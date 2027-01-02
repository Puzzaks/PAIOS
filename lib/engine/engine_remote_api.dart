part of '../engine.dart';

/// Remote OpenAI-compatible BYOK provider profile management, prompt/message
/// assembly, and streaming/internal inference routing for `AIEngine`.
extension AIEngineRemoteApi on AIEngine {
  bool get isRemoteApiBackend =>
      config.inferenceBackend == AppConfig.backendRemoteApi;

  List<RemoteApiProviderProfile> get remoteApiProfiles {
    final result = <RemoteApiProviderProfile>[];
    for (final raw in config.remoteApiProfiles) {
      final profile = RemoteApiProviderProfile.fromJson(raw);
      if (profile.id.isNotEmpty) {
        result.add(profile);
      }
    }
    return List<RemoteApiProviderProfile>.unmodifiable(result);
  }

  RemoteApiProviderProfile? get activeRemoteApiProfile {
    final activeId = config.remoteApiActiveProfileId.trim();
    if (activeId.isEmpty) return null;
    for (final profile in remoteApiProfiles) {
      if (profile.id == activeId) return profile;
    }
    return null;
  }

  String get activeRemoteApiModelId {
    final explicit = config.remoteApiActiveModelId.trim();
    if (explicit.isNotEmpty) return explicit;
    return activeRemoteApiProfile?.defaultModel.trim() ?? '';
  }

  bool get isRemoteApiReady =>
      activeRemoteApiProfile != null && activeRemoteApiModelId.isNotEmpty;

  String get activeRemoteApiModelName {
    final modelId = activeRemoteApiModelId;
    if (modelId.isNotEmpty) return modelId;
    final profile = activeRemoteApiProfile;
    if (profile != null && profile.name.isNotEmpty) return profile.name;
    return 'Remote API';
  }

  RemoteApiProviderProfile? get _pingTargetRemoteApiProfile {
    final active = activeRemoteApiProfile;
    if (active != null && active.normalizedBaseUrl.isNotEmpty) {
      return active;
    }
    for (final profile in remoteApiProfiles) {
      if (profile.normalizedBaseUrl.isNotEmpty) {
        return profile;
      }
    }
    return null;
  }

  RemotePingResult? get remoteApiPingResult {
    final target = _pingTargetRemoteApiProfile;
    if (target == null) return null;
    return remoteApiService.pingResultForProfile(target.id) ??
        (remoteApiService.lastPingProfileId == target.id
            ? remoteApiService.lastPingResult
            : null);
  }

  RemotePingResult? remoteApiPingResultFor(String profileId) =>
      remoteApiService.pingResultForProfile(profileId);

  bool? get remoteApiReachable => remoteApiPingResult?.reachable;
  int? get remoteApiPingLatencyMs => remoteApiPingResult?.latencyMs;
  String? get remoteApiPingError => remoteApiPingResult?.error;
  bool get isPingingRemoteApi => remoteApiService.isPinging;

  /// Starts or stops the 60-second periodic Remote API reachability ping timer
  /// based on whether a non-empty Remote API profile is configured.
  ///
  /// Never starts periodic timers in unit tests (`isFlutterTestHost`), Demo
  /// Mode, or after engine disposal.
  void syncRemoteApiPingTimer() {
    if (_disposed || isDemoMode || isFlutterTestHost) {
      remoteApiService.stopPeriodicPing();
      return;
    }
    final target = _pingTargetRemoteApiProfile;
    if (target == null) {
      remoteApiService.stopPeriodicPing();
      return;
    }
    remoteApiService.startPeriodicPing(
      interval: const Duration(seconds: 60),
      onTick: () async {
        if (_disposed || isDemoMode || isAppInBackground) return;
        await pingRemoteApiNow(silent: true);
      },
    );
  }

  void stopRemoteApiPingTimer() {
    remoteApiService.stopPeriodicPing();
  }

  /// Performs a deduplicated lightweight reachability ping against the active
  /// (or first configured) Remote API profile.
  Future<RemotePingResult?> pingRemoteApiNow({
    bool silent = false,
    RemoteApiProviderProfile? profileOverride,
  }) async {
    if (_disposed || isDemoMode) return null;
    final target = profileOverride ?? _pingTargetRemoteApiProfile;
    if (target == null || target.normalizedBaseUrl.isEmpty) {
      remoteApiService.stopPeriodicPing();
      return null;
    }
    if (remoteApiService.isPinging) {
      return remoteApiService.pingResultForProfile(target.id) ??
          remoteApiPingResult;
    }

    final prev = remoteApiService.pingResultForProfile(target.id);
    remoteApiService.setPinging(true, notify: !silent);
    try {
      final result = await remoteApiService.pingEndpoint(profile: target);
      if (_disposed) return result;
      final bool changed = prev == null ||
          prev.reachable != result.reachable ||
          prev.error != result.error;
      remoteApiService.setPinging(false, notify: false);
      remoteApiService.recordPingResult(
        target.id,
        result,
        notify: changed || !silent,
      );
      return result;
    } finally {
      if (!_disposed && remoteApiService.isPinging) {
        remoteApiService.setPinging(false, notify: !silent);
      }
    }
  }

