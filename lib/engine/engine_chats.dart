part of '../engine.dart';

final RegExp _exportToolCallJsonRegex = RegExp(
  r'''["'](?:tool|method)["']\s*:|["']action["']\s*:\s*["']tool(?:_)?call["']''',
  caseSensitive: false,
);

bool _isRawToolCallMessageForExport(String text) {
  final trimmed = text.trim();
  if (!trimmed.startsWith('{') && !trimmed.startsWith('```')) return false;
  if (_exportToolCallJsonRegex.hasMatch(trimmed)) return true;
  return M3xToolCallParser.extract(trimmed) != null;
}

bool _isValidChatTitle(String? rawTitle) {
  if (rawTitle == null) return false;
  final trimmed = rawTitle.trim();
  if (trimmed.isEmpty) return false;
  final lower = trimmed.toLowerCase();
  if (lower == 'error' ||
      lower == 'loading...' ||
      lower == 'still loading') {
    return false;
  }
  if (lower.contains('<think') ||
      lower.contains('</think') ||
      lower.contains('<thought') ||
      lower.contains('</thought')) {
    return false;
  }
  final withoutTags = trimmed.replaceAll(RegExp(r'<[^>]+>'), '').trim();
  if (withoutTags.isEmpty) return false;
  return true;
}

/// Compacts long chat transcripts into a head + tail summary bounded to
/// `maxChars` so title-generation prompts stay within small-model budgets.
String _compactTitleInput(String input, {int maxChars = 600}) {
  final trimmed = input.trim();
  if (trimmed.length <= maxChars) return trimmed;
  final lines = trimmed
      .split('\n')
      .map((l) => l.trim())
      .where((l) => l.isNotEmpty)
      .toList();
  if (lines.length <= 1) {
    return Prompt.boundHeadAtBoundary(trimmed, maxChars);
  }
  final first = Prompt.boundHeadAtBoundary(lines.first, 200);
  final List<String> tail = <String>[];
  int used = first.length;
  final tailStart = lines.length > 3 ? lines.length - 3 : 1;
  for (int i = lines.length - 1; i >= tailStart; i--) {
    final part = Prompt.boundHeadAtBoundary(lines[i], 160);
    if (used + 1 + part.length > maxChars) break;
    tail.add(part);
    used += 1 + part.length;
  }
  if (tail.isEmpty) {
    return Prompt.boundHeadAtBoundary(trimmed, maxChars);
  }
  return '$first\n${tail.reversed.join('\n')}';
}

/// Chat selection, context persistence, export formatting, and title
/// generation helpers for `AIEngine`.
extension AIEngineChats on AIEngine {
  /// Switches the active chat to `chatId`, decoding its persisted history and
  /// stopping any active voice I/O; no-ops while a generation turn is busy.
  Future<void> _selectChatImpl(String chatId) async {
    if (_isTurnBusy) {
      return;
    }
    await stopSpeaking();
    if (_isVoiceListening) {
      await cancelVoiceInput();
    }
    _lastTurnSubmittedByVoice = false;
    _currentTurnSubmittedViaVoice = false;
    if (!isLoading && !isGenerating && !isContinuing && !_isSynthesizing) {
      prompt.text = "";
      responseText = "";
      _clearThoughtChunk();
      lastPrompt = "";
    }
    final chat = chats[chatId];
    if (chat is Map) {
      contextSize = int.tryParse(chat["tokens"]?.toString() ?? "0") ?? 0;
      final rawHistory = chat["history"];
      if (rawHistory is String && rawHistory.isNotEmpty) {
        try {
          final decoded = jsonDecode(rawHistory);
          context = decoded is List ? decoded : <dynamic>[];
        } catch (_) {
          context = <dynamic>[];
        }
      } else if (rawHistory is List) {
        context = List<dynamic>.from(rawHistory);
      } else {
        context = <dynamic>[];
      }
    }
    chatData.currentChat = chatId;
    _notify();
  }


