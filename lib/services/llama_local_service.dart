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

part 'llama/llama_download_manager.dart';
part 'llama/llama_inference_runner.dart';
part 'llama/llama_npu_kernels.dart';

/// Cross-platform GGUF inference and download manager coordinating Android
/// MethodChannel / EventChannel calls and the Windows `LlamaFfiBridge`.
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

  /// Groups split GGUF shards and pairs companion `mmproj` vision projectors.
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
  Duration? get downloadEta => _downloadEtaImpl();
  String get downloadEtaLabel => _downloadEtaLabelImpl();

  int get downloadRemainingBytes =>
      _downloadTotalBytes > _downloadReceivedBytes
          ? _downloadTotalBytes - _downloadReceivedBytes
          : 0;
  int get prefillProcessed => _prefillProcessed;
  int get prefillTotal => _prefillTotal;

  /// Estimates total runtime RAM required for `modelBytes`, KV cache, and backend overhead.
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

  /// Evaluates whether a GGUF model fits comfortably within the current device's RAM budget.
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

  /// Queries storage usage across GGUF models, NPU caches, chat images, and system memory.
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

  /// Clears compiled NPU weight-pack cache files on Android and returns bytes freed.
  Future<int> clearNpuPackCache() => _clearNpuPackCacheImpl();

  /// Clears temporary chat/vision media cache files on Android and returns bytes freed.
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

  /// Initializes the native llama.cpp backend and refreshes cached `deviceInfo`.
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

  /// Subscribes once to Android's native llama.cpp log EventChannel and forwards to `onLog`.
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

  /// Refreshes device capabilities, lazily probes native backends once, and rescans local GGUFs.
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

  /// Loads a GGUF model at `path` (auto-attaching its paired `mmproj` when present).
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

  /// Unloads the active GGUF model from memory and refreshes device status.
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

  /// Requests immediate cancellation of any in-flight GGUF token generation.
  Future<void> cancelGeneration() => _cancelGenerationImpl();

  /// Toggles Android foreground-service keep-alive for the local AI server.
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

  /// Formats a chat message list using the active GGUF model's chat template.
  Future<String> formatChat(
    List<Map<String, String>> messages, {
    bool enableThinking = false,
  }) =>
      _formatChatImpl(messages, enableThinking: enableThinking);

  /// Saves the active KV-cache session state for `chatId` to speed up future turns.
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

  /// Restores a previously saved KV-cache session state for `chatId`.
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

  /// Strips leaked chat-template wrapper and control tokens from raw model output.
  static String sanitizeModelOutput(String text) =>
      llama_think.sanitizeModelOutput(text);

  /// Separates `<think>` / `<thought>` / Gemma 4 channel reasoning from visible answer text.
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

  /// Streams `AiEvent` updates (prefill, thought, text chunks, done/error) for `prompt`.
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
  }) =>
      _generateTextEventsImpl(
        prompt: prompt,
        maxTokens: maxTokens,
        temperature: temperature,
        topK: topK,
        nKeep: nKeep,
        seqId: seqId,
        grammar: grammar,
        imagePath: imagePath,
        parseThinkingTags: parseThinkingTags,
        startsInsideThink: startsInsideThink,
      );

  /// Runs a non-streaming internal helper prompt (e.g. title or reader summary) on seq 1.
  Future<String> generateInternalInference({
    required String instructions,
    required String prompt,
    int maxTokens = 256,
    double temperature = 0.3,
  }) =>
      _generateInternalInferenceImpl(
        instructions: instructions,
        prompt: prompt,
        maxTokens: maxTokens,
        temperature: temperature,
      );

  /// Removes a pending item from the download queue by `id`.
  void cancelQueuedDownload(String id) => _cancelQueuedDownloadImpl(id);

  /// Empties all pending (not yet active) items from the download queue.
  void clearDownloadQueue() => _clearDownloadQueueImpl();

  /// Enqueues a single or multi-shard GGUF download (plus optional `mmproj`), starting it if idle.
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
  }) =>
      _enqueueDownloadImpl(
        repoId: repoId,
        filename: filename,
        displayName: displayName,
        expectedBytes: expectedBytes,
        shardFilenames: shardFilenames,
        shardSizes: shardSizes,
        url: url,
        hfToken: hfToken,
        mmprojRepoPath: mmprojRepoPath,
        mmprojFilename: mmprojFilename,
        mmprojSizeBytes: mmprojSizeBytes,
      );

  /// Convenience alias for `enqueueDownload` targeting a Hugging Face repository.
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
  }) =>
      enqueueDownload(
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

  /// Downloads a curated GGUF preset by delegating to `downloadCustomGguf`.
  Future<String?> downloadPreset(CuratedGgufPreset preset) =>
      downloadCustomGguf(
        id: preset.id,
        name: preset.name,
        filename: preset.filename,
        url: preset.url,
        expectedBytes: preset.approxBytes,
      );

  /// Downloads an arbitrary GGUF URL into the local models directory with resume support.
  Future<String?> downloadCustomGguf({
    required String id,
    required String name,
    required String filename,
    required String url,
    int expectedBytes = 0,
    String? hfToken,
  }) =>
      _downloadCustomGgufImpl(
        id: id,
        name: name,
        filename: filename,
        url: url,
        expectedBytes: expectedBytes,
        hfToken: hfToken,
      );

  /// Cancels the active download and optionally removes partial `.part` files.
  void cancelDownload({bool deletePartial = false}) =>
      _cancelDownloadImpl(deletePartial: deletePartial);

  /// Opens the platform file picker to import a local `.gguf` file into the models directory.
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

  /// Deletes a local GGUF model, all sibling split shards, and any unshared companion `mmproj`.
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

  /// Downloads Tensor G6 EdgeTPU NPU kernel packs on supported Android devices.
  Future<bool> downloadG6NpuKernels() => _downloadG6NpuKernelsImpl();

  /// Deletes installed Tensor G6 NPU kernel packs on Android.
  Future<bool> deleteG6NpuKernels() => _deleteG6NpuKernelsImpl();

  /// Downloads Tensor G4 NPU kernel packs on supported Android devices.
  Future<bool> downloadG4NpuKernels() => _downloadG4NpuKernelsImpl();

  /// Removes installed Tensor G4 NPU kernel packs on Android.
  Future<bool> removeG4NpuKernels() => _removeG4NpuKernelsImpl();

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
