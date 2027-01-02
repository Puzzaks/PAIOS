part of '../engine.dart';

String _colorToHex(md.Color color) =>
    '#${color.toARGB32().toRadixString(16).padLeft(8, '0').toUpperCase()}';

String _buildInitialChatTitle(String message, {int maxChars = 48}) {
  final collapsed = message.replaceAll(RegExp(r'\s+'), ' ').trim();
  if (collapsed.isEmpty) return 'New Chat';
  if (collapsed.length <= maxChars) return collapsed;
  return '${collapsed.substring(0, maxChars - 1).trimRight()}…';
}


/// Local AI HTTP/SSE server lifecycle, pairing management, theme/config
/// broadcasting, and server-driven turn execution for `AIEngine`.
extension AIEngineLocalServer on AIEngine {
  /// Records the latest on-device user touch/activity timestamp for ambient
  /// dashboard idle detection.
  void recordPhoneUserInteraction() {
    _lastPhoneInteractionAt = DateTime.now();
  }

  bool get isPhoneIdleForAmbientDashboard =>
      _lastPhoneInteractionAt == null ||
      DateTime.now().difference(_lastPhoneInteractionAt!) >=
          const Duration(seconds: 45);

  void _broadcastLocalServerChatUpdated([String? chatId]) {
    if (!_localAiServer.isRunning) return;
    _localAiServer.broadcastEvent('chat_updated', <String, dynamic>{
      'chatId': chatId ?? chatData.currentChat,
    });
  }

  bool get localServerEnabled => _localServerEnabled;
  bool get localServerAutoDashboard => _localServerAutoDashboard;
  bool get isAppInBackground => _isAppInBackground;
  Map<String, dynamic>? get themeSnapshot => _themeSnapshot;
  bool get localServerRunning => _localAiServer.isRunning;
  int get localServerPort => _localAiServer.port;
  bool get localServerAllowLan => _localAiServer.allowLan;
  int get localServerRequestsServed => _localAiServer.requestsServed;
  List<String> get localServerUrls => _localAiServer.urls;
  String? get localServerLastError => _localAiServer.lastError;
  List<PendingPairingRequest> get localServerPendingPairings =>
      _localAiServer.pendingPairingRequests;
  List<PairedWebSession> get localServerPairedSessions =>
      _localAiServer.pairedSessions;

  /// Suspends until the app returns to the foreground (or `timeout` expires),
  /// returning `true` if foregrounded in time.
  Future<bool> waitForForeground({
    Duration timeout = const Duration(seconds: 60),
  }) async {
    if (!_isAppInBackground) return true;
    final completer = Completer<bool>();
    _foregroundWaiters.add(completer);
    try {
      return await completer.future.timeout(
        timeout,
        onTimeout: () => false,
      );
    } finally {
      _foregroundWaiters.remove(completer);
    }
  }

  /// Updates app background state, waking any `waitForForeground` waiters on
  /// resume and broadcasting a lifecycle event to connected web clients.
  void setAppInBackground(bool value) {
    if (_isAppInBackground == value) return;
    _isAppInBackground = value;
    if (!value && _foregroundWaiters.isNotEmpty) {
      final waiters = List<Completer<bool>>.from(_foregroundWaiters);
      _foregroundWaiters.clear();
      for (final waiter in waiters) {
        if (!waiter.isCompleted) {
          waiter.complete(true);
        }
      }
    }
    if (_localAiServer.isRunning) {
      _localAiServer.broadcastEvent('config_changed', <String, dynamic>{
        'reason': 'lifecycle',
        'isBackgrounded': value,
      });
    }
  }

  /// Broadcasts a `config_changed` SSE event to connected Local AI Server
  /// clients when the server is running.
  void notifyRemoteConfigChanged([String reason = 'config']) {
    if (!_localAiServer.isRunning) return;
    _localAiServer.broadcastEvent('config_changed', <String, dynamic>{
      'reason': reason,
    });
  }

  void _onDictUpdated() {
    if (_lastBroadcastLocale.isNotEmpty && dict.locale != _lastBroadcastLocale) {
      notifyRemoteConfigChanged('locale');
    }
    _lastBroadcastLocale = dict.locale;
    genericRefresh();
  }


