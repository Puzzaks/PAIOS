part of '../engine.dart';

final Expando<bool> _activeTurnUsedLlamaStore =
    Expando<bool>('activeTurnUsedLlama');

/// Local `llama.cpp` / GGUF configuration, RAM-guarded model loading,
/// hybrid background fallback, and backend stream routing for `AIEngine`.
extension AIEngineLlama on AIEngine {
  bool get _activeTurnUsedLlama => _activeTurnUsedLlamaStore[this] ?? false;
  set _activeTurnUsedLlama(bool value) =>
      _activeTurnUsedLlamaStore[this] = value;

  // Local llama.cpp / GGUF inference backend controls (AICore remains default)
  String get inferenceBackend => config.inferenceBackend;
  bool get isLlamaBackend => config.inferenceBackend == 'llama_cpp';
  bool get isActiveBackendVisionAvailable =>
      isLlamaBackend ? llamaService.supportsVision : true;
  String get llamaModelPath => config.llamaModelPath;
  bool get llamaUseNpu => config.llamaUseNpu;
  bool get llamaUseGpu => config.llamaUseGpu;
  int get llamaContextSize => config.llamaContextSize;
  String get llamaKvCacheType => config.llamaKvCacheType;
  int get llamaGpuLayerPercent => config.llamaGpuLayerPercent;
  int get llamaThreads => config.llamaThreads;
  int get llamaRamReserveMb => config.llamaRamReserveMb;

  bool get hybridBackgroundGgufFallback {
    if (!Hive.isBoxOpen('paios_storage')) return false;
    return Hive.box('paios_storage').get(
          'hybrid_bg_gguf_fallback',
          defaultValue: false,
        ) ==
        true;
  }

  /// Triggers a clean, non-blocking unload of any loaded local GGUF model to
  /// reclaim RAM/VRAM/DMA-BUF immediately when switching away from `llama_cpp`.
  void _autoUnloadLlamaInBackground(String reason) {
    final bool hasLoadedModel = llamaService.isModelLoaded ||
        (llamaService.loadedModelPath != null &&
            llamaService.loadedModelPath!.isNotEmpty);
    if (!hasLoadedModel) return;
    unawaited(
      log(
        'model',
        'info',
        '$reason: auto-unloading GGUF model to release RAM/VRAM/DMA-BUF memory',
        sendRemote: false,
      ),
    );
    unawaited(
      unloadLlamaModel().catchError((Object e) {
        unawaited(
          log(
            'model',
            'warning',
            'Auto-unload GGUF failed ($reason): $e',
            sendRemote: false,
          ),
        );
      }),
    );
  }

  /// Persists whether backgrounded AICore turns may fall back to a loaded
  /// local GGUF model.
  Future<void> setHybridBackgroundGgufFallback(bool enabled) async {
    if (Hive.isBoxOpen('paios_storage')) {
      await Hive.box('paios_storage').put('hybrid_bg_gguf_fallback', enabled);
    }
    if (!enabled && !isLlamaBackend) {
      _autoUnloadLlamaInBackground(
        'Disabled Hybrid Background GGUF fallback while on ${config.inferenceBackend}',
      );
    }
    notifyRemoteConfigChanged('model');
    _notify();
  }

  bool get canUseHybridBackgroundGgufFallback =>
      hybridBackgroundGgufFallback &&
      !isLlamaBackend &&
      !isRemoteApiBackend &&
      (llamaService.isModelLoaded || config.llamaModelPath.isNotEmpty);

  Future<void> _exitDemoModeForLocalGguf() async {
    if (!_demoModeEnabled) return;
    _demoModeEnabled = false;
    if (Hive.isBoxOpen('paios_storage')) {
      final box = Hive.box('paios_storage');
      await box.put('demo_mode_enabled', false);
    }
    if (modelInfo['isDemoMode'] == true) {
      modelInfo = {};
    }
    notifyRemoteConfigChanged('model');
  }

