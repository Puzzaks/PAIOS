part of '../engine.dart';

int? _parseIntField(dynamic raw) {
  if (raw is int) return raw;
  if (raw is num) return raw.toInt();
  if (raw is String) return int.tryParse(raw.trim());
  return null;
}

/// Normalizes heterogeneous native/wire download status strings into the
/// canonical states (`started`, `downloading`, `completed`, `failed`, `idle`).
String _normalizeDownloadStatus(dynamic raw) {
  final s = raw?.toString().trim().toLowerCase() ?? '';
  switch (s) {
    case 'started':
    case 'download_started':
    case 'downloadstarted':
      return 'started';
    case 'downloading':
    case 'progress':
    case 'download_progress':
    case 'downloadprogress':
      return 'downloading';
    case 'completed':
    case 'available':
    case 'download_completed':
    case 'downloadcompleted':
      return 'completed';
    case 'failed':
    case 'error':
    case 'download_failed':
    case 'downloadfailed':
      return 'failed';
    case 'idle':
      return 'idle';
    default:
      return s.isEmpty ? 'downloading' : s;
  }
}

/// AICore model download monitoring, network checks, stall recovery, and
/// sliding-window transfer speed tracking for `AIEngine`.
extension AIEngineDownloads on AIEngine {
  /// Appends a `status=info=value` download event entry to `modelDownloadLog`.
  void addDownloadLog(String log) {
    final parts = log.split("=");
    modelDownloadLog.add({
      "status": parts.isNotEmpty ? parts[0] : log,
      "info": parts.length > 1 ? parts[1] : "",
      "value": parts.length > 2 ? parts[2] : "",
      "time": DateTime.now().millisecondsSinceEpoch,
    });
    _notify();
  }

  /// Queries Android `ConnectivityManager` (with `connectivity_plus` fallback)
  /// to update and return metered/roaming network flags.
  Future<Map<String, dynamic>> getNetworkStatus() async {
    bool? metered;
    bool? roaming;
    if (_isAndroidPlatform) {
      try {
        final dynamic raw = await _localAiChannel
            .invokeMethod<dynamic>('getNetworkStatus')
            .timeout(const Duration(seconds: 2));
        if (raw is Map) {
          if (raw['isMetered'] is bool) {
            metered = raw['isMetered'] as bool;
          }
          if (raw['isRoaming'] is bool) {
            roaming = raw['isRoaming'] as bool;
          }
        }
      } catch (_) {}
    }
    if (metered == null || roaming == null) {
      try {
        final res = await Connectivity()
            .checkConnectivity()
            .timeout(const Duration(seconds: 2));
        metered ??= !res.contains(ConnectivityResult.wifi) &&
            !res.contains(ConnectivityResult.ethernet);
        roaming ??= false;
      } catch (_) {
        metered ??= isNetworkMetered;
        roaming ??= isNetworkRoaming;
      }
    }
    final bool nextMetered = metered;
    final bool nextRoaming = roaming;
    final bool changed =
        isNetworkMetered != nextMetered || isNetworkRoaming != nextRoaming;
    isNetworkMetered = nextMetered;
    isNetworkRoaming = nextRoaming;
    if (changed && !_disposed) {
      _notify();
    }
    return <String, dynamic>{
      'isMetered': isNetworkMetered,
      'isRoaming': isNetworkRoaming,
    };
  }

  /// Periodically monitors Wi-Fi connectivity during first-launch downloads
  /// to flag `waiting_network` transitions in `modelDownloadLog`.
  lateNetCheck() async {
    if (_lateNetCheckRunning) return;
    _lateNetCheckRunning = true;
    try {
      while (firstLaunch && !_disposed) {
        if (isAiCoreKnownUnavailable &&
            modelFeatureStatus != 'downloading' &&
            modelFeatureStatus != 'downloadable') {
          return;
        }
        unawaited(getNetworkStatus());
        try {
          final connectivityResult = await Connectivity()
              .checkConnectivity()
              .timeout(const Duration(seconds: 2));
          if (_disposed) return;
          if (!connectivityResult.contains(ConnectivityResult.wifi)) {
            if (modelDownloadLog.isNotEmpty) {
              if (!(modelDownloadLog[modelDownloadLog.length - 1]["info"] ==
                  "waiting_network")) {
                if (modelDownloadLog[modelDownloadLog.length - 1]["info"] ==
                    "downloading_model") {
                  addDownloadLog(
                    "Download=waiting_network=${modelDownloadLog[modelDownloadLog.length - 1]["value"]}",
                  );
                }
              }
            }
          } else {
            if (modelDownloadLog.isNotEmpty) {
              if ((modelDownloadLog[modelDownloadLog.length - 1]["info"] ==
                  "waiting_network")) {
                addDownloadLog(
                  "Download=downloading_model=${modelDownloadLog[modelDownloadLog.length - 1]["value"]}",
                );
              }
            }
          }
        } catch (_) {}
        await Future.delayed(const Duration(seconds: 2));
      }
    } finally {
      _lateNetCheckRunning = false;
    }
  }