  /// Formats the current conversation [context] into clean Markdown/text
  /// (`User:\n...\n\nPAIOS:\n...`), filtering out internal `System` entries
  /// and raw tool-call JSON turns.
  String formatConversationForExport() {
    final List<String> blocks = <String>[];
    for (final entry in context) {
      if (entry is! Map) continue;
      final role = entry['user']?.toString().trim() ?? '';
      final message = entry['message']?.toString().trim() ?? '';
      if (message.isEmpty) continue;
      if (role.toLowerCase() == 'system') continue;
      if (role == 'Gemini' && _isRawToolCallMessageForExport(message)) {
        continue;
      }
      final String label = switch (role) {
        'User' => 'User',
        'Gemini' => 'PAIOS',
        _ => role.isNotEmpty ? role : 'PAIOS',
      };
      blocks.add('$label:\n$message');
    }
    return blocks.join('\n\n');
  }

  /// Aggregates TTFT, total latency, token count, and tokens/sec across all
  /// continuation passes of the completed turn and resets per-turn counters.
  ({int? ttftMs, int? generationTimeMs, int? tokenCount, double? tokPerSec})
      _consumeTurnPerformanceStats({String? committedText}) {
    final bool usedLlama = isLlamaBackend || _activeTurnUsedLlama;
    final int stopwatchMs = _generationStopwatch.elapsedMilliseconds;
    final int responseGenMs = response.generationTimeMs?.toInt() ?? 0;
    final int llamaDoneGenMs =
        usedLlama ? (llamaService.lastDoneGenTimeMs ?? 0) : 0;

    final int totalMs;
    if (_continuationCount > 0 && cumulativeGenerationMs > 0) {
      final int lastPassMs = responseGenMs > 0
          ? responseGenMs
          : (llamaDoneGenMs > 0 ? llamaDoneGenMs : 0);
      totalMs = lastPassMs > 0
          ? (cumulativeGenerationMs + lastPassMs)
          : (stopwatchMs > 0 ? stopwatchMs : cumulativeGenerationMs);
    } else if (usedLlama && llamaDoneGenMs > 0) {
      totalMs = llamaDoneGenMs;
    } else if (responseGenMs > 0) {
      totalMs = responseGenMs;
    } else if (stopwatchMs > 0) {
      totalMs = stopwatchMs;
    } else {
      totalMs = cumulativeGenerationMs;
    }

    final int? respTokens =
        (response.tokenCount != null && response.tokenCount! > 0)
            ? response.tokenCount!.toInt()
            : null;
    final int? llamaTokens = usedLlama &&
            llamaService.lastDoneTokenCount != null &&
            llamaService.lastDoneTokenCount! > 0
        ? llamaService.lastDoneTokenCount!
        : null;

    int totalTokens = isDemoMode
        ? (cumulativeTokenCount > 0
            ? cumulativeTokenCount
            : (respTokens ?? 0))
        : (cumulativeTokenCount + (respTokens ?? llamaTokens ?? 0));

    if (totalTokens <= 0) {
      final String textForEstimate =
          (committedText != null && committedText.trim().isNotEmpty)
              ? committedText.trim()
              : (responseText.trim().isNotEmpty
                  ? responseText.trim()
                  : response.text.trim());
      if (textForEstimate.isNotEmpty) {
        totalTokens = (textForEstimate.length / 4).ceil().clamp(1, 1000000);
      }
    }

    final int? respTtft =
        (response.ttftMs != null && response.ttftMs! >= 0)
            ? response.ttftMs
            : null;
    final int? nativeLlamaTtft = usedLlama &&
            llamaService.lastDoneTtftMs != null &&
            llamaService.lastDoneTtftMs! >= 0
        ? llamaService.lastDoneTtftMs
        : null;
    final int? ttft = _continuationCount > 0
        ? (_firstTokenMs ?? respTtft ?? nativeLlamaTtft)
        : (respTtft ??
            (usedLlama
                ? (nativeLlamaTtft ?? _firstTokenMs)
                : (_firstTokenMs ?? nativeLlamaTtft)));
    _firstTokenMs = null;

    final double? respTps =
        (response.tokPerSec != null && response.tokPerSec! > 0)
            ? response.tokPerSec
            : null;
    final double? nativeLlamaTps = usedLlama &&
            llamaService.lastDoneTps != null &&
            llamaService.lastDoneTps! > 0
        ? llamaService.lastDoneTps
        : null;

    double? tokPerSec;
    if (_continuationCount == 0 && respTps != null) {
      tokPerSec = respTps;
    } else if (_continuationCount == 0 && nativeLlamaTps != null) {
      tokPerSec = nativeLlamaTps;
    } else if (totalTokens > 0 && totalMs > 0) {
      final int decodeMs =
          (ttft != null && totalMs > ttft) ? (totalMs - ttft) : totalMs;
      final int safeDecodeMs = decodeMs > 0 ? decodeMs : totalMs;
      if (safeDecodeMs > 0) {
        tokPerSec = totalTokens / (safeDecodeMs / 1000.0);
      }
    } else if (respTps != null) {
      tokPerSec = respTps;
    } else if (nativeLlamaTps != null) {
      tokPerSec = nativeLlamaTps;
    }

    _activeTurnUsedLlama = false;

    return (
      ttftMs: ttft,
      generationTimeMs: totalMs > 0 ? totalMs : null,
      tokenCount: totalTokens > 0 ? totalTokens : null,
      tokPerSec: tokPerSec,
    );
  }

