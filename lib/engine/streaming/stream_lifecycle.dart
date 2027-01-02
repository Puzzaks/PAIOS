part of '../../engine.dart';

/// Backend adapter dispatch, session initialization, active tool filtering,
/// turn cancellation, and post-turn visual memory capture for `AIEngine`.
extension AIEngineStreamLifecycle on AIEngine {
  InferenceBackendAdapter get _activeBackendAdapter {
    if (isRemoteApiBackend) {
      return RemoteApiBackendAdapter(
        remoteApiService: remoteApiService,
        activeProfileProvider: () => activeRemoteApiProfile,
        activeModelIdProvider: () => activeRemoteApiModelId,
      );
    }
    if (isLlamaBackend) {
      return LlamaBackendAdapter(llamaService: llamaService);
    }
    return AiCoreBackendAdapter(gemini: gemini);
  }

  /// Builds a deterministic AICore `sessionId` for multi-turn KV session
  /// caching, rotating automatically whenever the active chat, system prompt,
  /// or Gemini Nano variant changes.
  String? _buildAiCoreSessionId() {
    final String chatId = chatData.currentChat.trim();
    if (chatId.isEmpty || isDemoMode) return null;
    final String currentPromptId = chatData.chats.containsKey(chatId)
        ? (chatData.chats[chatId]["promptId"]?.toString() ??
            config.defaultPromptId)
        : config.defaultPromptId;
    final String specificPromptText =
        promptData.getPromptContent(currentPromptId);
    final String fingerprint =
        '${config.modelReleaseStage}|${config.modelPreference}|$currentPromptId|$specificPromptText';
    int hash = 5381;
    for (int i = 0; i < fingerprint.length; i++) {
      hash = (((hash << 5) + hash) + fingerprint.codeUnitAt(i)) & 0xffffffff;
    }
    final String shortHash = hash.toRadixString(16).padLeft(8, '0');
    return 'paios_${chatId}_$shortHash';
  }

