part of '../engine.dart';

/// Returns `true` while `text` looks like a JSON/tool draft or unclosed
/// `<thought>` block that should not be spoken aloud by incremental TTS.
bool _looksLikeNonProsePrefixOrToolDraft(String text) {
  final trimmedLeft = text.trimLeft();
  if (trimmedLeft.isEmpty) return true;
  if (trimmedLeft.startsWith('{') ||
      trimmedLeft.startsWith('```json') ||
      trimmedLeft.startsWith('<ctrl') ||
      trimmedLeft.startsWith('<thought') ||
      (trimmedLeft.startsWith('`') &&
          !trimmedLeft.contains('`', 1) &&
          trimmedLeft.length < 4) ||
      (trimmedLeft.startsWith('<') && !trimmedLeft.contains('>'))) {
    return true;
  }
  if (text.contains('<thought') && !text.contains('</thought>')) {
    return true;
  }
  if (M3xToolCallParser.looksLikeIncompleteToolCall(text) ||
      M3xToolCallParser.extract(text) != null) {
    return true;
  }
  return false;
}

/// Speech-to-text (STT) input, streaming sentence-level text-to-speech (TTS),
/// and voice turn tagging for `AIEngine`.
extension AIEngineVoice on AIEngine {
  /// Probes platform speech availability, resetting active voice state if
  /// speech services become unavailable.
  Future<void> refreshSpeechAvailability() async {
    final available = await _speechBridge.isSpeechAvailable();
    if (_disposed) return;
    final changed = _isSpeechAvailable != available;
    _isSpeechAvailable = available;
    if (!available) {
      final wasActive = _isVoiceListening ||
          _isVoiceSpeaking ||
          _speakingMessageIndex != null;
      _isVoiceListening = false;
      _isVoiceSpeaking = false;
      _voiceRmsDb = 0.0;
      _speakingMessageIndex = null;
      _pendingTtsUtterances = 0;
      _ttsGenerationId++;
      if (changed || wasActive) {
        _notify();
      }
      return;
    }
    _ensureSpeechEventSubscription();
    if (changed) {
      _notify();
    }
  }

  void _ensureSpeechEventSubscription() {
    if (_disposed || !_isSpeechAvailable || _speechSubscription != null) {
      return;
    }
    _speechSubscription = _speechBridge.events.listen(
      _handleSpeechEvent,
      onError: (_) {},
      cancelOnError: false,
    );
  }

  /// Processes STT/TTS bridge events, updating live transcript text, RMS
  /// meters, auto-submission on final STT result, and TTS queue completion.
  void _handleSpeechEvent(SpeechBridgeEvent event) {
    if (_disposed) return;
    switch (event.type) {
      case SpeechBridgeEventType.listeningStarted:
        _isVoiceListening = true;
        _notify();
        break;
      case SpeechBridgeEventType.partialResult:
        final text = event.text ?? '';
        if (text.isNotEmpty) {
          prompt.value = md.TextEditingValue(
            text: text,
            selection: md.TextSelection.collapsed(offset: text.length),
          );
          _notify();
        }
        break;
      case SpeechBridgeEventType.finalResult:
        _isVoiceListening = false;
        _voiceRmsDb = 0.0;
        final trimmed = (event.text ?? '').trim();
        if (trimmed.isNotEmpty) {
          prompt.value = md.TextEditingValue(
            text: trimmed,
            selection: md.TextSelection.collapsed(offset: trimmed.length),
          );
          _notify();
          if (!isLoading &&
              !isGenerating &&
              !isContinuing &&
              !_isSynthesizing &&
              !_activeToolHandling) {
            unawaited(generateStream(submittedViaVoice: true));
          }
        } else {
          _notify();
        }
        break;
      case SpeechBridgeEventType.rmsChanged:
        if (_isVoiceListening && event.rmsDb != null) {
          _voiceRmsDb = event.rmsDb!;
          _notify();
        }
        break;
      case SpeechBridgeEventType.listeningStopped:
        if (_isVoiceListening) {
          _isVoiceListening = false;
          _voiceRmsDb = 0.0;
          _notify();
        }
        break;
      case SpeechBridgeEventType.listeningError:
        _isVoiceListening = false;
        _voiceRmsDb = 0.0;
        unawaited(
          log(
            "speech",
            "warning",
            "STT error: ${event.error ?? 'unknown'}",
            sendRemote: false,
          ),
        );
        _notify();
        break;
      case SpeechBridgeEventType.ttsStart:
        _isVoiceSpeaking = true;
        _speakingMessageIndex ??= -1;
        _notify();
        break;
      case SpeechBridgeEventType.ttsDone:
        final hasQueueInfo =
            event.raw.containsKey('queueEmpty') ||
            event.raw.containsKey('isFinal');
        if (hasQueueInfo) {
          final isDone =
              event.raw['queueEmpty'] == true || event.raw['isFinal'] == true;
          if (!isDone) break;
          _pendingTtsUtterances = 0;
        } else if (event.raw.containsKey('utteranceId')) {
          if (_pendingTtsUtterances > 0) _pendingTtsUtterances--;
        } else {
          _pendingTtsUtterances = 0;
        }
        if (_pendingTtsUtterances <= 0) {
          _pendingTtsUtterances = 0;
          _isVoiceSpeaking = false;
          _speakingMessageIndex = null;
          _notify();
        }
        break;
      case SpeechBridgeEventType.ttsError:
        _pendingTtsUtterances = 0;
        _isVoiceSpeaking = false;
        _speakingMessageIndex = null;
        unawaited(
          log(
            "speech",
            "warning",
            "TTS error: ${event.error ?? 'unknown'}",
            sendRemote: false,
          ),
        );
        _notify();
        break;
      case SpeechBridgeEventType.unknown:
        break;
    }
  }