  /// Captures the active Material `ColorScheme` as hex strings and broadcasts
  /// a theme update to connected web clients if any color changed.
  void updateThemeSnapshot(md.ColorScheme scheme) {
    final nextSnapshot = <String, dynamic>{
      'brightness': scheme.brightness == md.Brightness.dark ? 'dark' : 'light',
      'primary': _colorToHex(scheme.primary),
      'onPrimary': _colorToHex(scheme.onPrimary),
      'primaryContainer': _colorToHex(scheme.primaryContainer),
      'onPrimaryContainer': _colorToHex(scheme.onPrimaryContainer),
      'secondary': _colorToHex(scheme.secondary),
      'onSecondary': _colorToHex(scheme.onSecondary),
      'secondaryContainer': _colorToHex(scheme.secondaryContainer),
      'onSecondaryContainer': _colorToHex(scheme.onSecondaryContainer),
      'tertiary': _colorToHex(scheme.tertiary),
      'onTertiary': _colorToHex(scheme.onTertiary),
      'surface': _colorToHex(scheme.surface),
      'surfaceContainer': _colorToHex(scheme.surfaceContainer),
      'surfaceContainerHigh': _colorToHex(scheme.surfaceContainerHigh),
      'onSurface': _colorToHex(scheme.onSurface),
      'onSurfaceVariant': _colorToHex(scheme.onSurfaceVariant),
      'outlineVariant': _colorToHex(scheme.outlineVariant),
      'error': _colorToHex(scheme.error),
      'onError': _colorToHex(scheme.onError),
    };
    final bool changed = !mapEquals(_themeSnapshot, nextSnapshot);
    _themeSnapshot = nextSnapshot;
    if (changed && _localAiServer.isRunning) {
      _localAiServer.broadcastEvent('config_changed', <String, dynamic>{
        'reason': 'theme',
      });
    }
  }

  List<Map<String, dynamic>> get activePromptToolsForServer =>
      _collectActivePromptTools()
          .map(
            (t) => <String, dynamic>{
              'app': t.packageName ?? t.app ?? 'paios',
              'name': t.name,
              'description': t.description,
            },
          )
          .toList(growable: false);

  void _persistLocalServerSetting(String key, dynamic value) {
    for (final boxName in const ['settings', 'paios_storage']) {
      if (Hive.isBoxOpen(boxName)) {
        unawaited(Hive.box(boxName).put(key, value));
      }
    }
  }

  T? _readLocalServerSetting<T>(String key) {
    for (final boxName in const ['settings', 'paios_storage']) {
      if (Hive.isBoxOpen(boxName)) {
        final box = Hive.box(boxName);
        if (box.containsKey(key)) {
          final val = box.get(key);
          if (val is T) return val;
        }
      }
    }
    return null;
  }

  /// Hydrates Local AI Server settings and paired sessions from Hive and
  /// starts the server if enabled (skipped in Flutter test hosts).
  Future<void> _initLocalServerFromHive() async {
    final savedPort = _readLocalServerSetting<int>('local_server_port') ??
        PaiosLocalAiServer.defaultPort;
    final savedAllowLan =
        _readLocalServerSetting<bool>('local_server_allow_lan') ?? false;
    final savedEnabled = _readLocalServerSetting<bool>('local_server_enabled');
    final savedToken =
        _readLocalServerSetting<String>('local_server_api_token');
    final savedRequireAuth =
        _readLocalServerSetting<bool>('local_server_require_auth') ?? true;
    final savedWebUiEnabled =
        _readLocalServerSetting<bool>('local_server_web_ui_enabled') ?? true;
    final savedPairedSessionsJson =
        _readLocalServerSetting<String>('local_server_paired_sessions_json');
    _localServerAutoDashboard =
        _readLocalServerSetting<bool>('local_server_auto_dashboard') ?? true;
    _localServerEnabled = savedEnabled ?? (kDebugMode && !isFlutterTestHost);

    if (savedToken != null && savedToken.trim().isNotEmpty) {
      _localAiServer.apiToken = savedToken.trim();
    } else {
      _persistLocalServerSetting(
        'local_server_api_token',
        _localAiServer.apiToken,
      );
    }
    _localAiServer.requireAuth = savedRequireAuth;
    _localAiServer.webUiEnabled = savedWebUiEnabled;
    _localAiServer.loadPairedSessionsJson(savedPairedSessionsJson);
    _localAiServer.onStateChanged = () {
      _persistLocalServerSetting(
        'local_server_api_token',
        _localAiServer.apiToken,
      );
      _persistLocalServerSetting(
        'local_server_require_auth',
        _localAiServer.requireAuth,
      );
      _persistLocalServerSetting(
        'local_server_web_ui_enabled',
        _localAiServer.webUiEnabled,
      );
      _persistLocalServerSetting(
        'local_server_paired_sessions_json',
        _localAiServer.encodePairedSessionsJson(),
      );
      _notify();
    };

    await _localAiServer.refreshLanUrls();
    if (_localServerEnabled && !isFlutterTestHost) {
      final started = await _localAiServer.start(
        portOverride: savedPort,
        allowLanOverride: savedAllowLan,
      );
      if (started) {
        unawaited(llamaService.setServerKeepAlive(true));
      }
    } else {
      _localAiServer.setDesiredPort(savedPort);
      _localAiServer.setDesiredAllowLan(savedAllowLan);
    }
    _notify();
  }