  /// Formats a byte count (or bytes/sec when `isSpeed` is `true`) into a
  /// human-readable B/KB/MB/GB string.
  String convertSize(int size, [bool isSpeed = false]) {
    if (size < 1024) {
      return '$size B${isSpeed ? "/s" : ""}';
    } else if (size < 10240) {
      double sizeKb = size / 1024;
      return '${sizeKb.toStringAsFixed(2)} KB${isSpeed ? "/s" : ""}';
    } else if (size < 1048576) {
      double sizeKb = size / 1024;
      return '${sizeKb.toStringAsFixed(1)} KB${isSpeed ? "/s" : ""}';
    } else if (size < 10485760) {
      double sizeMb = size / 1048576;
      return '${sizeMb.toStringAsFixed(2)} MB${isSpeed ? "/s" : ""}';
    } else if (size < 104857600) {
      double sizeMb = size / 1048576;
      return '${sizeMb.toStringAsFixed(1)} MB${isSpeed ? "/s" : ""}';
    } else if (size < 1073741824) {
      double sizeGb = size / 1073741824;
      return '${sizeGb.toStringAsFixed(2)} GB${isSpeed ? "/s" : ""}';
    } else if (size < 10737418240) {
      double sizeGb = size / 1073741824;
      return '${sizeGb.toStringAsFixed(1)} GB${isSpeed ? "/s" : ""}';
    } else {
      double sizeGb = size / 1073741824;
      return '${sizeGb.toInt()} GB${isSpeed ? "/s" : ""}';
    }
  }

  /// Polls `modelDownloadLog` every 15s during first-launch downloads and
  /// auto-retries `checkEngine` up to `maxStallRetries` if progress stalls.
  lateProgressCheck() async {
    if (_lateProgressCheckRunning) return;
    _lateProgressCheckRunning = true;
    try {
      Map? lastUpdate;
      int unchangedTicks = 0;
      const int maxUnchangedTicks = 4; // 4 x 15s = 60s
      while (firstLaunch && !_disposed) {
        if (isAvailable) return;
        if (isAiCoreKnownUnavailable &&
            modelFeatureStatus != 'downloading' &&
            modelFeatureStatus != 'downloadable') {
          return;
        }
        await Future.delayed(const Duration(seconds: 15));
        if (_disposed || isAvailable) return;
        if (isAiCoreKnownUnavailable &&
            modelFeatureStatus != 'downloading' &&
            modelFeatureStatus != 'downloadable') {
          return;
        }
        if (modelDownloadLog.isEmpty) {
          lastUpdate = null;
          unchangedTicks = 0;
          continue;
        }
        final latest = modelDownloadLog.last;
        final latestStatus = latest["status"]?.toString();
        if (latestStatus == "Error" || latestStatus == "Available") {
          return;
        }
        if (latestStatus != "Download") {
          lastUpdate = null;
          unchangedTicks = 0;
          continue;
        }
        if (lastUpdate == null || !identical(lastUpdate, latest)) {
          lastUpdate = latest;
          unchangedTicks = 0;
          continue;
        }
        unchangedTicks++;
        if (unchangedTicks < maxUnchangedTicks) {
          continue;
        }
        unchangedTicks = 0;
        lastUpdate = null;
        if (_stallRetryCount < AIEngine.maxStallRetries) {
          _stallRetryCount++;
          await log(
            "model",
            "warning",
            "Stopped getting model download events; auto-retrying ($_stallRetryCount/${AIEngine.maxStallRetries})",
          );
          unawaited(checkEngine(isAutoRetry: true));
        } else {
          isDownloadingModel = false;
          const stallMsg =
              "Model download stalled. Tap Retry to restart the download.";
          lastAiCoreError = stallMsg;
          addDownloadLog("Error=Download=$stallMsg");
          await log(
            "model",
            "error",
            "Model download stalled after ${AIEngine.maxStallRetries} auto-retries",
          );
          return;
        }
      }
    } finally {
      _lateProgressCheckRunning = false;
    }
  }

