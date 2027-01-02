import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:http/http.dart' as http;

import '../parts/gemini.dart';
import 'dart_parallel_downloader.dart';
import 'llama/llama_model_catalog.dart' as llama_catalog;
import 'llama/llama_models.dart';
import 'llama/llama_think_parser.dart' as llama_think;
import 'llama_ffi_bridge_stub.dart'
    if (dart.library.ffi) 'llama_ffi_bridge.dart';

export 'llama/llama_model_catalog.dart';
export 'llama/llama_models.dart';

class LlamaLocalService extends ChangeNotifier {
  static const MethodChannel _methodChannel =
      MethodChannel('page.puzzak.paios/llama');
  static const EventChannel _eventChannel =
      EventChannel('page.puzzak.paios/llama_events');
  static const EventChannel _downloadEventChannel =
      EventChannel('page.puzzak.paios/llama_download_events');
  static const EventChannel _nativeLogEventChannel =
      EventChannel('page.puzzak.paios/llama_native_logs');

  static const List<CuratedGgufPreset> curatedPresets =
      llama_catalog.curatedGgufPresets;

  static final RegExp splitShardRegex = llama_catalog.splitGgufShardRegex;

  static List<LocalGgufModel> groupLocalModels(
    List<LocalGgufModel> rawModels,
  ) =>
      llama_catalog.groupLocalModels(rawModels);

  LlamaDeviceInfo? _deviceInfo;
  List<LocalGgufModel> _localModels = const [];
  bool _isLoadingModel = false;
  String? _loadingModelPath;
  String? _lastError;
  bool _isDownloading = false;
  String? _activeDownloadId;
  String? _activeDownloadName;
  String? _activeDownloadFilename;
  int _downloadSessionSeq = 0;
  final List<QueuedGgufDownload> _downloadQueue = <QueuedGgufDownload>[];
  double _downloadProgress = 0.0;
  String _downloadStatusText = '';
  static const double _emaSpeedAlpha = 0.25;
  static const Duration _downloadUiNotifyInterval = Duration(milliseconds: 900);

  int _downloadReceivedBytes = 0;
  int _downloadTotalBytes = 0;
  double _emaBytesPerSec = 0.0;
  DateTime? _lastUiNotifyAt;
  int _prefillProcessed = 0;
  int _prefillTotal = 0;

  http.Client? _activeHttpClient;
  DartParallelDownloader? _activeDartDownloader;
  bool _downloadCancelled = false;
  bool _usingNativeDownloader = false;
  StreamSubscription<dynamic>? _nativeDownloadSub;
  StreamSubscription<dynamic>? _nativeLogSub;
  Completer<String?>? _nativeDownloadCompleter;
  bool _disposed = false;
  bool _backendInitializedOnce = false;
  int? _lastDoneTtftMs;
  double? _lastDoneTps;
  int? _lastDoneGenTimeMs;
  int? _lastDoneTokenCount;

  void Function(String level, String message)? onLog;

  void _log(String level, String message) => onLog?.call(level, message);

  int? get lastDoneTtftMs => _lastDoneTtftMs;
  double? get lastDoneTps => _lastDoneTps;
  int? get lastDoneGenTimeMs => _lastDoneGenTimeMs;
  int? get lastDoneTokenCount => _lastDoneTokenCount;

  LlamaDeviceInfo? get deviceInfo => _deviceInfo;
  List<LocalGgufModel> get localModels =>
      List<LocalGgufModel>.unmodifiable(_localModels);
  bool get isModelLoaded =>
      _deviceInfo?.loadedModelPath != null &&
      _deviceInfo!.loadedModelPath!.isNotEmpty;
  bool get isLoadingModel => _isLoadingModel;
  String? get loadingModelPath => _loadingModelPath;
  bool get hasVulkanBackend =>
      (_deviceInfo?.backends.toLowerCase().contains('vulkan') ?? false) ||
      (_deviceInfo?.vulkanAvailable ?? false);
  bool get supportsThinking => _deviceInfo?.supportsThinking ?? false;
  bool get supportsVision => _deviceInfo?.supportsVision ?? false;
  String? get loadedModelPath => _deviceInfo?.loadedModelPath;

  String? get loadedModelName {
    final path = loadedModelPath;
    if (path == null || path.trim().isEmpty) return null;
    final clean = llama_catalog.cleanGgufModelDisplayName(path);
    return clean.isNotEmpty ? clean : null;
  }

