part of '../llama_local_service.dart';

/// Download queue, EMA speed/ETA tracking, and native/Dart parallel transfer
/// orchestration for `LlamaLocalService`.
extension _LlamaDownloadManager on LlamaLocalService {
  Duration? _downloadEtaImpl() {
    if (_emaBytesPerSec > 1024 && _downloadTotalBytes > _downloadReceivedBytes) {
      final remainingSeconds =
          ((_downloadTotalBytes - _downloadReceivedBytes) / _emaBytesPerSec)
              .round();
      if (remainingSeconds > 0) {
        return Duration(seconds: remainingSeconds);
      }
    }
    return null;
  }

  /// Formats `downloadEta` as a compact human-readable duration (`1h 12m`, `4m 20s`, `15s`).
  String _downloadEtaLabelImpl() {
    final eta = downloadEta;
    if (eta == null) return '';
    final totalSeconds = eta.inSeconds;
    if (totalSeconds <= 0) return '';
    final hours = totalSeconds ~/ 3600;
    final minutes = (totalSeconds % 3600) ~/ 60;
    final seconds = totalSeconds % 60;
    if (hours > 0) {
      return minutes > 0 ? '${hours}h ${minutes}m' : '${hours}h';
    }
    if (minutes > 0) {
      return seconds > 0 ? '${minutes}m ${seconds}s' : '${minutes}m';
    }
    return '${seconds}s';
  }

  void _resetDownloadSpeedState() {
    _emaBytesPerSec = 0.0;
    _lastUiNotifyAt = null;
  }

  void _updateEmaSpeed(double instantBytesPerSec) {
    if (instantBytesPerSec <= 0 || !instantBytesPerSec.isFinite) return;
    if (_emaBytesPerSec <= 0) {
      _emaBytesPerSec = instantBytesPerSec;
    } else {
      _emaBytesPerSec =
          (LlamaLocalService._emaSpeedAlpha * instantBytesPerSec) +
              ((1.0 - LlamaLocalService._emaSpeedAlpha) * _emaBytesPerSec);
    }
  }

  void _notifyDownloadProgress({bool force = false}) {
    final now = DateTime.now();
    if (force ||
        _downloadProgress >= 0.999 ||
        _lastUiNotifyAt == null ||
        now.difference(_lastUiNotifyAt!) >=
            LlamaLocalService._downloadUiNotifyInterval) {
      _lastUiNotifyAt = now;
      _safeNotifyListeners();
    }
  }

  /// Returns `true` if `id` or `filename` is already active or waiting in `_downloadQueue`.
  bool _isDuplicateDownload(String id, String filename) {
    final lowerName = llama_catalog.ggufBasename(filename).toLowerCase();
    if (_isDownloading) {
      if (_activeDownloadId == id) return true;
      if (_activeDownloadFilename != null &&
          _activeDownloadFilename!.toLowerCase() == lowerName) {
        return true;
      }
    }
    for (final q in _downloadQueue) {
      if (q.id == id) return true;
      if (llama_catalog.ggufBasename(q.filename).toLowerCase() == lowerName) {
        return true;
      }
    }
    return false;
  }

  void _cancelQueuedDownloadImpl(String id) {
    final before = _downloadQueue.length;
    _downloadQueue.removeWhere((q) => q.id == id);
    if (_downloadQueue.length != before) {
      _safeNotifyListeners();
    }
  }

  void _clearDownloadQueueImpl() {
    if (_downloadQueue.isEmpty) return;
    _downloadQueue.clear();
    _safeNotifyListeners();
  }

  /// Dequeues and starts the next pending GGUF download when the service is idle.
  void _pumpDownloadQueue() {
    if (_disposed || _isDownloading || _downloadQueue.isEmpty) return;
    final next = _downloadQueue.removeAt(0);
    _safeNotifyListeners();
    unawaited(
      _runSingleGgufDownload(
        id: next.id,
        name: next.displayName,
        filename: next.filename,
        url: next.url,
        expectedBytes: next.expectedBytes,
        hfToken: next.hfToken,
      ),
    );
  }

