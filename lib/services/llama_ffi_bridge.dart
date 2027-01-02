import 'dart:async';
import 'dart:io';
import 'dart:isolate';

import 'package:flutter/foundation.dart';
import 'package:path_provider/path_provider.dart';

import 'llama_ffi/llama_c_bindings.dart';
import 'llama_ffi/win32_native_helpers.dart';

const int _maxSessionStateFiles = 3;

// ── Public Windows FFI Bridge Singleton ────────────────────────────────────────

/// Windows desktop FFI bridge to `paios_llama.dll` backed by a dedicated worker
/// isolate so native model loads and token generation never block the UI isolate.
class LlamaFfiBridge {
  LlamaFfiBridge._();

  static final LlamaFfiBridge instance = LlamaFfiBridge._();

  static final RegExp _thinkingModelRegex = RegExp(
    r'(rwkv7-g1|qwen3|qwq|deepseek-r1|\br1\b|thinking|reasoning|openthinker|smollm3|phi-4-reasoning|exaone-deep|magistral|cogito|sky-t1|gemma-4|gemma4)',
    caseSensitive: false,
  );

  static final RegExp _nonThinkingModelRegex = RegExp(
    r'qwen3.*instruct[-_ ]?25',
    caseSensitive: false,
  );

  static final RegExp _explicitThinkingRegex = RegExp(
    r'(thinking|reasoning)',
    caseSensitive: false,
  );

  SendPort? _workerSendPort;
  Future<SendPort>? _workerStarting;

  PaiosCancelDart? _mainCancelFn;
  bool _cancelLookupAttempted = false;

  bool _libraryLoaded = false;
  String? _loadError;
  bool _backendInitialized = false;
  String _backends = '';
  bool _vulkanAvailable = false;
  bool _gpuActive = false;
  int _vramFreeBytes = 0;
  int _vramTotalBytes = 0;
  String? _loadedModelPath;
  String? _loadedModelDesc;
  int _loadedNCtxTrain = 0;
  bool _loadedSupportsThinking = false;
  bool _loadedSupportsVision = false;
  String? _loadedMmprojPath;
  String? _cachedModelsDir;
  String? _cachedStateDir;

  bool get isSupportedPlatform => !kIsWeb && Platform.isWindows;

  static bool _isNonThinkingVariant(String text) {
    return _nonThinkingModelRegex.hasMatch(text) &&
        !_explicitThinkingRegex.hasMatch(text);
  }

  static bool _detectSupportsThinking(String modelPath, String? modelDesc) {
    if (_isNonThinkingVariant(modelPath) ||
        (modelDesc != null && _isNonThinkingVariant(modelDesc))) {
      return false;
    }
    return _thinkingModelRegex.hasMatch(modelPath) ||
        (modelDesc != null && _thinkingModelRegex.hasMatch(modelDesc));
  }

  void _probeDllPresenceIfNeeded() {
    if (_libraryLoaded || _loadError != null) return;
    final opened = openPaiosLlamaDll();
    if (opened.library != null) {
      _libraryLoaded = true;
      _loadError = null;
      final cancelFn = tryLookupCancelFunction(opened.library!);
      if (cancelFn != null) {
        _mainCancelFn = cancelFn;
        _cancelLookupAttempted = true;
      }
    } else {
      _libraryLoaded = false;
      _loadError = opened.error ?? 'paios_llama.dll not found next to executable';
    }
  }

  /// Lazily spawns the dedicated FFI worker isolate and caches its `SendPort`.
  Future<SendPort> _ensureWorker() async {
    if (_workerSendPort != null) return _workerSendPort!;
    if (_workerStarting != null) return _workerStarting!;
    final completer = Completer<SendPort>();
    _workerStarting = completer.future;
    final handshakePort = ReceivePort();
    try {
      await Isolate.spawn(
        llamaWorkerEntry,
        handshakePort.sendPort,
        debugName: 'paios-llama-ffi-worker',
      );
      final sendPort = await handshakePort.first as SendPort;
      _workerSendPort = sendPort;
      completer.complete(sendPort);
      return sendPort;
    } catch (e, st) {
      completer.completeError(e, st);
      rethrow;
    } finally {
      handshakePort.close();
      _workerStarting = null;
    }
  }

