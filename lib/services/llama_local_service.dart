import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:http/http.dart' as http;

import '../parts/gemini.dart';

class LlamaDeviceInfo {
  final String abi;
  final String socModel;
  final String deviceModel;
  final String board;
  final String kernelsDir;
  final String modelsDir;
  final String backends;
  final bool isTensorG6;
  final bool hasEdgeTpuLib;
  final bool kernelsInstalled;
  final bool libraryLoaded;
  final bool npuActive;
  final String? loadedModelPath;
  final String? loadedModelDesc;
  final String? loadError;
  final int totalRamBytes;
  final int availRamBytes;
  final bool lowMemory;
  final int freeStorageBytes;
  final int totalStorageBytes;
  final int thermalStatus;
  final bool gpuActive;
  final bool vulkanAvailable;
  final int cpuCores;
  final int nCtxTrain;
  final bool supportsThinking;

  const LlamaDeviceInfo({
    required this.abi,
    required this.socModel,
    required this.deviceModel,
    required this.board,
    required this.kernelsDir,
    required this.modelsDir,
    required this.backends,
    required this.isTensorG6,
    required this.hasEdgeTpuLib,
    required this.kernelsInstalled,
    required this.libraryLoaded,
    required this.npuActive,
    this.loadedModelPath,
    this.loadedModelDesc,
    this.loadError,
    this.totalRamBytes = 0,
    this.availRamBytes = 0,
    this.lowMemory = false,
    this.freeStorageBytes = 0,
    this.totalStorageBytes = 0,
    this.thermalStatus = 0,
    this.gpuActive = false,
    this.vulkanAvailable = false,
    this.cpuCores = 8,
    this.nCtxTrain = 0,
    this.supportsThinking = false,
  });

  static String? _nonEmptyString(dynamic value) {
    if (value == null) return null;
    final s = value.toString().trim();
    if (s.isEmpty || s == 'null') return null;
    return s;
  }

  static bool _asBool(dynamic value) {
    if (value is bool) return value;
    if (value is num) return value != 0;
    if (value is String) {
      final lower = value.trim().toLowerCase();
      return lower == 'true' || lower == '1';
    }
    return false;
  }

  static int _asInt(dynamic value) {
    if (value is int) return value;
    if (value is num) return value.toInt();
    if (value is String) return int.tryParse(value.trim()) ?? 0;
    return 0;
  }

  factory LlamaDeviceInfo.fromMap(Map<dynamic, dynamic> map) {
    return LlamaDeviceInfo(
      abi: (map['abi'] ?? '').toString(),
      socModel: (map['socModel'] ?? '').toString(),
      deviceModel: (map['deviceModel'] ?? '').toString(),
      board: (map['board'] ?? '').toString(),
      kernelsDir: (map['kernelsDir'] ?? '').toString(),
      modelsDir: (map['modelsDir'] ?? '').toString(),
      backends: (map['backends'] ?? '').toString(),
      isTensorG6: _asBool(map['isTensorG6']),
      hasEdgeTpuLib: _asBool(map['hasEdgeTpuLib']),
      kernelsInstalled: _asBool(map['kernelsInstalled']),
      libraryLoaded: _asBool(map['libraryLoaded']),
      npuActive: _asBool(map['npuActive']),
      loadedModelPath: _nonEmptyString(map['loadedModelPath']),
      loadedModelDesc: _nonEmptyString(map['loadedModelDesc']),
      loadError: _nonEmptyString(map['loadError']),
      totalRamBytes: _asInt(map['totalRamBytes']),
      availRamBytes: _asInt(map['availRamBytes']),
      lowMemory: _asBool(map['lowMemory']),
      freeStorageBytes: _asInt(map['freeStorageBytes']),
      totalStorageBytes: _asInt(map['totalStorageBytes']),
      thermalStatus: _asInt(map['thermalStatus']),
      gpuActive: _asBool(map['gpuActive']),
      vulkanAvailable: _asBool(map['vulkanAvailable']),
      cpuCores: _asInt(map['cpuCores']) > 0 ? _asInt(map['cpuCores']) : 8,
      nCtxTrain: _asInt(map['nCtxTrain']),
      supportsThinking: _asBool(map['supportsThinking']),
    );
  }
}