  /// Expands single/multi-shard GGUF and optional `mmproj` specs into queue items,
  /// deduplicates them, and starts the first item immediately if idle.
  Future<String?> _enqueueDownloadImpl({
    required String repoId,
    required String filename,
    String? displayName,
    int? expectedBytes,
    List<String>? shardFilenames,
    List<int?>? shardSizes,
    String? url,
    String? hfToken,
    String? mmprojRepoPath,
    String? mmprojFilename,
    int mmprojSizeBytes = 0,
  }) async {
    final trimmedRepo = repoId.trim();
    final List<QueuedGgufDownload> candidates = <QueuedGgufDownload>[];

    if (shardFilenames != null && shardFilenames.length > 1) {
      final int total = shardFilenames.length;
      final String baseDisplay =
          (displayName != null && displayName.trim().isNotEmpty)
              ? displayName.trim()
              : llama_catalog.cleanGgufModelDisplayName(filename);
      for (int i = 0; i < total; i++) {
        final rawShardPath = shardFilenames[i].trim();
        if (rawShardPath.isEmpty) continue;
        final safeShardName = llama_catalog.ggufBasename(rawShardPath);
        if (safeShardName.isEmpty) continue;
        final int shardBytes = (shardSizes != null &&
                i < shardSizes.length &&
                (shardSizes[i] ?? 0) > 0)
            ? shardSizes[i]!
            : 0;
        final String shardUrl = trimmedRepo.isNotEmpty
            ? 'https://huggingface.co/$trimmedRepo/resolve/main/${Uri.encodeFull(rawShardPath)}'
            : rawShardPath;
        final String shardId =
            trimmedRepo.isNotEmpty ? '$trimmedRepo:$safeShardName' : safeShardName;
        candidates.add(
          QueuedGgufDownload(
            id: shardId,
            repoId: trimmedRepo,
            filename: safeShardName,
            displayName: '$baseDisplay (${i + 1}/$total)',
            expectedBytes: shardBytes,
            shardIndex: i + 1,
            shardTotal: total,
            url: shardUrl,
            hfToken: hfToken,
          ),
        );
      }
    } else {
      final rawPath = filename.trim();
      final safeName = llama_catalog.ggufBasename(rawPath);
      if (safeName.isEmpty) {
        _lastError = 'Invalid model filename.';
        _safeNotifyListeners();
        return null;
      }
      final String resolvedUrl = (url != null && url.trim().isNotEmpty)
          ? url.trim()
          : 'https://huggingface.co/$trimmedRepo/resolve/main/${Uri.encodeFull(rawPath)}';
      final String itemId =
          trimmedRepo.isNotEmpty ? '$trimmedRepo:$safeName' : safeName;
      final String itemDisplay =
          (displayName != null && displayName.trim().isNotEmpty)
              ? displayName.trim()
              : llama_catalog.cleanGgufModelDisplayName(safeName);
      candidates.add(
        QueuedGgufDownload(
          id: itemId,
          repoId: trimmedRepo,
          filename: safeName,
          displayName: itemDisplay,
          expectedBytes:
              (expectedBytes != null && expectedBytes > 0) ? expectedBytes : 0,
          shardIndex: 1,
          shardTotal: 1,
          url: resolvedUrl,
          hfToken: hfToken,
        ),
      );
    }

    final String trimmedMmprojPath = mmprojRepoPath?.trim() ?? '';
    final String trimmedMmprojName = mmprojFilename?.trim() ?? '';
    if (trimmedMmprojPath.isNotEmpty || trimmedMmprojName.isNotEmpty) {
      final String rawMmprojPath =
          trimmedMmprojPath.isNotEmpty ? trimmedMmprojPath : trimmedMmprojName;
      final String baseMmprojName = trimmedMmprojName.isNotEmpty
          ? llama_catalog.ggufBasename(trimmedMmprojName)
          : llama_catalog.ggufBasename(rawMmprojPath);
      if (baseMmprojName.isNotEmpty) {
        final String slug = llama_catalog.ggufRepoSlug(trimmedRepo);
        final String collisionFreeName =
            slug.isNotEmpty ? '${slug}__$baseMmprojName' : baseMmprojName;
        final String mmprojUrl =
            (rawMmprojPath.startsWith('http://') ||
                    rawMmprojPath.startsWith('https://'))
                ? rawMmprojPath
                : 'https://huggingface.co/$trimmedRepo/resolve/main/${Uri.encodeFull(rawMmprojPath)}';
        final String mmprojId = trimmedRepo.isNotEmpty
            ? '$trimmedRepo:$collisionFreeName'
            : collisionFreeName;
        final String baseDisplay =
            (displayName != null && displayName.trim().isNotEmpty)
                ? displayName.trim()
                : llama_catalog.cleanGgufModelDisplayName(filename);
        candidates.add(
          QueuedGgufDownload(
            id: mmprojId,
            repoId: trimmedRepo,
            filename: collisionFreeName,
            displayName: '$baseDisplay (Vision Projector)',
            expectedBytes: mmprojSizeBytes > 0 ? mmprojSizeBytes : 0,
            shardIndex: 1,
            shardTotal: 1,
            url: mmprojUrl,
            hfToken: hfToken,
          ),
        );
      }
    }

    if (candidates.isEmpty) return null;

    final List<QueuedGgufDownload> toAdd = <QueuedGgufDownload>[];
    for (final item in candidates) {
      if (_isDuplicateDownload(item.id, item.filename)) continue;
      final lowerName = item.filename.toLowerCase();
      if (toAdd.any(
        (e) => e.id == item.id || e.filename.toLowerCase() == lowerName,
      )) {
        continue;
      }
      toAdd.add(item);
    }

    if (toAdd.isEmpty) return null;

    if (_isDownloading) {
      _downloadQueue.addAll(toAdd);
      _log(
        'info',
        'GGUF: Queued ${toAdd.length} download(s) (${toAdd.first.displayName}); queue size=${_downloadQueue.length}',
      );
      _safeNotifyListeners();
      return null;
    }

    final first = toAdd.first;
    if (toAdd.length > 1) {
      _downloadQueue.addAll(toAdd.skip(1));
      _safeNotifyListeners();
    }
    return _runSingleGgufDownload(
      id: first.id,
      name: first.displayName,
      filename: first.filename,
      url: first.url,
      expectedBytes: first.expectedBytes,
      hfToken: first.hfToken,
    );
  }