  /// Switches the active inference backend (`aicore`, `llama_cpp`, or
  /// `remote_api`), unloading GGUF RAM when leaving `llama_cpp` unless hybrid
  /// background fallback is enabled.
  Future<void> setInferenceBackend(String backend) async {
    final previousBackend = config.inferenceBackend;
    final normalized = AppConfig.normalizeInferenceBackend(backend);
    if (previousBackend == AppConfig.backendRemoteApi &&
        normalized != AppConfig.backendRemoteApi) {
      remoteApiService.cancelGeneration();
    } else if (previousBackend == 'llama_cpp' && normalized != 'llama_cpp') {
      unawaited(llamaService.cancelGeneration());
    }
    config.inferenceBackend = normalized;
    await config.saveLlamaConfig();
    if (normalized == AppConfig.backendRemoteApi) {
      await _exitDemoModeForLocalGguf();
      await _statusSubscription?.cancel();
      _statusSubscription = null;
      _isInitialAiCoreProbing = false;
      _autoUnloadLlamaInBackground(
        'Switching inference backend ($previousBackend -> $normalized)',
      );
      await config.saveRemoteApiConfig();
      if (isRemoteApiReady &&
          modelInfo['status']?.toString().toLowerCase() == 'unavailable') {
        modelInfo = {};
      }
      isAvailable = isRemoteApiReady;
      isInitialized = isRemoteApiReady;
      isError = false;
      status = '';
    } else if (normalized == 'llama_cpp') {
      await _exitDemoModeForLocalGguf();
      _isInitialAiCoreProbing = false;
      await llamaService.refreshStatus();
      if (llamaModelPath.isNotEmpty && !llamaService.isModelLoaded) {
        await llamaService.loadModel(
          llamaModelPath,
          nCtx: llamaContextSize,
          useNpu: llamaUseNpu,
          useGpu: llamaUseGpu && !llamaUseNpu,
          kvCacheType: llamaKvCacheType,
          gpuLayerPercent: llamaGpuLayerPercent,
          nThreads: llamaThreads,
        );
      }
      if (!llamaService.supportsVision) {
        pendingImageBytes = null;
        pendingImageName = null;
      }
      if (llamaService.isModelLoaded) {
        if (modelInfo['status']?.toString().toLowerCase() == 'unavailable') {
          modelInfo = {};
        }
        isAvailable = true;
        isInitialized = true;
        isError = false;
      }
    } else {
      if (!hybridBackgroundGgufFallback) {
        _autoUnloadLlamaInBackground(
          'Switching inference backend ($previousBackend -> $normalized)',
        );
      } else if (llamaService.isModelLoaded) {
        unawaited(
          log(
            'model',
            'info',
            'Switching inference backend ($previousBackend -> $normalized): keeping Local GGUF model loaded for Hybrid Background Fallback (${llamaService.loadedModelName})',
          ),
        );
      }
    }
    notifyRemoteConfigChanged('model');
    _notify();
  }

  /// Persists the RAM headroom reserve (0–4096 MB) used by GGUF fit checks.
  Future<void> setLlamaRamReserveMb(int mb) async {
    final clamped = mb.clamp(0, 4096);
    config.llamaRamReserveMb = clamped;
    if (Hive.isBoxOpen('paios_storage')) {
      await Hive.box('paios_storage').put('llama_ram_reserve_mb', clamped);
    }
    await config.saveLlamaConfig();
    _notify();
  }

  /// Enables or disables NPU acceleration (mutually exclusive with GPU) and
  /// reloads the active GGUF model if one is currently loaded.
  Future<void> setLlamaUseNpu(bool value) async {
    config.llamaUseNpu = value;
    if (value) {
      config.llamaUseGpu = false;
    }
    await config.saveLlamaConfig();
    if (llamaService.isModelLoaded) {
      final path = llamaService.loadedModelPath ?? llamaModelPath;
      if (path.isNotEmpty) {
        await llamaService.loadModel(
          path,
          nCtx: llamaContextSize,
          useNpu: value,
          useGpu: llamaUseGpu && !value,
          kvCacheType: llamaKvCacheType,
          gpuLayerPercent: llamaGpuLayerPercent,
          nThreads: llamaThreads,
        );
      }
    }
    _notify();
  }