class ParsedThinkResult {
  final String thought;
  final String text;
  final bool isInsideThink;

  const ParsedThinkResult({
    required this.thought,
    required this.text,
    required this.isInsideThink,
  });
}

enum RamFitLevel { fits, tight, mayOom, unknown }

class LlamaStorageBreakdown {
  final int ggufModelsBytes;
  final int ggufModelsCount;
  final int npuKernelsBytes;
  final int npuPackCacheBytes;
  final int chatImagesBytes;
  final int chatImagesCount;
  final int hiveDbBytes;
  final int freeStorageBytes;
  final int totalStorageBytes;
  final int totalRamBytes;
  final int availRamBytes;

  const LlamaStorageBreakdown({
    this.ggufModelsBytes = 0,
    this.ggufModelsCount = 0,
    this.npuKernelsBytes = 0,
    this.npuPackCacheBytes = 0,
    this.chatImagesBytes = 0,
    this.chatImagesCount = 0,
    this.hiveDbBytes = 0,
    this.freeStorageBytes = 0,
    this.totalStorageBytes = 0,
    this.totalRamBytes = 0,
    this.availRamBytes = 0,
  });

  int get totalPaiosBytes =>
      ggufModelsBytes +
      npuKernelsBytes +
      npuPackCacheBytes +
      chatImagesBytes +
      hiveDbBytes;

  static int _asInt(dynamic value) {
    if (value is int) return value;
    if (value is num) return value.toInt();
    if (value is String) return int.tryParse(value.trim()) ?? 0;
    return 0;
  }

  factory LlamaStorageBreakdown.fromMap(Map<dynamic, dynamic> map) {
    return LlamaStorageBreakdown(
      ggufModelsBytes: _asInt(map['ggufModelsBytes']),
      ggufModelsCount: _asInt(map['ggufModelsCount']),
      npuKernelsBytes: _asInt(map['npuKernelsBytes']),
      npuPackCacheBytes: _asInt(map['npuPackCacheBytes']),
      chatImagesBytes: _asInt(map['chatImagesBytes']),
      chatImagesCount: _asInt(map['chatImagesCount']),
      hiveDbBytes: _asInt(map['hiveDbBytes']),
      freeStorageBytes: _asInt(map['freeStorageBytes']),
      totalStorageBytes: _asInt(map['totalStorageBytes']),
      totalRamBytes: _asInt(map['totalRamBytes']),
      availRamBytes: _asInt(map['availRamBytes']),
    );
  }
}

class LocalGgufModel {
  final String name;
  final String path;
  final int sizeBytes;

  const LocalGgufModel({
    required this.name,
    required this.path,
    required this.sizeBytes,
  });

  factory LocalGgufModel.fromMap(Map<dynamic, dynamic> map) {
    final rawSize = map['sizeBytes'];
    final int parsedSize = rawSize is int
        ? rawSize
        : (rawSize is num
            ? rawSize.toInt()
            : int.tryParse(rawSize?.toString() ?? '') ?? 0);
    return LocalGgufModel(
      name: (map['name'] ?? '').toString(),
      path: (map['path'] ?? '').toString(),
      sizeBytes: parsedSize,
    );
  }
}

class CuratedGgufPreset {
  final String id;
  final String name;
  final String filename;
  final String url;
  final String sizeLabel;
  final String descriptionKey;
  final int approxBytes;

  const CuratedGgufPreset({
    required this.id,
    required this.name,
    required this.filename,
    required this.url,
    required this.sizeLabel,
    required this.descriptionKey,
    required this.approxBytes,
  });
}