  /// Queues or immediately starts a custom single-file GGUF URL download.
  Future<String?> _downloadCustomGgufImpl({
    required String id,
    required String name,
    required String filename,
    required String url,
    int expectedBytes = 0,
    String? hfToken,
  }) async {
    final safeFilename = llama_catalog.ggufBasename(filename);
    if (safeFilename.isEmpty) {
      _lastError = 'Invalid model filename.';
      _safeNotifyListeners();
      return null;
    }

    if (_isDownloading) {
      if (!_isDuplicateDownload(id, safeFilename)) {
        _downloadQueue.add(
          QueuedGgufDownload(
            id: id,
            repoId: '',
            filename: safeFilename,
            displayName: name,
            expectedBytes: expectedBytes > 0 ? expectedBytes : 0,
            shardIndex: 1,
            shardTotal: 1,
            url: url,
            hfToken: hfToken,
          ),
        );
        _log(
          'info',
          'GGUF: Queued $name; queue size=${_downloadQueue.length}',
        );
        _safeNotifyListeners();
      }
      return null;
    }

    return _runSingleGgufDownload(
      id: id,
      name: name,
      filename: safeFilename,
      url: url,
      expectedBytes: expectedBytes,
      hfToken: hfToken,
    );
  }

  /// Executes one GGUF download with free-storage guard (256 MB margin), Android
  /// native parallel fallback to 8x `DartParallelDownloader`, and GGUF magic validation.
  Future<String?> _runSingleGgufDownload({
    required String id,
    required String name,
    required String filename,
    required String url,
    int expectedBytes = 0,
    String? hfToken,
  }) async {
    if (_isDownloading) return null;
    if (_deviceInfo == null || _deviceInfo!.modelsDir.isEmpty) {
      await refreshStatus();
    }
    final modelsDir = _deviceInfo?.modelsDir ?? '';
    if (modelsDir.isEmpty) {
      _lastError = 'Models directory is unavailable.';
      _safeNotifyListeners();
      Future.microtask(_pumpDownloadQueue);
      return null;
    }

    final int freeBytes = _deviceInfo?.freeStorageBytes ?? 0;
    const int safetyMarginBytes = 256 * 1024 * 1024;
    if (freeBytes > 0 &&
        expectedBytes > 0 &&
        (expectedBytes + safetyMarginBytes) > freeBytes) {
      _lastError = 'insufficient_storage';
      _log(
        'warning',
        'GGUF: Insufficient storage for $name (need ~${((expectedBytes + safetyMarginBytes) / (1024 * 1024)).round()} MB, free ${(freeBytes / (1024 * 1024)).round()} MB)',
      );
      _safeNotifyListeners();
      Future.microtask(_pumpDownloadQueue);
      return null;
    }

    final safeFilename = llama_catalog.ggufBasename(filename);
    if (safeFilename.isEmpty) {
      _lastError = 'Invalid model filename.';
      _safeNotifyListeners();
      Future.microtask(_pumpDownloadQueue);
      return null;
    }

    final int sessionId = ++_downloadSessionSeq;
    _isDownloading = true;
    _activeDownloadId = id;
    _activeDownloadName = name;
    _activeDownloadFilename = safeFilename;
    _downloadProgress = 0.0;
    _downloadReceivedBytes = 0;
    _downloadTotalBytes = expectedBytes > 0 ? expectedBytes : 0;
    _resetDownloadSpeedState();
    final approxMb =
        expectedBytes > 0 ? (expectedBytes / (1024 * 1024)).round() : 0;
    _downloadStatusText = approxMb > 0 ? '0 / $approxMb MB' : '0 MB';
    _lastError = null;
    _downloadCancelled = false;
    _safeNotifyListeners();
    _log(
      'info',
      'GGUF: Downloading $name${approxMb > 0 ? ' (~$approxMb MB)' : ''}',
    );

    DartParallelDownloader? downloader;
    try {
      if (LlamaLocalService._isAndroidPlatform) {
        final nativeResult = await _tryNativeParallelDownload(
          id: id,
          name: name,
          filename: safeFilename,
          url: url,
          expectedBytes: expectedBytes,
          hfToken: hfToken,
        );
        if (nativeResult.handled) {
          return nativeResult.path;
        }
      }

      final dir = Directory(modelsDir);
      if (!await dir.exists()) {
        await dir.create(recursive: true);
      }
      final finalPath = '${dir.path}${Platform.pathSeparator}$safeFilename';
      final partFile = File('$finalPath.part');
      final metaFile = File('$finalPath.part.meta');

      downloader = DartParallelDownloader(
        connections: 8,
        minParallelBytes: 16 * 1024 * 1024,
      );
      _activeDartDownloader = downloader;
      if (_downloadCancelled || _disposed) {
        downloader.cancel(deletePartial: false);
      }

      final result = await downloader.download(
        url: url,
        finalPath: finalPath,
        hfToken: hfToken,
        expectedBytes: expectedBytes,
        renameOnComplete: false,
        onProgress: (receivedBytes, totalBytes, instantBps) {
          if (_downloadCancelled || _disposed) return;
          _downloadReceivedBytes = receivedBytes;
          if (totalBytes > 0) {
            _downloadTotalBytes = totalBytes;
          }
          _updateEmaSpeed(instantBps);
          _downloadProgress = _downloadTotalBytes > 0
              ? (_downloadReceivedBytes / _downloadTotalBytes).clamp(0.0, 1.0)
              : 0.0;
          final recMb = (_downloadReceivedBytes / (1024 * 1024)).round();
          final totalMb = _downloadTotalBytes > 0
              ? (_downloadTotalBytes / (1024 * 1024)).round().clamp(1, 1 << 30)
              : 0;
          _downloadStatusText =
              totalMb > 0 ? '$recMb / $totalMb MB' : '$recMb MB';
          _notifyDownloadProgress();
        },
      );

      if (_downloadCancelled || _disposed) {
        _log('warning', 'GGUF: Download cancelled ($name)');
        return null;
      }

      final validMagic = await llama_catalog.hasValidGgufMagic(partFile);
      if (!validMagic) {
        if (await partFile.exists()) {
          await partFile.delete();
        }
        if (await metaFile.exists()) {
          await metaFile.delete();
        }
        _lastError = 'Downloaded file is not a valid GGUF model.';
        _log('error', 'GGUF: Download failed ($name): $_lastError');
        return null;
      }

      final targetFile = File(finalPath);
      if (await targetFile.exists()) {
        await targetFile.delete();
      }
      await partFile.rename(finalPath);
      if (await metaFile.exists()) {
        try {
          await metaFile.delete();
        } catch (_) {
          // Best-effort cleanup of stale sidecar metadata.
        }
      }

      final int finalReceived = result.receivedBytes;
      final int finalTotal =
          result.totalBytes > 0 ? result.totalBytes : finalReceived;
      final int totalMb = finalTotal > 0
          ? (finalTotal / (1024 * 1024)).round().clamp(1, 1 << 30)
          : 0;

      _downloadProgress = 1.0;
      _downloadReceivedBytes = finalReceived;
      _downloadTotalBytes = finalTotal;
      _resetDownloadSpeedState();
      final finalMb = (finalReceived / (1024 * 1024)).round();
      _downloadStatusText =
          totalMb > 0 ? '$finalMb / $totalMb MB' : '$finalMb MB';
      _log(
        'info',
        'GGUF: Downloaded $name ($finalMb MB${result.usedParallel ? ', 8x parallel' : ''})',
      );
      await refreshStatus();
      return finalPath;
    } on DownloadCancelledException {
      _log('warning', 'GGUF: Download cancelled ($name)');
      return null;
    } catch (e) {
      if (_downloadCancelled) {
        _log('warning', 'GGUF: Download cancelled ($name)');
      } else {
        _lastError = e.toString();
        _log('error', 'GGUF: Download failed ($name): $_lastError');
      }
      return null;
    } finally {
      if (downloader != null && identical(_activeDartDownloader, downloader)) {
        _activeDartDownloader = null;
      }
      if (_downloadSessionSeq == sessionId) {
        _isDownloading = false;
        _activeDownloadId = null;
        _activeDownloadName = null;
        _activeDownloadFilename = null;
        _resetDownloadSpeedState();
        _safeNotifyListeners();
      }
      if (!_disposed) {
        Future.microtask(_pumpDownloadQueue);
      }
    }
  }