  /// Sends a request/response command to the FFI worker isolate and syncs DLL load state.
  Future<Map<String, dynamic>> _callWorker(
    String cmd, [
    Map<String, dynamic> args = const <String, dynamic>{},
  ]) async {
    final workerPort = await _ensureWorker();
    final replyPort = ReceivePort();
    try {
      workerPort.send(<String, dynamic>{
        'cmd': cmd,
        'args': args,
        'replyPort': replyPort.sendPort,
      });
      final raw = await replyPort.first;
      if (raw is Map) {
        final map = Map<String, dynamic>.from(raw);
        if (map['libraryLoaded'] == true) {
          _libraryLoaded = true;
          _loadError = null;
        } else if (map['libraryLoaded'] == false) {
          _libraryLoaded = false;
          final err = map['error']?.toString();
          if (err != null && err.isNotEmpty) {
            _loadError = err;
          }
        }
        return map;
      }
      return <String, dynamic>{'ok': false, 'error': 'Invalid worker response'};
    } finally {
      replyPort.close();
    }
  }

  /// Cancels an active generation immediately on the main isolate.
  /// `paios_cancel()` only sets an atomic flag in C++ so it interrupts the
  /// worker isolate without waiting for the worker queue.
  void cancelGeneration() {
    if (!isSupportedPlatform) return;
    if (!_cancelLookupAttempted) {
      _cancelLookupAttempted = true;
      final opened = openPaiosLlamaDll();
      if (opened.library != null) {
        final cancelFn = tryLookupCancelFunction(opened.library!);
        if (cancelFn != null) {
          _mainCancelFn = cancelFn;
          _libraryLoaded = true;
          _loadError = null;
        }
      }
    }
    try {
      _mainCancelFn?.call();
    } catch (e) {
      debugPrint('[LlamaFfiBridge] paios_cancel failed: $e');
    }
  }

  /// Resolves (and creates if needed) the Windows `models/gguf` storage directory.
  Future<String> getModelsDirectory() async {
    if (_cachedModelsDir != null && _cachedModelsDir!.isNotEmpty) {
      final dir = Directory(_cachedModelsDir!);
      if (!await dir.exists()) {
        await dir.create(recursive: true);
      }
      return _cachedModelsDir!;
    }
    final supportDir = await getApplicationSupportDirectory();
    final sep = Platform.pathSeparator;
    final dir = Directory('${supportDir.path}${sep}models${sep}gguf');
    if (!await dir.exists()) {
      await dir.create(recursive: true);
    }
    _cachedModelsDir = dir.path;
    return dir.path;
  }

  Future<String> _getStateCacheDirectory() async {
    if (_cachedStateDir != null && _cachedStateDir!.isNotEmpty) {
      final dir = Directory(_cachedStateDir!);
      if (!await dir.exists()) {
        await dir.create(recursive: true);
      }
      return _cachedStateDir!;
    }
    final supportDir = await getApplicationSupportDirectory();
    final sep = Platform.pathSeparator;
    final dir = Directory('${supportDir.path}${sep}cache${sep}llama_state');
    if (!await dir.exists()) {
      await dir.create(recursive: true);
    }
    _cachedStateDir = dir.path;
    return dir.path;
  }

  /// Collects Windows host RAM, disk, VRAM, CPU, and loaded GGUF model metadata.
  Future<Map<String, dynamic>> getDeviceInfo() async {
    _probeDllPresenceIfNeeded();
    final modelsDir = await getModelsDirectory();
    final mem = Win32Heap.queryMemoryStatus();
    final disk = Win32Heap.queryDiskSpace(modelsDir);

    int rssBytes = 0;
    try {
      rssBytes = ProcessInfo.currentRss;
    } catch (_) {}

    String hostname = 'Windows PC';
    try {
      final h = Platform.localHostname.trim();
      if (h.isNotEmpty) hostname = h;
    } catch (_) {}

    final isArm64 = Platform.version.toLowerCase().contains('arm64');
    return <String, dynamic>{
      'abi': isArm64 ? 'arm64' : 'x86_64',
      'socModel': isArm64 ? 'Windows ARM64' : 'Windows x64',
      'deviceModel': hostname,
      'board': 'Desktop',
      'kernelsDir': '',
      'modelsDir': modelsDir,
      'backends': _backends,
      'isTensorG6': false,
      'isTensorG4': false,
      'hasEdgeTpuLib': false,
      'kernelsInstalled': false,
      'g4KernelsInstalled': false,
      'g4KernelsDir': '',
      'libraryLoaded': _libraryLoaded,
      'npuActive': false,
      'loadedModelPath': _loadedModelPath,
      'loadedModelDesc': _loadedModelDesc,
      'loadError': _loadError,
      'totalRamBytes': mem.totalRamBytes,
      'availRamBytes': mem.availRamBytes,
      'lowMemory': mem.lowMemory,
      'freeStorageBytes': disk.freeBytes,
      'totalStorageBytes': disk.totalBytes,
      'thermalStatus': 0,
      'gpuActive': _gpuActive,
      'vulkanAvailable': _vulkanAvailable,
      'cpuCores': Platform.numberOfProcessors,
      'nCtxTrain': _loadedNCtxTrain,
      'supportsThinking': _loadedSupportsThinking,
      'supportsVision': _loadedSupportsVision,
      'loadedMmprojPath': _loadedMmprojPath,
      'appPssBytes': rssBytes,
      'appNativePssBytes': 0,
      'ramThresholdBytes': 0,
      'swapFreeBytes': mem.swapFreeBytes,
      'vramFreeBytes': _vramFreeBytes,
      'vramTotalBytes': _vramTotalBytes,
    };
  }