class LlamaLocalService extends ChangeNotifier {
  static const MethodChannel _methodChannel =
      MethodChannel('page.puzzak.paios/llama');
  static const EventChannel _eventChannel =
      EventChannel('page.puzzak.paios/llama_events');
  static const EventChannel _downloadEventChannel =
      EventChannel('page.puzzak.paios/llama_download_events');

  static const List<CuratedGgufPreset> curatedPresets = [
    CuratedGgufPreset(
      id: 'qwen25_1_5b',
      name: 'Qwen2.5 1.5B Instruct (Q4_K_M)',
      filename: 'qwen2.5-1.5b-instruct-q4_k_m.gguf',
      url:
          'https://huggingface.co/Qwen/Qwen2.5-1.5B-Instruct-GGUF/resolve/main/qwen2.5-1.5b-instruct-q4_k_m.gguf',
      sizeLabel: '~1.0 GB',
      descriptionKey: 'gguf_preset_qwen25_desc',
      approxBytes: 1117320512,
    ),
    CuratedGgufPreset(
      id: 'gemma3_1b',
      name: 'Gemma 3 1B Instruct (Q4_K_M)',
      filename: 'google_gemma-3-1b-it-Q4_K_M.gguf',
      url:
          'https://huggingface.co/bartowski/google_gemma-3-1b-it-GGUF/resolve/main/google_gemma-3-1b-it-Q4_K_M.gguf',
      sizeLabel: '~0.8 GB',
      descriptionKey: 'gguf_preset_gemma3_desc',
      approxBytes: 806058240,
    ),
    CuratedGgufPreset(
      id: 'llama32_3b',
      name: 'Llama 3.2 3B Instruct (Q4_K_M)',
      filename: 'Llama-3.2-3B-Instruct-Q4_K_M.gguf',
      url:
          'https://huggingface.co/bartowski/Llama-3.2-3B-Instruct-GGUF/resolve/main/Llama-3.2-3B-Instruct-Q4_K_M.gguf',
      sizeLabel: '~2.0 GB',
      descriptionKey: 'gguf_preset_llama32_desc',
      approxBytes: 2019377696,
    ),
  ];

  LlamaDeviceInfo? _deviceInfo;
  List<LocalGgufModel> _localModels = const [];
  bool _isLoadingModel = false;
  String? _loadingModelPath;
  String? _lastError;
  bool _isDownloading = false;
  String? _activeDownloadId;
  String? _activeDownloadName;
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
  File? _activePartFile;
  bool _downloadCancelled = false;
  bool _usingNativeDownloader = false;
  StreamSubscription<dynamic>? _nativeDownloadSub;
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
  String? get loadedModelPath => _deviceInfo?.loadedModelPath;

  String? get loadedModelName {
    final path = loadedModelPath;
    if (path == null || path.trim().isEmpty) return null;
    final normalized = path.replaceAll('\\', '/');
    final base = normalized.split('/').last;
    if (base.isEmpty) return null;
    if (base.toLowerCase().endsWith('.gguf')) {
      final stripped = base.substring(0, base.length - 5);
      return stripped.isNotEmpty ? stripped : base;
    }
    return base;
  }

  String? get lastError => _lastError;
  bool get isDownloading => _isDownloading;
  String? get activeDownloadId => _activeDownloadId;
  String? get activeDownloadName => _activeDownloadName;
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