  /// Attempts Android's native parallel downloader via MethodChannel/EventChannel,
  /// returning `handled: false` on `MissingPluginException` so Dart fallback runs.
  Future<({bool handled, String? path})> _tryNativeParallelDownload({
    required String id,
    required String name,
    required String filename,
    required String url,
    required int expectedBytes,
    String? hfToken,
  }) async {
    final completer = Completer<String?>();
    _nativeDownloadCompleter = completer;
    _usingNativeDownloader = true;
    bool fallbackToDart = false;
    int lastSampleBytes = 0;
    DateTime? lastSampleAt;

    final sub =
        LlamaLocalService._downloadEventChannel.receiveBroadcastStream().listen(
      (dynamic event) {
        if (event is! Map) return;
        final eventId = event['id']?.toString();
        if (eventId != null && eventId.isNotEmpty && eventId != id) return;

        final status = event['status']?.toString() ?? '';
        final int receivedBytes = LlamaDeviceInfo.parseInt(event['receivedBytes']);
        final int totalBytesRaw = LlamaDeviceInfo.parseInt(event['totalBytes']);
        final int totalBytes = totalBytesRaw > 0
            ? totalBytesRaw
            : (expectedBytes > 0 ? expectedBytes : _downloadTotalBytes);
        final rawBps = event['bytesPerSec'];
        final double bps = rawBps is num
            ? rawBps.toDouble()
            : (double.tryParse(rawBps?.toString() ?? '') ?? 0.0);

        final now = DateTime.now();
        double instantBps = bps > 0 ? bps : 0.0;
        if (instantBps <= 0 &&
            lastSampleAt != null &&
            receivedBytes > lastSampleBytes) {
          final elapsedMs = now.difference(lastSampleAt!).inMilliseconds;
          if (elapsedMs > 0) {
            instantBps =
                ((receivedBytes - lastSampleBytes) * 1000.0) / elapsedMs;
          }
        }
        if (lastSampleAt == null || receivedBytes > lastSampleBytes) {
          lastSampleBytes = receivedBytes >= 0 ? receivedBytes : lastSampleBytes;
          lastSampleAt = now;
        }

        if (receivedBytes >= 0) {
          _downloadReceivedBytes = receivedBytes;
        }
        if (totalBytes > 0) {
          _downloadTotalBytes = totalBytes;
        }
        _updateEmaSpeed(instantBps);
        if (_downloadTotalBytes > 0) {
          _downloadProgress =
              (_downloadReceivedBytes / _downloadTotalBytes).clamp(0.0, 1.0);
        }
        final int recMb = (_downloadReceivedBytes / (1024 * 1024)).round();
        final int totalMb = _downloadTotalBytes > 0
            ? (_downloadTotalBytes / (1024 * 1024)).round().clamp(1, 1 << 30)
            : 0;
        _downloadStatusText =
            totalMb > 0 ? '$recMb / $totalMb MB' : '$recMb MB';

        if (status == 'done') {
          _downloadProgress = 1.0;
          _resetDownloadSpeedState();
          final path = event['path']?.toString().trim();
          _log('info', 'GGUF: Downloaded $name ($recMb MB)');
          _safeNotifyListeners();
          if (!completer.isCompleted) {
            completer.complete(
              (path != null && path.isNotEmpty) ? path : null,
            );
          }
        } else if (status == 'cancelled') {
          _resetDownloadSpeedState();
          _log('warning', 'GGUF: Download cancelled ($name)');
          _safeNotifyListeners();
          if (!completer.isCompleted) {
            completer.complete(null);
          }
        } else if (status == 'error') {
          _resetDownloadSpeedState();
          final err = event['error']?.toString().trim();
          _lastError =
              (err != null && err.isNotEmpty) ? err : 'Download failed.';
          _log('error', 'GGUF: Download failed ($name): $_lastError');
          _safeNotifyListeners();
          if (!completer.isCompleted) {
            completer.complete(null);
          }
        } else {
          _notifyDownloadProgress();
        }
      },
      onError: (Object error) {
        if (error is MissingPluginException || error is UnsupportedError) {
          fallbackToDart = true;
        } else {
          _lastError = error.toString();
          _log('error', 'GGUF: Download failed ($name): $_lastError');
          _safeNotifyListeners();
        }
        if (!completer.isCompleted) {
          completer.complete(null);
        }
      },
      onDone: () {
        if (!completer.isCompleted) {
          completer.complete(null);
        }
      },
    );
    _nativeDownloadSub = sub;

    try {
      final trimmedToken = hfToken?.trim();
      await LlamaLocalService._methodChannel.invokeMethod<dynamic>(
        'startParallelDownload',
        <String, dynamic>{
          'id': id,
          'name': name,
          'filename': filename,
          'url': url,
          'hfToken':
              (trimmedToken != null && trimmedToken.isNotEmpty) ? trimmedToken : null,
        },
      );

      final resultPath = await completer.future;
      if (fallbackToDart) {
        return (handled: false, path: null);
      }
      if (resultPath != null && resultPath.isNotEmpty) {
        await refreshStatus();
        return (handled: true, path: resultPath);
      }
      return (handled: true, path: null);
    } on MissingPluginException {
      return (handled: false, path: null);
    } on UnsupportedError {
      return (handled: false, path: null);
    } catch (e) {
      if (_downloadCancelled) {
        _log('warning', 'GGUF: Download cancelled ($name)');
      } else {
        _lastError = e.toString();
        _log('error', 'GGUF: Download failed ($name): $_lastError');
      }
      return (handled: true, path: null);
    } finally {
      if (identical(_nativeDownloadSub, sub)) {
        _nativeDownloadSub = null;
      }
      try {
        await sub.cancel();
      } catch (_) {
        // Best-effort cleanup of native download stream subscription.
      }
      if (identical(_nativeDownloadCompleter, completer)) {
        _nativeDownloadCompleter = null;
      }
      _usingNativeDownloader = false;
    }
  }