  /// Probes active backend readiness and attaches the native AICore download
  /// status stream on Android when AICore is the active backend.
  Future<void> _checkEngineImpl({bool isAutoRetry = false}) async {
    if (_disposed) return;
    unawaited(getNetworkStatus());
    if ((isLlamaBackend && llamaService.isModelLoaded) ||
        (isRemoteApiBackend && isRemoteApiReady)) {
      await _statusSubscription?.cancel();
      _statusSubscription = null;
      if (modelInfo['status']?.toString().toLowerCase() == 'unavailable') {
        modelInfo = {};
      }
      isAvailable = true;
      isInitialized = true;
      isError = false;
      status = '';
      _isInitialAiCoreProbing = false;
      _notify();
      return;
    }
    if (isDemoMode) {
      _isInitialAiCoreProbing = false;
      await _statusSubscription?.cancel();
      _statusSubscription = null;
      modelDownloadLog.clear();
      modelInfo = PaiosDemoService.buildMockModelInfo(
        releaseStage: config.modelReleaseStage,
        preference: config.modelPreference,
      );
      isAvailable = true;
      isInitialized = true;
      isError = false;
      status = "";
      _notify();
      return;
    }
    if (!_isAndroidPlatform) {
      await _statusSubscription?.cancel();
      _statusSubscription = null;
      modelDownloadLog.clear();
      if (isLlamaBackend || isRemoteApiBackend) {
        if (modelInfo['status']?.toString().toLowerCase() == 'unavailable') {
          modelInfo = {};
        }
      } else {
        modelInfo = {
          'status': 'unavailable',
          'available': false,
          'statusCode': 0,
          'version': 'Unsupported platform',
        };
      }
      isAvailable = false;
      isInitialized = false;
      _notify();
      return;
    }
    if (!isAutoRetry) {
      _downloadErrorRetryCount = 0;
      _stallRetryCount = 0;
      _unavailableToastShown = false;
      modelDownloadLog.clear();
    }
    if (!isDownloadingModel) {
      try {
        await refreshModelInfo().timeout(const Duration(seconds: 12));
      } catch (_) {}
      if (_disposed) return;
      if (modelInfo.isNotEmpty &&
          await _maybeAutoEnableUnsupportedDebugDemo()) {
        return;
      }
    }
    await _statusSubscription?.cancel();
    _attachDownloadStatusSubscription();
    lateNetCheck();
    lateProgressCheck();
  }

  /// Subscribes to the native AICore download `EventChannel` and routes events
  /// through `_handleDownloadChannelEvent`.
  void _attachDownloadStatusSubscription({dynamic arguments}) {
    if (!_isAndroidPlatform || isDemoMode) {
      return;
    }
    final rawDownloadStream = arguments == null
        ? gemini.downloadChannel.receiveBroadcastStream()
        : gemini.downloadChannel.receiveBroadcastStream(arguments);
    gemini.statusStream = rawDownloadStream.map(
      (dynamic event) => event.toString(),
    );
    _statusSubscription = rawDownloadStream.listen(
      (dynamic event) async {
        await _handleDownloadChannelEvent(event);
      },
      onError: (e) async {
        if (isRemoteApiBackend || isLlamaBackend) return;
        await log("model", "error", e.toString());
        analyzeError("Received new status: ", e);
      },
      onDone: () {
        if (!_disposed) {
          _notify();
        }
      },
    );
  }


  /// Computes a ~1-second sliding-window download speed (bytes/sec) for `key`.
  double _computeSlidingWindowSpeed(String key, int bytesDownloaded) {
    final nowMs = DateTime.now().millisecondsSinceEpoch;
    final samples = _downloadSpeedSamples.putIfAbsent(key, () => []);
    if (samples.isNotEmpty && bytesDownloaded < samples.last.bytes) {
      samples.clear();
    }
    samples.add((timeMs: nowMs, bytes: bytesDownloaded));

    // Keep roughly a 1-second sliding window while retaining an anchor sample
    // so speed stays stable across irregular update intervals.
    while (samples.length > 2 &&
        (nowMs - samples.first.timeMs) > 1000 &&
        (nowMs - samples[1].timeMs) >= 1000) {
      samples.removeAt(0);
    }

    if (samples.length < 2) {
      return variantDownloads[key]?.bytesPerSec ?? 0.0;
    }
    final dtMs = samples.last.timeMs - samples.first.timeMs;
    final dBytes = samples.last.bytes - samples.first.bytes;
    if (dtMs <= 0 || dBytes < 0) {
      return variantDownloads[key]?.bytesPerSec ?? 0.0;
    }
    return (dBytes * 1000.0) / dtMs;
  }