  RamFitLevel evaluateRamFit(
    int modelBytes, {
    int nCtx = 4096,
    String kvCacheType = 'f16',
  }) {
    if (_deviceInfo == null ||
        _deviceInfo!.totalRamBytes <= 0 ||
        modelBytes <= 0) {
      return RamFitLevel.unknown;
    }
    if (_deviceInfo!.lowMemory) {
      return RamFitLevel.mayOom;
    }
    final String normalizedKv = kvCacheType.trim().toLowerCase();
    final double kvMult = normalizedKv == 'q4_0'
        ? 0.30
        : (normalizedKv == 'q8_0' ? 0.55 : 1.0);
    final int kvBytes = (nCtx * 64 * 1024 * kvMult).round();
    final int footprint = modelBytes + kvBytes;
    final int totalUsable = (_deviceInfo!.totalRamBytes * 0.55).round();
    final int availRam = _deviceInfo!.availRamBytes;
    final int availUsable = availRam > 0 ? (availRam * 0.85).round() : totalUsable;
    final int usable = totalUsable < availUsable ? totalUsable : availUsable;
    if (footprint <= usable * 0.75) {
      return RamFitLevel.fits;
    }
    if (footprint <= usable) {
      return RamFitLevel.tight;
    }
    return RamFitLevel.mayOom;
  }