  /// Cancels any active native or Dart GGUF transfer and resets progress state.
  void _cancelDownloadImpl({bool deletePartial = false}) {
    _downloadCancelled = true;
    if (_usingNativeDownloader) {
      _usingNativeDownloader = false;
      unawaited(
        LlamaLocalService._methodChannel
            .invokeMethod<dynamic>('cancelParallelDownload')
            .catchError((_) {}),
      );
      final sub = _nativeDownloadSub;
      _nativeDownloadSub = null;
      if (sub != null) {
        unawaited(sub.cancel().catchError((_) {}));
      }
      final completer = _nativeDownloadCompleter;
      _nativeDownloadCompleter = null;
      if (completer != null && !completer.isCompleted) {
        completer.complete(null);
      }
    }
    final downloader = _activeDartDownloader;
    _activeDartDownloader = null;
    downloader?.cancel(deletePartial: deletePartial);

    final client = _activeHttpClient;
    _activeHttpClient = null;
    try {
      client?.close();
    } catch (_) {
      // Best-effort cleanup of HTTP client on cancel.
    }
    _isDownloading = false;
    _activeDownloadId = null;
    _activeDownloadName = null;
    _activeDownloadFilename = null;
    _downloadProgress = 0.0;
    _downloadReceivedBytes = 0;
    _downloadTotalBytes = 0;
    _resetDownloadSpeedState();
    _downloadStatusText = '';
    _safeNotifyListeners();
  }
}