  String? get lastError => _lastError;
  bool get isDownloading => _isDownloading;
  String? get activeDownloadId => _activeDownloadId;
  String? get activeDownloadName => _activeDownloadName;
  List<QueuedGgufDownload> get queuedDownloads =>
      List<QueuedGgufDownload>.unmodifiable(_downloadQueue);
  double get downloadProgress => _downloadProgress;
  String get downloadStatusText => _downloadStatusText;
  int get downloadReceivedBytes => _downloadReceivedBytes;
  int get downloadTotalBytes => _downloadTotalBytes;
  double get downloadBytesPerSec => _emaBytesPerSec;
  double get downloadSpeedMBps => _emaBytesPerSec / (1024 * 1024);
  Duration? get downloadEta {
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

  String get downloadEtaLabel {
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

  int get downloadRemainingBytes =>
      _downloadTotalBytes > _downloadReceivedBytes
          ? _downloadTotalBytes - _downloadReceivedBytes
          : 0;
  int get prefillProcessed => _prefillProcessed;
  int get prefillTotal => _prefillTotal;

  void _resetDownloadSpeedState() {
    _emaBytesPerSec = 0.0;
    _lastUiNotifyAt = null;
  }

  void _updateEmaSpeed(double instantBytesPerSec) {
    if (instantBytesPerSec <= 0 || !instantBytesPerSec.isFinite) return;
    if (_emaBytesPerSec <= 0) {
      _emaBytesPerSec = instantBytesPerSec;
    } else {
      _emaBytesPerSec = (_emaSpeedAlpha * instantBytesPerSec) +
          ((1.0 - _emaSpeedAlpha) * _emaBytesPerSec);
    }
  }

  void _notifyDownloadProgress({bool force = false}) {
    final now = DateTime.now();
    if (force ||
        _downloadProgress >= 0.999 ||
        _lastUiNotifyAt == null ||
        now.difference(_lastUiNotifyAt!) >= _downloadUiNotifyInterval) {
      _lastUiNotifyAt = now;
      _safeNotifyListeners();
    }
  }

  void _resetPrefillProgress() {
    if (_prefillProcessed != 0 || _prefillTotal != 0) {
      _prefillProcessed = 0;
      _prefillTotal = 0;
      _safeNotifyListeners();
    }
  }

  static int estimateRamFootprintBytes(
    int modelBytes, {
    int nCtx = 4096,
    String kvCacheType = 'f16',
    bool npuMode = false,
    bool isG4Npu = false,
    String? modelName,
  }) =>
      llama_catalog.estimateRamFootprintBytes(
        modelBytes,
        nCtx: nCtx,
        kvCacheType: kvCacheType,
        npuMode: npuMode,
        isG4Npu: isG4Npu,
        modelName: modelName,
      );

  RamFitLevel evaluateRamFit(
    int modelBytes, {
    int nCtx = 4096,
    String kvCacheType = 'f16',
    int ramReserveMb = 1536,
    bool npuMode = false,
    bool isG4Npu = false,
    String? modelName,
  }) =>
      llama_catalog.evaluateRamFitForDevice(
        _deviceInfo,
        modelBytes,
        nCtx: nCtx,
        kvCacheType: kvCacheType,
        ramReserveMb: ramReserveMb,
        npuMode: npuMode,
        isG4Npu: isG4Npu,
        modelName: modelName,
      );

  Future<LlamaStorageBreakdown?> getStorageBreakdown() async {
    if (!_supportsLocalLlama) return null;
    try {
      if (_isWindowsPlatform) {
        final raw = await LlamaFfiBridge.instance.getStorageBreakdown();
        return LlamaStorageBreakdown.fromMap(raw);
      }
      final raw = await _methodChannel
          .invokeMapMethod<dynamic, dynamic>('getStorageBreakdown');
      if (raw != null) {
        return LlamaStorageBreakdown.fromMap(raw);
      }
      return null;
    } on MissingPluginException {
      return null;
    } on UnsupportedError {
      return null;
    } catch (e) {
      _lastError = e.toString();
      return null;
    }
  }

  static int _parseFreedBytes(dynamic res) {
    if (res is int) return res;
    if (res is num) return res.toInt();
    if (res is Map) {
      final raw = res['freedBytes'] ?? res['bytes'];
      if (raw is int) return raw;
      if (raw is num) return raw.toInt();
      return int.tryParse(raw?.toString() ?? '') ?? 0;
    }
    return int.tryParse(res?.toString() ?? '') ?? 0;
  }

  Future<int> clearNpuPackCache() async {
    if (!_isAndroidPlatform) return 0;
    try {
      final res =
          await _methodChannel.invokeMethod<dynamic>('clearNpuPackCache');
      final freed = _parseFreedBytes(res);
      _log('info', 'GGUF: Cleared NPU pack cache ($freed bytes)');
      await refreshStatus();
      return freed;
    } on MissingPluginException {
      return 0;
    } on UnsupportedError {
      return 0;
    } catch (e) {
      _lastError = e.toString();
      _safeNotifyListeners();
      return 0;
    }
  }

  Future<int> clearTempMediaCache() async {
    if (!_isAndroidPlatform) return 0;
    try {
      final res =
          await _methodChannel.invokeMethod<dynamic>('clearTempMediaCache');
      final freed = _parseFreedBytes(res);
      _log('info', 'GGUF: Cleared temp media cache ($freed bytes)');
      await refreshStatus();
      return freed;
    } on MissingPluginException {
      return 0;
    } on UnsupportedError {
      return 0;
    } catch (e) {
      _lastError = e.toString();
      _safeNotifyListeners();
      return 0;
    }
  }

  static bool get _isAndroidPlatform {
    if (kIsWeb) return false;
    try {
      if (Platform.environment.containsKey('FLUTTER_TEST')) return true;
      return Platform.isAndroid;
    } catch (_) {
      return false;
    }
  }

  static bool get _isWindowsPlatform {
    if (kIsWeb) return false;
    try {
      if (Platform.environment.containsKey('FLUTTER_TEST')) return false;
      return Platform.isWindows;
    } catch (_) {
      return false;
    }
  }

  static bool get _supportsLocalLlama =>
      _isAndroidPlatform || _isWindowsPlatform;

  void _safeNotifyListeners() {
    if (!_disposed) {
      notifyListeners();
    }
  }

  Future<bool> initBackend({bool enableG6Npu = false}) async {
    if (!_supportsLocalLlama) return false;
    try {
      if (_isWindowsPlatform) {
        final res = await LlamaFfiBridge.instance.initBackend(
          enableG6Npu: false,
        );
        final bool ok = res['ok'] == true;
        final rawInfo = await LlamaFfiBridge.instance.getDeviceInfo();
        _deviceInfo = LlamaDeviceInfo.fromMap(rawInfo);
        _safeNotifyListeners();
        return ok;
      }
      final res = await _methodChannel.invokeMethod<dynamic>(
        'initBackend',
        <String, dynamic>{
          'enableG6Npu': enableG6Npu,
        },
      );
      final bool ok = res is Map && res['ok'] == true;
      final rawInfo =
          await _methodChannel.invokeMapMethod<dynamic, dynamic>('getDeviceInfo');
      if (rawInfo != null) {
        _deviceInfo = LlamaDeviceInfo.fromMap(rawInfo);
      }
      _safeNotifyListeners();
      return ok;
    } on MissingPluginException {
      return false;
    } on UnsupportedError {
      return false;
    } catch (e) {
      _log('warning', 'GGUF: initBackend probe failed: $e');
      return false;
    }
  }

  void _ensureNativeLogStreamAttached() {
    if (_disposed || _nativeLogSub != null || kIsWeb || !Platform.isAndroid) {
      return;
    }
    try {
      _nativeLogSub = _nativeLogEventChannel.receiveBroadcastStream().listen(
        (dynamic event) {
          if (_disposed) return;
          if (event is Map) {
            final rawLevel =
                event['level']?.toString().trim().toLowerCase() ?? 'info';
            final level = rawLevel.isNotEmpty ? rawLevel : 'info';
            final message = event['message']?.toString().trim() ?? '';
            if (message.isNotEmpty) {
              _log(level, '[native] $message');
            }
          } else if (event is String) {
            final message = event.trim();
            if (message.isNotEmpty) {
              _log('info', '[native] $message');
            }
          }
        },
        onError: (_) {
          // Best-effort native log stream; ignore missing channel errors.
        },
        cancelOnError: false,
      );
    } catch (_) {
      // Ignore on environments without native log event channel.
    }
  }

  Future<void> refreshStatus() async {
    if (!_supportsLocalLlama) return;
    _ensureNativeLogStreamAttached();
    if (_isWindowsPlatform) {
      try {
        final rawInfo = await LlamaFfiBridge.instance.getDeviceInfo();
        _deviceInfo = LlamaDeviceInfo.fromMap(rawInfo);
      } catch (e) {
        _lastError = e.toString();
      }

      if (_deviceInfo != null &&
          _deviceInfo!.backends.isEmpty &&
          !_isLoadingModel &&
          !_backendInitializedOnce) {
        _backendInitializedOnce = true;
        try {
          await initBackend(enableG6Npu: false);
        } catch (e) {
          debugPrint('[LlamaLocalService] Auto initBackend (Windows) failed: $e');
        }
      }

      try {
        final rawModels = await LlamaFfiBridge.instance.listLocalModels();
        final parsed = rawModels
            .map((m) => LocalGgufModel.fromMap(m))
            .where((m) => m.path.isNotEmpty)
            .toList(growable: false);
        _localModels = groupLocalModels(parsed);
      } catch (e) {
        _lastError = e.toString();
      }

      _safeNotifyListeners();
      return;
    }

    try {
      final rawInfo =
          await _methodChannel.invokeMapMethod<dynamic, dynamic>('getDeviceInfo');
      if (rawInfo != null) {
        _deviceInfo = LlamaDeviceInfo.fromMap(rawInfo);
      }
    } on MissingPluginException {
      return;
    } on UnsupportedError {
      return;
    } catch (e) {
      _lastError = e.toString();
    }

    if (Platform.isAndroid &&
        _deviceInfo != null &&
        _deviceInfo!.backends.isEmpty &&
        !_isLoadingModel &&
        !_backendInitializedOnce) {
      _backendInitializedOnce = true;
      try {
        await initBackend(enableG6Npu: _deviceInfo?.anyNpuSupported ?? false);
      } catch (e) {
        debugPrint('[LlamaLocalService] Auto initBackend failed: $e');
      }
    }

    try {
      final rawModels = await _methodChannel.invokeMethod<dynamic>('listLocalModels');
      if (rawModels is List) {
        final parsed = rawModels
            .whereType<Map>()
            .map((m) => LocalGgufModel.fromMap(m))
            .where((m) => m.path.isNotEmpty)
            .toList(growable: false);
        _localModels = groupLocalModels(parsed);
      }
    } on MissingPluginException {
      // Ignore on unsupported / test environments without channel mock.
    } on UnsupportedError {
      // Ignore on unsupported platforms.
    } catch (e) {
      _lastError = e.toString();
    }

    _safeNotifyListeners();
  }

  Future<bool> loadModel(
    String path, {
    int nCtx = 4096,
    bool useNpu = true,
    bool useGpu = false,
    String kvCacheType = 'f16',
    int gpuLayerPercent = 100,
    int nThreads = 0,
    String? mmprojPath,
  }) async {
    if (!_supportsLocalLlama) {
      _lastError = 'Local GGUF inference is only available on Android and Windows.';
      _log('error', 'GGUF: Load failed: $_lastError');
      _safeNotifyListeners();
      return false;
    }
    if (_deviceInfo == null || _localModels.isEmpty) {
      await refreshStatus();
    }
    _isLoadingModel = true;
    _loadingModelPath = path;
    _lastError = null;
    _safeNotifyListeners();

    String effectiveMmprojPath = mmprojPath?.trim() ?? '';
    if (effectiveMmprojPath.isEmpty) {
      for (final m in _localModels) {
        if (m.path == path || m.shardPaths.contains(path)) {
          if (m.mmprojPath != null && m.mmprojPath!.trim().isNotEmpty) {
            effectiveMmprojPath = m.mmprojPath!.trim();
          }
          break;
        }
      }
    }

    final bool effectiveUseNpu =
        useNpu && (_deviceInfo?.anyNpuSupported ?? false);
    final String normalizedKv = kvCacheType.trim().toLowerCase();
    final int kvTypeInt = switch (normalizedKv) {
      'q8_0' => 1,
      'q4_0' => 2,
      _ => 0,
    };
    final int clampedGpuLayers = gpuLayerPercent.clamp(0, 100);
    final int effectiveThreads = nThreads < 0 ? 0 : nThreads;
    final String name = path.replaceAll('\\', '/').split('/').last;
    _log(
      'info',
      'GGUF: Loading $name (ctx=$nCtx, npu=$effectiveUseNpu, gpu=$useGpu, kv=$kvCacheType, gpuLayers=$clampedGpuLayers%, threads=$effectiveThreads, vision=${effectiveMmprojPath.isNotEmpty})',
    );
    bool ok = false;
    try {
      final dynamic res = _isWindowsPlatform
          ? await LlamaFfiBridge.instance.loadModel(
              modelPath: path,
              nCtx: nCtx,
              nThreads: effectiveThreads,
              nThreadsBatch: effectiveThreads,
              useNpu: false,
              useGpu: useGpu,
              kvCacheType: kvTypeInt,
              gpuLayerPercent: clampedGpuLayers,
              mmprojPath: effectiveMmprojPath,
            )
          : await _methodChannel.invokeMethod<dynamic>(
              'loadModel',
              <String, dynamic>{
                'modelPath': path,
                'nCtx': nCtx,
                'nThreads': effectiveThreads,
                'nThreadsBatch': effectiveThreads,
                'useNpu': effectiveUseNpu,
                'useGpu': useGpu,
                'kvCacheType': kvTypeInt,
                'gpuLayerPercent': clampedGpuLayers,
                'mmprojPath': effectiveMmprojPath,
              },
            );
      if (res is bool) {
        ok = res;
      } else if (res is Map) {
        ok = res['ok'] == true ||
            res['loaded'] == true ||
            res['success'] == true;
        final err = res['error']?.toString();
        if (!ok && err != null && err.isNotEmpty) {
          _lastError = err;
        }
      }
      await refreshStatus();
      if (!ok && isModelLoaded && loadedModelPath == path) {
        ok = true;
      }
      if (!ok && (_lastError == null || _lastError!.isEmpty)) {
        _lastError = _deviceInfo?.loadError ?? 'Failed to load GGUF model.';
      }
      if (ok) {
        _log(
          'info',
          'GGUF: Loaded $name (backends=${_deviceInfo?.backends ?? ''}, npu=${_deviceInfo?.npuActive ?? false}, gpu=${_deviceInfo?.gpuActive ?? false})',
        );
      } else {
        _log('error', 'GGUF: Load failed: $_lastError');
      }
      return ok;
    } on MissingPluginException {
      _lastError = 'Native llama.cpp plugin is unavailable on this platform.';
      _log('error', 'GGUF: Load failed: $_lastError');
      return false;
    } on UnsupportedError {
      _lastError = 'Native llama.cpp plugin is unavailable on this platform.';
      _log('error', 'GGUF: Load failed: $_lastError');
      return false;
    } catch (e) {
      _lastError = e.toString();
      _log('error', 'GGUF: Load failed: $_lastError');
      await refreshStatus();
      return false;
    } finally {
      _isLoadingModel = false;
      _loadingModelPath = null;
      _safeNotifyListeners();
    }
  }

  Future<void> unloadModel() async {
    if (!_supportsLocalLlama) return;
    try {
      if (_isWindowsPlatform) {
        await LlamaFfiBridge.instance.unloadModel();
      } else {
        await _methodChannel.invokeMethod<dynamic>('unloadModel');
      }
      _log('info', 'GGUF: Unloaded model');
    } on MissingPluginException {
      return;
    } on UnsupportedError {
      return;
    } catch (e) {
      _lastError = e.toString();
      _log('error', 'GGUF: Unload failed: $_lastError');
    }
    await refreshStatus();
  }

  Future<void> cancelGeneration() async {
    if (!_supportsLocalLlama) return;
    if (_isWindowsPlatform) {
      LlamaFfiBridge.instance.cancelGeneration();
      return;
    }
    try {
      await _methodChannel.invokeMethod<dynamic>('cancel');
    } on MissingPluginException {
      return;
    } on UnsupportedError {
      return;
    } catch (e) {
      debugPrint('[LlamaLocalService] cancelGeneration failed: $e');
    }
  }

  Future<void> setServerKeepAlive(bool enabled) async {
    if (!_isAndroidPlatform) return;
    try {
      await _methodChannel.invokeMethod<dynamic>(
        'setServerKeepAlive',
        <String, dynamic>{'enabled': enabled},
      );
    } on MissingPluginException {
      return;
    } on UnsupportedError {
      return;
    } catch (e) {
      debugPrint('[LlamaLocalService] setServerKeepAlive failed: $e');
    }
  }

  Future<String> formatChat(
    List<Map<String, String>> messages, {
    bool enableThinking = false,
  }) async {
    if (!_supportsLocalLlama) {
      return llama_think.fallbackFormatChat(messages);
    }
    final roles = messages.map((m) => m['role'] ?? 'user').toList(growable: false);
    final contents =
        messages.map((m) => m['content'] ?? '').toList(growable: false);
    try {
      final String? formatted = _isWindowsPlatform
          ? await LlamaFfiBridge.instance.formatChat(
              roles: roles,
              contents: contents,
              enableThinking: enableThinking,
            )
          : await _methodChannel.invokeMethod<String>(
              'formatChat',
              <String, dynamic>{
                'roles': roles,
                'contents': contents,
                'enableThinking': enableThinking,
              },
            );
      if (formatted != null && formatted.isNotEmpty) {
        return formatted;
      }
    } on MissingPluginException {
      // Fallback below.
    } on UnsupportedError {
      // Fallback below.
    } catch (e) {
      // Fallback below.
      debugPrint(
        '[LlamaLocalService] formatChat native call failed, using fallback: $e',
      );
    }
    return llama_think.fallbackFormatChat(messages);
  }

  Future<bool> saveSessionState(String chatId) async {
    if (!_supportsLocalLlama || !isModelLoaded || chatId.trim().isEmpty) {
      return false;
    }
    try {
      if (_isWindowsPlatform) {
        return await LlamaFfiBridge.instance.saveSessionState(chatId.trim());
      }
      final res = await _methodChannel.invokeMethod<dynamic>(
        'saveSessionState',
        <String, dynamic>{'chatId': chatId.trim()},
      );
      return res == true || (res is Map && res['ok'] == true);
    } on MissingPluginException {
      return false;
    } on UnsupportedError {
      return false;
    } catch (e) {
      _log('warning', 'GGUF: saveSessionState failed: $e');
      return false;
    }
  }

  Future<bool> loadSessionState(String chatId) async {
    if (!_supportsLocalLlama || !isModelLoaded || chatId.trim().isEmpty) {
      return false;
    }
    try {
      if (_isWindowsPlatform) {
        return await LlamaFfiBridge.instance.loadSessionState(chatId.trim());
      }
      final res = await _methodChannel.invokeMethod<dynamic>(
        'loadSessionState',
        <String, dynamic>{'chatId': chatId.trim()},
      );
      return res == true || (res is Map && res['ok'] == true);
    } on MissingPluginException {
      return false;
    } on UnsupportedError {
      return false;
    } catch (e) {
      _log('warning', 'GGUF: loadSessionState failed: $e');
      return false;
    }
  }

  static String sanitizeModelOutput(String text) =>
      llama_think.sanitizeModelOutput(text);

  static ParsedThinkResult splitThinkTags(
    String raw, {
    required bool isFinal,
    bool startsInsideThink = false,
  }) =>
      llama_think.splitThinkTags(
        raw,
        isFinal: isFinal,
        startsInsideThink: startsInsideThink,
      );

  Stream<Map<String, dynamic>> _windowsGenerateRawEvents({
    required String prompt,
    required int maxTokens,
    required double temperature,
    double topP = 0.90,
    required int topK,
    required int nKeep,
    required int seqId,
    required String grammar,
    String? imagePath,
  }) async* {
    yield const <String, dynamic>{'status': 'Loading'};
    final stopwatch = Stopwatch()..start();
    final sb = StringBuffer();
    int streamedTokenCount = 0;

    await for (final ev in LlamaFfiBridge.instance.generateStream(
      prompt: prompt,
      maxTokens: maxTokens,
      temperature: temperature,
      topP: topP,
      topK: topK,
      nKeep: nKeep,
      seqId: seqId,
      grammar: grammar,
      imagePath: imagePath?.trim() ?? '',
    )) {
      final type = ev['type']?.toString() ?? '';
      if (type == 'prefill') {
        yield <String, dynamic>{
          'status': 'Loading',
          'prefillProcessed': (ev['done'] as num?)?.toInt() ?? 0,
          'prefillTotal': (ev['total'] as num?)?.toInt() ?? 0,
        };
      } else if (type == 'token') {
        final piece = (ev['piece'] ?? '').toString();
        final reportedCount = (ev['tokenCount'] as num?)?.toInt() ?? 0;
        streamedTokenCount =
            reportedCount > streamedTokenCount ? reportedCount : (streamedTokenCount + 1);
        sb.write(piece);
        final elapsedMs =
            stopwatch.elapsedMilliseconds > 0 ? stopwatch.elapsedMilliseconds : 1;
        yield <String, dynamic>{
          'status': 'Streaming',
          'response': <String, dynamic>{
            'chunk': piece,
            'text': sb.toString(),
            'tokenCount': streamedTokenCount,
            'generationTimeMs': elapsedMs,
          },
        };
      } else if (type == 'done') {
        final totalTokens = (ev['totalTokens'] as num?)?.toInt() ?? 0;
        final finalTokenCount =
            totalTokens > 0 ? totalTokens : streamedTokenCount;
        final ttftMs = (ev['ttftMs'] as num?)?.toInt() ?? 0;
        final decodeTps = (ev['decodeTps'] as num?)?.toDouble() ?? 0.0;
        final finishReason = (ev['finishReason'] ?? '').toString().trim();
        final elapsedMs =
            stopwatch.elapsedMilliseconds > 0 ? stopwatch.elapsedMilliseconds : 1;
        yield <String, dynamic>{
          'status': 'Done',
          'response': <String, dynamic>{
            'text': sb.toString(),
            'tokenCount': finalTokenCount,
            'generationTimeMs': elapsedMs,
            'ttftMs': ttftMs,
            'tps': decodeTps,
            'reason': finishReason.isNotEmpty ? finishReason : 'stop',
          },
        };
      } else if (type == 'error') {
        final msg = (ev['message'] ?? 'Unknown native error').toString();
        yield <String, dynamic>{
          'status': 'Error',
          'error': msg,
        };
      }
    }
  }

  Stream<AiEvent> generateTextEvents({
    required String prompt,
    int maxTokens = 1024,
    double temperature = 0.7,
    int topK = 40,
    int nKeep = 0,
    int seqId = 0,
    String grammar = '',
    String? imagePath,
    bool parseThinkingTags = true,
    bool startsInsideThink = false,
  }) async* {
    if (!_supportsLocalLlama) {
      const err = 'Local GGUF inference is only available on Android and Windows.';
      _log('error', 'GGUF: Generation error: $err');
      yield AiEvent(
        status: AiEventStatus.error,
        error: err,
      );
      return;
    }
    if (seqId == 0) {
      _resetPrefillProgress();
      _lastDoneTtftMs = null;
      _lastDoneTps = null;
      _lastDoneGenTimeMs = null;
      _lastDoneTokenCount = null;
    }
    final String effectiveImagePath = imagePath?.trim() ?? '';
    final Stream<dynamic> rawStream = _isWindowsPlatform
        ? _windowsGenerateRawEvents(
            prompt: prompt,
            maxTokens: maxTokens,
            temperature: temperature,
            topK: topK,
            nKeep: nKeep,
            seqId: seqId,
            grammar: grammar,
            imagePath: effectiveImagePath,
          )
        : _eventChannel.receiveBroadcastStream(<String, dynamic>{
            'prompt': prompt,
            'maxTokens': maxTokens,
            'temperature': temperature,
            'topK': topK,
            'nKeep': nKeep,
            'seqId': seqId,
            'grammar': grammar,
            'imagePath': effectiveImagePath,
          });
    String lastEmittedText = '';
    try {
      await for (final dynamic event in rawStream) {
        if (event is Map) {
          final aiEvent = AiEvent.fromMap(Map<dynamic, dynamic>.from(event));
          int? doneTtftMs;
          double? doneTps;
          if (event['status'] == 'Loading' && event['prefillTotal'] != null) {
            _prefillProcessed =
                LlamaDeviceInfo.parseInt(event['prefillProcessed']);
            _prefillTotal = LlamaDeviceInfo.parseInt(event['prefillTotal']);
            _safeNotifyListeners();
          } else if (aiEvent.status == AiEventStatus.streaming) {
            _resetPrefillProgress();
          } else if (aiEvent.status == AiEventStatus.done) {
            _resetPrefillProgress();
            final resp = aiEvent.response;
            final rawResp = event['response'];
            final respMap = rawResp is Map ? rawResp : null;
            final tokenCount = resp?.tokenCount ?? 0;
            final genTimeMs = resp?.generationTimeMs ?? 0;
            final rawTtft = respMap?['ttftMs'] ?? resp?.ttftMs;
            final int? parsedTtftMs = rawTtft is num
                ? rawTtft.toInt()
                : (rawTtft is String ? int.tryParse(rawTtft) : null);
            doneTtftMs =
                (parsedTtftMs != null && parsedTtftMs >= 0) ? parsedTtftMs : null;
            final int ttftMsForCalc = doneTtftMs ?? 0;
            final rawTps =
                respMap?['tps'] ?? respMap?['tokPerSec'] ?? resp?.tokPerSec;
            final double? nativeTps = rawTps is num && rawTps.toDouble() > 0
                ? rawTps.toDouble()
                : null;
            final int decodeMs = (ttftMsForCalc > 0 && genTimeMs > ttftMsForCalc)
                ? (genTimeMs - ttftMsForCalc)
                : genTimeMs;
            final double tpsVal = nativeTps ??
                (decodeMs > 0 && tokenCount > 0
                    ? (tokenCount * 1000.0 / decodeMs)
                    : 0.0);
            doneTps = tpsVal > 0 ? tpsVal : null;
            if (seqId == 0) {
              _lastDoneTtftMs = doneTtftMs;
              _lastDoneTps = doneTps;
              _lastDoneGenTimeMs = genTimeMs > 0 ? genTimeMs : null;
              _lastDoneTokenCount = tokenCount > 0 ? tokenCount : null;
            }
            final tps = tpsVal.toStringAsFixed(1);
            _log(
              'info',
              'GGUF: Generation completed: ${tokenCount}t in ${genTimeMs}ms ($tps t/s, ttft=${doneTtftMs ?? 0}ms)',
            );
          } else if (aiEvent.status == AiEventStatus.error) {
            _resetPrefillProgress();
            final err = aiEvent.error ?? 'Unknown error';
            _log('error', 'GGUF: Generation error: $err');
          }

          if (parseThinkingTags &&
              (aiEvent.status == AiEventStatus.streaming ||
                  aiEvent.status == AiEventStatus.done) &&
              aiEvent.response != null) {
            final origResp = aiEvent.response!;
            final bool isDone = aiEvent.status == AiEventStatus.done;
            final parsed = splitThinkTags(
              origResp.text,
              isFinal: isDone,
              startsInsideThink: startsInsideThink,
            );
            final String adjustedChunk;
            if (parsed.text.startsWith(lastEmittedText)) {
              adjustedChunk = parsed.text.substring(lastEmittedText.length);
            } else {
              adjustedChunk = parsed.text;
            }
            lastEmittedText = parsed.text;
            yield AiEvent(
              status: aiEvent.status,
              response: AiResponse(
                text: parsed.text,
                chunk: adjustedChunk,
                tokenCount: origResp.tokenCount,
                generationTimeMs: origResp.generationTimeMs,
                finishReason: origResp.finishReason,
                ttftMs: doneTtftMs ?? origResp.ttftMs,
                tokPerSec: doneTps ?? origResp.tokPerSec,
              ),
              error: aiEvent.error,
              reason: aiEvent.reason,
              thought: parsed.thought.isNotEmpty
                  ? parsed.thought
                  : aiEvent.thought,
            );
          } else if (aiEvent.status == AiEventStatus.done &&
              aiEvent.response != null) {
            final origResp = aiEvent.response!;
            yield AiEvent(
              status: aiEvent.status,
              response: AiResponse(
                text: origResp.text,
                chunk: origResp.chunk,
                tokenCount: origResp.tokenCount,
                generationTimeMs: origResp.generationTimeMs,
                finishReason: origResp.finishReason,
                ttftMs: doneTtftMs ?? origResp.ttftMs,
                tokPerSec: doneTps ?? origResp.tokPerSec,
              ),
              error: aiEvent.error,
              reason: aiEvent.reason,
              thought: aiEvent.thought,
            );
          } else {
            yield aiEvent;
          }
        } else {
          _resetPrefillProgress();
          const err = 'Malformed llama event payload';
          _log('error', 'GGUF: Generation error: $err');
          yield AiEvent(
            status: AiEventStatus.error,
            error: err,
          );
        }
      }
    } finally {
      _resetPrefillProgress();
    }
  }

  Future<String> generateInternalInference({
    required String instructions,
    required String prompt,
    int maxTokens = 256,
    double temperature = 0.3,
  }) async {
    if (!_supportsLocalLlama || !isModelLoaded) return '';
    final messages = <Map<String, String>>[
      if (instructions.trim().isNotEmpty)
        {'role': 'system', 'content': instructions},
      {'role': 'user', 'content': prompt},
    ];
    String formattedPrompt = await formatChat(messages);
    if (supportsThinking) {
      final trimmedRight = formattedPrompt.trimRight();
      final isGemma4Model = RegExp(
        r'gemma[-_ ]?4',
        caseSensitive: false,
      ).hasMatch(
        '${loadedModelPath ?? ''} ${_deviceInfo?.loadedModelDesc ?? ''}',
      );
      if (trimmedRight.endsWith('<|channel>thought')) {
        formattedPrompt = '$formattedPrompt<channel|>\n';
      } else if (trimmedRight.endsWith('<think>')) {
        formattedPrompt = '$formattedPrompt</think>\n';
      } else if (isGemma4Model) {
        formattedPrompt = '$formattedPrompt<|channel>thought\n<channel|>\n';
      } else if (trimmedRight.endsWith('Assistant:')) {
        formattedPrompt = '$formattedPrompt <think>\n</think>\n';
      } else {
        formattedPrompt = '$formattedPrompt<think>\n</think>\n';
      }
    }
    final completer = Completer<String>();
    final buffer = StringBuffer();
    String latestText = '';
    final sub = generateTextEvents(
      prompt: formattedPrompt,
      maxTokens: maxTokens,
      temperature: temperature,
      seqId: 1,
      parseThinkingTags: true,
    ).listen(
      (AiEvent event) {
        if (event.status == AiEventStatus.streaming) {
          final fullText = event.response?.text ?? '';
          final chunk = event.response?.chunk ?? '';
          if (fullText.isNotEmpty) {
            latestText = fullText;
          } else if (chunk.isNotEmpty) {
            buffer.write(chunk);
          }
        } else if (event.status == AiEventStatus.done) {
          final doneText = event.response?.text ?? '';
          if (doneText.isNotEmpty) {
            latestText = doneText;
          }
          if (!completer.isCompleted) {
            final result = latestText.isNotEmpty ? latestText : buffer.toString();
            completer.complete(llama_think.stripResidualThinkTags(result));
          }
        } else if (event.status == AiEventStatus.error) {
          if (!completer.isCompleted) {
            completer.complete('');
          }
        }
      },
      onError: (_) {
        if (!completer.isCompleted) {
          completer.complete('');
        }
      },
      onDone: () {
        if (!completer.isCompleted) {
          final result = latestText.isNotEmpty ? latestText : buffer.toString();
          completer.complete(llama_think.stripResidualThinkTags(result));
        }
      },
    );
    try {
      return await completer.future.timeout(
        const Duration(seconds: 60),
        onTimeout: () {
          unawaited(cancelGeneration());
          final result = latestText.isNotEmpty ? latestText : buffer.toString();
          return llama_think.stripResidualThinkTags(result);
        },
      );
    } finally {
      await sub.cancel();
    }
  }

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

  void cancelQueuedDownload(String id) {
    final before = _downloadQueue.length;
    _downloadQueue.removeWhere((q) => q.id == id);
    if (_downloadQueue.length != before) {
      _safeNotifyListeners();
    }
  }

  void clearDownloadQueue() {
    if (_downloadQueue.isEmpty) return;
    _downloadQueue.clear();
    _safeNotifyListeners();
  }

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

  Future<String?> enqueueDownload({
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

  Future<String?> downloadFromHuggingFace({
    required String repoId,
    required String filename,
    String? displayName,
    int? expectedBytes,
    List<String>? shardFilenames,
    List<int?>? shardSizes,
    String? hfToken,
    String? mmprojRepoPath,
    String? mmprojFilename,
    int mmprojSizeBytes = 0,
  }) {
    return enqueueDownload(
      repoId: repoId,
      filename: filename,
      displayName: displayName,
      expectedBytes: expectedBytes,
      shardFilenames: shardFilenames,
      shardSizes: shardSizes,
      hfToken: hfToken,
      mmprojRepoPath: mmprojRepoPath,
      mmprojFilename: mmprojFilename,
      mmprojSizeBytes: mmprojSizeBytes,
    );
  }

  Future<String?> downloadPreset(CuratedGgufPreset preset) {
    return downloadCustomGguf(
      id: preset.id,
      name: preset.name,
      filename: preset.filename,
      url: preset.url,
      expectedBytes: preset.approxBytes,
    );
  }

  Future<String?> downloadCustomGguf({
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
      if (_isAndroidPlatform) {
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

    final sub = _downloadEventChannel.receiveBroadcastStream().listen(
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
      await _methodChannel.invokeMethod<dynamic>(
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

  void cancelDownload({bool deletePartial = false}) {
    _downloadCancelled = true;
    if (_usingNativeDownloader) {
      _usingNativeDownloader = false;
      unawaited(
        _methodChannel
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

  Future<String?> importLocalGguf() async {
    if (!_supportsLocalLlama) return null;
    _lastError = null;
    try {
      String? path;
      if (_isWindowsPlatform) {
        final picked = await LlamaFfiBridge.instance.pickGgufFile();
        if (picked != null && picked.trim().isNotEmpty) {
          path = picked.trim();
        }
      } else {
        final res = await _methodChannel.invokeMethod<dynamic>('pickGgufFile');
        if (res is String && res.trim().isNotEmpty) {
          path = res.trim();
        } else if (res is Map) {
          final p = res['path']?.toString().trim();
          if (p != null && p.isNotEmpty) {
            path = p;
          }
          final err = res['error']?.toString();
          if (path == null && err != null && err.isNotEmpty) {
            _lastError = err;
          }
        }
      }
      if (path != null) {
        final importedName = path.replaceAll('\\', '/').split('/').last;
        _log('info', 'GGUF: Imported local model ($importedName)');
        await refreshStatus();
        return path;
      }
      if (_lastError != null && _lastError!.isNotEmpty) {
        _log('error', 'GGUF: Import failed: $_lastError');
      }
      _safeNotifyListeners();
      return null;
    } on MissingPluginException {
      _lastError = 'File picker is unavailable on this platform.';
      _log('error', 'GGUF: Import failed: $_lastError');
      _safeNotifyListeners();
      return null;
    } on UnsupportedError {
      _lastError = 'File picker is unavailable on this platform.';
      _log('error', 'GGUF: Import failed: $_lastError');
      _safeNotifyListeners();
      return null;
    } catch (e) {
      _lastError = e.toString();
      _log('error', 'GGUF: Import failed: $_lastError');
      _safeNotifyListeners();
      return null;
    }
  }

  Future<bool> deleteLocalModel(String path) async {
    if (!_supportsLocalLlama) return false;
    final Set<String> pathsToDelete = <String>{path};
    final Set<String> candidateMmprojPaths = <String>{};

    // Include all known sibling shards and companion mmproj from _localModels.
    for (final model in _localModels) {
      if (model.path == path || model.shardPaths.contains(path)) {
        if (model.shardPaths.isNotEmpty) {
          pathsToDelete.addAll(model.shardPaths);
        } else if (model.path.isNotEmpty) {
          pathsToDelete.add(model.path);
        }
        if (model.mmprojPath != null && model.mmprojPath!.trim().isNotEmpty) {
          candidateMmprojPaths.add(model.mmprojPath!.trim());
        }
      }
    }

    for (final mmPath in candidateMmprojPaths) {
      final mmLower = mmPath.toLowerCase();
      final bool sharedByOtherModel = _localModels.any((other) {
        if (other.path == path || other.shardPaths.contains(path)) {
          return false;
        }
        return other.mmprojPath != null &&
            other.mmprojPath!.trim().toLowerCase() == mmLower;
      });
      if (!sharedByOtherModel) {
        pathsToDelete.add(mmPath);
      }
    }

    // Also resolve sibling shards directly if path matches splitShardRegex.
    final targetFilename = llama_catalog.ggufBasename(path);
    final shardMatch = splitShardRegex.firstMatch(targetFilename);
    if (shardMatch != null) {
      final baseLower = shardMatch.group(1)!.toLowerCase();
      final totalStr = shardMatch.group(3)!;
      final dirPath = llama_catalog.ggufDirname(path);

      for (final model in _localModels) {
        final candidates = model.shardPaths.isNotEmpty
            ? model.shardPaths
            : <String>[model.path];
        for (final candidate in candidates) {
          if (llama_catalog.ggufDirname(candidate).toLowerCase() !=
              dirPath.toLowerCase()) {
            continue;
          }
          final m =
              splitShardRegex.firstMatch(llama_catalog.ggufBasename(candidate));
          if (m != null &&
              m.group(1)!.toLowerCase() == baseLower &&
              m.group(3) == totalStr) {
            pathsToDelete.add(candidate);
          }
        }
      }

      if (dirPath.isNotEmpty) {
        try {
          final dir = Directory(dirPath);
          if (await dir.exists()) {
            await for (final entity in dir.list(followLinks: false)) {
              if (entity is! File) continue;
              final m = splitShardRegex
                  .firstMatch(llama_catalog.ggufBasename(entity.path));
              if (m != null &&
                  m.group(1)!.toLowerCase() == baseLower &&
                  m.group(3) == totalStr) {
                pathsToDelete.add(entity.path);
              }
            }
          }
        } catch (_) {
          // Best-effort filesystem sibling scan; fall back to known paths.
        }
      }
    }

    try {
      bool anyDeleted = false;
      for (final targetPath in pathsToDelete) {
        final bool deleted = _isWindowsPlatform
            ? await LlamaFfiBridge.instance.deleteLocalModel(targetPath)
            : (await _methodChannel.invokeMethod<dynamic>(
                  'deleteLocalModel',
                  <String, dynamic>{'path': targetPath},
                ) ==
                true);
        if (deleted) {
          anyDeleted = true;
        }
      }
      await refreshStatus();
      return anyDeleted;
    } on MissingPluginException {
      return false;
    } on UnsupportedError {
      return false;
    } catch (e) {
      _lastError = e.toString();
      _safeNotifyListeners();
      return false;
    }
  }

  Future<bool> downloadG6NpuKernels() async {
    if (_isDownloading) return false;
    if (_deviceInfo == null || _deviceInfo!.kernelsDir.isEmpty) {
      await refreshStatus();
    }
    final kernelsDir = _deviceInfo?.kernelsDir ?? '';
    if (kernelsDir.isEmpty) {
      _lastError = 'Kernels directory is unavailable.';
      _safeNotifyListeners();
      return false;
    }

    _isDownloading = true;
    _activeDownloadId = 'g6_kernels';
    _activeDownloadName = 'Tensor G6 NPU Kernels';
    _downloadProgress = 0.0;
    _downloadReceivedBytes = 0;
    _downloadTotalBytes = 0;
    _resetDownloadSpeedState();
    _downloadStatusText = '0 / 0';
    _lastError = null;
    _downloadCancelled = false;
    _safeNotifyListeners();
    _log('info', 'GGUF: Downloading Tensor G6 NPU kernels');

    final client = http.Client();
    _activeHttpClient = client;

    try {
      const modelsTreeUrl =
          'https://huggingface.co/api/models/xThr45hx/Tensor_G6-NPU-kernels/tree/main?recursive=true';
      const datasetsTreeUrl =
          'https://huggingface.co/api/datasets/xThr45hx/Tensor_G6-NPU-kernels/tree/main?recursive=true';

      String rawBaseUrl =
          'https://huggingface.co/xThr45hx/Tensor_G6-NPU-kernels/resolve/main/';
      http.Response treeResp = await client.get(Uri.parse(modelsTreeUrl));
      if (treeResp.statusCode != 200) {
        rawBaseUrl =
            'https://huggingface.co/datasets/xThr45hx/Tensor_G6-NPU-kernels/resolve/main/';
        treeResp = await client.get(Uri.parse(datasetsTreeUrl));
      }

      if (_downloadCancelled || _disposed) {
        _log('warning', 'GGUF: Tensor G6 NPU kernel download cancelled');
        return false;
      }

      if (treeResp.statusCode != 200) {
        _lastError =
            'Failed to list G6 NPU kernels (HTTP ${treeResp.statusCode}).';
        _log('error', 'GGUF: Tensor G6 NPU kernel download failed: $_lastError');
        return false;
      }

      final decoded = jsonDecode(treeResp.body);
      if (decoded is! List) {
        _lastError = 'Unexpected kernel repository listing format.';
        _log('error', 'GGUF: Tensor G6 NPU kernel download failed: $_lastError');
        return false;
      }

      final filePaths = <String>[];
      for (final item in decoded) {
        if (item is! Map) continue;
        if (item['type']?.toString() != 'file') continue;
        final relPath = item['path']?.toString().trim() ?? '';
        if (relPath.isEmpty) continue;
        final segments = relPath.split('/');
        if (segments.any((s) => s == '..' || s.isEmpty)) continue;
        final baseLower = segments.last.toLowerCase();
        if (baseLower == '.gitattributes' || baseLower == 'readme.md') {
          continue;
        }
        filePaths.add(relPath);
      }

      if (filePaths.isEmpty) {
        _lastError = 'No kernel files found in repository.';
        _log('error', 'GGUF: Tensor G6 NPU kernel download failed: $_lastError');
        return false;
      }

      final rootDir = Directory(kernelsDir);
      if (!await rootDir.exists()) {
        await rootDir.create(recursive: true);
      }

      final int totalFiles = filePaths.length;
      int completed = 0;
      _downloadStatusText = '0 / $totalFiles';
      _safeNotifyListeners();

      for (final relPath in filePaths) {
        if (_downloadCancelled || _disposed) {
          _log('warning', 'GGUF: Tensor G6 NPU kernel download cancelled');
          return false;
        }

        final encodedPath = relPath
            .split('/')
            .map(Uri.encodeComponent)
            .join('/');
        final fileUrl = Uri.parse('$rawBaseUrl$encodedPath');
        final outFile = File(
          '$kernelsDir${Platform.pathSeparator}${relPath.replaceAll('/', Platform.pathSeparator)}',
        );
        if (!await outFile.parent.exists()) {
          await outFile.parent.create(recursive: true);
        }

        final request = http.Request('GET', fileUrl);
        final streamed = await client.send(request);
        if (streamed.statusCode != 200) {
          _lastError =
              'Failed to download kernel "$relPath" (HTTP ${streamed.statusCode}).';
          _log('error', 'GGUF: Tensor G6 NPU kernel download failed: $_lastError');
          return false;
        }

        final sink = outFile.openWrite();
        try {
          await for (final chunk in streamed.stream) {
            if (_downloadCancelled || _disposed) break;
            sink.add(chunk);
          }
          await sink.flush();
        } finally {
          await sink.close();
        }

        if (_downloadCancelled || _disposed) {
          _log('warning', 'GGUF: Tensor G6 NPU kernel download cancelled');
          return false;
        }

        completed++;
        _downloadProgress = (completed / totalFiles).clamp(0.0, 1.0);
        _downloadStatusText = '$completed / $totalFiles';
        _safeNotifyListeners();
      }

      _log('info', 'GGUF: Downloaded Tensor G6 NPU kernels ($totalFiles files)');
      await refreshStatus();
      return true;
    } catch (e) {
      if (_downloadCancelled) {
        _log('warning', 'GGUF: Tensor G6 NPU kernel download cancelled');
      } else {
        _lastError = e.toString();
        _log('error', 'GGUF: Tensor G6 NPU kernel download failed: $_lastError');
      }
      return false;
    } finally {
      try {
        client.close();
      } catch (_) {
        // Best-effort cleanup of HTTP client.
      }
      if (identical(_activeHttpClient, client)) {
        _activeHttpClient = null;
      }
      _isDownloading = false;
      _activeDownloadId = null;
      _activeDownloadName = null;
      _activeDownloadFilename = null;
      _resetDownloadSpeedState();
      _safeNotifyListeners();
      if (!_disposed) {
        Future.microtask(_pumpDownloadQueue);
      }
    }
  }

  Future<bool> deleteG6NpuKernels() async {
    if (!_isAndroidPlatform) return false;
    try {
      final res = await _methodChannel.invokeMethod<dynamic>('deleteNpuKernels');
      await refreshStatus();
      return res == true;
    } on MissingPluginException {
      return false;
    } on UnsupportedError {
      return false;
    } catch (e) {
      _lastError = e.toString();
      _safeNotifyListeners();
      return false;
    }
  }

  Future<bool> downloadG4NpuKernels() async {
    if (_isDownloading) return false;
    if (_deviceInfo == null || (_deviceInfo!.g4KernelsDir ?? '').isEmpty) {
      await refreshStatus();
    }
    final g4KernelsDir = _deviceInfo?.g4KernelsDir ?? '';
    if (g4KernelsDir.isEmpty) {
      _lastError = 'Tensor G4 kernels directory is unavailable.';
      _safeNotifyListeners();
      return false;
    }

    _isDownloading = true;
    _activeDownloadId = 'g4_kernels';
    _activeDownloadName = 'Tensor G4 NPU Kernels';
    _downloadProgress = 0.0;
    _downloadReceivedBytes = 0;
    _downloadTotalBytes = 0;
    _resetDownloadSpeedState();
    _downloadStatusText = '0 / 0';
    _lastError = null;
    _downloadCancelled = false;
    _safeNotifyListeners();
    _log('info', 'GGUF: Downloading Tensor G4 NPU kernels');

    final client = http.Client();
    _activeHttpClient = client;

    try {
      const modelsTreeUrl =
          'https://huggingface.co/api/models/xThr45hx/Tensor_G4-NPU-kernels/tree/main/g4npu_kernels16?recursive=true';
      const datasetsTreeUrl =
          'https://huggingface.co/api/datasets/xThr45hx/Tensor_G4-NPU-kernels/tree/main/g4npu_kernels16?recursive=true';

      String rawBaseUrl =
          'https://huggingface.co/xThr45hx/Tensor_G4-NPU-kernels/resolve/main/';
      http.Response treeResp = await client.get(Uri.parse(modelsTreeUrl));
      if (treeResp.statusCode != 200) {
        rawBaseUrl =
            'https://huggingface.co/datasets/xThr45hx/Tensor_G4-NPU-kernels/resolve/main/';
        treeResp = await client.get(Uri.parse(datasetsTreeUrl));
      }

      if (_downloadCancelled || _disposed) {
        _log('warning', 'GGUF: Tensor G4 NPU kernel download cancelled');
        return false;
      }

      if (treeResp.statusCode != 200) {
        _lastError =
            'Failed to list G4 NPU kernels (HTTP ${treeResp.statusCode}).';
        _log('error', 'GGUF: Tensor G4 NPU kernel download failed: $_lastError');
        return false;
      }

      final decoded = jsonDecode(treeResp.body);
      if (decoded is! List) {
        _lastError = 'Unexpected G4 kernel repository listing format.';
        _log('error', 'GGUF: Tensor G4 NPU kernel download failed: $_lastError');
        return false;
      }

      final filePaths = <String>[];
      for (final item in decoded) {
        if (item is! Map) continue;
        if (item['type']?.toString() != 'file') continue;
        final relPath = item['path']?.toString().trim() ?? '';
        if (relPath.isEmpty) continue;
        final segments = relPath.split('/');
        if (segments.any((s) => s == '..' || s.isEmpty)) continue;
        final baseLower = segments.last.toLowerCase();
        if (baseLower == '.gitattributes' || baseLower == 'readme.md') {
          continue;
        }
        filePaths.add(relPath);
      }

      if (filePaths.isEmpty) {
        _lastError = 'No G4 kernel files found in repository.';
        _log('error', 'GGUF: Tensor G4 NPU kernel download failed: $_lastError');
        return false;
      }

      // Download manifest.txt last so it serves as an atomic completion marker.
      filePaths.sort((a, b) {
        final aIsManifest = a.split('/').last.toLowerCase() == 'manifest.txt';
        final bIsManifest = b.split('/').last.toLowerCase() == 'manifest.txt';
        if (aIsManifest == bIsManifest) return a.compareTo(b);
        return aIsManifest ? 1 : -1;
      });

      final rootDir = Directory(g4KernelsDir);
      if (!await rootDir.exists()) {
        await rootDir.create(recursive: true);
      }

      final int totalFiles = filePaths.length;
      int completed = 0;
      _downloadStatusText = '0 / $totalFiles';
      _safeNotifyListeners();

      const String treePrefix = 'g4npu_kernels16/';
      for (final relPath in filePaths) {
        if (_downloadCancelled || _disposed) {
          _log('warning', 'GGUF: Tensor G4 NPU kernel download cancelled');
          return false;
        }

        final String localRelPath = relPath.startsWith(treePrefix)
            ? relPath.substring(treePrefix.length)
            : relPath;
        if (localRelPath.isEmpty) continue;

        final encodedPath = relPath
            .split('/')
            .map(Uri.encodeComponent)
            .join('/');
        final fileUrl = Uri.parse('$rawBaseUrl$encodedPath');
        final outFile = File(
          '$g4KernelsDir${Platform.pathSeparator}${localRelPath.replaceAll('/', Platform.pathSeparator)}',
        );
        if (!await outFile.parent.exists()) {
          await outFile.parent.create(recursive: true);
        }

        final request = http.Request('GET', fileUrl);
        final streamed = await client.send(request);
        if (streamed.statusCode != 200) {
          _lastError =
              'Failed to download G4 kernel "$relPath" (HTTP ${streamed.statusCode}).';
          _log('error', 'GGUF: Tensor G4 NPU kernel download failed: $_lastError');
          return false;
        }

        final sink = outFile.openWrite();
        try {
          await for (final chunk in streamed.stream) {
            if (_downloadCancelled || _disposed) break;
            sink.add(chunk);
          }
          await sink.flush();
        } finally {
          await sink.close();
        }

        if (_downloadCancelled || _disposed) {
          _log('warning', 'GGUF: Tensor G4 NPU kernel download cancelled');
          return false;
        }

        completed++;
        _downloadProgress = (completed / totalFiles).clamp(0.0, 1.0);
        _downloadStatusText = '$completed / $totalFiles';
        _safeNotifyListeners();
      }

      _log('info', 'GGUF: Downloaded Tensor G4 NPU kernels ($totalFiles files)');
      await refreshStatus();
      return true;
    } catch (e) {
      if (_downloadCancelled) {
        _log('warning', 'GGUF: Tensor G4 NPU kernel download cancelled');
      } else {
        _lastError = e.toString();
        _log('error', 'GGUF: Tensor G4 NPU kernel download failed: $_lastError');
      }
      return false;
    } finally {
      try {
        client.close();
      } catch (_) {
        // Best-effort cleanup of HTTP client.
      }
      if (identical(_activeHttpClient, client)) {
        _activeHttpClient = null;
      }
      _isDownloading = false;
      _activeDownloadId = null;
      _activeDownloadName = null;
      _activeDownloadFilename = null;
      _resetDownloadSpeedState();
      _safeNotifyListeners();
      if (!_disposed) {
        Future.microtask(_pumpDownloadQueue);
      }
    }
  }

  Future<bool> removeG4NpuKernels() async {
    if (!_isAndroidPlatform) return false;
    try {
      final res =
          await _methodChannel.invokeMethod<dynamic>('removeG4NpuKernels');
      await refreshStatus();
      return res == true;
    } on MissingPluginException {
      return false;
    } on UnsupportedError {
      return false;
    } catch (e) {
      _lastError = e.toString();
      _safeNotifyListeners();
      return false;
    }
  }

  @override
  void dispose() {
    _disposed = true;
    final logSub = _nativeLogSub;
    _nativeLogSub = null;
    if (logSub != null) {
      unawaited(logSub.cancel().catchError((_) {}));
    }
    _downloadQueue.clear();
    cancelDownload();
    super.dispose();
  }
}