  /// Toggles microphone voice input, requesting mic permission and stopping
  /// active TTS playback before starting STT.
  Future<void> _toggleVoiceInputImpl() async {
    if (_disposed) return;
    if (_isVoiceListening) {
      await stopVoiceInput();
      return;
    }
    if (!_isSpeechAvailable) {
      await refreshSpeechAvailability();
      if (!_isSpeechAvailable || _disposed) return;
    }
    if (_isVoiceSpeaking) {
      await stopSpeaking();
      if (_disposed) return;
    }
    bool granted = await _speechBridge.hasMicPermission();
    if (!granted) {
      granted = await _speechBridge.requestMicPermission();
    }
    if (!granted || _disposed) return;
    _ensureSpeechEventSubscription();
    _voiceRmsDb = 0.0;
    final locale = dict.locale.isNotEmpty ? dict.locale : null;
    final started = await _speechBridge.startListening(locale: locale);
    if (_disposed) return;
    _isVoiceListening = started;
    _notify();
  }

  Future<void> _stopVoiceInputImpl() async {
    if (!_isVoiceListening) return;
    _isVoiceListening = false;
    _voiceRmsDb = 0.0;
    _notify();
    await _speechBridge.stopListening();
  }

  Future<void> _cancelVoiceInputImpl() async {
    final wasListening = _isVoiceListening;
    _isVoiceListening = false;
    _voiceRmsDb = 0.0;
    if (wasListening) {
      _notify();
    }
    await _speechBridge.cancelListening();
  }

  /// Speaks `rawText` sentence-by-sentence via `_speechBridge`, sanitizing
  /// markdown and cancelling any prior TTS queue.
  Future<void> _speakMessageImpl(String rawText, {int? messageIndex}) async {
    if (_disposed) return;
    if (!_isSpeechAvailable) {
      await refreshSpeechAvailability();
      if (!_isSpeechAvailable || _disposed) return;
    }
    final sanitized = SpeechBridgeService.sanitizeForSpeech(rawText);
    if (sanitized.isEmpty) return;

    await stopSpeaking();
    if (_disposed) return;
    _ensureSpeechEventSubscription();

    final split = SpeechBridgeService.splitCompletedSentences(sanitized);
    final chunks = <String>[
      ...split.sentences,
      if (split.remainder.trim().isNotEmpty) split.remainder.trim(),
    ];
    if (chunks.isEmpty) return;

    _spokenSentenceCount = 0;
    final targetIndex = messageIndex ?? -1;
    for (final chunk in chunks) {
      _enqueueVoiceSentence(chunk, messageIndex: targetIndex);
    }
    await _ttsSpeakChain;
  }

  /// Stops active TTS playback, invalidates queued utterances via
  /// `_ttsGenerationId`, and mutes TTS for the remainder of a voice turn.
  Future<void> _stopSpeakingImpl() async {
    _ttsGenerationId++;
    if (_currentTurnSubmittedViaVoice) {
      _voiceTtsMutedForTurn = true;
    }
    final wasSpeaking = _isVoiceSpeaking ||
        _speakingMessageIndex != null ||
        _pendingTtsUtterances > 0;
    _isVoiceSpeaking = false;
    _speakingMessageIndex = null;
    _pendingTtsUtterances = 0;
    if (wasSpeaking && !_disposed) {
      _notify();
    }
    await _speechBridge.stopSpeaking();
  }

  /// Opens the platform Speech Services settings screen.
  Future<void> openSpeechServicesApp() async {
    await _speechBridge.openSpeechSettings();
  }