  void _updateVramFromResponse(Map<String, dynamic> res) {
    final vramTotal = (res['vramTotalBytes'] as num?)?.toInt() ?? 0;
    final vramFree = (res['vramFreeBytes'] as num?)?.toInt() ?? 0;
    if (vramTotal > 0) {
      _vramTotalBytes = vramTotal;
      _vramFreeBytes = vramFree >= 0 ? vramFree : 0;
    }
  }

  /// Initializes the native llama.cpp backend in the worker isolate and probes Vulkan/VRAM.
  Future<Map<String, dynamic>> initBackend({bool enableG6Npu = false}) async {
    if (!isSupportedPlatform) {
      return <String, dynamic>{
        'ok': false,
        'error': 'Windows FFI bridge is only available on Windows.',
      };
    }
    final res = await _callWorker('initBackend', <String, dynamic>{
      'kernelDir': '',
      'packCacheDir': '',
      'enableG6Npu': false,
    });
    if (res['ok'] == true) {
      _backendInitialized = true;
      _vulkanAvailable = res['vulkan_available'] == true;
      _gpuActive = res['gpu_active'] == true;
      final bStr = res['backends']?.toString();
      if (bStr != null) {
        _backends = bStr;
      }
      _updateVramFromResponse(res);
    }
    return res;
  }

  /// Loads a GGUF model (and optional `mmprojPath` vision projector) in the worker isolate.
  Future<Map<String, dynamic>> loadModel({
    required String modelPath,
    int nCtx = 4096,
    int nThreads = 0,
    int nThreadsBatch = 0,
    bool useNpu = false,
    bool useGpu = false,
    int kvCacheType = 0,
    int gpuLayerPercent = 100,
    String mmprojPath = '',
  }) async {
    if (!isSupportedPlatform) {
      return <String, dynamic>{
        'ok': false,
        'error': 'Windows FFI bridge is only available on Windows.',
      };
    }
    if (!_backendInitialized) {
      await initBackend(enableG6Npu: false);
    }

    _clearLoadedState();

    final res = await _callWorker('loadModel', <String, dynamic>{
      'modelPath': modelPath,
      'nCtx': nCtx,
      'nThreads': nThreads,
      'nThreadsBatch': nThreadsBatch,
      'useNpu': false,
      'useGpu': useGpu,
      'kvCacheType': kvCacheType,
      'gpuLayerPercent': gpuLayerPercent,
      'mmprojPath': mmprojPath,
    });

    if (res['ok'] == true) {
      _loadedModelPath = modelPath;
      _loadedModelDesc = res['model_desc']?.toString();
      _loadedNCtxTrain = (res['n_ctx_train'] as num?)?.toInt() ?? 0;
      _loadedSupportsThinking =
          _detectSupportsThinking(modelPath, _loadedModelDesc);
      _loadedSupportsVision = res['supports_vision'] == true;
      final rawMmproj = res['mmproj_path']?.toString().trim();
      _loadedMmprojPath =
          (rawMmproj != null && rawMmproj.isNotEmpty && rawMmproj != 'null')
              ? rawMmproj
              : (_loadedSupportsVision && mmprojPath.trim().isNotEmpty
                  ? mmprojPath.trim()
                  : null);
      _gpuActive = res['gpu_active'] == true;
      if (res.containsKey('vulkan_available')) {
        _vulkanAvailable = res['vulkan_available'] == true;
      }
      final bStr = res['backends']?.toString();
      if (bStr != null && bStr.isNotEmpty) {
        _backends = bStr;
      }
      _updateVramFromResponse(res);
      _loadError = null;
    } else {
      _clearLoadedState();
      final err = res['error']?.toString();
      if (err != null && err.isNotEmpty) {
        _loadError = err;
      }
    }
    return res;
  }