  /// Appends `messagesToAppend` directly to `targetChatId` in Hive when the
  /// user switched away from the originating chat mid-generation.
  Future<bool> _commitToOriginatingChatIfSwitched({
    required String targetChatId,
    required List<Map<String, dynamic>> messagesToAppend,
  }) async {
    if (_disposed || !Hive.isBoxOpen('paios_storage')) return true;
    if (targetChatId.isEmpty ||
        targetChatId == '0' ||
        targetChatId == 'testing' ||
        chatData.currentChat == targetChatId) {
      return false;
    }
    final rawChat = chatData.chats[targetChatId];
    if (rawChat is! Map) return false;
    List<dynamic> history = <dynamic>[];
    final rawHistory = rawChat['history'];
    if (rawHistory is String && rawHistory.isNotEmpty) {
      try {
        final decoded = jsonDecode(rawHistory);
        if (decoded is List) {
          history = List<dynamic>.from(decoded);
        }
      } catch (_) {}
    } else if (rawHistory is List) {
      history = List<dynamic>.from(rawHistory);
    }
    int addedTokens = 0;
    for (final msg in messagesToAppend) {
      history.add(msg);
      final text = msg['message']?.toString() ?? '';
      if (text.isNotEmpty) {
        addedTokens += text.split(' ').length;
      }
    }
    final existingTokens =
        int.tryParse(rawChat['tokens']?.toString() ?? '0') ?? 0;
    rawChat['history'] = jsonEncode(history);
    rawChat['messageCount'] = history.length;
    rawChat['updated'] = DateTime.now().millisecondsSinceEpoch.toString();
    rawChat['tokens'] = (existingTokens + addedTokens).toString();
    await chatData.saveChats();
    _broadcastLocalServerChatUpdated(targetChatId);
    return true;
  }