  @visibleForTesting
  Future<void> handleDownloadChannelEvent(dynamic event) =>
      _handleDownloadChannelEvent(event);

  /// Dispatches a raw download channel event (Map, JSON string, or legacy
  /// `Status=Info=Value` string) to the appropriate handler.
  Future<void> _handleDownloadChannelEvent(dynamic event) async {
    if (_disposed) return;
    if (event is Map) {
      await _handleStructuredDownloadEvent(Map<dynamic, dynamic>.from(event));
      return;
    }
    final rawStr = event?.toString() ?? '';
    final trimmed = rawStr.trim();
    if (trimmed.startsWith('{')) {
      try {
        final decoded = jsonDecode(trimmed);
        if (decoded is Map) {
          await _handleStructuredDownloadEvent(decoded);
          return;
        }
      } catch (_) {}
    }
    await handleDownloadStatus(rawStr);
  }

  /// Processes a structured per-variant download event map, updating
  /// `variantDownloads`, speed samples, and `modelDownloadLog`.
  Future<void> _handleStructuredDownloadEvent(Map<dynamic, dynamic> map) async {
    if (_disposed) return;
    final rawVariantKey = map['variantKey']?.toString().trim() ?? '';
    String? rawStage = map['releaseStage']?.toString();
    String? rawPref = map['preference']?.toString();
    if ((rawStage == null || rawStage.trim().isEmpty) &&
        rawVariantKey.contains(':')) {
      final parts = rawVariantKey.split(':');
      rawStage = parts[0];
      if ((rawPref == null || rawPref.trim().isEmpty) && parts.length > 1) {
        rawPref = parts[1];
      }
    }
    final stage = AppConfig.normalizeReleaseStage(
      rawStage ?? config.modelReleaseStage,
    );
    final pref = AppConfig.normalizePreference(
      rawPref ?? config.modelPreference,
    );
    final key = rawVariantKey.isNotEmpty ? rawVariantKey : '$stage:$pref';

    final statusNorm = _normalizeDownloadStatus(map['status']);
    final incomingBytes = _parseIntField(
      map['bytes'] ?? map['bytesDownloaded'] ?? map['totalBytesDownloaded'],
    );
    final incomingTotal = _parseIntField(
      map['bytesToDownload'] ?? map['totalBytes'],
    );
    final previous = variantDownloads[key];

    final int resolvedTotalBytes;
    if (incomingTotal != null && incomingTotal > 0) {
      resolvedTotalBytes = incomingTotal;
    } else if (previous != null && previous.totalBytes > 0) {
      resolvedTotalBytes = previous.totalBytes;
    } else {
      resolvedTotalBytes = usualModelSize;
    }

    final int resolvedBytes =
        incomingBytes ?? previous?.bytesDownloaded ?? 0;

    switch (statusNorm) {
      case 'started':
        _downloadSpeedSamples[key] = [
          (timeMs: DateTime.now().millisecondsSinceEpoch, bytes: resolvedBytes),
        ];
        variantDownloads[key] = PaiosVariantDownloadState(
          releaseStage: stage,
          preference: pref,
          variantKey: key,
          status: 'started',
          bytesDownloaded: resolvedBytes,
          totalBytes: resolvedTotalBytes,
          bytesPerSec: 0.0,
        );
        isDownloadingModel = true;
        if (modelDownloadLog.isEmpty ||
            modelDownloadLog.last['info'] != 'downloading_model') {
          addDownloadLog('Download=downloading_model=$resolvedBytes');
        } else {
          _notify();
        }
        break;

      case 'downloading':
        final speed = _computeSlidingWindowSpeed(key, resolvedBytes);
        variantDownloads[key] = PaiosVariantDownloadState(
          releaseStage: stage,
          preference: pref,
          variantKey: key,
          status: 'downloading',
          bytesDownloaded: resolvedBytes,
          totalBytes: resolvedTotalBytes,
          bytesPerSec: speed,
        );
        isDownloadingModel = true;
        final lastVal = modelDownloadLog.isNotEmpty
            ? (modelDownloadLog.last['value']?.toString() ?? '')
            : '';
        final parsedLast = int.tryParse(lastVal);
        if (modelDownloadLog.isEmpty ||
            (!lastVal.contains('error') &&
                (parsedLast == null || resolvedBytes > parsedLast))) {
          if (parsedLast != null && resolvedBytes > parsedLast) {
            _stallRetryCount = 0;
          }
          addDownloadLog('Download=downloading_model=$resolvedBytes');
        } else {
          _notify();
        }
        break;

      case 'completed':
        _downloadSpeedSamples.remove(key);
        final finalBytes =
            resolvedBytes > 0 ? resolvedBytes : resolvedTotalBytes;
        variantDownloads[key] = PaiosVariantDownloadState(
          releaseStage: stage,
          preference: pref,
          variantKey: key,
          status: 'completed',
          bytesDownloaded: finalBytes,
          totalBytes: resolvedTotalBytes,
          bytesPerSec: 0.0,
        );
        isDownloadingModel =
            variantDownloads.values.any((s) => s.isDownloading);
        addDownloadLog('Available=Download=0');
        await refreshModelInfo();
        break;

      case 'failed':
        _downloadSpeedSamples.remove(key);
        final errMsg = (map['error'] ?? map['message'] ?? 'Download failed')
            .toString()
            .trim();
        lastAiCoreError = errMsg;
        variantDownloads[key] = PaiosVariantDownloadState(
          releaseStage: stage,
          preference: pref,
          variantKey: key,
          status: 'failed',
          bytesDownloaded: resolvedBytes,
          totalBytes: resolvedTotalBytes,
          bytesPerSec: 0.0,
          error: errMsg,
        );
        isDownloadingModel =
            variantDownloads.values.any((s) => s.isDownloading);
        addDownloadLog('Error=Download=$errMsg');
        break;

      default:
        variantDownloads[key] = (previous ??
                PaiosVariantDownloadState(
                  releaseStage: stage,
                  preference: pref,
                  variantKey: key,
                ))
            .copyWith(
          status: statusNorm,
          bytesDownloaded: resolvedBytes,
          totalBytes: resolvedTotalBytes,
        );
        isDownloadingModel =
            variantDownloads.values.any((s) => s.isDownloading);
        _notify();
    }
  }