  /// Enables or disables GPU offload (mutually exclusive with NPU) and
  /// reloads the active GGUF model if one is currently loaded.
  Future<void> setLlamaUseGpu(bool value) async {
    config.llamaUseGpu = value;
    if (value) {
      config.llamaUseNpu = false;
    }
    await config.saveLlamaConfig();
    if (llamaService.isModelLoaded) {
      final path = llamaService.loadedModelPath ?? llamaModelPath;
      if (path.isNotEmpty) {
        await llamaService.loadModel(
          path,
          nCtx: llamaContextSize,
          useNpu: llamaUseNpu,
          useGpu: value && !llamaUseNpu,
          kvCacheType: llamaKvCacheType,
          gpuLayerPercent: llamaGpuLayerPercent,
          nThreads: llamaThreads,
        );
      }
    }
    _notify();
  }

  /// Persists the normalized KV cache quantization type and reloads the active
  /// GGUF model if loaded.
  Future<void> setLlamaKvCacheType(String value) async {
    config.llamaKvCacheType = AppConfig.normalizeLlamaKvCacheType(value);
    await config.saveLlamaConfig();
    if (llamaService.isModelLoaded) {
      final path = llamaService.loadedModelPath ?? llamaModelPath;
      if (path.isNotEmpty) {
        await llamaService.loadModel(
          path,
          nCtx: llamaContextSize,
          useNpu: llamaUseNpu,
          useGpu: llamaUseGpu && !llamaUseNpu,
          kvCacheType: config.llamaKvCacheType,
          gpuLayerPercent: llamaGpuLayerPercent,
          nThreads: llamaThreads,
        );
      }
    }
    _notify();
  }

  /// Persists GPU layer offload percentage (0–100) and reloads the active GGUF
  /// model when GPU offload is active.
  Future<void> setLlamaGpuLayerPercent(int value) async {
    config.llamaGpuLayerPercent = value.clamp(0, 100);
    await config.saveLlamaConfig();
    if (llamaService.isModelLoaded && llamaUseGpu && !llamaUseNpu) {
      final path = llamaService.loadedModelPath ?? llamaModelPath;
      if (path.isNotEmpty) {
        await llamaService.loadModel(
          path,
          nCtx: llamaContextSize,
          useNpu: llamaUseNpu,
          useGpu: llamaUseGpu && !llamaUseNpu,
          kvCacheType: llamaKvCacheType,
          gpuLayerPercent: config.llamaGpuLayerPercent,
          nThreads: llamaThreads,
        );
      }
    }
    _notify();
  }

  /// Persists the CPU thread count (`0` = auto) and reloads the active GGUF
  /// model if loaded.
  Future<void> setLlamaThreads(int value) async {
    config.llamaThreads = value < 0 ? 0 : value;
    await config.saveLlamaConfig();
    if (llamaService.isModelLoaded) {
      final path = llamaService.loadedModelPath ?? llamaModelPath;
      if (path.isNotEmpty) {
        await llamaService.loadModel(
          path,
          nCtx: llamaContextSize,
          useNpu: llamaUseNpu,
          useGpu: llamaUseGpu && !llamaUseNpu,
          kvCacheType: llamaKvCacheType,
          gpuLayerPercent: llamaGpuLayerPercent,
          nThreads: config.llamaThreads,
        );
      }
    }
    _notify();
  }

  /// Persists the GGUF context window size (512–65536 tokens) and reloads the
  /// active model if loaded.
  Future<void> setLlamaContextSize(int nCtx) async {
    config.llamaContextSize = nCtx.clamp(512, 65536);
    await config.saveLlamaConfig();
    if (llamaService.isModelLoaded) {
      final path = llamaService.loadedModelPath ?? llamaModelPath;
      if (path.isNotEmpty) {
        await llamaService.loadModel(
          path,
          nCtx: config.llamaContextSize,
          useNpu: llamaUseNpu,
          useGpu: llamaUseGpu && !llamaUseNpu,
          kvCacheType: llamaKvCacheType,
          gpuLayerPercent: llamaGpuLayerPercent,
          nThreads: llamaThreads,
        );
      }
    }
    _notify();
  }