  /// Saves the last exchange (user prompt + AI response) to Hive via ChatRepository.
  /// The response text lives on the engine; the repository handles everything else.
  Future<void> addToContext() async {
    final targetChatId = _activeTurnChatId ?? chatData.currentChat;
    _activeTurnChatId = null;
    final committedResponse = _sanitizeCommittedResponse(responseText);
    _flushVoiceStreamFinal(committedResponse);
    final rawUntrimmed = _lastRawUntrimmedText.isNotEmpty
        ? _lastRawUntrimmedText
        : committedResponse;
    _lastRawUntrimmedText = "";
    final trimmedThought = _sanitizeThoughtChunk(currentThoughtChunk).trim();
    final aiTime = streamingMessageTime ?? DateTime.now();
    final userTime = streamingUserMessageTime ?? aiTime;
    final perfStats =
        _consumeTurnPerformanceStats(committedText: committedResponse);
    final capturedPrompt = lastPrompt;
    final capturedImagePath = chatData.lastImagePath;
    final capturedImageDescription = chatData.lastImageDescription?.trim();
    responseText = "";
    _clearThoughtChunk();
    streamingMessageTime = null;
    streamingUserMessageTime = null;
    if (_disposed || !Hive.isBoxOpen('paios_storage')) {
      return;
    }
    final switchedCommitted = await _commitToOriginatingChatIfSwitched(
      targetChatId: targetChatId,
      messagesToAppend: <Map<String, dynamic>>[
        <String, dynamic>{
          'user': 'User',
          'time': userTime.millisecondsSinceEpoch.toString(),
          'message': capturedPrompt,
          if (capturedImagePath != null && capturedImagePath.isNotEmpty)
            'imagePath': capturedImagePath,
          if (capturedImageDescription != null &&
              capturedImageDescription.isNotEmpty)
            'imageDescription': capturedImageDescription,
          if (_currentTurnSubmittedViaVoice) 'viaVoice': true,
        },
        <String, dynamic>{
          'user': 'Gemini',
          if (assistantAuthorLabel.trim().isNotEmpty)
            'author': assistantAuthorLabel.trim(),
          'time': aiTime.millisecondsSinceEpoch.toString(),
          'message': committedResponse,
          if (trimmedThought.isNotEmpty) 'thoughtProcess': trimmedThought,
          if (perfStats.ttftMs != null) 'ttftMs': perfStats.ttftMs,
          if (perfStats.generationTimeMs != null)
            'generationTimeMs': perfStats.generationTimeMs,
          if (perfStats.tokenCount != null) 'tokenCount': perfStats.tokenCount,
          if (perfStats.tokPerSec != null) 'tokPerSec': perfStats.tokPerSec,
          if (_currentTurnSubmittedViaVoice) 'viaVoice': true,
        },
      ],
    );
    if (switchedCommitted) {
      lastPrompt = "";
      chatData.lastImagePath = null;
      chatData.lastImageDescription = null;
      _activeTurnTraceCollector?.complete(
        rawUntrimmedText: rawUntrimmed,
        committedText: committedResponse,
        chatKey: targetChatId,
        thoughtProcess: trimmedThought.isNotEmpty ? trimmedThought : null,
        totalTokens: perfStats.tokenCount ??
            (cumulativeTokenCount + (response.tokenCount?.toInt() ?? 0)),
        ttftMs: perfStats.ttftMs,
        tokPerSec: perfStats.tokPerSec,
      );
      return;
    }
    await chatData.addToContext(
      committedResponse,
      thoughtProcess: trimmedThought.isNotEmpty ? trimmedThought : null,
      author: assistantAuthorLabel,
      userTime: userTime,
      aiTime: aiTime,
      ttftMs: perfStats.ttftMs,
      generationTimeMs: perfStats.generationTimeMs,
      tokenCount: perfStats.tokenCount,
      tokPerSec: perfStats.tokPerSec,
    );
    if (_disposed) return;
    if (_currentTurnSubmittedViaVoice) {
      await _tagRecentContextMessagesViaVoice(count: 2);
    }
    _broadcastLocalServerChatUpdated(chatData.currentChat);
    _activeTurnTraceCollector?.complete(
      rawUntrimmedText: rawUntrimmed,
      committedText: committedResponse,
      chatKey: chatData.currentChat,
      thoughtProcess: trimmedThought.isNotEmpty ? trimmedThought : null,
      totalTokens: perfStats.tokenCount ??
          (cumulativeTokenCount + (response.tokenCount?.toInt() ?? 0)),
      ttftMs: perfStats.ttftMs,
      tokPerSec: perfStats.tokPerSec,
    );
  }

  /// Persists the current in-memory chats map to Hive via ChatRepository.
  Future<void> saveChats() async {
    if (_disposed || !Hive.isBoxOpen('paios_storage')) return;
    await chatData.saveChats();
    _broadcastLocalServerChatUpdated();
  }

  /// Removes a chat from Hive (no-op for sentinel IDs "0" / "testing").
  Future<void> deleteChat(String chatID) async {
    if (chatID == currentChat) {
      await stopSpeaking();
      if (_isVoiceListening) {
        await cancelVoiceInput();
      }
    }
    await chatData.deleteChat(chatID);
    _broadcastLocalServerChatUpdated(chatID);
  }