  /// Upserts a Remote API provider profile (minting an ID if blank) and
  /// persists it to `AppConfig`.
  Future<void> saveRemoteApiProfile(RemoteApiProviderProfile profile) async {
    final normalized = profile.id.trim().isEmpty
        ? profile.copyWith(
            id: 'remote_${DateTime.now().millisecondsSinceEpoch}',
          )
        : profile;
    final list = List<Map<String, dynamic>>.from(config.remoteApiProfiles);
    final idx = list.indexWhere(
      (item) => (item['id'] ?? '').toString().trim() == normalized.id,
    );
    if (idx >= 0) {
      list[idx] = normalized.toJson();
    } else {
      list.add(normalized.toJson());
    }
    config.remoteApiProfiles = list;
    await config.saveRemoteApiConfig();
    syncRemoteApiPingTimer();
    if (!isFlutterTestHost && !isDemoMode && normalized.normalizedBaseUrl.isNotEmpty) {
      unawaited(pingRemoteApiNow(silent: true, profileOverride: normalized));
    }
    unawaited(
      log(
        'model',
        'info',
        'Saved Remote API profile: ${normalized.name} (${normalized.hostLabel})',
        sendRemote: false,
      ),
    );
    _notify();
  }

  /// Deletes the Remote API profile with `id`, falling back to the default
  /// backend if the deleted profile was currently active.
  Future<void> deleteRemoteApiProfile(String id) async {
    final trimmedId = id.trim();
    if (trimmedId.isEmpty) return;
    final list = List<Map<String, dynamic>>.from(config.remoteApiProfiles)
      ..removeWhere((item) => (item['id'] ?? '').toString().trim() == trimmedId);
    config.remoteApiProfiles = list;
    if (config.remoteApiActiveProfileId == trimmedId) {
      config.remoteApiActiveProfileId = '';
      config.remoteApiActiveModelId = '';
      if (isRemoteApiBackend) {
        remoteApiService.cancelGeneration();
        config.inferenceBackend = AppConfig.defaultInferenceBackend;
      }
    }
    await config.saveRemoteApiConfig();
    remoteApiService.clearPingState(profileId: trimmedId, notify: false);
    syncRemoteApiPingTimer();
    unawaited(
      log(
        'model',
        'info',
        'Deleted Remote API profile ($trimmedId)',
        sendRemote: false,
      ),
    );
    notifyRemoteConfigChanged('model');
    _notify();
  }

  /// Activates `modelId` on `profileId`, cancelling any active turn, unloading
  /// local GGUF RAM if loaded, and exiting Demo Mode.
  Future<void> selectRemoteApiModel(String profileId, String modelId) async {
    if (_isTurnBusy || isGenerating) {
      await cancelGeneration();
    }
    final trimmedProfileId = profileId.trim();
    final trimmedModelId = modelId.trim();
    if (trimmedProfileId.isEmpty || trimmedModelId.isEmpty) return;

    final profiles = List<Map<String, dynamic>>.from(config.remoteApiProfiles);
    final idx = profiles.indexWhere(
      (item) => (item['id'] ?? '').toString().trim() == trimmedProfileId,
    );
    if (idx < 0) return;

    final profile = RemoteApiProviderProfile.fromJson(profiles[idx]);
    if (profile.defaultModel.trim().isEmpty) {
      profiles[idx] = profile.copyWith(defaultModel: trimmedModelId).toJson();
      config.remoteApiProfiles = profiles;
    }

    if (llamaService.isModelLoaded) {
      unawaited(
        log(
          'model',
          'info',
          'Switching to Remote API: unloading active Local GGUF model',
          sendRemote: false,
        ),
      );
      await llamaService.unloadModel();
    }

    await _exitDemoModeForLocalGguf();
    await _statusSubscription?.cancel();
    _statusSubscription = null;
    if (modelInfo['status']?.toString().toLowerCase() == 'unavailable') {
      modelInfo = {};
    }
    _isInitialAiCoreProbing = false;
    config.inferenceBackend = AppConfig.backendRemoteApi;
    config.remoteApiActiveProfileId = trimmedProfileId;
    config.remoteApiActiveModelId = trimmedModelId;
    await config.saveRemoteApiConfig();

    isAvailable = true;
    isInitialized = true;
    isError = false;
    status = '';
    syncRemoteApiPingTimer();
    if (!isFlutterTestHost && !isDemoMode) {
      unawaited(pingRemoteApiNow(silent: true, profileOverride: profile));
    }

    unawaited(
      log(
        'model',
        'info',
        'Selected Remote API model: $trimmedModelId via ${profile.name} (${profile.hostLabel})',
        sendRemote: false,
      ),
    );
    notifyRemoteConfigChanged('model');
    _notify();
  }