  /// Serializes a single sentence onto `_ttsSpeakChain`, guarding against
  /// stale utterances after `_stopSpeakingImpl` increments `_ttsGenerationId`.
  void _enqueueVoiceSentence(
    String rawSentence, {
    int? messageIndex,
    String? queueMode,
    bool alreadySanitized = false,
  }) {
    if (_disposed || !_isSpeechAvailable) return;
    final sanitized = alreadySanitized
        ? rawSentence.trim()
        : SpeechBridgeService.sanitizeForSpeech(rawSentence);
    if (sanitized.isEmpty) return;

    final int myTtsGenId = _ttsGenerationId;
    final String effectiveQueueMode =
        queueMode ?? (_spokenSentenceCount == 0 ? 'flush' : 'add');
    _spokenSentenceCount++;
    _pendingTtsUtterances++;
    _isVoiceSpeaking = true;
    _speakingMessageIndex = messageIndex ?? (_speakingMessageIndex ?? -1);
    _notify();

    final locale = dict.locale.isNotEmpty ? dict.locale : null;
    _ttsSpeakChain = _ttsSpeakChain.then((_) async {
      if (_disposed || myTtsGenId != _ttsGenerationId) return;
      final ok = await _speechBridge.speakText(
        sanitized,
        queueMode: effectiveQueueMode,
        locale: locale,
      );
      if (_disposed || myTtsGenId != _ttsGenerationId) return;
      if (!ok) {
        if (_pendingTtsUtterances > 0) _pendingTtsUtterances--;
        if (_pendingTtsUtterances <= 0) {
          _pendingTtsUtterances = 0;
          _isVoiceSpeaking = false;
          _speakingMessageIndex = null;
          _notify();
        }
      }
    });
  }


  /// Feeds incremental streaming response text into `_streamingTtsChunker`
  /// and queues completed prose sentences for low-latency voice playback.
  void _feedVoiceStreamIncremental(
    String currentText, {
    bool isThoughtStreaming = false,
  }) {
    if (!_currentTurnSubmittedViaVoice ||
        !_isSpeechAvailable ||
        _voiceTtsMutedForTurn ||
        _disposed ||
        isThoughtStreaming) {
      return;
    }
    if (_looksLikeNonProsePrefixOrToolDraft(currentText) ||
        _looksLikeInvalidToolJson(currentText) ||
        _extractCtrlToolCall(currentText) != null) {
      return;
    }
    final chunks = _streamingTtsChunker.takeReadyChunks(currentText);
    if (chunks.isEmpty) return;

    _ensureSpeechEventSubscription();
    for (final chunk in chunks) {
      _enqueueVoiceSentence(
        chunk.text,
        messageIndex: -1,
        queueMode: chunk.queueMode,
        alreadySanitized: true,
      );
    }
  }

  /// Flushes any remaining unspoken tail text to TTS when a voice turn ends.
  void _flushVoiceStreamFinal(String finalText) {
    if (!_currentTurnSubmittedViaVoice ||
        !_isSpeechAvailable ||
        _voiceTtsMutedForTurn ||
        _disposed) {
      return;
    }
    if (finalText.trim().isEmpty) return;
    if (_looksLikeNonProsePrefixOrToolDraft(finalText) ||
        _looksLikeInvalidToolJson(finalText) ||
        _extractCtrlToolCall(finalText) != null) {
      return;
    }
    final tail = _streamingTtsChunker.flushTail(finalText);
    if (tail == null) return;
    _ensureSpeechEventSubscription();
    _enqueueVoiceSentence(
      tail.text,
      messageIndex: -1,
      queueMode: tail.queueMode,
      alreadySanitized: true,
    );
  }

  /// Marks the most recent `count` chat context entries with `viaVoice: true`
  /// and persists the updated history to Hive.
  Future<void> _tagRecentContextMessagesViaVoice({required int count}) async {
    if (!_currentTurnSubmittedViaVoice ||
        chatData.context.isEmpty ||
        count <= 0) {
      return;
    }
    final int start =
        chatData.context.length > count ? chatData.context.length - count : 0;
    bool changed = false;
    for (int i = start; i < chatData.context.length; i++) {
      final entry = chatData.context[i];
      if (entry is Map) {
        entry["viaVoice"] = true;
        changed = true;
      }
    }
    if (!changed) return;
    if (_isVoiceSpeaking && _speakingMessageIndex == -1) {
      _speakingMessageIndex = chatData.context.length - 1;
    }
    if (chatData.currentChat != "testing" && Hive.isBoxOpen('paios_storage')) {
      final box = Hive.box('paios_storage');
      await box.put("context", jsonEncode(chatData.context));
      if (chatData.chats.containsKey(chatData.currentChat)) {
        chatData.chats[chatData.currentChat]!["history"] =
            jsonEncode(chatData.context).toString();
        await box.put("chats", jsonEncode(chatData.chats));
      }
    }
    _notify();
  }
}