  /// Triggers background chat title generation once generation and synthesis are completely finished.
  void _checkAndTriggerTitle() {
    final currentChatId = chatData.currentChat;
    final chat = chatData.chats[currentChatId];
    if (chat != null && (chat["name"] == null || chat["name"] == "" || chat["name"] == "Still loading")) {
      unawaited(generateAndSaveChatTitle(currentChatId));
    }
  }


  /// Generates an AI title for [targetChatId] from its conversation history
  /// and persists it to Hive.
  Future<void> generateAndSaveChatTitle(String targetChatId) async {
    await regenerateChatTitle(targetChatId);
  }

  /// Regenerates a chat's title via isolated [generateInternalInference]
  /// without mutating [isLoading] or disturbing the active chat EventChannel.
  Future<String?> regenerateChatTitle(String chatId) async {
    try {
      if (_disposed) return null;
      final rawChat = chatData.chats[chatId];
      if (rawChat is! Map) return null;

      List<dynamic> messages = <dynamic>[];
      final rawHistory = rawChat['history'];
      if (rawHistory is String && rawHistory.trim().isNotEmpty) {
        try {
          final decoded = jsonDecode(rawHistory);
          if (decoded is List) {
            messages = decoded;
          }
        } catch (_) {}
      } else if (rawHistory is List) {
        messages = rawHistory;
      }
      if (messages.isEmpty && chatData.currentChat == chatId) {
        messages = chatData.context;
      }
      if (messages.isEmpty) return null;

      final buf = StringBuffer();
      for (final line in messages) {
        if (line is Map && line['message'] != null) {
          buf.write('\n - ${line['message']}');
        }
      }
      final composeConversation = buf.toString();
      if (composeConversation.trim().isEmpty) return null;

      final title = await generateChatTitle(composeConversation);
      if (_disposed) return null;
      final cleanTitle = title.trim();
      if (!_isValidChatTitle(cleanTitle)) return null;
      if (chatData.chats.containsKey(chatId)) {
        chatData.chats[chatId]!['name'] = cleanTitle;
        if (Hive.isBoxOpen('paios_storage')) {
          await chatData.saveChats();
        }
        _broadcastLocalServerChatUpdated(chatId);
        return cleanTitle;
      }
      return null;
    } catch (_) {
      return null;
    }
  }


  /// Generates a concise 3–5 word title for a conversation `input`.
  Future<String> generateChatTitle(String input) async {
    if (isDemoMode) {
      return PaiosDemoService.deriveTitleFromPrompt(input);
    }
    final boundedInput = _compactTitleInput(input);
    await log("model", "info", "Generating new chat title", sendRemote: false);
    return generateTitle("Task: Create a short, 3-5 word title for this conversation.\n"
        "Rules:\n"
        "1. DO NOT use full sentences.\n"
        "2. DO NOT use phrases like \"The conversation is about\" or \"Summary of\".\n"
        "3. Be extremely concise.\n"
        "4. The title MUST be in the same language as the conversation.\n"
        "5. The title MUST be about whole conversation if there is more than one message.\n"
        "6. The title MUST NOT contain ANY name of any conversation party like \"Gemini\", \"Gemini's\", \"User\" or \"User's\".\n"
        "Examples:\n"
        "Conversation: \"Hello, how are you?\"\n"
        "Title: Greeting\n\n"
        "Conversation: \"Привіт, як справи?\"\n"
        "Title: Привітання\n\n"
        "Conversation: \"Write a python script to sort a list\"\n"
        "Title: Python sorting script\n\n"
        "Conversation: \"Why is the sky blue?\"\n"
        "Title: Sky color explanation\n\n"
        "Conversation: \"I need help with my printer\"\n"
        "Title: Printer troubleshooting\n\n"
        "Conversation: \"sdlkfjsdf\"\n"
        "Title: Random characters\n\n"
        "Conversation: \n\"$boundedInput\"\n"
        "Title: ");
  }