  /// Cancels active generation, unloads the native model, and refreshes free VRAM stats.
  Future<void> unloadModel() async {
    if (!isSupportedPlatform) return;
    cancelGeneration();
    await _callWorker('unloadModel');
    _clearLoadedState();
    try {
      final res = await _callWorker('initBackend', <String, dynamic>{
        'kernelDir': '',
        'packCacheDir': '',
        'enableG6Npu': false,
      });
      if (res['ok'] == true) {
        _updateVramFromResponse(res);
      }
    } catch (_) {}
  }

  void _clearLoadedState() {
    _loadedModelPath = null;
    _loadedModelDesc = null;
    _loadedNCtxTrain = 0;
    _loadedSupportsThinking = false;
    _loadedSupportsVision = false;
    _loadedMmprojPath = null;
    _gpuActive = false;
  }

  /// Formats chat `roles` and `contents` using the loaded model's native chat template.
  Future<String> formatChat({
    required List<String> roles,
    required List<String> contents,
    bool addAssistant = true,
    bool enableThinking = false,
  }) async {
    if (!isSupportedPlatform) return '';
    final res = await _callWorker('formatChat', <String, dynamic>{
      'roles': roles,
      'contents': contents,
      'addAssistant': addAssistant,
      'enableThinking': enableThinking,
    });
    if (res['ok'] == true) {
      return res['formatted']?.toString() ?? '';
    }
    return '';
  }

  /// Streams token, prefill, and completion events from the worker isolate;
  /// cancelling the stream immediately invokes `paios_cancel()` on the main isolate.
  Stream<Map<String, dynamic>> generateStream({
    required String prompt,
    int maxTokens = 1024,
    double temperature = 0.7,
    double topP = 0.90,
    int topK = 40,
    String stopSequencesJoined = '',
    int nKeep = 0,
    int seqId = 0,
    String grammar = '',
    String imagePath = '',
  }) {
    late final StreamController<Map<String, dynamic>> controller;
    ReceivePort? streamPort;
    bool closed = false;

    void finish() {
      if (closed) return;
      closed = true;
      streamPort?.close();
      streamPort = null;
      if (!controller.isClosed) {
        controller.close();
      }
    }

    controller = StreamController<Map<String, dynamic>>(
      onListen: () async {
        if (!isSupportedPlatform) {
          controller.add(<String, dynamic>{
            'type': 'error',
            'message': 'Windows FFI bridge is only available on Windows.',
          });
          finish();
          return;
        }
        try {
          final workerPort = await _ensureWorker();
          if (closed) return;
          final port = ReceivePort();
          streamPort = port;
          port.listen((dynamic raw) {
            if (closed) return;
            if (raw is Map) {
              final event = Map<String, dynamic>.from(raw);
              if (event['type'] == 'end') {
                finish();
                return;
              }
              if (!controller.isClosed) {
                controller.add(event);
              }
            }
          });
          workerPort.send(<String, dynamic>{
            'cmd': 'generateStream',
            'args': <String, dynamic>{
              'prompt': prompt,
              'maxTokens': maxTokens,
              'temperature': temperature,
              'topP': topP,
              'topK': topK,
              'stopSequencesJoined': stopSequencesJoined,
              'nKeep': nKeep,
              'seqId': seqId,
              'grammar': grammar,
              'imagePath': imagePath,
            },
            'replyPort': port.sendPort,
          });
        } catch (e) {
          if (!closed && !controller.isClosed) {
            controller.add(<String, dynamic>{
              'type': 'error',
              'message': e.toString(),
            });
          }
          finish();
        }
      },
      onCancel: () {
        cancelGeneration();
        finish();
      },
    );

    return controller.stream;
  }

  String _sanitizeSessionId(String chatId) {
    final cleaned = chatId.trim().replaceAll(RegExp(r'[^a-zA-Z0-9._-]'), '_');
    return cleaned.isEmpty ? 'default' : cleaned;
  }