  /// Persists whether the ambient dashboard opens automatically when idle.
  Future<void> setLocalServerAutoDashboard(bool value) async {
    _localServerAutoDashboard = value;
    _persistLocalServerSetting('local_server_auto_dashboard', value);
    _notify();
  }

  /// Persists whether API/web requests to the Local AI Server require auth.
  Future<void> setLocalServerRequireAuth(bool value) async {
    _localAiServer.requireAuth = value;
    _persistLocalServerSetting('local_server_require_auth', value);
    _notify();
  }

  /// Rotates and persists the Local AI Server bearer API token.
  Future<String> regenerateLocalServerToken() async {
    final nextToken = _localAiServer.regenerateApiToken();
    _persistLocalServerSetting('local_server_api_token', nextToken);
    _notify();
    return nextToken;
  }

  /// Persists whether the embedded Web UI is served by the Local AI Server.
  Future<void> setLocalServerWebUiEnabled(bool value) async {
    _localAiServer.webUiEnabled = value;
    _persistLocalServerSetting('local_server_web_ui_enabled', value);
    _notify();
  }

  /// Starts or stops the Local AI Server, syncing keep-alive state and Hive.
  Future<void> setLocalServerEnabled(bool enabled) async {
    _localServerEnabled = enabled;
    _persistLocalServerSetting('local_server_enabled', enabled);
    if (enabled) {
      final started = await _localAiServer.start();
      if (started) {
        unawaited(llamaService.setServerKeepAlive(true));
      }
    } else {
      await _localAiServer.stop();
      unawaited(llamaService.setServerKeepAlive(false));
    }
    _notify();
  }

  /// Toggles LAN binding for the Local AI Server and restarts it if active.
  Future<void> setLocalServerAllowLan(bool allowLan) async {
    _persistLocalServerSetting('local_server_allow_lan', allowLan);
    await _localAiServer.refreshLanUrls();
    if (_localServerEnabled || _localAiServer.isRunning) {
      final started = await _localAiServer.start(allowLanOverride: allowLan);
      unawaited(llamaService.setServerKeepAlive(started));
    } else {
      _localAiServer.setDesiredAllowLan(allowLan);
    }
    _notify();
  }

  /// Updates the Local AI Server listen port (defaulting on out-of-range
  /// values) and restarts the server if active.
  Future<void> setLocalServerPort(int port) async {
    final normalizedPort = (port >= 0 && port <= 65535)
        ? port
        : PaiosLocalAiServer.defaultPort;
    _persistLocalServerSetting('local_server_port', normalizedPort);
    if (_localServerEnabled || _localAiServer.isRunning) {
      final started = await _localAiServer.start(portOverride: normalizedPort);
      unawaited(llamaService.setServerKeepAlive(started));
    } else {
      _localAiServer.setDesiredPort(normalizedPort);
    }
    _notify();
  }

  /// Refreshes detected LAN interface URLs exposed by the Local AI Server.
  Future<void> refreshLocalServerUrls() async {
    await _localAiServer.refreshLanUrls();
    _notify();
  }

  /// Approves a pending Web UI pairing request and persists the paired session.
  PairedWebSession? approvePairingRequest(String requestId) {
    final session = _localAiServer.approvePairingRequest(requestId);
    if (session != null) {
      _persistLocalServerSetting(
        'local_server_paired_sessions_json',
        _localAiServer.encodePairedSessionsJson(),
      );
      _notify();
    }
    return session;
  }

  /// Denies and removes a pending Web UI pairing request.
  bool denyPairingRequest(String requestId) {
    final denied = _localAiServer.denyPairingRequest(requestId);
    if (denied) {
      _notify();
    }
    return denied;
  }

