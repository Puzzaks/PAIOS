part of '../elements.dart';

/// Legacy info-footer and chat-transcript widget builder (aliased as `TextPart`).
// ignore: camel_case_types
class text {
  /// Informational footer block with an info icon, body text, and optional underlined action link.
  static Widget info({
    required String title,
    required String subtitle,
    required VoidCallback action,
    required BuildContext context,
  }) {
    return Padding(
      padding: const EdgeInsets.only(
        bottom: 50,
        left: 20,
        right: 20,
        top: 10,
      ),
      child: SizedBox(
        width: double.infinity,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Icon(
              Icons.info_outline_rounded,
              color: Theme.of(context).colorScheme.onSurfaceVariant,
              size: 24,
            ),
            const SizedBox(height: 20),
            Text(
              title,
              style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                    color: Theme.of(context).colorScheme.onSurfaceVariant,
                  ),
            ),
            if (subtitle.isNotEmpty) const SizedBox(height: 5),
            if (subtitle.isNotEmpty)
              InkWell(
                onTap: action,
                child: Text(
                  subtitle,
                  style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                        color: Theme.of(context).colorScheme.onSurfaceVariant,
                        fontWeight: FontWeight.bold,
                        decoration: TextDecoration.underline,
                      ),
                ),
              ),
          ],
        ),
      ),
    );
  }

  /// Compact variant of `info` with zero bottom padding.
  static Widget infoShort({
    required String title,
    required String subtitle,
    required VoidCallback action,
    required BuildContext context,
  }) {
    return Padding(
      padding: const EdgeInsets.only(
        bottom: 0,
        left: 20,
        right: 20,
        top: 10,
      ),
      child: SizedBox(
        width: double.infinity,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Icon(
              Icons.info_outline_rounded,
              color: Theme.of(context).colorScheme.onSurfaceVariant,
              size: 24,
            ),
            const SizedBox(height: 20),
            Text(
              title,
              style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                    color: Theme.of(context).colorScheme.onSurfaceVariant,
                  ),
            ),
            if (subtitle.isNotEmpty) const SizedBox(height: 5),
            if (subtitle.isNotEmpty)
              InkWell(
                onTap: action,
                child: Text(
                  subtitle,
                  style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                        color: Theme.of(context).colorScheme.onSurfaceVariant,
                        fontWeight: FontWeight.bold,
                        decoration: TextDecoration.underline,
                      ),
                ),
              ),
          ],
        ),
      ),
    );
  }

  static Future<void> _copyUserMessageText(
    BuildContext context,
    String text, {
    Dictionary? dict,
  }) async {
    await Clipboard.setData(ClipboardData(text: text));
    HapticFeedback.selectionClick();
    if (!context.mounted) return;
    final ScaffoldMessengerState? messenger =
        ScaffoldMessenger.maybeOf(context);
    if (messenger == null) return;
    final String copiedLabel = dictOrDefault(
      dict,
      'local_server_copied',
      'Copied to clipboard',
    );
    messenger.hideCurrentSnackBar();
    messenger.showSnackBar(
      SnackBar(
        content: Text(copiedLabel),
        behavior: SnackBarBehavior.floating,
        duration: const Duration(seconds: 2),
      ),
    );
  }

  static Widget _buildUserMessageBubble({
    required ChatMessageBubble bubble,
    required String rawText,
    required String revealKey,
    required String copyButtonKey,
    required Dictionary? dict,
  }) {
    final Widget selectableBubble = SelectionArea(child: bubble);
    if (rawText.trim().isEmpty) {
      return selectableBubble;
    }
    return TapRevealAiMessage(
      key: ValueKey<String>(revealKey),
      bubble: selectableBubble,
      enableTapReveal: true,
      dict: dict,
      actionsBuilder: (ctx, isExpanded) {
        if (!isExpanded) return const SizedBox.shrink();
        final ColorScheme scheme = Theme.of(ctx).colorScheme;
        return Align(
          alignment: Alignment.centerRight,
          child: Padding(
            padding: const EdgeInsets.only(right: 6, top: 2, bottom: 2),
            child: IconButton(
              key: ValueKey<String>(copyButtonKey),
              icon: const Icon(Icons.copy_rounded),
              iconSize: 20,
              color: scheme.onSurfaceVariant,
              tooltip: dictOrDefault(
                dict,
                'chat_copy_response',
                'Copy',
              ),
              padding: const EdgeInsets.all(10),
              constraints: const BoxConstraints(minWidth: 44, minHeight: 44),
              style: IconButton.styleFrom(
                tapTargetSize: MaterialTapTargetSize.padded,
              ),
              onPressed: () => _copyUserMessageText(ctx, rawText, dict: dict),
            ),
          ),
        );
      },
    );
  }

  Widget userMessage(String text, BuildContext context, double width) {
    final ColorScheme scheme = Theme.of(context).colorScheme;
    final double contentWidth = (width - 40).clamp(0.0, double.infinity);
    return Padding(
      padding: const EdgeInsets.only(
        bottom: 50,
        left: 20,
        right: 20,
        top: 10,
      ),
      child: SizedBox(
        width: contentWidth,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Icon(
                  Icons.info_outline_rounded,
                  color: scheme.onSurfaceVariant,
                  size: 24,
                ),
                const Spacer(),
                if (text.trim().isNotEmpty)
                  IconButton(
                    icon: const Icon(Icons.copy_rounded),
                    iconSize: 20,
                    color: scheme.onSurfaceVariant,
                    tooltip: 'Copy',
                    padding: const EdgeInsets.all(8),
                    constraints: const BoxConstraints(
                      minWidth: 40,
                      minHeight: 40,
                    ),
                    onPressed: () => _copyUserMessageText(context, text),
                  ),
              ],
            ),
            const SizedBox(height: 12),
            SelectableText(
              text,
              style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                    color: scheme.onSurfaceVariant,
                  ),
            ),
          ],
        ),
      ),
    );
  }

  static final Map<String, bool> _existingImagePathCache = <String, bool>{};

  static bool _imagePathExists(String? path, {bool useCache = true}) {
    if (path == null || path.isEmpty) return false;
    if (useCache) {
      final cached = _existingImagePathCache[path];
      if (cached != null) return cached;
    }
    bool exists = false;
    try {
      exists = localFileExistsSync(path);
    } catch (_) {
      exists = false;
    }
    if (useCache || exists) {
      if (_existingImagePathCache.length >= 256) {
        _existingImagePathCache.clear();
      }
      _existingImagePathCache[path] = exists;
    }
    return exists;
  }

  static String _dictOrDefault(Dictionary? dict, String key, String fallback) =>
      dictOrDefault(dict, key, fallback);

  static bool _readControllerBool(
    PaiosChatController? controller,
    bool Function(dynamic target) reader,
    bool fallback,
  ) {
    if (controller == null) return fallback;
    try {
      final dynamic value = reader(controller);
      if (value is bool) return value;
    } catch (_) {}
    return fallback;
  }

  /// Builds the full list of user, assistant, thought-process, and tool-call bubbles for `conversation`
  /// plus any active streaming `aiChunk` / `aiThoughtChunk` and pending user message without duplicates.
  List<Widget> chatlog({
    required String aiChunk,
    String? aiThoughtChunk,
    required String lastUser,
    required List conversation,
    required BuildContext context,
    String? pendingUserImagePath,
    Dictionary? dict,
    bool isContinuing = false,
    bool? isLoading,
    bool? isError,
    String? assistantAuthor,
    String? userAuthor,
    DateTime? streamingMessageTime,
    DateTime? streamingUserMessageTime,
    bool? isSpeechAvailable,
    bool? isVoiceSpeaking,
    int? speakingMessageIndex,
    void Function(String rawText, int messageIndex)? onSpeakMessage,
    VoidCallback? onStopSpeaking,
    bool? showLiveThoughts,
    bool? showPerformanceStats,
  }) {
    final PaiosChatController? controller = maybeReadChatController(context);

    final bool effectiveShowLiveThoughts = showLiveThoughts ??
        _readControllerBool(controller, (d) => d.showLiveThoughts, true);
    final bool effectiveShowPerformanceStats =
        showPerformanceStats ?? (controller?.showPerformanceStats ?? false);

    final bool effectiveSpeechAvailable =
        isSpeechAvailable ?? (controller?.isSpeechAvailable ?? false);
    final bool effectiveIsVoiceSpeaking =
        isVoiceSpeaking ?? (controller?.isVoiceSpeaking ?? false);
    final int? effectiveSpeakingIndex =
        speakingMessageIndex ?? controller?.speakingMessageIndex;
    final void Function(String rawText, int messageIndex)? effectiveOnSpeak =
        onSpeakMessage ??
            (controller != null
                ? (String rawText, int idx) =>
                    controller.speakMessage(rawText, messageIndex: idx)
                : null);
    final VoidCallback? effectiveOnStopSpeaking = onStopSpeaking ??
        (controller != null ? () => controller.stopSpeaking() : null);

    final Dictionary? effectiveDict = dict ?? controller?.dict;
    final String effectiveThoughtChunk =
        aiThoughtChunk ?? (controller?.currentThoughtChunk ?? "");
    final bool effectiveIsLoading =
        isLoading ?? (controller?.isLoading ?? false);
    final bool effectiveIsError = isError ?? (controller?.isError ?? false);
    final String resolvedAssistantAuthor =
        (assistantAuthor != null && assistantAuthor.trim().isNotEmpty)
            ? assistantAuthor.trim()
            : (controller?.assistantAuthorLabel ?? 'Gemini Nano');
    final String resolvedUserAuthor =
        (userAuthor != null && userAuthor.trim().isNotEmpty)
            ? userAuthor.trim()
            : dictOrDefault(effectiveDict, 'chat_author_you', 'You');
    final DateTime? effectiveAiTime =
        streamingMessageTime ?? controller?.streamingMessageTime;
    final DateTime? effectiveUserTime =
        streamingUserMessageTime ?? controller?.streamingUserMessageTime;

    final String thinkingInProgressLabel = dictOrDefault(
      effectiveDict,
      'thinking_in_progress',
      'Thinking...',
    );
    final String thoughtProcessLabel = dictOrDefault(
      effectiveDict,
      'thought_process',
      'Thought process',
    );
    final String continuingLabel = dictOrDefault(
      effectiveDict,
      'model_continuing',
      'Continuing response…',
    );
    final MarkdownStyleSheet aiStyleSheet = buildAiMarkdownStyleSheet(context);

    final List<Widget> splits = [];
    final int lastUserIdx =
        conversation.lastIndexWhere((m) => senderOf(m) == "User");
    final int lastGeminiIdx =
        conversation.lastIndexWhere((m) => senderOf(m) == "Gemini");

    for (int i = 0; i < conversation.length; i++) {
      final rawLine = conversation[i];
      if (rawLine is! Map) continue;
      final String sender = senderOf(rawLine);

      if (sender == "System") {
        // System tool results are attached to the corresponding ToolCallBubble
        continue;
      }

      final ChatMessage parsed = ChatMessage.fromLegacyMap(rawLine);
      final bool isUser = parsed.isUser;
      final String rawMsg = parsed.message;
      final String effectiveAuthor =
          (parsed.author != null && parsed.author!.trim().isNotEmpty)
              ? parsed.author!.trim()
              : (isUser ? resolvedUserAuthor : resolvedAssistantAuthor);

      if (isUser) {
        bool hasLocalImage =
            parsed.imageBytes != null && parsed.imageBytes!.isNotEmpty;
        if (!hasLocalImage &&
            parsed.imagePath != null &&
            parsed.imagePath!.isNotEmpty) {
          hasLocalImage = _imagePathExists(parsed.imagePath);
        }
        final String? rawImageUrl = rawLine['imageUrl']?.toString().trim();
        final String? remoteBaseUrl = controller?.remoteBaseUrl;
        final String? resolvedImageUrl = (!hasLocalImage &&
                rawImageUrl != null &&
                rawImageUrl.isNotEmpty &&
                remoteBaseUrl != null &&
                remoteBaseUrl.isNotEmpty)
            ? (rawImageUrl.startsWith('http://') ||
                    rawImageUrl.startsWith('https://')
                ? rawImageUrl
                : '$remoteBaseUrl$rawImageUrl')
            : null;
        final bool hasValidImage = hasLocalImage || resolvedImageUrl != null;
        if (rawMsg.isNotEmpty || hasValidImage) {
          final ChatMessageBubble userBubble = ChatMessageBubble(
            showAvatar: false,
            message: parsed.copyWith(
              sender: sender.isNotEmpty ? sender : 'User',
              isUser: true,
              author: effectiveAuthor,
            ),
            customContent: resolvedImageUrl != null
                ? buildRemoteImageThumbnail(context, resolvedImageUrl)
                : null,
          );
          splits.add(
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 2),
              child: _buildUserMessageBubble(
                bubble: userBubble,
                rawText: rawMsg,
                revealKey: 'user_message_reveal_$i',
                copyButtonKey: 'copy_user_message_btn_$i',
                dict: effectiveDict,
              ),
            ),
          );
        }
        continue;
      }

      // Only skip trailing duplicate matching the streaming AI chunk
      if (i == lastGeminiIdx &&
          aiChunk.isNotEmpty &&
          (rawMsg == aiChunk || aiChunk.startsWith(rawMsg))) {
        continue;
      }

      final toolCall = rawMsg.isNotEmpty ? _extractToolCall(rawMsg) : null;
      if (toolCall != null) {
        String? toolResult;
        if (i + 1 < conversation.length) {
          final nextLine = conversation[i + 1];
          if (nextLine is Map && senderOf(nextLine) == "System") {
            final nextMsg = nextLine["message"]?.toString() ?? "";
            if (nextMsg.startsWith("[TOOL RESULT:")) {
              final match = RegExp(r'^\[TOOL RESULT:\s*([\s\S]*)\]$')
                  .firstMatch(nextMsg.trim());
              toolResult = match != null ? match.group(1) : nextMsg;
            } else {
              toolResult = nextMsg;
            }
          }
        }
        final String toolPreamble = extractToolCallPreamble(rawMsg);
        splits.add(
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 4),
            child: ChatMessageBubble(
              showAvatar: false,
              thoughtProcessLabel: thoughtProcessLabel,
              thinkingInProgressLabel: thinkingInProgressLabel,
              markdownStyleSheet: aiStyleSheet,
              message: parsed.copyWith(
                sender: sender.isNotEmpty ? sender : 'Gemini',
                isUser: false,
                author: effectiveAuthor,
                message: toolPreamble,
              ),
              customContent: ToolCallBubble(
                toolCall: toolCall,
                rawMessage: rawMsg,
                toolResult: toolResult,
                dict: effectiveDict,
                embeddedInBubble: true,
                isInProgress:
                    toolResult == null && i == conversation.length - 1,
              ),
            ),
          ),
        );
        continue;
      }

      String? effectiveThoughts = parsed.thoughts;
      String effectiveMessage = rawMsg;
      if (!parsed.hasThoughts && rawMsg.isNotEmpty) {
        final extracted = extractRetroactiveThoughts(rawMsg);
        if (extracted.thoughts != null || extracted.answer != rawMsg) {
          effectiveThoughts = extracted.thoughts;
          effectiveMessage = extracted.answer;
        }
      } else if (rawMsg.isNotEmpty) {
        effectiveMessage = stripLeakedControlTokens(rawMsg);
      }
      if (effectiveThoughts != null && effectiveThoughts.isNotEmpty) {
        effectiveThoughts = stripLeakedControlTokens(effectiveThoughts);
      }
      final bool hasEffectiveThoughts =
          effectiveThoughts != null && effectiveThoughts.trim().isNotEmpty;

      if (effectiveMessage.isNotEmpty || hasEffectiveThoughts) {
        final bool isActiveLastHistoryAi = isContinuing &&
            aiChunk.isEmpty &&
            lastUser.isEmpty &&
            i == lastGeminiIdx &&
            i > lastUserIdx;
        final bool hasAnswerText = effectiveMessage.trim().isNotEmpty;
        final bool isCompletedHistoryAi =
            !isActiveLastHistoryAi && (hasAnswerText || hasEffectiveThoughts);
        final bool showReadAloud =
            effectiveSpeechAvailable && !isActiveLastHistoryAi && hasAnswerText;
        final handoffContext = isCompletedHistoryAi
            ? extractTurnContextForHandoff(conversation, i, lastUser)
            : (userPrompt: '', priorTurns: const <Map<String, dynamic>>[]);
        final bool showHandoff =
            isCompletedHistoryAi && handoffContext.userPrompt.isNotEmpty;
        final bool isHistoryError = effectiveIsError &&
            aiChunk.isEmpty &&
            i == lastGeminiIdx &&
            i > lastUserIdx;
        final bool isSpeakingThis =
            effectiveIsVoiceSpeaking && effectiveSpeakingIndex == i;
        final String? perfStatsLabel =
            (effectiveShowPerformanceStats && isCompletedHistoryAi)
                ? formatPerfStatsLabel(rawLine)
                : null;
        final Widget bubble = ChatMessageBubble(
          showAvatar: false,
          thoughtProcessLabel: thoughtProcessLabel,
          thinkingInProgressLabel: thinkingInProgressLabel,
          markdownStyleSheet: aiStyleSheet,
          message: parsed.copyWith(
            sender: sender.isNotEmpty ? sender : 'Gemini',
            isUser: false,
            author: effectiveAuthor,
            message: effectiveMessage,
            thoughts: effectiveThoughts,
            isThinkingStreaming: false,
            isLoading: isActiveLastHistoryAi,
            loadingLabel: isActiveLastHistoryAi ? continuingLabel : null,
            clearLoadingLabel: !isActiveLastHistoryAi,
          ),
        );
        final String actionsAiText =
            hasAnswerText ? effectiveMessage : (effectiveThoughts ?? '');
        splits.add(
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 2),
            child: (isCompletedHistoryAi || showReadAloud || showHandoff)
                ? TapRevealAiMessage(
                    key: ValueKey<String>('ai_message_reveal_$i'),
                    bubble: bubble,
                    enableTapReveal: isCompletedHistoryAi || showHandoff,
                    dict: effectiveDict,
                    actionsBuilder: (ctx, isExpanded) => buildAiMessageActions(
                      context: ctx,
                      aiText: actionsAiText,
                      messageIndex: i,
                      dict: effectiveDict,
                      showReadAloud: showReadAloud,
                      isSpeakingThis: isSpeakingThis,
                      onSpeakMessage: effectiveOnSpeak,
                      onStopSpeaking: effectiveOnStopSpeaking,
                      userPrompt: handoffContext.userPrompt,
                      priorTurns: handoffContext.priorTurns,
                      isError: isHistoryError,
                      showSubtleHandoff: isExpanded,
                      perfStatsLabel: perfStatsLabel,
                    ),
                  )
                : bubble,
          ),
        );
      }
    }

    bool hasPendingImage = false;
    if (pendingUserImagePath != null && pendingUserImagePath.isNotEmpty) {
      hasPendingImage = _imagePathExists(pendingUserImagePath, useCache: false);
    }

    // Determine if the pending user prompt is already committed in the conversation list
    // (e.g., during tool execution / synthesis where _handleToolCall committed it prior to tool calls).
    bool isPendingUserCommitted = false;
    if (lastUser.isNotEmpty && lastUserIdx != -1) {
      final lastUserMsg =
          (conversation[lastUserIdx] as Map)["message"]?.toString() ?? "";
      if (lastUserMsg == lastUser) {
        final hasToolCallOrResult = conversation.sublist(lastUserIdx + 1).any(
              (m) =>
                  m is Map &&
                  (senderOf(m) == "System" ||
                      (senderOf(m) == "Gemini" &&
                          _extractToolCall(m["message"]?.toString() ?? "") !=
                              null)),
            );
        if (hasToolCallOrResult || lastUserIdx > lastGeminiIdx) {
          isPendingUserCommitted = true;
        }
      }
    }

    if ((lastUser.isNotEmpty || hasPendingImage) && !isPendingUserCommitted) {
      final ChatMessageBubble pendingUserBubble = ChatMessageBubble(
        showAvatar: false,
        message: ChatMessage(
          sender: 'User',
          author: resolvedUserAuthor,
          message: lastUser,
          isUser: true,
          timestamp: effectiveUserTime,
          imagePath: hasPendingImage ? pendingUserImagePath : null,
        ),
      );
      splits.add(
        Padding(
          padding: const EdgeInsets.symmetric(vertical: 2),
          child: _buildUserMessageBubble(
            bubble: pendingUserBubble,
            rawText: lastUser,
            revealKey: 'user_message_reveal_pending',
            copyButtonKey: 'copy_user_message_btn_pending',
            dict: effectiveDict,
          ),
        ),
      );
    }

    final String trimmedLiveThought = effectiveShowLiveThoughts
        ? stripLeakedControlTokens(effectiveThoughtChunk).trim()
        : '';
    final bool hasLiveThought = trimmedLiveThought.isNotEmpty;
    final bool hasAiChunk = aiChunk.isNotEmpty;
    final bool isWaitingInitial =
        effectiveIsLoading && !hasAiChunk && !isContinuing;
    final bool isActiveContinuing = isContinuing && (isLoading ?? true);
    final bool hasCommittedAiForContinuation = isContinuing &&
        !hasAiChunk &&
        lastUser.isEmpty &&
        lastGeminiIdx != -1 &&
        lastGeminiIdx > lastUserIdx;
    final bool shouldRenderActiveAiBubble = hasAiChunk ||
        hasLiveThought ||
        (isWaitingInitial && !hasCommittedAiForContinuation);

    if (shouldRenderActiveAiBubble) {
      final completeTool = hasAiChunk ? _extractToolCall(aiChunk) : null;
      if (hasAiChunk &&
          (completeTool != null || _looksLikeStreamingToolDraft(aiChunk))) {
        final streamingTool = completeTool ?? _extractPartialToolCall(aiChunk);
        final String streamingPreamble = extractToolCallPreamble(aiChunk);
        splits.add(
          Padding(
            key: const ValueKey<String>('active_ai_bubble'),
            padding: const EdgeInsets.symmetric(vertical: 4),
            child: ChatMessageBubble(
              showAvatar: false,
              thoughtProcessLabel: thoughtProcessLabel,
              thinkingInProgressLabel: thinkingInProgressLabel,
              markdownStyleSheet: aiStyleSheet,
              message: ChatMessage(
                sender: 'Gemini',
                author: resolvedAssistantAuthor,
                message: streamingPreamble,
                isUser: false,
                timestamp: effectiveAiTime,
                thoughts: hasLiveThought ? trimmedLiveThought : null,
                isThinkingStreaming: hasLiveThought && !hasAiChunk,
                isLoading: isActiveContinuing,
                loadingLabel: isActiveContinuing ? continuingLabel : null,
              ),
              customContent: ToolCallBubble(
                toolCall: streamingTool,
                rawMessage: aiChunk,
                toolResult: null,
                dict: effectiveDict,
                embeddedInBubble: true,
                isInProgress: true,
              ),
            ),
          ),
        );
      } else {
        final bool activeBubbleLoading =
            isWaitingInitial || isActiveContinuing;
        final bool isCompletedActiveBubble = !activeBubbleLoading &&
            !effectiveIsLoading &&
            hasAiChunk &&
            aiChunk.trim().isNotEmpty;
        final int activeMessageIndex = (lastGeminiIdx != -1 &&
                conversation[lastGeminiIdx] is Map &&
                ((conversation[lastGeminiIdx] as Map)['message']?.toString() ==
                        aiChunk ||
                    aiChunk.startsWith(
                        (conversation[lastGeminiIdx] as Map)['message']
                                ?.toString() ??
                            '')))
            ? lastGeminiIdx
            : conversation.length;
        final bool showActiveReadAloud =
            effectiveSpeechAvailable && isCompletedActiveBubble;
        final activeHandoffContext = isCompletedActiveBubble
            ? extractTurnContextForHandoff(
                conversation,
                activeMessageIndex,
                lastUser,
              )
            : (userPrompt: '', priorTurns: const <Map<String, dynamic>>[]);
        final bool showActiveHandoff = isCompletedActiveBubble &&
            activeHandoffContext.userPrompt.isNotEmpty;
        final bool isSpeakingActive = effectiveIsVoiceSpeaking &&
            effectiveSpeakingIndex == activeMessageIndex;
        final String? activePerfStatsLabel = (effectiveShowPerformanceStats &&
                isCompletedActiveBubble &&
                activeMessageIndex < conversation.length &&
                conversation[activeMessageIndex] is Map)
            ? formatPerfStatsLabel(conversation[activeMessageIndex] as Map)
            : null;
        final String displayAiChunk = stripLeakedControlTokens(aiChunk);
        final Widget activeBubble = ChatMessageBubble(
          showAvatar: false,
          thoughtProcessLabel: thoughtProcessLabel,
          thinkingInProgressLabel: thinkingInProgressLabel,
          markdownStyleSheet: aiStyleSheet,
          message: ChatMessage(
            sender: 'Gemini',
            author: resolvedAssistantAuthor,
            message: displayAiChunk,
            isUser: false,
            timestamp: effectiveAiTime,
            thoughts: hasLiveThought ? trimmedLiveThought : null,
            isThinkingStreaming: hasLiveThought && !hasAiChunk,
            isLoading: activeBubbleLoading,
            loadingLabel: isActiveContinuing ? continuingLabel : null,
          ),
        );
        splits.add(
          Padding(
            key: const ValueKey<String>('active_ai_bubble'),
            padding: const EdgeInsets.symmetric(vertical: 2),
            child: (isCompletedActiveBubble ||
                    showActiveReadAloud ||
                    showActiveHandoff)
                ? TapRevealAiMessage(
                    key: ValueKey<String>(
                      'ai_message_reveal_$activeMessageIndex',
                    ),
                    bubble: activeBubble,
                    enableTapReveal:
                        isCompletedActiveBubble || showActiveHandoff,
                    dict: effectiveDict,
                    actionsBuilder: (ctx, isExpanded) => buildAiMessageActions(
                      context: ctx,
                      aiText: displayAiChunk,
                      messageIndex: activeMessageIndex,
                      dict: effectiveDict,
                      showReadAloud: showActiveReadAloud,
                      isSpeakingThis: isSpeakingActive,
                      onSpeakMessage: effectiveOnSpeak,
                      onStopSpeaking: effectiveOnStopSpeaking,
                      userPrompt: activeHandoffContext.userPrompt,
                      priorTurns: activeHandoffContext.priorTurns,
                      isError: effectiveIsError,
                      showSubtleHandoff: isExpanded,
                      perfStatsLabel: activePerfStatsLabel,
                    ),
                  )
                : activeBubble,
          ),
        );
      }
    }
    return splits;
  }
}

typedef TextPart = text;