  String _cleanRemoteUserPrompt(String rawPrompt) {
    String cleaned = rawPrompt;
    const imagePrefix = '[Image attached to this message]\n';
    if (cleaned.startsWith(imagePrefix)) {
      cleaned = cleaned.substring(imagePrefix.length);
    }
    const requestPrefix = "User's request: ";
    if (cleaned.startsWith(requestPrefix)) {
      cleaned = cleaned.substring(requestPrefix.length);
    }
    return cleaned.trim();
  }

  /// Builds the OpenAI-style `messages` array from system instructions, recent
  /// chat history, and the cleaned user prompt.
  List<Map<String, dynamic>> _buildRemoteApiMessages({
    required String prompt,
    String? systemInstructions,
    List<Map<String, String>>? chatHistory,
  }) {
    final effectiveSystem =
        (systemInstructions ?? _lastLlamaSystemInstructions).trim();
    final history = chatHistory ?? _buildLlamaChatHistory(maxTurns: 32);
    final messages = <Map<String, dynamic>>[
      if (effectiveSystem.isNotEmpty)
        <String, dynamic>{'role': 'system', 'content': effectiveSystem},
      for (final msg in history)
        <String, dynamic>{
          'role': msg['role'] ?? 'user',
          'content': msg['content'] ?? '',
        },
      <String, dynamic>{
        'role': 'user',
        'content': _cleanRemoteUserPrompt(prompt),
      },
    ];
    return messages;
  }

  /// Prepares system instructions (and optional mesh/MCP tool schemas) for a
  /// Remote API turn, guarded by `_initToken` against concurrent re-inits.
  Future<void> _initRemoteApiEngine({
    bool includeTools = true,
    bool hasAttachedImage = false,
    int? maxHistoryCharsOverride,
    int? maxSystemPromptCharsOverride,
  }) async {
    if (isInitializing) return;
    final int myInitToken = ++_initToken;
    isInitializing = true;
    isError = false;
    _notify();
    try {
      final String currentPromptId = chatData.chats.containsKey(currentChat)
          ? chatData.chats[currentChat]['promptId'] ?? config.defaultPromptId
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

      final bool runAddTime = chatData.chats.containsKey(currentChat) &&
              chatData.chats[currentChat].containsKey('addCurrentTime')
          ? chatData.chats[currentChat]['addCurrentTime']
          : addCurrentTimeToRequests;
      final bool runShareLocale = chatData.chats.containsKey(currentChat) &&
              chatData.chats[currentChat].containsKey('shareLocale')
          ? chatData.chats[currentChat]['shareLocale']
          : shareLocale;

      if (includeTools && config.enableMesh) {
        await ensureMeshToolsDiscovered();
        if (myInitToken != _initToken || _disposed) return;
      }

      final externalTools = _collectActivePromptTools();
      final instruction = await promptEngine.generate(
        specificPromptText,
        const [],
        modelInfo,
        currentLocale: dict.value('current_language'),
        addTime: runAddTime,
        shareLocale: runShareLocale,
        ignoreInstructions: ignoreInstructions,
        ignoreContext: ignoreContext,
        tools: externalTools,
        includeTools: includeTools,
        hasAttachedImage: hasAttachedImage,
        maxHistoryChars: maxHistoryCharsOverride ?? 3200,
        maxToolSchemaChars: 3500,
        activeModelLabel: activeRemoteApiModelName,
        isLocalGguf: true,
      );
      if (myInitToken != _initToken || _disposed) return;

      _lastLlamaSystemInstructions = instruction;
      if (isRemoteApiReady) {
        isAvailable = true;
        isInitialized = true;
        isError = false;
      } else {
        analyzeError(
          'Initialization',
          'No Remote API profile or model selected.',
        );
      }
    } catch (e) {
      if (myInitToken != _initToken || _disposed) return;
      analyzeError('Initialization', e);
    } finally {
      if (myInitToken == _initToken) {
        isInitializing = false;
        _notify();
      }
    }
  }