  /// Loads the GGUF model at `path` after logging RAM fit diagnostics,
  /// flushing Flutter image caches, and optionally reclaiming Android RAM via
  /// Shizuku; activates `llama_cpp` on success.
  Future<bool> loadLlamaModel(String path) async {
    if (_isTurnBusy || isGenerating) {
      await cancelGeneration();
    }
    isSwitchingModelConfig = true;
    isError = false;
    _notify();
    try {
      await llamaService.refreshStatus();
      int modelBytes = 0;
      for (final local in llamaService.localModels) {
        if (local.path == path) {
          modelBytes = local.sizeBytes;
          break;
        }
      }
      if (modelBytes <= 0 && path.isNotEmpty) {
        try {
          final file = File(path);
          if (file.existsSync()) {
            modelBytes = file.lengthSync();
          }
        } catch (_) {}
      }
      final bool effectiveNpuMode =
          config.llamaUseNpu && (llamaService.deviceInfo?.anyNpuSupported ?? false);
      final bool isG4Npu = llamaService.deviceInfo?.g4NpuSupported == true;
      final int reserveMb = config.llamaRamReserveMb.clamp(0, 4096);
      final int reserveBytes = reserveMb * 1024 * 1024;
      final int availRamBytes = llamaService.deviceInfo?.availRamBytes ?? 0;
      final int estimatedNeedBytes = LlamaLocalService.estimateRamFootprintBytes(
        modelBytes,
        nCtx: llamaContextSize,
        kvCacheType: llamaKvCacheType,
        npuMode: effectiveNpuMode,
        isG4Npu: isG4Npu,
        modelName: path,
      );
      final RamFitLevel fit = llamaService.evaluateRamFit(
        modelBytes,
        nCtx: llamaContextSize,
        kvCacheType: llamaKvCacheType,
        ramReserveMb: reserveMb,
        npuMode: effectiveNpuMode,
        isG4Npu: isG4Npu,
        modelName: path,
      );
      if (modelBytes > 0) {
        final int estMb = (estimatedNeedBytes / (1024 * 1024)).round();
        final int availMb = (availRamBytes / (1024 * 1024)).round();
        unawaited(
          log(
            'model',
            'info',
            'GGUF pre-load RAM check: est=${estMb}MB, avail=${availMb}MB, reserve=${reserveMb}MB, npu=$effectiveNpuMode, fit=${fit.name}',
          ),
        );
        if (effectiveNpuMode && isG4Npu && fit == RamFitLevel.mayOom) {
          unawaited(
            log(
              'model',
              'warning',
              'G4 NPU RAM pressure warning: estimated footprint (${estMb}MB, avail=${availMb}MB) may OOM; G4 NPU MoE expert offloading will be guarded/clamped to prevent an OOM crash at prefill.',
            ),
          );
        }
        if (reserveMb > 0 &&
            availRamBytes > 0 &&
            (availRamBytes - estimatedNeedBytes) < reserveBytes) {
          final int headroomMb =
              ((availRamBytes - estimatedNeedBytes) / (1024 * 1024)).round();
          unawaited(
            log(
              'model',
              'warning',
              'GGUF RAM reserve warning: estimated footprint (${estMb}MB, npu=$effectiveNpuMode) leaves ${headroomMb}MB headroom, below configured ${reserveMb}MB reserve (avail=${availMb}MB, fit=${fit.name})',
            ),
          );
        }
      }
      // Flush Flutter image caches right before allocating native GGUF buffers
      // to maximize free headroom on low-RAM devices (e.g. 6 GB phones).
      try {
        md.PaintingBinding.instance.imageCache.clear();
        md.PaintingBinding.instance.imageCache.clearLiveImages();
      } catch (e) {
        debugPrint('[PAIOS] Pre-load image cache flush skipped: $e');
      }
      if (!kIsWeb && Platform.isAndroid && config.shizukuAutoReclaimRam) {
        try {
          final status = await ShizukuService.instance.getStatus();
          if (status.isReady) {
            final res = await ShizukuService.instance.reclaimBackgroundRam();
            final int beforeMb =
                (res.availBeforeBytes / (1024 * 1024)).round();
            final int afterMb = (res.availAfterBytes / (1024 * 1024)).round();
            final int freedMb = (res.reclaimedBytes / (1024 * 1024)).round();
            unawaited(
              log(
                'model',
                res.ok ? 'info' : 'warning',
                'Shizuku pre-load RAM reclaim: +$freedMb MB (${beforeMb}MB -> ${afterMb}MB)${res.ok ? '' : ' [error: ${res.error ?? 'unknown'}]'}',
              ),
            );
            await llamaService.refreshStatus();
          }
        } catch (e) {
          debugPrint('[PAIOS] Shizuku pre-load RAM reclaim skipped: $e');
        }
      }
      final ok = await llamaService.loadModel(
        path,
        nCtx: llamaContextSize,
        useNpu: llamaUseNpu,
        useGpu: llamaUseGpu && !llamaUseNpu,
        kvCacheType: llamaKvCacheType,
        gpuLayerPercent: llamaGpuLayerPercent,
        nThreads: llamaThreads,
      );
      if (ok) {
        config.llamaModelPath = path;
        config.inferenceBackend = 'llama_cpp';
        if (!llamaService.supportsVision) {
          pendingImageBytes = null;
          pendingImageName = null;
        }
        await config.saveLlamaConfig();
        await _exitDemoModeForLocalGguf();
        if (modelInfo['status']?.toString().toLowerCase() == 'unavailable') {
          modelInfo = {};
        }
        _isInitialAiCoreProbing = false;
        isAvailable = true;
        isInitialized = true;
        isError = false;
        status = "";
        notifyRemoteConfigChanged('model');
      }
      return ok;
    } finally {
      isSwitchingModelConfig = false;
      if (!_disposed) {
        _notify();
      }
    }
  }