  /// Dispatches a generation stream through the active `InferenceBackendAdapter`
  /// (or the hybrid background GGUF fallback when AICore is backgrounded).
  Stream<AiEvent> _dispatchActiveBackendStream({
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
    if (!isRemoteApiBackend &&
        !isLlamaBackend &&
        isAppInBackground &&
        canUseHybridBackgroundGgufFallback) {
      return _streamActiveBackend(
        prompt: prompt,
        config: config,
        stream: stream,
        imageBytes: imageBytes,
        imagePath: imagePath,
        imageBase64: imageBase64,
        downsample: downsample,
        systemInstructions: systemInstructions,
        chatHistory: chatHistory,
      );
    }

    final adapter = _activeBackendAdapter;
    if (adapter.id == PaiosBackendId.llamaCpp) {
      _activeTurnUsedLlama = true;
    }

    final List<Map<String, String>> effectiveHistory = switch (adapter.id) {
      PaiosBackendId.remoteApi =>
        chatHistory ?? _buildLlamaChatHistory(maxTurns: 32),
      PaiosBackendId.llamaCpp => chatHistory ?? _buildLlamaChatHistory(),
      PaiosBackendId.aicore => const <Map<String, String>>[],
    };

    return adapter.generateStream(
      BackendStreamRequest(
        prompt: prompt,
        config: config,
        stream: stream,
        imageBytes: imageBytes,
        imagePath: imagePath,
        imageBase64: imageBase64,
        downsample: downsample,
        sessionId: _buildAiCoreSessionId(),
        systemInstructions: systemInstructions ?? _lastLlamaSystemInstructions,
        chatHistory: effectiveHistory,
        defaultMaxTokens: tokens,
        defaultTemperature: temperature,
        llamaContextSize: llamaContextSize,
        llamaModelPath: llamaModelPath,
        llamaUseNpu: llamaUseNpu,
        llamaUseGpu: llamaUseGpu,
        llamaKvCacheType: llamaKvCacheType,
        llamaGpuLayerPercent: llamaGpuLayerPercent,
        llamaThreads: llamaThreads,
        missingModelError:
            _dictValueOrFallback('gguf_no_model_loaded', 'No GGUF model loaded.'),
      ),
    );
  }

  void _clearThoughtChunk() {
    _rawThoughtChunk = "";
    currentThoughtChunk = "";
  }

  void _appendThoughtChunk(String? incoming) {
    final trimmed = incoming?.trim();
    if (trimmed == null || trimmed.isEmpty) return;
    if (_rawThoughtChunk.isEmpty || trimmed.startsWith(_rawThoughtChunk)) {
      _rawThoughtChunk = trimmed;
    } else if (!_rawThoughtChunk.endsWith(trimmed)) {
      _rawThoughtChunk = "$_rawThoughtChunk\n\n$trimmed";
    }
    currentThoughtChunk = _sanitizeThoughtChunk(_rawThoughtChunk);
    if (currentThoughtChunk.isNotEmpty) {
      _activeTurnTraceCollector?.onThoughtUpdate(currentThoughtChunk);
    }
  }

  /// Builds system instructions (including active persona, history budget, and
  /// enabled tool schemas) and initializes the active backend adapter.
  Future<void> initEngine({
    bool includeTools = true,
    bool hasAttachedImage = false,
    int? maxHistoryCharsOverride,
    int? maxSystemPromptCharsOverride,
  }) async {
    if (isDemoMode) {
      modelInfo = PaiosDemoService.buildMockModelInfo(
        releaseStage: config.modelReleaseStage,
        preference: config.modelPreference,
      );
      isAvailable = true;
      isInitialized = true;
      isInitializing = false;
      isError = false;
      _notify();
      return;
    }
    if (isRemoteApiBackend && !isDemoMode) {
      return _initRemoteApiEngine(
        includeTools: includeTools,
        hasAttachedImage: hasAttachedImage,
        maxHistoryCharsOverride: maxHistoryCharsOverride,
        maxSystemPromptCharsOverride: maxSystemPromptCharsOverride,
      );
    }
    if (isInitializing) return;
    final int myInitToken = ++_initToken;
    isInitializing = true;
    isError = false;
    _notify();
    try {
      String currentPromptId = chatData.chats.containsKey(currentChat)
          ? chatData.chats[currentChat]["promptId"] ?? config.defaultPromptId
          : config.defaultPromptId;
      String specificPromptText = promptData.getPromptContent(currentPromptId);
      if (maxSystemPromptCharsOverride != null &&
          specificPromptText.length > maxSystemPromptCharsOverride) {
        specificPromptText = Prompt.boundHeadAtBoundary(
          specificPromptText,
          maxSystemPromptCharsOverride,
          appendEllipsis: false,
        );
      }

      bool runAddTime = chatData.chats.containsKey(currentChat) &&
              chatData.chats[currentChat].containsKey("addCurrentTime")
          ? chatData.chats[currentChat]["addCurrentTime"]
          : addCurrentTimeToRequests;
      bool runShareLocale = chatData.chats.containsKey(currentChat) &&
              chatData.chats[currentChat].containsKey("shareLocale")
          ? chatData.chats[currentChat]["shareLocale"]
          : shareLocale;

      if (includeTools && config.enableMesh) {
        await ensureMeshToolsDiscovered();
        if (myInitToken != _initToken || _disposed) return;
      }

      final externalTools = _collectActivePromptTools();

      final int historyBudget =
          maxHistoryCharsOverride ?? (isNanoV4Active ? 3200 : 2400);
      final int schemaBudget = isNanoV4Active ? 3500 : 3200;

      final instruction = await promptEngine.generate(
        specificPromptText,
        isLlamaBackend ? const [] : context,
        modelInfo,
        currentLocale: dict.value("current_language"),
        addTime: runAddTime,
        shareLocale: runShareLocale,
        ignoreInstructions: ignoreInstructions,
        ignoreContext: ignoreContext,
        tools: externalTools,
        includeTools: includeTools,
        hasAttachedImage: hasAttachedImage,
        maxHistoryChars: historyBudget,
        maxToolSchemaChars: schemaBudget,
        activeModelLabel: activeModelName,
        isLocalGguf: isLlamaBackend,
      );
      if (myInitToken != _initToken || _disposed) return;

      _lastLlamaSystemInstructions = instruction;
      final adapter = _activeBackendAdapter;
      final initResult = await adapter.initialize(
        BackendInitRequest(
          instructions: instruction,
          releaseStage: config.modelReleaseStage,
          preference: config.modelPreference,
          modelPath: llamaModelPath,
          nCtx: llamaContextSize,
          useNpu: llamaUseNpu,
          useGpu: llamaUseGpu && !llamaUseNpu,
          kvCacheType: llamaKvCacheType,
          gpuLayerPercent: llamaGpuLayerPercent,
          nThreads: llamaThreads,
        ),
      );
      if (myInitToken != _initToken || _disposed) return;

      if (initResult.success) {
        if (initResult.logMessage != null) {
          await log("model", "info", initResult.logMessage!, sendRemote: false);
          if (myInitToken != _initToken || _disposed) return;
        }
        isAvailable = true;
        isInitialized = true;
        if (isLlamaBackend) {
          isError = false;
        }
      } else {
        if (initResult.logMessage != null) {
          await log("model", "error", initResult.logMessage!, sendRemote: false);
          if (myInitToken != _initToken || _disposed) return;
        }
        final fallbackError = isLlamaBackend
            ? _dictValueOrFallback(
                'gguf_no_model_loaded',
                'No GGUF model loaded.',
              )
            : 'Did not get response from AICore communication attempt';
        analyzeError("Initialization", initResult.errorMessage ?? fallbackError);
        if (initResult.isAiCoreUnavailable) {
          status = _unavailableStatusMessage();
          if (modelInfo.isEmpty) {
            modelInfo = {
              "status": "unavailable",
              "available": false,
              "statusCode": 0,
            };
          }
          _notify();
        }
      }
    } catch (e) {
      if (myInitToken != _initToken || _disposed) return;
      await log("model", "error", e.toString(), sendRemote: false);
      if (myInitToken != _initToken || _disposed) return;
      analyzeError("Initialization", e);
    } finally {
      if (myInitToken == _initToken) {
        isInitializing = false;
        _notify();
      }
    }
  }

  void _resetTurnLifecycleFlags() {
    _initToken++;
    isInitializing = false;
    isLoading = false;
    isGenerating = false;
    isContinuing = false;
    _isSynthesizing = false;
    _activeToolHandling = false;
    _forcedFinalSynthesis = false;
  }

  /// Collects tools eligible for the current turn's system prompt, filtering
  /// disabled extensions/MCP servers and placing prioritized/MCP tools first.
  List<M3xTool> _collectActivePromptTools() {
    final active = toolRegistry.tools.where((t) {
      if (t.name == 'query_local_ai' || t.name == 'get_ai_status') {
        return false;
      }
      if (t.name == 'query_aicore_documentation' &&
          (isLlamaBackend || isRemoteApiBackend)) {
        return false;
      }
      if (t.app == 'paios_mcp') {
        return _mcpServers.any(
          (s) =>
              s.enabled &&
              s.enabledTools.isNotEmpty &&
              s.orchestratorToolName == t.name,
        );
      }
      final internalMod = InternalToolsService.moduleForTool(t.name);
      if (internalMod != null) {
        return isExtensionEnabled(internalMod.id);
      }
      if (!config.enableMesh) {
        return false;
      }
      final extId = AIEngine.canonicalToolExtensionId(t);
      if (extId == _selfPackageId) {
        return false;
      }
      if (extId.isNotEmpty && !isExtensionEnabled(extId)) {
        return false;
      }
      return true;
    }).toList();

    final prioritizedName = isLlamaBackend ? null : _turnPrioritizedToolName;
    final prioritized = <M3xTool>[];
    final mcpTools = <M3xTool>[];
    final otherTools = <M3xTool>[];
    for (final tool in active) {
      if (prioritizedName != null && tool.name == prioritizedName) {
        prioritized.add(tool);
      } else if (tool.app == 'paios_mcp') {
        mcpTools.add(tool);
      } else {
        otherTools.add(tool);
      }
    }
    return <M3xTool>[...prioritized, ...mcpTools, ...otherTools];
  }

  /// Returns `true` if `toolMap` refers to a known enabled tool in the prompt
  /// tool list, `toolRegistry`, internal modules, or enabled MCP servers.
  bool _isKnownActiveTool(Map<String, dynamic> toolMap) {
    final rawCall = M3xToolCall.fromJson(toolMap);
    final canonName = _canonicalizeToolName(rawCall.tool).trim();
    if (canonName.isEmpty) return false;
    final lowerName = canonName.toLowerCase();

    if (_collectActivePromptTools()
        .any((t) => t.name.toLowerCase() == lowerName)) {
      return true;
    }

    if (toolRegistry.get(canonName) != null ||
        toolRegistry.tools.any((t) => t.name.toLowerCase() == lowerName)) {
      return true;
    }

    final internalMod = InternalToolsService.moduleForTool(canonName);
    if (internalMod != null && isExtensionEnabled(internalMod.id)) {
      return true;
    }

    final bool matchesMcp = _mcpServers.any((s) {
      if (!s.enabled || s.enabledTools.isEmpty) return false;
      if (s.orchestratorToolName.toLowerCase() == lowerName) return true;
      if (lowerName == 'paios_mcp' &&
          (rawCall.app?.trim().toLowerCase() == 'paios_mcp')) {
        return true;
      }
      return s.enabledTools.any((t) => t.name.toLowerCase() == lowerName);
    });
    return matchesMcp;
  }

  /// Cancels any ongoing generation
  Future<void> _cancelGenerationImpl() async {
    _voiceTtsMutedForTurn = true;
    unawaited(stopSpeaking());
    _currentTurnSubmittedViaVoice = false;
    _streamingTtsChunker.reset();
    _spokenSentenceCount = 0;
    final wasLoading = isLoading ||
        isGenerating ||
        isContinuing ||
        _isSynthesizing ||
        _activeToolHandling;
    final String? orphanImagePath =
        chatData.lastImagePath ?? _turnImagePathForMemory;
    final String orphanChatId = _turnChatIdForMemory ?? chatData.currentChat;
    _streamGenerationId++;
    final sub = _aiSubscription;
    _aiSubscription = null;
    unawaited(sub?.cancel());
    final passSub = _passthroughSubscription;
    _passthroughSubscription = null;
    unawaited(passSub?.cancel());
    final demoSub = _demoSubscription;
    _demoSubscription = null;
    unawaited(demoSub?.cancel());
    unawaited(_activeBackendAdapter.cancel());
    final bool wasSynthesizing = _isSynthesizing;
    final bool hasPreservableContent = lastPrompt.isNotEmpty ||
        responseText.trim().isNotEmpty ||
        _combinedResponse.trim().isNotEmpty ||
        currentThoughtChunk.trim().isNotEmpty;
    bool preservedTurn = false;
    if (wasLoading && hasPreservableContent) {
      if (responseText.trim().isEmpty && _combinedResponse.trim().isNotEmpty) {
        responseText = _combinedResponse;
      }
      if (lastPrompt.isNotEmpty && !wasSynthesizing) {
        await addToContext();
        preservedTurn = true;
      } else if (!_activeToolHandling &&
          (responseText.trim().isNotEmpty ||
              currentThoughtChunk.trim().isNotEmpty)) {
        await _commitSynthesisMessage(
          responseText,
          logNote: "Committed partial synthesis response on cancel",
        );
        preservedTurn = true;
      }
    }
    _activeTurnChatId = null;
    _activeTurnUsedLlama = false;
    _clearTurnVisualMemory();
    _resetTurnLifecycleFlags();
    _toolFreeFallbackUsed = false;
    _combinedResponse = "";
    _currentSynthesisPrompt = "";
    _currentUserPromptForSynthesis = "";
    _lastFinishReason = "";
    _continuationCount = 0;
    _nullReasonContinuationCount = 0;
    _stopCutoffContinuationCount = 0;
    _continuationZeroAddedRetried = false;
    _emptyStreamRetryCount = 0;
    _streamErrorRetryCount = 0;
    _toolTurnCount = 0;
    _executedToolCallSignatures.clear();
    _turnPrioritizedToolName = null;
    _recoverableErrorRetries = 0;
    _lastToolFailed = false;
    _lastToolErrorIsInfra = false;
    _lastToolErrorText = "";
    _lastToolResultPayload = "";
    _lastToolCall = null;
    _clearThoughtChunk();
    responseText = "";
    lastPrompt = "";
    chatData.lastImagePath = null;
    streamingMessageTime = null;
    streamingUserMessageTime = null;
    status = _dictValueOrFallback('generation_cancelled', 'Generation cancelled');
    if (!preservedTurn) {
      _completeActiveTraceWithError(
        status,
        rawText: "",
        committedText: "",
      );
      if (orphanImagePath != null && orphanImagePath.isNotEmpty) {
        unawaited(
          chatData.purgeOrphanedTurnImage(orphanImagePath, chatId: orphanChatId),
        );
      }
    }
    _notify();
    scrollChatlog(Duration(milliseconds: 250));
    await log("model", "error", "Cancelling generation", sendRemote: false);
    if (wasLoading) {
      await logger.logAiGeneration(
        success: false,
        latencyMs: _generationStopwatch.elapsedMilliseconds,
        tokensGenerated:
            cumulativeTokenCount + (response.tokenCount?.toInt() ?? 0),
        errorType: "cancelled",
        errorCode: 0,
        finishReason: "cancelled",
        modelVersion: _getModelVersion(),
        promptId: _getCurrentPromptId(),
        isMultimodal: _isCurrentSessionMultimodal,
      );
    }
  }

  void _clearTurnVisualMemory() {
    _turnImageBytesForMemory = null;
    _turnImagePathForMemory = null;
    _turnChatIdForMemory = null;
  }

  /// Generates a concise 2–4 sentence post-turn summary of an attached image
  /// via isolated internal inference and caches it on the saved chat message.
  Future<void> _captureVisualMemoryIfNeeded() async {
    Uint8List? bytes = _turnImageBytesForMemory;
    final String? imagePath = _turnImagePathForMemory;
    final String? chatId =
        (_turnChatIdForMemory != null &&
                _turnChatIdForMemory!.isNotEmpty &&
                _turnChatIdForMemory != "0")
            ? _turnChatIdForMemory
            : (chatData.currentChat.isNotEmpty && chatData.currentChat != "0"
                ? chatData.currentChat
                : null);
    _clearTurnVisualMemory();

    if (imagePath == null ||
        imagePath.isEmpty ||
        chatId == null ||
        chatId.isEmpty) {
      return;
    }
    if (isGenerating ||
        isLoading ||
        _isSynthesizing ||
        isContinuing ||
        _isCapturingVisualMemory) {
      return;
    }

    _isCapturingVisualMemory = true;
    try {
      await Future.delayed(const Duration(milliseconds: 50));
      if (isGenerating || isLoading || _isSynthesizing || isContinuing) {
        return;
      }

      if (bytes == null || bytes.isEmpty) {
        final imageFile = File(imagePath);
        if (!await imageFile.exists()) {
          return;
        }
        bytes = await imageFile.readAsBytes();
        if (bytes.isEmpty ||
            isGenerating ||
            isLoading ||
            _isSynthesizing ||
            isContinuing) {
          return;
        }
      }

      final note = (await _generateInternalInferenceActive(
        imageBytes: bytes,
        prompt: "Summarize this image for chat memory.",
        instructions:
            "Concisely describe the key subjects/scene and transcribe any important readable text verbatim in 2-4 sentences.",
        maxTokens: 160,
        temperature: 0.2,
      ))
          .trim();

      if (note.isEmpty || isGenerating || isLoading) {
        return;
      }

      final updated = await chatData.updateMessageImageDescription(
        chatId,
        note,
        imagePath: imagePath,
      );
      if (updated) {
        await log(
          "vision",
          "info",
          "Cached post-turn visual memory (${note.length} chars) for $imagePath",
          sendRemote: false,
        );
        _notify();
      }
    } catch (e) {
      await log(
        "vision",
        "warning",
        "Post-turn visual memory skipped: $e",
        sendRemote: false,
      );
    } finally {
      _isCapturingVisualMemory = false;
    }
  }
}