  /// Revokes a single paired Web UI session and persists the updated list.
  bool revokePairedSession(String sessionId) {
    final revoked = _localAiServer.revokePairedSession(sessionId);
    if (revoked) {
      _persistLocalServerSetting(
        'local_server_paired_sessions_json',
        _localAiServer.encodePairedSessionsJson(),
      );
      _notify();
    }
    return revoked;
  }

  /// Revokes all paired Web UI sessions and returns the count revoked.
  int revokeAllPairedSessions() {
    final count = _localAiServer.revokeAllPairedSessions();
    if (count > 0) {
      _persistLocalServerSetting(
        'local_server_paired_sessions_json',
        _localAiServer.encodePairedSessionsJson(),
      );
      _notify();
    }
    return count;
  }

  /// Builds a concise initial chat title from a user's first message.
  /// Runs a generation turn through the real [generateStream] pipeline and
  /// captures a complete [PaiosEvalTrace].
  Future<PaiosEvalTrace> runLocalServerTurn({
    required String userPrompt,
    required String sessionId,
    required String chatKey,
    bool isWebUiClient = false,
    bool isNewChat = false,
    String? imagePath,
    void Function(PaiosEvalEvent event)? onEvent,
  }) async {
    if (_isTurnBusy) {
      final busyCollector = PaiosTurnTraceCollector(
        trace: PaiosEvalTrace(
          prompt: userPrompt,
          sessionId: sessionId,
          chatKey: chatKey,
          modelVersion: _getModelVersion(),
          isDemoMode: isDemoMode,
          isNanoV4: isNanoV4Active,
        ),
        onEvent: onEvent,
      );
      busyCollector.complete(
        rawUntrimmedText: '',
        committedText: '',
        chatKey: chatKey,
        totalTokens: 0,
        error: 'Device is busy with an active generation turn',
      );
      return busyCollector.trace;
    }
    final bool isWebSession = isWebUiClient || sessionId.startsWith('web_');
    final existingChat = chatData.chats[chatKey];
    final existingName =
        existingChat is Map ? (existingChat['name']?.toString() ?? '') : '';
    final bool needsWebTitle = isWebSession &&
        (isNewChat ||
            existingName.isEmpty ||
            existingName == 'Still loading' ||
            existingName.startsWith('Local API ('));
    if (needsWebTitle && existingChat is Map) {
      existingChat['name'] = AIEngine.buildInitialChatTitle(userPrompt);
    }

    final collector = PaiosTurnTraceCollector(
      trace: PaiosEvalTrace(
        prompt: userPrompt,
        sessionId: sessionId,
        chatKey: chatKey,
        modelVersion: _getModelVersion(),
        isDemoMode: isDemoMode,
        isNanoV4: isNanoV4Active,
      ),
      onEvent: onEvent,
    );
    _activeTurnTraceCollector = collector;
    _lastRawUntrimmedText = "";
    bool loadedServerImage = false;
    if (imagePath != null && imagePath.trim().isNotEmpty) {
      try {
        final imageFile = File(imagePath);
        if (await imageFile.exists()) {
          final bytes = await imageFile.readAsBytes();
          if (bytes.isNotEmpty) {
            pendingImageBytes = bytes;
            pendingImageName = imageFile.uri.pathSegments.isNotEmpty
                ? imageFile.uri.pathSegments.last
                : 'image.jpg';
            loadedServerImage = true;
          }
        }
      } catch (_) {}
    }
    try {
      await generateStream(promptOverride: userPrompt);
      final effectiveChatKey = currentChat != '0' ? currentChat : chatKey;
      if (!collector.isCompleted &&
          !isLoading &&
          !isGenerating &&
          !isContinuing &&
          !_isSynthesizing &&
          !_activeToolHandling) {
        collector.complete(
          rawUntrimmedText: _lastRawUntrimmedText.isNotEmpty
              ? _lastRawUntrimmedText
              : responseText,
          committedText: responseText,
          chatKey: effectiveChatKey,
          thoughtProcess: currentThoughtChunk,
          totalTokens: cumulativeTokenCount,
          error: isError ? (responseText.isNotEmpty ? responseText : status) : null,
        );
      }
      final trace = await collector.future.timeout(
        const Duration(minutes: 3),
        onTimeout: () {
          unawaited(cancelGeneration());
          collector.complete(
            rawUntrimmedText: _lastRawUntrimmedText.isNotEmpty
                ? _lastRawUntrimmedText
                : responseText,
            committedText: responseText,
            chatKey: effectiveChatKey,
            thoughtProcess: currentThoughtChunk,
            totalTokens: cumulativeTokenCount,
            error: 'Turn evaluation timed out after 180s',
          );
          return collector.trace;
        },
      );
      if (needsWebTitle &&
          (trace.error == null || trace.error!.isEmpty) &&
          trace.committedText.trim().isNotEmpty) {
        final targetChatId =
            (trace.chatKey.isNotEmpty && trace.chatKey != '0')
                ? trace.chatKey
                : effectiveChatKey;
        unawaited(generateAndSaveChatTitle(targetChatId));
      }
      return trace;
    } finally {
      if (loadedServerImage) {
        pendingImageBytes = null;
        pendingImageName = null;
      }
      if (identical(_activeTurnTraceCollector, collector)) {
        _activeTurnTraceCollector = null;
      }
    }
  }