  /// Unloads the currently loaded GGUF model and notifies listeners.
  Future<void> unloadLlamaModel() async {
    await llamaService.unloadModel();
    if (!_disposed) {
      _notify();
    }
  }

  /// Converts recent `chatData.context` entries into role/content pairs for
  /// `llama.cpp` chat-template formatting, capping stored tool result blocks.
  List<Map<String, String>> _buildLlamaChatHistory({int? maxTurns}) {
    if (ignoreContext || chatData.context.isEmpty) {
      return const <Map<String, String>>[];
    }
    final int effectiveMaxTurns = maxTurns ??
        (llamaContextSize >= 16384 ? 48 : (llamaContextSize >= 8192 ? 24 : 12));
    final int maxMessages = effectiveMaxTurns * 2;
    final int startIdx = chatData.context.length > maxMessages
        ? chatData.context.length - maxMessages
        : 0;
    final history = <Map<String, String>>[];
    for (int i = startIdx; i < chatData.context.length; i++) {
      final entry = chatData.context[i];
      if (entry is! Map) continue;
      final content = (entry['message'] ?? '').toString().trim();
      if (content.isEmpty) continue;
      final rawUser = (entry['user'] ?? '').toString().trim().toLowerCase();
      if (rawUser == 'system' && content.startsWith('[TOOL RESULT:')) {
        if (_isSynthesizing && i == chatData.context.length - 1) {
          continue;
        }
        final capped = content.length > 1600
            ? Prompt.boundHeadAtBoundary(content, 1600, appendEllipsis: true)
            : content;
        history.add({'role': 'assistant', 'content': capped});
        continue;
      }
      final role = rawUser == 'user' ? 'user' : 'assistant';
      history.add({'role': role, 'content': content});
    }
    return history;
  }