  Future<LlamaStorageBreakdown?> getStorageBreakdown() async {
    if (!_isAndroidPlatform) return null;
    try {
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

  void _safeNotifyListeners() {
    if (!_disposed) {
      notifyListeners();
    }
  }

  Future<bool> initBackend({bool enableG6Npu = false}) async {
    if (!_isAndroidPlatform) return false;
    try {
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

  Future<void> refreshStatus() async {
    if (!_isAndroidPlatform) return;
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
        await initBackend(enableG6Npu: false);
      } catch (_) {}
    }

    try {
      final rawModels = await _methodChannel.invokeMethod<dynamic>('listLocalModels');
      if (rawModels is List) {
        _localModels = rawModels
            .whereType<Map>()
            .map((m) => LocalGgufModel.fromMap(m))
            .where((m) => m.path.isNotEmpty)
            .toList(growable: false);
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
  }) async {
    if (!_isAndroidPlatform) {
      _lastError = 'Local GGUF inference is only available on Android.';
      _log('error', 'GGUF: Load failed: $_lastError');
      _safeNotifyListeners();
      return false;
    }
    if (_deviceInfo == null) {
      await refreshStatus();
    }
    _isLoadingModel = true;
    _loadingModelPath = path;
    _lastError = null;
    _safeNotifyListeners();

    final bool effectiveUseNpu = useNpu &&
        (_deviceInfo?.isTensorG6 ?? false) &&
        (_deviceInfo?.kernelsInstalled ?? false);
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
      'GGUF: Loading $name (ctx=$nCtx, npu=$effectiveUseNpu, gpu=$useGpu, kv=$kvCacheType, gpuLayers=$clampedGpuLayers%, threads=$effectiveThreads)',
    );
    bool ok = false;
    try {
      final res = await _methodChannel.invokeMethod<dynamic>(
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
    if (!_isAndroidPlatform) return;
    try {
      await _methodChannel.invokeMethod<dynamic>('unloadModel');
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
    if (!_isAndroidPlatform) return;
    try {
      await _methodChannel.invokeMethod<dynamic>('cancel');
    } on MissingPluginException {
      return;
    } on UnsupportedError {
      return;
    } catch (_) {}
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
    } catch (_) {}
  }

  static String _fallbackFormatChat(List<Map<String, String>> messages) {
    final buffer = StringBuffer();
    for (final msg in messages) {
      final role = (msg['role'] ?? 'user').trim();
      final content = msg['content'] ?? '';
      buffer.write('<|im_start|>$role\n$content<|im_end|>\n');
    }
    buffer.write('<|im_start|>assistant\n');
    return buffer.toString();
  }

  Future<String> formatChat(List<Map<String, String>> messages) async {
    if (!_isAndroidPlatform) {
      return _fallbackFormatChat(messages);
    }
    final roles = messages.map((m) => m['role'] ?? 'user').toList(growable: false);
    final contents =
        messages.map((m) => m['content'] ?? '').toList(growable: false);
    try {
      final formatted = await _methodChannel.invokeMethod<String>(
        'formatChat',
        <String, dynamic>{
          'roles': roles,
          'contents': contents,
        },
      );
      if (formatted != null && formatted.isNotEmpty) {
        return formatted;
      }
    } on MissingPluginException {
      // Fallback below.
    } on UnsupportedError {
      // Fallback below.
    } catch (_) {
      // Fallback below.
    }
    return _fallbackFormatChat(messages);
  }

  Future<bool> saveSessionState(String chatId) async {
    if (!_isAndroidPlatform || !isModelLoaded || chatId.trim().isEmpty) {
      return false;
    }
    try {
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
    if (!_isAndroidPlatform || !isModelLoaded || chatId.trim().isEmpty) {
      return false;
    }
    try {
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

  static const List<String> _thinkTagLiterals = <String>[
    '<think>',
    '</think>',
    '<thought>',
    '</thought>',
  ];

  static final RegExp _thinkTagRegex = RegExp(
    r'<(/?)(?:think|thought)>',
    caseSensitive: false,
  );

  static ParsedThinkResult splitThinkTags(
    String raw, {
    required bool isFinal,
    bool startsInsideThink = false,
  }) {
    if (raw.isEmpty) {
      return ParsedThinkResult(
        thought: '',
        text: '',
        isInsideThink: startsInsideThink,
      );
    }

    String working = raw;
    if (!isFinal) {
      final int lastLt = working.lastIndexOf('<');
      if (lastLt >= 0 && (working.length - lastLt) < 10) {
        final String tail = working.substring(lastLt).toLowerCase();
        final bool isPartialTag = _thinkTagLiterals.any(
          (tag) => tail.length < tag.length && tag.startsWith(tail),
        );
        if (isPartialTag) {
          working = working.substring(0, lastLt);
        }
      }
    }

    final matches = _thinkTagRegex.allMatches(working).toList(growable: false);
    if (matches.isEmpty) {
      if (startsInsideThink) {
        return ParsedThinkResult(
          thought: working.trim(),
          text: '',
          isInsideThink: true,
        );
      }
      return ParsedThinkResult(
        thought: '',
        text: working,
        isInsideThink: false,
      );
    }

    final thoughtBuf = StringBuffer();
    final textBuf = StringBuffer();
    bool inThink = startsInsideThink;
    bool hadCloseTag = false;
    int cursor = 0;

    void appendThought(String segment) {
      if (segment.isEmpty) return;
      if (thoughtBuf.isNotEmpty) {
        final existing = thoughtBuf.toString();
        if (!existing.endsWith('\n') && !segment.startsWith('\n')) {
          thoughtBuf.write('\n\n');
        }
      }
      thoughtBuf.write(segment);
    }

    for (final m in matches) {
      final segment = working.substring(cursor, m.start);
      if (inThink) {
        appendThought(segment);
      } else {
        textBuf.write(segment);
      }

      final bool isClosing = m.group(1) == '/';
      if (isClosing) {
        hadCloseTag = true;
        if (!inThink && textBuf.isNotEmpty) {
          appendThought(textBuf.toString());
          textBuf.clear();
        }
        inThink = false;
      } else {
        inThink = true;
      }
      cursor = m.end;
    }

    if (cursor < working.length) {
      final tail = working.substring(cursor);
      if (inThink) {
        appendThought(tail);
      } else {
        textBuf.write(tail);
      }
    }

    final String thought = thoughtBuf.toString().trim();
    String text = textBuf.toString();
    if (hadCloseTag || startsInsideThink) {
      text = text.trimLeft();
    }

    return ParsedThinkResult(
      thought: thought,
      text: text,
      isInsideThink: inThink,
    );
  }

  static String _stripResidualThinkTags(String raw) {
    return raw
        .replaceAll(
          RegExp(r'<think>[\s\S]*?</think>', caseSensitive: false),
          '',
        )
        .replaceAll(
          RegExp(r'<thought>[\s\S]*?</thought>', caseSensitive: false),
          '',
        )
        .replaceAll(
          RegExp(r'<think>[\s\S]*$', caseSensitive: false),
          '',
        )
        .replaceAll(
          RegExp(r'<thought>[\s\S]*$', caseSensitive: false),
          '',
        )
        .replaceAll(
          RegExp(r'^[\s\S]*?</(?:think|thought)>', caseSensitive: false),
          '',
        )
        .trim();
  }

  Stream<AiEvent> generateTextEvents({
    required String prompt,
    int maxTokens = 1024,
    double temperature = 0.7,
    int topK = 40,
    int nKeep = 0,
    int seqId = 0,
    String grammar = '',
    bool parseThinkingTags = true,
    bool startsInsideThink = false,
  }) async* {
    if (!_isAndroidPlatform) {
      const err = 'Local GGUF inference is only available on Android.';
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
    final arguments = <String, dynamic>{
      'prompt': prompt,
      'maxTokens': maxTokens,
      'temperature': temperature,
      'topK': topK,
      'nKeep': nKeep,
      'seqId': seqId,
      'grammar': grammar,
    };
    String lastEmittedText = '';
    try {
      await for (final dynamic event
          in _eventChannel.receiveBroadcastStream(arguments)) {
        if (event is Map) {
          final aiEvent = AiEvent.fromMap(Map<dynamic, dynamic>.from(event));
          if (event['status'] == 'Loading' && event['prefillTotal'] != null) {
            _prefillProcessed =
                LlamaDeviceInfo._asInt(event['prefillProcessed']);
            _prefillTotal = LlamaDeviceInfo._asInt(event['prefillTotal']);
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
            final ttftMs = (respMap?['ttftMs'] as num?)?.toInt() ?? 0;
            final rawTps = respMap?['tps'];
            final double? nativeTps = rawTps is num && rawTps.toDouble() > 0
                ? rawTps.toDouble()
                : null;
            final int decodeMs =
                (ttftMs > 0 && genTimeMs > ttftMs) ? (genTimeMs - ttftMs) : genTimeMs;
            final double tpsVal = nativeTps ??
                (decodeMs > 0 ? (tokenCount * 1000.0 / decodeMs) : 0.0);
            if (seqId == 0) {
              _lastDoneTtftMs = ttftMs > 0 ? ttftMs : null;
              _lastDoneTps = tpsVal > 0 ? tpsVal : null;
              _lastDoneGenTimeMs = genTimeMs > 0 ? genTimeMs : null;
              _lastDoneTokenCount = tokenCount > 0 ? tokenCount : null;
            }
            final tps = tpsVal.toStringAsFixed(1);
            _log(
              'info',
              'GGUF: Generation completed: ${tokenCount}t in ${genTimeMs}ms ($tps t/s, ttft=${ttftMs}ms)',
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
              ),
              error: aiEvent.error,
              reason: aiEvent.reason,
              thought: parsed.thought.isNotEmpty
                  ? parsed.thought
                  : aiEvent.thought,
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
    if (!_isAndroidPlatform || !isModelLoaded) return '';
    final messages = <Map<String, String>>[
      if (instructions.trim().isNotEmpty)
        {'role': 'system', 'content': instructions},
      {'role': 'user', 'content': prompt},
    ];
    String formattedPrompt = await formatChat(messages);
    if (supportsThinking) {
      if (formattedPrompt.trimRight().endsWith('<think>')) {
        formattedPrompt = '$formattedPrompt</think>\n';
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
            completer.complete(_stripResidualThinkTags(result));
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
          completer.complete(_stripResidualThinkTags(result));
        }
      },
    );
    try {
      return await completer.future.timeout(
        const Duration(seconds: 60),
        onTimeout: () {
          unawaited(cancelGeneration());
          final result = latestText.isNotEmpty ? latestText : buffer.toString();
          return _stripResidualThinkTags(result);
        },
      );
    } finally {
      await sub.cancel();
    }
  }

  Future<bool> _hasValidGgufMagic(File file) async {
    RandomAccessFile? raf;
    try {
      raf = await file.open();
      final header = await raf.read(4);
      return header.length == 4 &&
          header[0] == 0x47 && // 'G'
          header[1] == 0x47 && // 'G'
          header[2] == 0x55 && // 'U'
          header[3] == 0x46; // 'F'
    } catch (_) {
      return false;
    } finally {
      await raf?.close();
    }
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
    if (_isDownloading) return null;
    if (_deviceInfo == null || _deviceInfo!.modelsDir.isEmpty) {
      await refreshStatus();
    }
    final modelsDir = _deviceInfo?.modelsDir ?? '';
    if (modelsDir.isEmpty) {
      _lastError = 'Models directory is unavailable.';
      _safeNotifyListeners();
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
      return null;
    }

    final safeFilename =
        filename.replaceAll('\\', '/').split('/').last.trim();
    if (safeFilename.isEmpty) {
      _lastError = 'Invalid model filename.';
      _safeNotifyListeners();
      return null;
    }

    _isDownloading = true;
    _activeDownloadId = id;
    _activeDownloadName = name;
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
        _isDownloading = false;
        _activeDownloadId = null;
        _activeDownloadName = null;
        _resetDownloadSpeedState();
        _safeNotifyListeners();
        return nativeResult.path;
      }
    }

    final client = http.Client();
    _activeHttpClient = client;

    final dir = Directory(modelsDir);
    if (!await dir.exists()) {
      await dir.create(recursive: true);
    }
    final finalPath = '${dir.path}${Platform.pathSeparator}$safeFilename';
    final partFile = File('$finalPath.part');
    _activePartFile = partFile;

    IOSink? sink;
    try {
      if (await partFile.exists()) {
        await partFile.delete();
      }
      final request = http.Request('GET', Uri.parse(url));
      final trimmedToken = hfToken?.trim();
      if (trimmedToken != null && trimmedToken.isNotEmpty) {
        request.headers['Authorization'] = 'Bearer $trimmedToken';
      }
      final streamedResponse = await client.send(request);
      if (streamedResponse.statusCode != 200) {
        _lastError = 'Download failed (HTTP ${streamedResponse.statusCode}).';
        _log('error', 'GGUF: Download failed ($name): $_lastError');
        return null;
      }

      final int totalBytes =
          (streamedResponse.contentLength != null &&
                  streamedResponse.contentLength! > 0)
              ? streamedResponse.contentLength!
              : expectedBytes;
      _downloadTotalBytes = totalBytes > 0 ? totalBytes : 0;
      final int totalMb = totalBytes > 0
          ? (totalBytes / (1024 * 1024)).round().clamp(1, 1 << 30)
          : 0;

      sink = partFile.openWrite();
      int receivedBytes = 0;
      int lastSpeedBytes = 0;
      final speedWatch = Stopwatch()..start();

      await for (final chunk in streamedResponse.stream) {
        if (_downloadCancelled || _disposed) {
          break;
        }
        sink.add(chunk);
        receivedBytes += chunk.length;
        final elapsedMs = speedWatch.elapsedMilliseconds;
        if (elapsedMs >= 250 ||
            (totalBytes > 0 && receivedBytes >= totalBytes)) {
          if (elapsedMs > 0) {
            final deltaBytes = receivedBytes - lastSpeedBytes;
            final double instantBps = (deltaBytes * 1000.0) / elapsedMs;
            _updateEmaSpeed(instantBps);
            lastSpeedBytes = receivedBytes;
            speedWatch.reset();
          }
          _downloadReceivedBytes = receivedBytes;
          _downloadProgress =
              totalBytes > 0 ? (receivedBytes / totalBytes).clamp(0.0, 1.0) : 0.0;
          final recMb = (receivedBytes / (1024 * 1024)).round();
          _downloadStatusText =
              totalMb > 0 ? '$recMb / $totalMb MB' : '$recMb MB';
          _notifyDownloadProgress();
        }
      }

      await sink.flush();
      await sink.close();
      sink = null;

      if (_downloadCancelled || _disposed) {
        if (await partFile.exists()) {
          await partFile.delete();
        }
        _log('warning', 'GGUF: Download cancelled ($name)');
        return null;
      }

      final validMagic = await _hasValidGgufMagic(partFile);
      if (!validMagic) {
        if (await partFile.exists()) {
          await partFile.delete();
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
      _activePartFile = null;

      _downloadProgress = 1.0;
      _downloadReceivedBytes = receivedBytes;
      _downloadTotalBytes = totalBytes > 0 ? totalBytes : receivedBytes;
      _resetDownloadSpeedState();
      final finalMb = (receivedBytes / (1024 * 1024)).round();
      _downloadStatusText =
          totalMb > 0 ? '$finalMb / $totalMb MB' : '$finalMb MB';
      _log('info', 'GGUF: Downloaded $name ($finalMb MB)');
      await refreshStatus();
      return finalPath;
    } catch (e) {
      try {
        await sink?.close();
      } catch (_) {}
      try {
        if (await partFile.exists()) {
          await partFile.delete();
        }
      } catch (_) {}
      if (_downloadCancelled) {
        _log('warning', 'GGUF: Download cancelled ($name)');
      } else {
        _lastError = e.toString();
        _log('error', 'GGUF: Download failed ($name): $_lastError');
      }
      return null;
    } finally {
      try {
        client.close();
      } catch (_) {}
      if (identical(_activeHttpClient, client)) {
        _activeHttpClient = null;
      }
      _activePartFile = null;
      _isDownloading = false;
      _activeDownloadId = null;
      _activeDownloadName = null;
      _resetDownloadSpeedState();
      _safeNotifyListeners();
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
        final int receivedBytes = LlamaDeviceInfo._asInt(event['receivedBytes']);
        final int totalBytesRaw = LlamaDeviceInfo._asInt(event['totalBytes']);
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
      } catch (_) {}
      if (identical(_nativeDownloadCompleter, completer)) {
        _nativeDownloadCompleter = null;
      }
      _usingNativeDownloader = false;
    }
  }

  void cancelDownload() {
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
    final client = _activeHttpClient;
    _activeHttpClient = null;
    try {
      client?.close();
    } catch (_) {}
    final part = _activePartFile;
    _activePartFile = null;
    if (part != null) {
      unawaited(() async {
        try {
          if (await part.exists()) {
            await part.delete();
          }
        } catch (_) {}
      }());
    }
    _isDownloading = false;
    _activeDownloadId = null;
    _activeDownloadName = null;
    _downloadProgress = 0.0;
    _downloadReceivedBytes = 0;
    _downloadTotalBytes = 0;
    _resetDownloadSpeedState();
    _downloadStatusText = '';
    _safeNotifyListeners();
  }

  Future<String?> importLocalGguf() async {
    if (!_isAndroidPlatform) return null;
    _lastError = null;
    try {
      final res = await _methodChannel.invokeMethod<dynamic>('pickGgufFile');
      String? path;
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
    if (!_isAndroidPlatform) return false;
    try {
      final res = await _methodChannel.invokeMethod<dynamic>(
        'deleteLocalModel',
        <String, dynamic>{'path': path},
      );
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
      } catch (_) {}
      if (identical(_activeHttpClient, client)) {
        _activeHttpClient = null;
      }
      _isDownloading = false;
      _activeDownloadId = null;
      _activeDownloadName = null;
      _resetDownloadSpeedState();
      _safeNotifyListeners();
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

  @override
  void dispose() {
    _disposed = true;
    cancelDownload();
    super.dispose();
  }
}