  /// Prepares continuation system instructions for a Remote API follow-up pass.
  Future<void> _initRemoteApiContinuation(
    String partialText, {
    bool isSynthesis = false,
    bool includeTools = true,
  }) async {
    if (isInitializing) return;
    final int myInitToken = ++_initToken;
    isInitializing = true;
    isError = false;
    _notify();
    try {
      final String currentPromptId = chatData.chats.containsKey(currentChat)
          ? chatData.chats[currentChat]['promptId'] ?? config.defaultPromptId
          : config.defaultPromptId;
      final String specificPromptText =
          promptData.getPromptContent(currentPromptId);
      final bool runAddTime = chatData.chats.containsKey(currentChat) &&
              chatData.chats[currentChat].containsKey('addCurrentTime')
          ? chatData.chats[currentChat]['addCurrentTime']
          : addCurrentTimeToRequests;
      final bool runShareLocale = chatData.chats.containsKey(currentChat) &&
              chatData.chats[currentChat].containsKey('shareLocale')
          ? chatData.chats[currentChat]['shareLocale']
          : shareLocale;
      final promptForContinuation =
          (isSynthesis && _currentSynthesisPrompt.isNotEmpty)
              ? _currentSynthesisPrompt
              : lastPrompt;
      final String? toolsSummary = includeTools
          ? Prompt.buildCompactToolsSummary(_collectActivePromptTools())
          : null;
      final instruction = await promptEngine.generateContinuation(
        specificPromptText,
        modelInfo,
        partialText,
        promptForContinuation,
        addTime: runAddTime,
        shareLocale: runShareLocale,
        currentLocale: dict.value('current_language'),
        maxQuestionChars: isSynthesis
            ? 1400
            : Prompt.defaultContinuationQuestionChars,
        toolsSummary: toolsSummary,
        activeModelLabel: activeRemoteApiModelName,
        isLocalGguf: true,
      );
      if (myInitToken != _initToken || _disposed) return;
      _lastLlamaSystemInstructions = instruction;
      if (isRemoteApiReady) {
        isAvailable = true;
        isInitialized = true;
        isError = false;
      } else {
        analyzeError(
          'ContinuationInit',
          'No Remote API profile or model selected.',
        );
      }
    } catch (e) {
      if (myInitToken != _initToken || _disposed) return;
      analyzeError('ContinuationInit', e);
    } finally {
      if (myInitToken == _initToken) {
        isInitializing = false;
        _notify();
      }
    }
  }

  /// Streams token events from `remoteApiService` using the active profile
  /// and model, yielding an error event if no profile/model is configured.
  Stream<AiEvent> _streamRemoteApiBackend({
    required String prompt,
    required GenerationConfig config,
    String? imagePath,
    String? systemInstructions,
    List<Map<String, String>>? chatHistory,
  }) async* {
    final profile = activeRemoteApiProfile;
    final modelId = activeRemoteApiModelId;
    if (profile == null || modelId.isEmpty) {
      yield AiEvent(
        status: AiEventStatus.error,
        error: 'No Remote API profile or model selected.',
      );
      return;
    }

    final messages = _buildRemoteApiMessages(
      prompt: prompt,
      systemInstructions: systemInstructions,
      chatHistory: chatHistory,
    );
    final int maxTok = config.maxTokens ?? (tokens > 2048 ? tokens : 2048);
    final double temp = config.temperature ?? temperature;

    yield* remoteApiService.generateTextEvents(
      profile: profile,
      modelId: modelId,
      messages: messages,
      temperature: temp,
      maxTokens: maxTok,
      imagePath: imagePath,
      enableThinking: config.enableThinking,
    );
  }

  /// Executes a non-streaming internal inference call against the active
  /// Remote API profile (e.g. for chat titles or MCP sub-agent steps).
  Future<String> _generateInternalInferenceRemoteApi({
    required String prompt,
    String? instructions,
    int maxTokens = 48,
    double temperature = 0.2,
  }) async {
    final profile = activeRemoteApiProfile;
    final modelId = activeRemoteApiModelId;
    if (profile == null || modelId.isEmpty) return '';
    return remoteApiService.generateInternalInference(
      profile: profile,
      modelId: modelId,
      prompt: prompt,
      instructions: instructions,
      maxTokens: maxTokens,
      temperature: temperature,
    );
  }
}