  /// Routes a streaming turn to the active backend (`remote_api`, `llama_cpp`,
  /// or `aicore` with optional background GGUF fallback).
  Stream<AiEvent> _streamActiveBackend({
    required String prompt,
    required GenerationConfig config,
    required bool stream,
    Uint8List? imageBytes,
    String? imagePath,
    String? imageBase64,
    bool downsample = true,
    String? systemInstructions,
    List<Map<String, String>>? chatHistory,
  }) {
    if (isRemoteApiBackend) {
      return _streamRemoteApiBackend(
        prompt: prompt,
        config: config,
        imagePath: imagePath,
        systemInstructions: systemInstructions,
        chatHistory: chatHistory,
      );
    }
    if (!isLlamaBackend) {
      if (isAppInBackground && canUseHybridBackgroundGgufFallback) {
        final String fallbackModel = llamaService.loadedModelName ??
            (llamaModelPath.isNotEmpty
                ? llamaModelPath.split(RegExp(r'[/\\]')).last
                : 'GGUF');
        unawaited(
          log(
            'model',
            'info',
            'App backgrounded — routing turn via Hybrid Local GGUF fallback ($fallbackModel)',
          ),
        );
        return _streamLlamaBackend(
          prompt: prompt,
          config: config,
          imagePath: imagePath,
          systemInstructions: systemInstructions,
          chatHistory: chatHistory,
        );
      }
      return gemini.generateTextEvents(
        prompt: prompt,
        config: config,
        stream: stream,
        imageBytes: imageBytes,
        imagePath: imagePath,
        imageBase64: imageBase64,
        downsample: downsample,
        sessionId: chatData.currentChat.isNotEmpty
            ? 'paios_${chatData.currentChat}'
            : null,
      );
    }
    return _streamLlamaBackend(
      prompt: prompt,
      config: config,
      imagePath: imagePath,
      systemInstructions: systemInstructions,
      chatHistory: chatHistory,
    );
  }