  /// Processes legacy `Status=Info=Value` AICore download status strings,
  /// managing availability re-checks, retry counters, and error toasts.
  @visibleForTesting
  Future<void> handleDownloadStatus(String downloadStatus) async {
    if (_disposed) return;
    if (isRemoteApiBackend || isLlamaBackend) return;
    if (_isInitialAiCoreProbing) {
      _isInitialAiCoreProbing = false;
    }
    final parts = downloadStatus.split("=");
    final activeKey = '$activeReleaseStage:$activePreference';
    switch (parts[0]) {
      case "Available":
      case "available":
        final fetchedInfo = await gemini
            .getModelInfo(
              releaseStage: config.modelReleaseStage,
              preference: config.modelPreference,
            )
            .timeout(
              const Duration(seconds: 12),
              onTimeout: () => <String, dynamic>{},
            );
        if (_disposed) return;
        if (fetchedInfo.isNotEmpty) {
          modelInfo = fetchedInfo;
        }
        final bool reportedAvailable = _modelBool("available") ||
            hasAnyAvailableModel ||
            modelFeatureStatus == "available";
        if (reportedAvailable) {
          final String reportedVersion =
              (modelInfo["version"]?.toString() ?? "").trim();
          if (reportedVersion.isEmpty) {
            modelInfo = {
              ...modelInfo,
              "version": "gemini-nano",
            };
          }
          isAvailable = true;
          _downloadErrorRetryCount = 0;
          _unavailableToastShown = false;
          _downloadSpeedSamples.remove(activeKey);
          final prev = variantDownloads[activeKey];
          if (prev != null && (prev.isDownloading || prev.isFailed)) {
            final total = prev.totalBytes > 0 ? prev.totalBytes : usualModelSize;
            variantDownloads[activeKey] = prev.copyWith(
              status: 'completed',
              bytesDownloaded: total,
              totalBytes: total,
              bytesPerSec: 0.0,
              clearError: true,
            );
          }
          isDownloadingModel =
              variantDownloads.values.any((s) => s.isDownloading);
          addDownloadLog("Available=Available=0");
          await log("model", "info", "Model is ready");
          _notify();
        } else if (!reportedAvailable &&
            (fetchedInfo.isEmpty || modelInfo["version"] == null)) {
          if (_downloadErrorRetryCount < AIEngine.maxDownloadErrorRetries) {
            _downloadErrorRetryCount++;
            final String reason = fetchedInfo.isEmpty
                ? "getModelInfo timed out after 12s"
                : "Model version was not reported";
            await log(
              "model",
              "warning",
              "$reason, trying again ($_downloadErrorRetryCount/${AIEngine.maxDownloadErrorRetries})",
            );
            await Future.delayed(const Duration(seconds: 2));
            if (!_disposed) {
              await checkEngine(isAutoRetry: true);
            }
          } else {
            isAvailable = false;
            _notify();
          }
        } else {
          final subState = parts.length > 1 ? parts[1] : "";
          if (subState == "Download") {
            if (modelDownloadLog.isEmpty ||
                modelDownloadLog.last["info"] != "waiting_network") {
              addDownloadLog("Download=downloading_model=0");
              await log("model", "info", "Downloading model");
            }
          } else {
            addDownloadLog(downloadStatus);
          }
        }
        break;
      case "Download":
        final parsedIncoming =
            parts.length > 2 ? int.tryParse(parts[2]) : null;
        if (parsedIncoming != null) {
          final prev = variantDownloads[activeKey];
          final total = (prev != null && prev.totalBytes > 0)
              ? prev.totalBytes
              : usualModelSize;
          final speed = _computeSlidingWindowSpeed(activeKey, parsedIncoming);
          variantDownloads[activeKey] = PaiosVariantDownloadState(
            releaseStage: activeReleaseStage,
            preference: activePreference,
            variantKey: activeKey,
            status: 'downloading',
            bytesDownloaded: parsedIncoming,
            totalBytes: total,
            bytesPerSec: speed,
          );
          isDownloadingModel = true;
        }
        if (modelDownloadLog.isEmpty) {
          addDownloadLog(downloadStatus);
        } else {
          final lastVal = modelDownloadLog.last["value"]?.toString() ?? "";
          if (!lastVal.contains("error")) {
            final parsedLast = int.tryParse(lastVal);
            if (parsedLast != null) {
              await log(
                "model",
                "info",
                "Downloading, ${convertSize(parsedLast, false)}",
              );
            }
            if (parsedIncoming != null &&
                (parsedLast == null || parsedIncoming > parsedLast)) {
              if (parsedLast != null && parsedIncoming > parsedLast) {
                _stallRetryCount = 0;
              }
              addDownloadLog(downloadStatus);
            }
          }
        }
        break;
      case "Error":
        final errInfo = parts.length > 1 ? parts[1] : "";
        final errDetail = parts.length > 2 ? parts[2] : downloadStatus;
        lastAiCoreError = errDetail;
        if (variantDownloads.containsKey(activeKey) &&
            variantDownloads[activeKey]!.isDownloading) {
          _downloadSpeedSamples.remove(activeKey);
          variantDownloads[activeKey] = variantDownloads[activeKey]!.copyWith(
            status: 'failed',
            bytesPerSec: 0.0,
            error: errDetail,
          );
          isDownloadingModel =
              variantDownloads.values.any((s) => s.isDownloading);
        }
        addDownloadLog(downloadStatus);
        await log("model", "error", errDetail);
        if (errDetail.contains("1-DOWNLOAD_ERROR")) {
          if (_downloadErrorRetryCount < AIEngine.maxDownloadErrorRetries) {
            _downloadErrorRetryCount++;
            await log(
              "model",
              "warning",
              "Download error ($errDetail); retrying ($_downloadErrorRetryCount/${AIEngine.maxDownloadErrorRetries})",
              sendRemote: false,
            );
            await Future.delayed(const Duration(seconds: 2));
            if (!_disposed) {
              await checkEngine(isAutoRetry: true);
            }
          } else {
            isAvailable = false;
            _notify();
            if (!firstLaunch && !_unavailableToastShown) {
              _unavailableToastShown = true;
              await _showToast(_unavailableToastText());
            }
          }
        } else if (errInfo == "AICore" || errDetail == "Unavailable") {
          isAvailable = false;
          if (await _maybeAutoEnableUnsupportedDebugDemo()) {
            break;
          }
          _notify();
          if (!firstLaunch && !_unavailableToastShown) {
            _unavailableToastShown = true;
            await _showToast(_unavailableToastText());
          }
        } else {
          if (!_unavailableToastShown) {
            _unavailableToastShown = true;
            await _showToast(_unavailableToastText());
          }
        }
        break;
      default:
        addDownloadLog(downloadStatus);
    }
  }

}