  /// Standard OpenAI pass-through turn for the Local AI Server (`gemini-nano-*`
  /// model ids). Bypasses PAIOS tools/mesh/chat persistence entirely: the caller
  /// supplies the system prompt + flattened transcript. Continuation rounds are
  /// stitched (tail-anchored, thinking disabled) and [onText] receives the full
  /// clean stitched text after every update so the server can emit suffix deltas.
  Future<({String text, String finishReason, int tokenCount, String error})>
      runOpenAiPassthroughTurn({
    required String systemPrompt,
    required String prompt,
    double? temperature,
    int? maxTokens,
    void Function(String fullText)? onText,
    String? forceBackend,
  }) async {
    if (_isTurnBusy) {
      return (
        text: '',
        finishReason: 'busy',
        tokenCount: 0,
        error: 'Device is busy with an active generation turn',
      );
    }
    final int myGenId = ++_streamGenerationId;
    final bool useLlama = forceBackend == 'llama_cpp' ||
        (forceBackend == null && isLlamaBackend);
    final bool useRemoteApi = !useLlama &&
        (forceBackend == AppConfig.backendRemoteApi ||
            (forceBackend != 'aicore' && isRemoteApiBackend));
    if (useLlama) {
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
      if (myGenId != _streamGenerationId || _disposed) {
        return (text: '', finishReason: 'cancelled', tokenCount: 0, error: 'cancelled');
      }
      if (!llamaService.isModelLoaded) {
        return (
          text: '',
          finishReason: 'error',
          tokenCount: 0,
          error: llamaService.lastError ?? 'No GGUF model loaded',
        );
      }
    } else if (useRemoteApi) {
      if (!isRemoteApiReady) {
        return (
          text: '',
          finishReason: 'error',
          tokenCount: 0,
          error: 'No Remote API profile or model selected',
        );
      }
    } else {
      final initStatus = await gemini.init(
        instructions: systemPrompt,
        releaseStage: config.modelReleaseStage,
        preference: config.modelPreference,
      );
      if (myGenId != _streamGenerationId || _disposed) {
        return (text: '', finishReason: 'cancelled', tokenCount: 0, error: 'cancelled');
      }
      if (initStatus == null || initStatus.contains('Error')) {
        return (text: '', finishReason: 'error', tokenCount: 0, error: 'init failed: $initStatus');
      }
    }
    String combined = '';
    String finishReason = '';
    int tokens = 0;
    try {
      for (int round = 0; round <= AIEngine.maxProseContinuations; round++) {
        if (myGenId != _streamGenerationId || _disposed) {
          return (text: combined, finishReason: 'cancelled', tokenCount: tokens, error: 'cancelled');
        }
        String roundPrompt = prompt;
        if (round > 0) {
          final tail = Prompt.boundTailAtBoundary(combined, maxChars: 160).trim();
          roundPrompt = '$prompt\n\nContinue the answer below immediately after its final word without repeating any part of it:\n\n"...$tail"';
        }
        String roundText = '';
        String roundReason = '';
        String roundError = '';
        final roundCompleter = Completer<void>();
        final prevPassSub = _passthroughSubscription;
        _passthroughSubscription = null;
        await prevPassSub?.cancel();
        if (myGenId != _streamGenerationId || _disposed) {
          return (text: combined, finishReason: 'cancelled', tokenCount: tokens, error: 'cancelled');
        }
        final genConfig = GenerationConfig(
          temperature: temperature ?? this.temperature,
          maxTokens: maxTokens,
          enableThinking: round == 0 ? effectiveEnableThinking : false,
        );
        final roundStream = useLlama
            ? _streamLlamaBackend(
                prompt: roundPrompt,
                config: genConfig,
                systemInstructions: systemPrompt,
                chatHistory: const [],
              )
            : useRemoteApi
                ? _streamRemoteApiBackend(
                    prompt: roundPrompt,
                    config: genConfig,
                    systemInstructions: systemPrompt,
                    chatHistory: const [],
                  )
                : gemini.generateTextEvents(
                    prompt: roundPrompt,
                    config: genConfig,
                    stream: true,
                  );
        _passthroughSubscription = roundStream.listen(
          (AiEvent event) {
            if (myGenId != _streamGenerationId || _disposed) {
              if (!roundCompleter.isCompleted) {
                roundError = 'cancelled';
                roundCompleter.complete();
              }
              return;
            }
            if (event.response != null) {
              if (event.response!.text.isNotEmpty) roundText = event.response!.text;
              final fr = event.response!.finishReason;
              if (fr != null && fr != 'null' && fr.isNotEmpty) roundReason = fr;
              if (event.status == AiEventStatus.streaming) {
                if (round == 0) {
                  if (!_isPotentialLeadingSpeakerPrefix(roundText)) {
                    final cleaned = AIEngine.stripLeadingSpeakerPrefix(roundText);
                    if (cleaned.isNotEmpty) {
                      onText?.call(cleaned);
                    }
                  }
                } else {
                  onText?.call(_stitchContinuationWithMeta(combined, roundText).text);
                }
              }
            }
            if (event.status == AiEventStatus.error) {
              roundError = event.error ?? 'generation error';
              if (!roundCompleter.isCompleted) roundCompleter.complete();
            } else if (event.status == AiEventStatus.done) {
              if (roundReason.isEmpty) roundReason = event.reason ?? '';
              tokens += event.response?.tokenCount?.toInt() ?? 0;
              if (!roundCompleter.isCompleted) roundCompleter.complete();
            }
          },
          onError: (Object e) {
            roundError = e.toString();
            if (!roundCompleter.isCompleted) roundCompleter.complete();
          },
          onDone: () {
            if (!roundCompleter.isCompleted) roundCompleter.complete();
          },
        );
        try {
          final int timeoutSeconds = (useLlama || useRemoteApi) ? 240 : 90;
          await roundCompleter.future.timeout(
            Duration(seconds: timeoutSeconds),
            onTimeout: () {
              roundError = 'Passthrough round timed out after ${timeoutSeconds}s';
            },
          );
        } finally {
          final sub = _passthroughSubscription;
          _passthroughSubscription = null;
          await sub?.cancel();
        }
        if (myGenId != _streamGenerationId || _disposed) {
          return (text: combined, finishReason: 'cancelled', tokenCount: tokens, error: 'cancelled');
        }
        if (roundError.isNotEmpty) {
          combined = AIEngine.scrubTrailingPartialMarkdown(combined);
          return (text: combined, finishReason: 'error', tokenCount: tokens, error: roundError);
        }
        final before = combined.replaceAll(RegExp(r'\s+'), '').length;
        bool loopDetected = false;
        String stitched;
        if (round == 0) {
          stitched = AIEngine.stripLeadingSpeakerPrefix(roundText);
        } else {
          final stitchMeta = _stitchContinuationWithMeta(combined, roundText);
          stitched = stitchMeta.text;
          loopDetected = stitchMeta.trimmedLoop;
        }
        final stutterCheck = AIEngine.detectAndTrimStutterLoop(stitched);
        if (stutterCheck.detected) {
          stitched = stutterCheck.text;
          loopDetected = true;
        }
        final added = stitched.replaceAll(RegExp(r'\s+'), '').length - before;
        combined = stitched;
        finishReason = roundReason;
        onText?.call(combined);
        if (maxTokens != null) break; // client asked for an explicit cap
        if (loopDetected) break;
        final more = _shouldContinueOnDone(
          roundReason,
          combined,
          lastRoundAddedNonWs: added,
          continuationCountOverride: round,
          nullReasonCountOverride: 0,
          stopCutoffCountOverride: round,
          isSynthesisOverride: false,
        );
        if (!more) break;
      }
      combined = AIEngine.scrubTrailingPartialMarkdown(combined);
      return (text: combined, finishReason: finishReason, tokenCount: tokens, error: '');
    } finally {
      final sub = _passthroughSubscription;
      _passthroughSubscription = null;
      await sub?.cancel();
    }
  }

}