  /// Formats chat history and thinking/vision delimiters for `llamaService`
  /// and streams `AiEvent` updates, lazy-loading `llamaModelPath` if needed.
  Stream<AiEvent> _streamLlamaBackend({
    required String prompt,
    required GenerationConfig config,
    String? imagePath,
    String? systemInstructions,
    List<Map<String, String>>? chatHistory,
  }) async* {
    _activeTurnUsedLlama = true;
    if (!llamaService.isModelLoaded && llamaModelPath.isNotEmpty) {
      await llamaService.loadModel(
        llamaModelPath,
        nCtx: llamaContextSize,
        useNpu: llamaUseNpu,
        useGpu: llamaUseGpu && !llamaUseNpu,
        kvCacheType: llamaKvCacheType,
        gpuLayerPercent: llamaGpuLayerPercent,
        nThreads: llamaThreads,
      );
    }
    if (!llamaService.isModelLoaded) {
      yield AiEvent(
        status: AiEventStatus.error,
        error: llamaService.lastError ??
            _dictValueOrFallback('gguf_no_model_loaded', 'No GGUF model loaded.'),
      );
      return;
    }

    final effectiveSystem =
        (systemInstructions ?? _lastLlamaSystemInstructions).trim();
    final history = chatHistory ?? _buildLlamaChatHistory();
    final String? trimmedImagePath = imagePath?.trim();
    final bool attachVisionImage = trimmedImagePath != null &&
        trimmedImagePath.isNotEmpty &&
        llamaService.supportsVision;
    final String userContent = attachVisionImage
        ? (prompt.contains('<__media__>') ? prompt : '<__media__>\n$prompt')
        : prompt;
    final bool supportsThink = llamaService.supportsThinking;
    final bool shouldThink = supportsThink && config.enableThinking;
    final String modelHint =
        '${llamaService.loadedModelPath ?? ''} ${llamaService.deviceInfo?.loadedModelDesc ?? ''}';
    final bool isGemma4Model =
        RegExp(r'gemma[-_ ]?4', caseSensitive: false).hasMatch(modelHint);
    final String effectiveSystemForFormat =
        (isGemma4Model && shouldThink && !effectiveSystem.contains('<|think|>'))
            ? (effectiveSystem.isEmpty
                ? '<|think|>'
                : '<|think|>\n$effectiveSystem')
            : effectiveSystem;
    final messages = <Map<String, String>>[
      if (effectiveSystemForFormat.isNotEmpty)
        {'role': 'system', 'content': effectiveSystemForFormat},
      ...history,
      {'role': 'user', 'content': userContent},
    ];
    String formattedPrompt = await llamaService.formatChat(
      messages,
      enableThinking: shouldThink,
    );
    final String trimmedFormattedPrompt = formattedPrompt.trimRight();
    final bool isRwkvPrompt = trimmedFormattedPrompt.endsWith('Assistant:') ||
        modelHint.toLowerCase().contains('rwkv');
    final bool promptEndsWithStandardThink =
        trimmedFormattedPrompt.endsWith('<think>');
    final bool promptEndsWithGemmaChannelThought =
        trimmedFormattedPrompt.endsWith('<|channel>thought');
    bool promptEndsWithThink =
        promptEndsWithStandardThink || promptEndsWithGemmaChannelThought;
    if (shouldThink && !promptEndsWithThink && !isRwkvPrompt) {
      if (isGemma4Model) {
        formattedPrompt = '$formattedPrompt<|channel>thought\n';
      } else {
        formattedPrompt = '$formattedPrompt<think>\n';
      }
      promptEndsWithThink = true;
    } else if (supportsThink && !shouldThink) {
      if (promptEndsWithGemmaChannelThought) {
        formattedPrompt = '$formattedPrompt<channel|>\n';
      } else if (promptEndsWithStandardThink) {
        formattedPrompt = '$formattedPrompt</think>\n';
      } else if (isGemma4Model) {
        formattedPrompt = '$formattedPrompt<|channel>thought\n<channel|>\n';
      } else if (trimmedFormattedPrompt.endsWith('Assistant:')) {
        formattedPrompt = '$formattedPrompt <think>\n</think>\n';
      } else {
        formattedPrompt = '$formattedPrompt<think>\n</think>\n';
      }
    }
    final int contextDefaultMaxTok = (llamaContextSize ~/ 2).clamp(1024, 4096);
    final int maxTok = config.maxTokens ??
        (tokens > contextDefaultMaxTok ? tokens : contextDefaultMaxTok);
    final double temp = config.temperature ?? temperature;
    final int maxKeep = llamaContextSize ~/ 3;
    final int nKeep = effectiveSystem.isNotEmpty
        ? (effectiveSystem.length / 4)
            .round()
            .clamp(64, maxKeep < 64 ? 64 : maxKeep)
        : 0;
    yield* llamaService.generateTextEvents(
      prompt: formattedPrompt,
      maxTokens: maxTok,
      temperature: temp,
      nKeep: nKeep,
      seqId: 0,
      parseThinkingTags: true,
      startsInsideThink: shouldThink && promptEndsWithThink,
      imagePath: attachVisionImage ? trimmedImagePath : null,
    );
  }

  /// Runs an isolated, non-streaming internal inference call (e.g. title or
  /// visual memory synthesis) against whichever backend is currently active.
  Future<String> _generateInternalInferenceActive({
    required String prompt,
    String? instructions,
    Uint8List? imageBytes,
    int maxTokens = 192,
    double temperature = 0.2,
  }) async {
    if (isRemoteApiBackend) {
      if (!isRemoteApiReady || (imageBytes != null && imageBytes.isNotEmpty)) {
        return '';
      }
      return _generateInternalInferenceRemoteApi(
        prompt: prompt,
        instructions: instructions,
        maxTokens: maxTokens,
        temperature: temperature,
      );
    }
    if (isLlamaBackend ||
        (isAppInBackground && canUseHybridBackgroundGgufFallback)) {
      if (!llamaService.isModelLoaded ||
          (imageBytes != null && imageBytes.isNotEmpty)) {
        return '';
      }
      return llamaService.generateInternalInference(
        instructions: instructions ?? '',
        prompt: prompt,
        maxTokens: maxTokens,
        temperature: temperature,
      );
    }
    return gemini.generateInternalInference(
      prompt: prompt,
      instructions: instructions,
      imageBytes: imageBytes,
      maxTokens: maxTokens,
      temperature: temperature,
    );
  }

}