  /// Generates a concise 3–5 word title describing a custom system prompt.
  Future<String> generatePromptTitle(String input) async {
    if (isDemoMode) {
      return PaiosDemoService.deriveTitleFromPrompt(input);
    }
    await log("model", "info", "Generating new prompt title", sendRemote: false);
    return generateTitle("Task: Create a short, 3-5 word title for this prompt.\n"
        "Rules:\n"
        "1. DO NOT use full sentences.\n"
        "2. DO NOT use phrases like \"The prompt is about\" or \"Summary of\".\n"
        "3. Be extremely concise.\n"
        "4. The title MUST be in the same language as the prompt.\n"
        "5. The title MUST be about whole prompt.\n"
        "6. The title MUST NOT contain ANY name of any party like \"Gemini\", \"Gemini's\", \"User\" or \"User's\".\n"
        "7. The title must not be a word-for-word representation for small prompts.\n"
        "8. If the prompt is empty, title it like \"Empty prompt\" or \"No prompt\" or in similar way.\n"
        "Examples:\n"
        "Prompt: \"Speak only in pirate language, do not break character\"\n"
        "Title: Pirate speak\n\n"
        "Prompt: \"Розмовляй як науковець\"\n"
        "Title: Науковець\n\n"
        "Prompt: \"Be a coding assistant, do not try to do anything but fix, optimize or refactor the code\"\n"
        "Title: Coding assistant\n\n"
        "Prompt: \"sdlkfjsdf\"\n"
        "Title: Bad prompt (gibberish)\n\n"
        "Prompt: \"\"\n"
        "Title: Empty prompt\n\n"
        "Prompt: \n\"$input\"\n"
        "Title: ");
  }

  /// Runs isolated internal inference to produce a single-line title,
  /// stripping thinking tags, markdown punctuation, and trailing noise.
  Future<String> generateTitle(String input) async {
    try {
      final raw = await _generateInternalInferenceActive(
        prompt: input,
        maxTokens: (isLlamaBackend || isRemoteApiBackend) ? 128 : 20,
        temperature: 0.7,
      );
      if (raw.trim().isEmpty) return "";
      final cleanedRaw = raw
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
      if (cleanedRaw.isEmpty) return "";
      final nonEmptyLines = cleanedRaw
          .split('\n')
          .map((line) => line.trim())
          .where((line) => line.isNotEmpty);
      if (nonEmptyLines.isEmpty) return "";
      String newTitle = nonEmptyLines.first;
      newTitle = newTitle
          .replaceFirst(RegExp(r'^\s*title\s*:\s*', caseSensitive: false), '')
          .replaceAll(RegExp(r'[*#_`]'), '')
          .trim()
          .replaceAll('.', '')
          .trim();
      if (newTitle.length > 40) {
        newTitle = "${newTitle.substring(0, 40)}...";
      }
      if (!_isValidChatTitle(newTitle)) return "";
      return newTitle;
    } catch (_) {
      return "";
    }
  }


  /// Resets the engine to a fresh unsaved chat (`"0"`) and clears voice and
  /// draft state without interrupting an active turn.
  void _startNewChatImpl() {
    unawaited(stopSpeaking());
    if (_isVoiceListening) {
      unawaited(cancelVoiceInput());
    }
    _lastTurnSubmittedByVoice = false;
    _currentTurnSubmittedViaVoice = false;
    _voiceTtsMutedForTurn = false;
    _streamingTtsChunker.reset();
    _spokenSentenceCount = 0;
    currentChat = "0";
    context.clear();
    contextSize = 0;
    if (!isLoading && !isGenerating && !isContinuing && !_isSynthesizing) {
      _clearTurnVisualMemory();
      prompt.clear();
      responseText = "";
      _clearThoughtChunk();
      lastPrompt = "";
      pendingImageBytes = null;
      pendingImageName = null;
      chatData.lastImagePath = null;
      chatData.lastImageDescription = null;
      streamingMessageTime = null;
      streamingUserMessageTime = null;
      isError = false;
      status = "";
    }
    _notify();
  }

  /// Clears the active chat's message history, voice state, and visual memory.
  Future<void> clearContext() async {
    unawaited(stopSpeaking());
    _lastTurnSubmittedByVoice = false;
    _currentTurnSubmittedViaVoice = false;
    _voiceTtsMutedForTurn = false;
    _streamingTtsChunker.reset();
    _spokenSentenceCount = 0;
    _clearTurnVisualMemory();
    await chatData.clearContext();
    responseText = "";
    _clearThoughtChunk();
    streamingMessageTime = null;
    streamingUserMessageTime = null;
  }

}