  /// Keeps only the `_maxSessionStateFiles` most recently modified KV-cache `.bin` files.
  Future<void> _pruneSessionStateCache(Directory dir) async {
    try {
      final files = <File>[];
      await for (final entity in dir.list(followLinks: false)) {
        if (entity is File && entity.path.toLowerCase().endsWith('.bin')) {
          files.add(entity);
        }
      }
      if (files.length <= _maxSessionStateFiles) return;
      final entries = <({File file, DateTime modified})>[];
      for (final f in files) {
        try {
          final stat = await f.stat();
          entries.add((file: f, modified: stat.modified));
        } catch (_) {}
      }
      entries.sort((a, b) => b.modified.compareTo(a.modified));
      for (final extra in entries.skip(_maxSessionStateFiles)) {
        try {
          await extra.file.delete();
        } catch (_) {}
      }
    } catch (_) {}
  }

  /// Persists the active KV-cache sequence state for `chatId` to disk and prunes old snapshots.
  Future<bool> saveSessionState(String chatId, {int seqId = 0}) async {
    if (!isSupportedPlatform || chatId.trim().isEmpty) return false;
    final dirPath = await _getStateCacheDirectory();
    final safeId = _sanitizeSessionId(chatId);
    final statePath = '$dirPath${Platform.pathSeparator}$safeId.bin';
    final res = await _callWorker('saveSessionState', <String, dynamic>{
      'statePath': statePath,
      'seqId': seqId,
    });
    final ok = res['ok'] == true;
    if (ok) {
      unawaited(_pruneSessionStateCache(Directory(dirPath)));
    }
    return ok;
  }

  /// Restores a previously saved KV-cache `.bin` snapshot for `chatId` if present.
  Future<bool> loadSessionState(String chatId, {int seqId = 0}) async {
    if (!isSupportedPlatform || chatId.trim().isEmpty) return false;
    final dirPath = await _getStateCacheDirectory();
    final safeId = _sanitizeSessionId(chatId);
    final statePath = '$dirPath${Platform.pathSeparator}$safeId.bin';
    final file = File(statePath);
    if (!await file.exists()) return false;
    final res = await _callWorker('loadSessionState', <String, dynamic>{
      'statePath': statePath,
      'seqId': seqId,
    });
    return res['ok'] == true;
  }

  /// Scans `getModelsDirectory()` for `.gguf` files sorted alphabetically by filename.
  Future<List<Map<String, dynamic>>> listLocalModels() async {
    final modelsDirPath = await getModelsDirectory();
    final dir = Directory(modelsDirPath);
    if (!await dir.exists()) return const <Map<String, dynamic>>[];
    final results = <Map<String, dynamic>>[];
    await for (final entity in dir.list(followLinks: false)) {
      if (entity is! File) continue;
      final lowerPath = entity.path.toLowerCase();
      if (!lowerPath.endsWith('.gguf')) continue;
      try {
        final stat = await entity.stat();
        final name = entity.path.replaceAll('\\', '/').split('/').last;
        results.add(<String, dynamic>{
          'name': name,
          'path': entity.path,
          'sizeBytes': stat.size,
        });
      } catch (_) {}
    }
    results.sort(
      (a, b) => (a['name'] as String)
          .toLowerCase()
          .compareTo((b['name'] as String).toLowerCase()),
    );
    return results;
  }

  /// Deletes a local `.gguf` file, unloading it first if it is currently active.
  Future<bool> deleteLocalModel(String path) async {
    if (path.trim().isEmpty) return false;
    try {
      if (_loadedModelPath != null &&
          _loadedModelPath!.toLowerCase() == path.toLowerCase()) {
        await unloadModel();
      }
      final file = File(path);
      if (await file.exists()) {
        await file.delete();
        return true;
      }
      return false;
    } catch (_) {
      return false;
    }
  }

  /// Aggregates GGUF disk usage alongside Windows RAM and free storage metrics.
  Future<Map<String, dynamic>> getStorageBreakdown() async {
    final modelsDirPath = await getModelsDirectory();
    int ggufBytes = 0;
    int ggufCount = 0;
    try {
      final dir = Directory(modelsDirPath);
      if (await dir.exists()) {
        await for (final entity in dir.list(followLinks: false)) {
          if (entity is File && entity.path.toLowerCase().endsWith('.gguf')) {
            try {
              ggufBytes += await entity.length();
              ggufCount++;
            } catch (_) {}
          }
        }
      }
    } catch (_) {}

    final mem = Win32Heap.queryMemoryStatus();
    final disk = Win32Heap.queryDiskSpace(modelsDirPath);

    return <String, dynamic>{
      'ggufModelsBytes': ggufBytes,
      'ggufModelsCount': ggufCount,
      'npuKernelsBytes': 0,
      'npuPackCacheBytes': 0,
      'chatImagesBytes': 0,
      'chatImagesCount': 0,
      'hiveDbBytes': 0,
      'freeStorageBytes': disk.freeBytes,
      'totalStorageBytes': disk.totalBytes,
      'totalRamBytes': mem.totalRamBytes,
      'availRamBytes': mem.availRamBytes,
    };
  }

  Future<bool> _hasValidGgufMagic(File file) async {
    RandomAccessFile? raf;
    try {
      raf = await file.open();
      final header = await raf.read(4);
      return header.length == 4 &&
          header[0] == 0x47 &&
          header[1] == 0x47 &&
          header[2] == 0x55 &&
          header[3] == 0x46;
    } catch (_) {
      return false;
    } finally {
      await raf?.close();
    }
  }

  /// Opens a native Win32 file picker for `.gguf` models and imports the
  /// selected file into the app's models directory (or returns its path
  /// directly if it already resides inside the models directory).
  Future<String?> pickGgufFile() async {
    if (!isSupportedPlatform) return null;
    final modelsDirPath = await getModelsDirectory();
    final selectedPath = await Isolate.run<String?>(
      () => pickGgufFileOnWindowsSync(modelsDirPath),
    );
    if (selectedPath == null || selectedPath.isEmpty) return null;

    final sourceFile = File(selectedPath);
    if (!await sourceFile.exists()) return null;

    final validMagic = await _hasValidGgufMagic(sourceFile);
    if (!validMagic) {
      throw const FormatException('Selected file is not a valid GGUF model.');
    }

    final normalizedModelsDir =
        modelsDirPath.replaceAll('\\', '/').toLowerCase();
    final normalizedSourceParent =
        sourceFile.parent.path.replaceAll('\\', '/').toLowerCase();
    if (normalizedSourceParent == normalizedModelsDir) {
      return sourceFile.path;
    }

    final baseName = sourceFile.path.replaceAll('\\', '/').split('/').last;
    final targetPath = '$modelsDirPath${Platform.pathSeparator}$baseName';
    final targetFile = File(targetPath);
    if (await targetFile.exists()) {
      await targetFile.delete();
    }
    await sourceFile.copy(targetPath);
    return targetPath;
  }

  /// Opens a native Win32 file picker for image attachments and returns
  /// `{'bytes': Uint8List, 'name': String}` (or `null` if cancelled/unreadable).
  Future<Map<String, dynamic>?> pickImageFile() async {
    if (!isSupportedPlatform) return null;
    final selectedPath = await Isolate.run<String?>(
      pickImageFileOnWindowsSync,
    );
    if (selectedPath == null || selectedPath.isEmpty) return null;
    try {
      final file = File(selectedPath);
      if (!await file.exists()) return null;
      final bytes = await file.readAsBytes();
      if (bytes.isEmpty) return null;
      final baseName = selectedPath.replaceAll('\\', '/').split('/').last;
      return <String, dynamic>{
        'bytes': bytes,
        'name': baseName.isNotEmpty ? baseName : 'image.png',
      };
    } catch (_) {
      return null;
    }
  }

  /// Reads an image from the Windows clipboard (`CF_DIB` wrapped as BMP, or
  /// `CF_HDROP` copied image file) and returns `{'bytes': Uint8List, 'name': String}`,
  /// or `null` when the clipboard does not contain an image.
  Future<Map<String, dynamic>?> readClipboardImage() async {
    if (!isSupportedPlatform) return null;
    final result = readClipboardImageOnWindowsSync();
    if (result.dibBmpBytes != null && result.dibBmpBytes!.isNotEmpty) {
      return <String, dynamic>{
        'bytes': result.dibBmpBytes!,
        'name': 'clipboard_${DateTime.now().millisecondsSinceEpoch}.bmp',
      };
    }
    final droppedPath = result.droppedImagePath;
    if (droppedPath != null && droppedPath.isNotEmpty) {
      try {
        final file = File(droppedPath);
        if (!await file.exists()) return null;
        final bytes = await file.readAsBytes();
        if (bytes.isEmpty) return null;
        final baseName = droppedPath.replaceAll('\\', '/').split('/').last;
        return <String, dynamic>{
          'bytes': bytes,
          'name': baseName.isNotEmpty ? baseName : 'clipboard_image.png',
        };
      } catch (_) {
        return null;
      }
    }
    return null;
  }
}
