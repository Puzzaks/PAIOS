import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:geminilocal/controllers/paios_chat_controller.dart';
import 'package:geminilocal/pages/support/platform_bridge_stub.dart'
    if (dart.library.io) 'package:geminilocal/pages/support/platform_bridge_io.dart';
import 'package:geminilocal/services/chat_bubble_service.dart';
import 'package:geminilocal/services/cloud_handoff_service.dart';
import 'package:geminilocal/services/keyboard_shortcuts_service.dart';
import 'package:geminilocal/services/web_image_picker.dart';
import 'package:geminilocal/pages/support/paios_motion_blur.dart';
import 'package:geminilocal/pages/widgets/mcp_mention_strip.dart';
import 'package:geminilocal/pages/widgets/voice_status_pill.dart';
import 'package:m3x_ui/m3x_ui.dart' show M3xAdaptiveContentFrame;
import 'support/elements.dart';

/// Main conversation surface supporting standalone, split-pane (`embedded`), and Android Bubble modes.
///
/// Manages streaming message rendering, multimodal image attachments, voice I/O, and desktop shortcuts.
class ChatPage extends StatefulWidget {
  final bool embedded;
  final bool isBubble;
  final VoidCallback? onClose;
  final bool isSidebarCollapsed;
  final VoidCallback? onToggleSidebar;
  final VoidCallback? onOpenChatSettings;

  const ChatPage({
    super.key,
    this.embedded = false,
    this.isBubble = false,
    this.onClose,
    this.isSidebarCollapsed = false,
    this.onToggleSidebar,
    this.onOpenChatSettings,
  });

  @override
  ChatPageState createState() => ChatPageState();
}

class ChatPageState extends State<ChatPage> {
  text tWid = text();
  late final FocusNode _promptFocusNode;
  WebImageDropHandle? _webImageDropHandle;
  bool _isDraggingImage = false;
  double _lastBottomInset = 0.0;
  bool _keepBottomOnKeyboardOpen = true;

  /// Keeps the chat scrolled to the bottom when the soft keyboard opens if the user was already near the end.
  void _syncScrollWithKeyboard(
    PaiosChatController engine,
    double bottomInset,
  ) {
    if (bottomInset > _lastBottomInset) {
      if (_lastBottomInset <= 0.0) {
        final scroller = engine.scroller;
        _keepBottomOnKeyboardOpen = scroller.positions.length != 1 ||
            (scroller.position.maxScrollExtent - scroller.offset) <= 180.0;
      }
      if (_keepBottomOnKeyboardOpen) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (!mounted) return;
          final scroller = engine.scroller;
          if (scroller.positions.length == 1) {
            scroller.jumpTo(scroller.position.maxScrollExtent);
          }
        });
      }
    } else if (bottomInset <= 0.0 && _lastBottomInset > 0.0) {
      _keepBottomOnKeyboardOpen = true;
    }
    _lastBottomInset = bottomInset;
  }

  bool get _isDesktopPlatform =>
      defaultTargetPlatform == TargetPlatform.windows ||
      defaultTargetPlatform == TargetPlatform.macOS ||
      defaultTargetPlatform == TargetPlatform.linux;

  bool _isLlamaBackend(PaiosChatController engine) =>
      engine.backendState.isLlama;

  bool _isRemoteApiBackend(PaiosChatController engine) =>
      engine.backendState.isRemoteApi;

  bool _isLlamaActive(PaiosChatController engine) =>
      engine.backendState.isLlama && engine.backendState.isReady;

  bool _isRemoteApiActive(PaiosChatController engine) =>
      engine.backendState.isRemoteApi && engine.backendState.isReady;

  bool _isBackendUnavailable(PaiosChatController engine) {
    if (engine.isDemoMode) return false;
    return !engine.isBackendReady;
  }

  bool _supportsImageAttachment(PaiosChatController engine) =>
      engine.supportsImageAttachment;

  ChatEscapeBehavior _chatEscapeBehavior(PaiosChatController engine) {
    try {
      final dynamic behavior =
          (engine as dynamic).config.resolvedChatEscapeBehavior;
      if (behavior is ChatEscapeBehavior) {
        return behavior;
      }
    } catch (_) {}
    return ChatEscapeBehavior.stopGenerationFirst;
  }

  void _handleFocusComposer() {
    if (!mounted) return;
    if (!(ModalRoute.of(context)?.isCurrent ?? true)) return;
    _promptFocusNode.requestFocus();
  }

  @override
  void initState() {
    super.initState();
    _promptFocusNode = FocusNode(onKeyEvent: _handlePromptKeyEvent);
    PaiosShortcutDispatcher.instance.onFocusComposer = _handleFocusComposer;
    if (kIsWeb) {
      _webImageDropHandle = registerWebImageDropAndPaste(
        onImage: (PickedWebImage image) {
          if (!mounted) return;
          final engine = readChatController(context);
          final bool unavailable = _isBackendUnavailable(engine);
          if (unavailable ||
              engine.isLoading ||
              engine.isContinuing ||
              !_supportsImageAttachment(engine)) {
            return;
          }
          engine.pendingImageBytes = image.bytes;
          engine.pendingImageName = image.name;
        },
        onDragStateChanged: (bool isDragging) {
          if (!mounted) return;
          if (isDragging) {
            final engine = readChatController(context);
            if (!_supportsImageAttachment(engine)) {
              if (_isDraggingImage) {
                setState(() {
                  _isDraggingImage = false;
                });
              }
              return;
            }
          }
          if (_isDraggingImage == isDragging) return;
          setState(() {
            _isDraggingImage = isDragging;
          });
        },
      );
    }
  }

  @override
  void dispose() {
    if (PaiosShortcutDispatcher.instance.onFocusComposer ==
        _handleFocusComposer) {
      PaiosShortcutDispatcher.instance.onFocusComposer = null;
    }
    _webImageDropHandle?.dispose();
    _webImageDropHandle = null;
    _promptFocusNode.dispose();
    super.dispose();
  }

  /// Handles composer key bindings: Escape (stop/unfocus), Windows Ctrl+V image paste, and Enter/Ctrl+Enter submit.
  KeyEventResult _handlePromptKeyEvent(FocusNode node, KeyEvent event) {
    if (event is! KeyDownEvent) return KeyEventResult.ignored;
    if (!(ModalRoute.of(context)?.isCurrent ?? true)) {
      return KeyEventResult.ignored;
    }

    if (event.logicalKey == LogicalKeyboardKey.escape) {
      final engine = readChatController(context);
      final behavior = _chatEscapeBehavior(engine);
      if (behavior == ChatEscapeBehavior.stopGenerationFirst &&
          (engine.isLoading || engine.isContinuing)) {
        HapticFeedback.lightImpact();
        engine.cancelGeneration();
        return KeyEventResult.handled;
      }
      node.unfocus();
      return KeyEventResult.ignored;
    }

    if (!kIsWeb &&
        defaultTargetPlatform == TargetPlatform.windows &&
        event.logicalKey == LogicalKeyboardKey.keyV &&
        HardwareKeyboard.instance.isControlPressed &&
        !HardwareKeyboard.instance.isShiftPressed &&
        !HardwareKeyboard.instance.isAltPressed) {
      final engine = readChatController(context);
      final bool busy = engine.isLoading || engine.isContinuing;
      final bool unavailable = _isBackendUnavailable(engine);
      if (!busy && !unavailable && _supportsImageAttachment(engine)) {
        try {
          (engine as dynamic).pasteClipboardImageAttachment();
        } catch (_) {}
      }
      return KeyEventResult.ignored;
    }

    if (event.logicalKey != LogicalKeyboardKey.enter &&
        event.logicalKey != LogicalKeyboardKey.numpadEnter) {
      return KeyEventResult.ignored;
    }

    final bool isCtrl = HardwareKeyboard.instance.isControlPressed;
    final bool isMeta = HardwareKeyboard.instance.isMetaPressed;
    final bool isShift = HardwareKeyboard.instance.isShiftPressed;
    final bool isAlt = HardwareKeyboard.instance.isAltPressed;

    final bool isCtrlOrCmdEnter = (isCtrl || isMeta) && !isShift && !isAlt;
    final bool isBareDesktopEnter =
        _isDesktopPlatform && !isShift && !isAlt && !isCtrl && !isMeta;
    if (!isCtrlOrCmdEnter && !isBareDesktopEnter) {
      return KeyEventResult.ignored;
    }

    final engine = readChatController(context);
    final TextRange composing = engine.prompt.value.composing;
    if (composing.isValid && !composing.isCollapsed) {
      return KeyEventResult.ignored;
    }

    final bool busy = engine.isLoading || engine.isContinuing;
    final bool unavailable = _isBackendUnavailable(engine);
    if (busy || unavailable) {
      return KeyEventResult.handled;
    }

    if (engine.prompt.text.trim().isNotEmpty ||
        (_supportsImageAttachment(engine) &&
            engine.pendingImageBytes != null)) {
      HapticFeedback.lightImpact();
      engine.generateStream();
    }
    return KeyEventResult.handled;
  }

  void _cleanupDraftOnExit(PaiosChatController engine) {
    if (!engine.isLoading && !engine.isGenerating && !engine.isContinuing) {
      engine.prompt.clear();
      engine.pendingImageBytes = null;
      engine.pendingImageName = null;
    }
  }

  ({int processed, int total})? _activeLlamaPrefill(
    PaiosChatController engine,
  ) {
    if (!engine.isLoading) return null;
    if (!_isLlamaBackend(engine)) return null;
    try {
      final dynamic dyn = engine;
      final dynamic llama = dyn.llamaService;
      final int total = (llama?.prefillTotal as int?) ?? 0;
      if (total <= 0) return null;
      final int processed =
          ((llama?.prefillProcessed as int?) ?? 0).clamp(0, total);
      return (processed: processed, total: total);
    } catch (_) {
      return null;
    }
  }

  /// Builds the live status/telemetry helper line under the prompt composer (routing, prefill, or tok/s stats).
  String _buildComposerHelperText(PaiosChatController engine) {
    if ((engine.isLoading || engine.isGenerating) &&
        (engine.status.startsWith('Routing ') ||
            engine.status.startsWith('Calling ') ||
            engine.status.startsWith('Distilling '))) {
      return engine.status;
    }
    if (engine.isLoading && engine.responseText.isEmpty) {
      final prefill = _activeLlamaPrefill(engine);
      if (prefill != null) {
        return '${engine.dict.value('gguf_reading_prompt')} ${prefill.processed} / ${prefill.total}';
      }
    }
    if (engine.isLoading && engine.responseText.isNotEmpty) {
      final int totalMs = engine.cumulativeGenerationMs +
          (engine.responseGenerationTimeMs ?? 0);
      final int totalTokens =
          engine.cumulativeTokenCount + (engine.responseTokenCount ?? 0);
      return engine.dict
          .value("generating_hint")
          .replaceAll("%seconds%", (totalMs / 1000).toStringAsFixed(2))
          .replaceAll("%tokens%", totalTokens.toString())
          .replaceAll(
            "%tokenspersec%",
            totalMs > 0
                ? (totalTokens / (totalMs / 1000)).toStringAsFixed(2)
                : "0",
          );
    }
    if (engine.responseText.isEmpty) {
      return engine.dict.value("no_context_yet");
    }
    final int totalMs = engine.cumulativeGenerationMs +
        (engine.responseGenerationTimeMs ?? 0);
    final int totalTokens =
        engine.cumulativeTokenCount + (engine.responseTokenCount ?? 0);
    return engine.dict
        .value("generated_hint")
        .replaceAll("%seconds%", (totalMs / 1000).toStringAsFixed(2))
        .replaceAll("%tokens%", totalTokens.toString())
        .replaceAll(
          "%tokenspersec%",
          totalMs > 0
              ? (totalTokens / (totalMs / 1000)).toStringAsFixed(2)
              : "0",
        );
  }

  /// Builds the app bar leading button (hidden in bubble mode, sidebar toggle when embedded, back button otherwise).
  Widget? _buildAppBarLeading(
    BuildContext context,
    PaiosChatController engine,
  ) {
    if (widget.isBubble) {
      return null;
    }
    if (widget.embedded) {
      if (widget.onToggleSidebar == null) return null;
      return Padding(
        padding: const EdgeInsets.only(left: 5),
        child: IconButton(
          key: const ValueKey<String>('chat_toggle_sidebar_btn'),
          tooltip: widget.isSidebarCollapsed ? 'Show chat list' : 'Hide chat list',
          onPressed: widget.onToggleSidebar,
          icon: Transform.flip(
            flipX: true,
            child: Icon(
              widget.isSidebarCollapsed
                  ? Icons.view_sidebar_outlined
                  : Icons.view_sidebar_rounded,
            ),
          ),
        ),
      );
    }

    return Padding(
      padding: const EdgeInsets.only(left: 5),
      child: IconButton(
        tooltip: engine.dict.value('back'),
        onPressed: () {
          _cleanupDraftOnExit(engine);
          if (engine.currentChat == "testing") {
            engine.chats.remove("testing");
          }
          if (widget.onClose != null) {
            widget.onClose!();
          } else {
            if (!engine.isLoading &&
                !engine.isGenerating &&
                !engine.isContinuing) {
              engine.currentChat = "0";
              engine.context.clear();
              engine.contextSize = 0;
            }
            Navigator.pop(context);
          }
        },
        icon: const Icon(Icons.arrow_back_rounded),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final bool isCurrentRoute = ModalRoute.of(context)?.isCurrent ?? true;
    _promptFocusNode.canRequestFocus = isCurrentRoute;
    if (!isCurrentRoute && _promptFocusNode.hasFocus) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && !(ModalRoute.of(context)?.isCurrent ?? true)) {
          _promptFocusNode.unfocus();
        }
      });
    }
    final Widget pageContent = LayoutBuilder(
      builder: (BuildContext context, BoxConstraints constraints) {
        final bool isCompactHeight = constraints.maxHeight < 540;
        final engine = watchChatController(context);
        _syncScrollWithKeyboard(engine, MediaQuery.viewInsetsOf(context).bottom);
        final scheme = Theme.of(context).colorScheme;
        final textTheme = Theme.of(context).textTheme;
        final bool isLlamaBackend = _isLlamaBackend(engine);
        final bool isRemoteApiBackend = _isRemoteApiBackend(engine);
        final bool supportsImageAttachment = _supportsImageAttachment(engine);
        final bool isLlamaActive = _isLlamaActive(engine);
        final bool isRemoteApiActive = _isRemoteApiActive(engine);
        final bool isLlamaUnloaded =
            !engine.isDemoMode && isLlamaBackend && !isLlamaActive;
        final bool isRemoteApiUnconfigured =
            !engine.isDemoMode && isRemoteApiBackend && !isRemoteApiActive;
        final bool aiCoreUnavailable = _isBackendUnavailable(engine);
        final bool showStatusBanner = aiCoreUnavailable || engine.isError;
        final String currentChatTitle = () {
          final raw = engine.chats[engine.currentChat]?["name"]?.toString();
          if (raw == null || raw.isEmpty) {
            return engine.dict.value("new_chat");
          }
          if (raw == "Still loading") {
            return engine.dict.value("generating_title");
          }
          return raw;
        }();

        final bool isGenerating = engine.isLoading || engine.isContinuing;
        final ChatEscapeBehavior escapeBehavior = _chatEscapeBehavior(engine);

        return Actions(
          actions: <Type, Action<Intent>>{
            if (isGenerating &&
                isCurrentRoute &&
                escapeBehavior == ChatEscapeBehavior.stopGenerationFirst)
              DismissIntent: CallbackAction<DismissIntent>(
                onInvoke: (DismissIntent intent) {
                  HapticFeedback.lightImpact();
                  engine.cancelGeneration();
                  return null;
                },
              ),
          },
          child: Scaffold(
            backgroundColor:
                (widget.embedded && !widget.isBubble) ? Colors.transparent : null,
            appBar: AppBar(
              scrolledUnderElevation: 0,
              backgroundColor: (widget.embedded && !widget.isBubble)
                  ? Colors.transparent
                  : scheme.surface,
              surfaceTintColor: Colors.transparent,
              automaticallyImplyLeading: false,
              leading: _buildAppBarLeading(context, engine),
              title: Row(
                children: [
                  Flexible(
                    child: Text(
                      currentChatTitle,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                  if (engine.isDemoMode &&
                      (engine.modelInfo.isEmpty ||
                          engine.modelInfo["isDemoMode"] == true)) ...[
                    const SizedBox(width: 8),
                    Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 8,
                        vertical: 2,
                      ),
                      decoration: BoxDecoration(
                        color: scheme.tertiaryContainer,
                        borderRadius: BorderRadius.circular(10),
                      ),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Icon(
                            Icons.science_rounded,
                            size: 13,
                            color: scheme.onTertiaryContainer,
                          ),
                          const SizedBox(width: 4),
                          Text(
                            'Demo',
                            style: textTheme.labelSmall?.copyWith(
                              color: scheme.onTertiaryContainer,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ],
                ],
              ),
              actions: [
                if (widget.isBubble)
                  IconButton(
                    key: const ValueKey<String>('chat_bubble_open_in_app_btn'),
                    icon: const Icon(Icons.open_in_full_rounded),
                    tooltip: 'Open in PAIOS',
                    onPressed: () async {
                      HapticFeedback.lightImpact();
                      try {
                        await const MethodChannel('page.puzzak.paios/bubble')
                            .invokeMethod<void>('openInMainApp');
                      } catch (_) {}
                    },
                  ),
                if (ChatBubbleService.isSupported &&
                    !widget.embedded &&
                    !widget.isBubble &&
                    engine.currentChat != "testing")
                  IconButton(
                    key: const ValueKey<String>('chat_pop_out_bubble_btn'),
                    icon: const Icon(Icons.picture_in_picture_alt_rounded),
                    tooltip: engine.dict.value("bubble_pop_out_tooltip"),
                    onPressed: () async {
                      HapticFeedback.lightImpact();
                      final List<Map<String, dynamic>> recentMessages = engine
                          .context
                          .whereType<Map>()
                          .map((e) => Map<String, dynamic>.from(e))
                          .toList();
                      final res = await ChatBubbleService.popOutChatBubble(
                        chatId: engine.currentChat,
                        chatTitle: currentChatTitle,
                        recentMessages: recentMessages,
                      );
                      if (!context.mounted) return;
                      if (res.ok) {
                        ScaffoldMessenger.of(context).showSnackBar(
                          SnackBar(
                            content: Text(
                              engine.dict.value("bubble_popped_out"),
                            ),
                            behavior: SnackBarBehavior.floating,
                          ),
                        );
                      } else if (res.reason == 'permission_denied' ||
                          res.reason == 'bubbles_disabled') {
                        ScaffoldMessenger.of(context).showSnackBar(
                          SnackBar(
                            content: Text(
                              engine.dict.value("bubble_permission_needed"),
                            ),
                            behavior: SnackBarBehavior.floating,
                          ),
                        );
                      }
                    },
                  ),
                if (!widget.isBubble &&
                    supportsNativeSettingsPages &&
                    engine.currentChat != "testing")
                  IconButton(
                    key: const ValueKey<String>('chat_settings_btn'),
                    icon: const Icon(Icons.tune_rounded),
                    tooltip: engine.dict.value("chat_settings"),
                    onPressed: () {
                      engine.chats[engine.currentChat] =
                          engine.chats[engine.currentChat] ?? {};
                      if (widget.onOpenChatSettings != null) {
                        widget.onOpenChatSettings!();
                        return;
                      }
                      showChatSettingsSheet(
                        context,
                        chatId: engine.currentChat,
                      );
                    },
                  ),
              ],
              actionsPadding: const EdgeInsets.only(right: 10),
            ),
            body: Builder(
              builder: (context) {
                return Stack(
                  children: [
                    SafeArea(
                      top: false,
                      child: Column(
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    children: [
                      SizedBox(height: isCompactHeight ? 4 : 8),
                      Expanded(
                        child: Padding(
                          padding: EdgeInsets.symmetric(
                            horizontal: constraints.maxWidth >= 600 ? 16 : 12,
                          ),
                          child: Card(
                            margin: EdgeInsets.zero,
                            clipBehavior: Clip.hardEdge,
                            elevation: 0,
                            shape: const RoundedRectangleBorder(
                              borderRadius:
                                  BorderRadius.all(Radius.circular(30)),
                            ),
                            color: scheme.surfaceContainerLow,
                            child: SizedBox(
                              width: double.infinity,
                              height: double.infinity,
                              child: Stack(
                                children: [
                                  PaiosMotionBlur(
                                    child: SingleChildScrollView(
                                      controller: engine.scroller,
                                      scrollDirection: Axis.vertical,
                                      child: Padding(
                                        padding: const EdgeInsets.symmetric(
                                          vertical: 5,
                                          horizontal: 12.0,
                                        ),
                                        child: Center(
                                          child: ConstrainedBox(
                                            constraints: const BoxConstraints(
                                              maxWidth: 860,
                                            ),
                                            child: Column(
                                              crossAxisAlignment:
                                                  CrossAxisAlignment.end,
                                              children: [
                                            (engine.context.isEmpty &&
                                                    !engine.isLoading)
                                                ? Column(
                                                    mainAxisAlignment:
                                                        MainAxisAlignment
                                                            .spaceBetween,
                                                    crossAxisAlignment:
                                                        CrossAxisAlignment
                                                            .start,
                                                    children: [
                                                      Column(
                                                        children: tWid.chatlog(
                                                          conversation: [
                                                            {
                                                              "user": "User",
                                                              "message": engine
                                                                  .dict
                                                                  .value(
                                                                      "mock_user_1")
                                                            },
                                                            {
                                                              "user": "Gemini",
                                                              "message": engine
                                                                  .dict
                                                                  .value(
                                                                      "mock_gemini_1")
                                                            },
                                                            {
                                                              "user": "User",
                                                              "message": engine
                                                                  .dict
                                                                  .value(
                                                                      "mock_user_2")
                                                            },
                                                            {
                                                              "user": "Gemini",
                                                              "message": engine
                                                                  .dict
                                                                  .value(
                                                                      "mock_gemini_2")
                                                            },
                                                            {
                                                              "user": "User",
                                                              "message": engine
                                                                  .dict
                                                                  .value(
                                                                      "mock_user_3")
                                                            },
                                                            {
                                                              "user": "Gemini",
                                                              "message": engine
                                                                  .dict
                                                                  .value(
                                                                      "mock_gemini_3")
                                                            }
                                                          ],
                                                          context: context,
                                                          aiChunk: "",
                                                          lastUser: "",
                                                          dict: engine.dict,
                                                          isLoading: false,
                                                          assistantAuthor: engine
                                                              .assistantAuthorLabel,
                                                          userAuthor: engine
                                                              .dict
                                                              .value(
                                                                  "chat_author_you"),
                                                          isSpeechAvailable:
                                                              false,
                                                        ),
                                                      ),
                                                      text.infoShort(
                                                        title: engine.dict
                                                            .value("welcome"),
                                                        context: context,
                                                        subtitle: "",
                                                        action: () {},
                                                      ),
                                                    ],
                                                  )
                                                : Column(
                                                    children: engine.isLoading
                                                        ? [
                                                            ...tWid.chatlog(
                                                              conversation:
                                                                  engine
                                                                      .context,
                                                              context: context,
                                                              aiChunk: "",
                                                              aiThoughtChunk:
                                                                  "",
                                                              lastUser: engine
                                                                  .lastPrompt,
                                                              pendingUserImagePath:
                                                                  engine
                                                                      .lastImagePath,
                                                              dict: engine.dict,
                                                              isLoading: false,
                                                              isError: engine
                                                                  .isError,
                                                              isContinuing: engine
                                                                      .isContinuing &&
                                                                  engine
                                                                      .isLoading &&
                                                                  engine
                                                                      .responseText
                                                                      .isEmpty &&
                                                                  engine
                                                                      .lastPrompt
                                                                      .isEmpty,
                                                              assistantAuthor:
                                                                  engine
                                                                      .assistantAuthorLabel,
                                                              userAuthor: engine
                                                                  .dict
                                                                  .value(
                                                                      "chat_author_you"),
                                                              streamingMessageTime:
                                                                  engine
                                                                      .streamingMessageTime,
                                                              streamingUserMessageTime:
                                                                  engine
                                                                      .streamingUserMessageTime,
                                                              isSpeechAvailable:
                                                                  engine
                                                                      .isSpeechAvailable,
                                                              isVoiceSpeaking:
                                                                  engine
                                                                      .isVoiceSpeaking,
                                                              speakingMessageIndex:
                                                                  engine
                                                                      .speakingMessageIndex,
                                                              onSpeakMessage: (
                                                                rawText,
                                                                idx,
                                                              ) =>
                                                                  engine
                                                                      .speakMessage(
                                                                rawText,
                                                                messageIndex:
                                                                    idx,
                                                              ),
                                                              onStopSpeaking:
                                                                  () => engine
                                                                      .stopSpeaking(),
                                                            ),
                                                            ValueListenableBuilder<
                                                                int>(
                                                              valueListenable:
                                                                  engine
                                                                      .streamTick,
                                                              builder: (
                                                                context,
                                                                _,
                                                                __,
                                                              ) {
                                                                final activeWidgets =
                                                                    tWid
                                                                        .chatlog(
                                                                  conversation:
                                                                      const [],
                                                                  context:
                                                                      context,
                                                                  aiChunk: engine
                                                                      .responseText,
                                                                  aiThoughtChunk:
                                                                      engine
                                                                          .currentThoughtChunk,
                                                                  lastUser: "",
                                                                  dict: engine
                                                                      .dict,
                                                                  isLoading:
                                                                      engine
                                                                          .isLoading,
                                                                  isError: engine
                                                                      .isError,
                                                                  isContinuing:
                                                                      engine
                                                                              .isContinuing &&
                                                                          engine
                                                                              .isLoading,
                                                                  assistantAuthor:
                                                                      engine
                                                                          .assistantAuthorLabel,
                                                                  userAuthor: engine
                                                                      .dict
                                                                      .value(
                                                                          "chat_author_you"),
                                                                  streamingMessageTime:
                                                                      engine
                                                                          .streamingMessageTime,
                                                                  streamingUserMessageTime:
                                                                      engine
                                                                          .streamingUserMessageTime,
                                                                  isSpeechAvailable:
                                                                      engine
                                                                          .isSpeechAvailable,
                                                                  isVoiceSpeaking:
                                                                      engine
                                                                          .isVoiceSpeaking,
                                                                  speakingMessageIndex:
                                                                      engine
                                                                          .speakingMessageIndex,
                                                                  onSpeakMessage: (
                                                                    rawText,
                                                                    idx,
                                                                  ) =>
                                                                      engine
                                                                          .speakMessage(
                                                                    rawText,
                                                                    messageIndex:
                                                                        idx,
                                                                  ),
                                                                  onStopSpeaking:
                                                                      () => engine
                                                                          .stopSpeaking(),
                                                                );
                                                                if (activeWidgets
                                                                    .isEmpty) {
                                                                  return const SizedBox
                                                                      .shrink();
                                                                }
                                                                return Column(
                                                                  mainAxisSize:
                                                                      MainAxisSize
                                                                          .min,
                                                                  children:
                                                                      activeWidgets,
                                                                );
                                                              },
                                                            ),
                                                          ]
                                                        : [
                                                            ...tWid.chatlog(
                                                              conversation:
                                                                  engine
                                                                      .context,
                                                              context: context,
                                                              aiChunk: engine
                                                                  .responseText,
                                                              aiThoughtChunk: engine
                                                                  .currentThoughtChunk,
                                                              lastUser: engine
                                                                  .lastPrompt,
                                                              pendingUserImagePath:
                                                                  engine
                                                                      .lastImagePath,
                                                              dict: engine.dict,
                                                              isLoading: engine
                                                                  .isLoading,
                                                              isError: engine
                                                                  .isError,
                                                              isContinuing: engine
                                                                      .isContinuing &&
                                                                  engine
                                                                      .isLoading,
                                                              assistantAuthor:
                                                                  engine
                                                                      .assistantAuthorLabel,
                                                              userAuthor: engine
                                                                  .dict
                                                                  .value(
                                                                      "chat_author_you"),
                                                              streamingMessageTime:
                                                                  engine
                                                                      .streamingMessageTime,
                                                              streamingUserMessageTime:
                                                                  engine
                                                                      .streamingUserMessageTime,
                                                              isSpeechAvailable:
                                                                  engine
                                                                      .isSpeechAvailable,
                                                              isVoiceSpeaking:
                                                                  engine
                                                                      .isVoiceSpeaking,
                                                              speakingMessageIndex:
                                                                  engine
                                                                      .speakingMessageIndex,
                                                              onSpeakMessage: (
                                                                rawText,
                                                                idx,
                                                              ) =>
                                                                  engine
                                                                      .speakMessage(
                                                                rawText,
                                                                messageIndex:
                                                                    idx,
                                                              ),
                                                              onStopSpeaking:
                                                                  () => engine
                                                                      .stopSpeaking(),
                                                            ),
                                                          ],
                                                  ),
                                          ],
                                        ),
                                      ),
                                    ),
                                  ),
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                    ),
                  ),
                      M3xAdaptiveContentFrame(
                        maxWidth: 860,
                        compactPadding: EdgeInsets.zero,
                        mediumPadding:
                            const EdgeInsets.symmetric(horizontal: 4),
                        expandedPadding:
                            const EdgeInsets.symmetric(horizontal: 12),
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            if (supportsImageAttachment &&
                                engine.pendingImageBytes != null)
                              Padding(
                                padding:
                                    const EdgeInsets.fromLTRB(20, 6, 20, 0),
                                child: Card(
                                  elevation: 0,
                                  color: Theme.of(context)
                                      .colorScheme
                                      .surfaceContainerHigh,
                                  shape: RoundedRectangleBorder(
                                    borderRadius: BorderRadius.circular(16),
                                  ),
                                  child: Padding(
                                    padding: const EdgeInsets.symmetric(
                                      horizontal: 10,
                                      vertical: 8,
                                    ),
                                    child: Row(
                                      children: [
                                        ClipRRect(
                                          borderRadius:
                                              BorderRadius.circular(10),
                                          child: Image.memory(
                                            engine.pendingImageBytes!,
                                            width: 48,
                                            height: 48,
                                            cacheWidth: 144,
                                            cacheHeight: 144,
                                            fit: BoxFit.cover,
                                          ),
                                        ),
                                        const SizedBox(width: 12),
                                        Expanded(
                                          child: Column(
                                            crossAxisAlignment:
                                                CrossAxisAlignment.start,
                                            mainAxisSize: MainAxisSize.min,
                                            children: [
                                              Text(
                                                engine.pendingImageName ??
                                                    'image.jpg',
                                                maxLines: 1,
                                                overflow:
                                                    TextOverflow.ellipsis,
                                                style: const TextStyle(
                                                  fontWeight: FontWeight.bold,
                                                  fontSize: 13,
                                                ),
                                              ),
                                              const SizedBox(height: 4),
                                              Container(
                                                padding:
                                                    const EdgeInsets.symmetric(
                                                  horizontal: 8,
                                                  vertical: 2,
                                                ),
                                                decoration: BoxDecoration(
                                                  color: Theme.of(context)
                                                      .colorScheme
                                                      .primaryContainer,
                                                  borderRadius:
                                                      BorderRadius.circular(8),
                                                ),
                                                child: Text(
                                                  engine.downsampleImages
                                                      ? engine.dict.value(
                                                          "vision_fast_badge")
                                                      : engine.dict.value(
                                                          "vision_full_badge"),
                                                  style: TextStyle(
                                                    fontSize: 11,
                                                    fontWeight: FontWeight.w600,
                                                    color: Theme.of(context)
                                                        .colorScheme
                                                        .onPrimaryContainer,
                                                  ),
                                                ),
                                              ),
                                            ],
                                          ),
                                        ),
                                        IconButton(
                                          icon: const Icon(
                                            Icons.close_rounded,
                                            size: 20,
                                          ),
                                          tooltip: engine.dict
                                              .value("remove_image"),
                                          onPressed: () {
                                            HapticFeedback.lightImpact();
                                            engine.clearImageAttachment();
                                          },
                                        ),
                                      ],
                                    ),
                                  ),
                                ),
                              ),
                            if (showStatusBanner)
                              Padding(
                                padding: EdgeInsets.fromLTRB(
                                  16,
                                  isCompactHeight ? 4 : 8,
                                  16,
                                  0,
                                ),
                                child: Card(
                                  elevation: 0,
                                  color: scheme.errorContainer,
                                  shape: RoundedRectangleBorder(
                                    borderRadius: BorderRadius.circular(20),
                                  ),
                                  clipBehavior: Clip.hardEdge,
                                  child: ConstrainedBox(
                                    constraints: BoxConstraints(
                                      maxHeight: isCompactHeight
                                          ? constraints.maxHeight * 0.28
                                          : double.infinity,
                                    ),
                                    child: SingleChildScrollView(
                                      padding: isCompactHeight
                                          ? const EdgeInsets.fromLTRB(
                                              12, 8, 12, 6)
                                          : const EdgeInsets.fromLTRB(
                                              16, 12, 16, 8),
                                      child: Column(
                                        crossAxisAlignment:
                                            CrossAxisAlignment.start,
                                        mainAxisSize: MainAxisSize.min,
                                        children: [
                                          Row(
                                            crossAxisAlignment:
                                                CrossAxisAlignment.start,
                                            children: [
                                              Icon(
                                                isLlamaUnloaded
                                                    ? Icons.memory_rounded
                                                    : isRemoteApiUnconfigured
                                                        ? Icons
                                                            .cloud_off_rounded
                                                        : aiCoreUnavailable
                                                            ? Icons
                                                                .phonelink_erase_rounded
                                                            : Icons
                                                                .error_outline_rounded,
                                                color: scheme.onErrorContainer,
                                                size: 22,
                                              ),
                                              const SizedBox(width: 10),
                                              Expanded(
                                                child: Column(
                                                  crossAxisAlignment:
                                                      CrossAxisAlignment.start,
                                                  children: [
                                                    Text(
                                                      isLlamaUnloaded
                                                          ? engine.dict.value(
                                                              "gguf_no_model_loaded")
                                                          : isRemoteApiUnconfigured
                                                              ? engine.dict.value(
                                                                  "chat_remote_api_unconfigured_title")
                                                              : aiCoreUnavailable
                                                                  ? engine.dict.value(
                                                                      "chat_aicore_unavailable_title")
                                                                  : engine.dict.value(
                                                                      "chat_error_title"),
                                                      style: textTheme
                                                          .titleSmall
                                                          ?.copyWith(
                                                        color: scheme
                                                            .onErrorContainer,
                                                        fontWeight:
                                                            FontWeight.bold,
                                                      ),
                                                    ),
                                                    const SizedBox(height: 2),
                                                    Text(
                                                      isLlamaUnloaded
                                                          ? engine.dict.value(
                                                              "chat_gguf_no_model_desc")
                                                          : isRemoteApiUnconfigured
                                                              ? engine.dict.value(
                                                                  "chat_remote_api_unconfigured_desc")
                                                              : aiCoreUnavailable
                                                                  ? engine.dict.value(
                                                                      "chat_aicore_unavailable_desc")
                                                                  : (engine.status
                                                                          .isNotEmpty
                                                                      ? engine
                                                                          .status
                                                                      : (_isRemoteApiActive(
                                                                                  engine) ||
                                                                              _isLlamaBackend(
                                                                                  engine)
                                                                          ? engine
                                                                              .dict
                                                                              .value(
                                                                                  "chat_error_title")
                                                                          : engine
                                                                              .dict
                                                                              .value(
                                                                                  "chat_aicore_unavailable_desc"))),
                                                      style: textTheme
                                                          .bodySmall
                                                          ?.copyWith(
                                                        color: scheme
                                                            .onErrorContainer,
                                                      ),
                                                    ),
                                                  ],
                                                ),
                                              ),
                                            ],
                                          ),
                                          SizedBox(
                                            height: isCompactHeight ? 2 : 6,
                                          ),
                                          Wrap(
                                            spacing: 6,
                                            runSpacing: 2,
                                            children: [
                                              if (engine.lastPrompt
                                                  .trim()
                                                  .isNotEmpty)
                                                FilledButton.tonalIcon(
                                                  key: const ValueKey<String>(
                                                    'chat_error_handoff_gemini_btn',
                                                  ),
                                                  style: FilledButton.styleFrom(
                                                    backgroundColor: scheme
                                                        .secondaryContainer,
                                                    foregroundColor: scheme
                                                        .onSecondaryContainer,
                                                    visualDensity:
                                                        VisualDensity.compact,
                                                    tapTargetSize:
                                                        MaterialTapTargetSize
                                                            .shrinkWrap,
                                                  ),
                                                  icon: const Icon(
                                                    Icons.auto_awesome_rounded,
                                                    size: 18,
                                                  ),
                                                  label: Text(
                                                    engine.dict.value(
                                                      "handoff_pill_label",
                                                    ),
                                                  ),
                                                  onPressed: () async {
                                                    HapticFeedback
                                                        .lightImpact();
                                                    final List<
                                                        Map<String,
                                                            dynamic>> priorTurns =
                                                        engine.context
                                                            .whereType<Map>()
                                                            .map(
                                                              (e) => Map<String,
                                                                      dynamic>.from(
                                                                  e),
                                                            )
                                                            .where((m) {
                                                      final sender =
                                                          (m['user'] ??
                                                                      m['sender'])
                                                                  ?.toString() ??
                                                              '';
                                                      final msg = m['message']
                                                              ?.toString()
                                                              .trim() ??
                                                          '';
                                                      return (sender ==
                                                                  'User' ||
                                                              sender ==
                                                                  'Gemini') &&
                                                          msg.isNotEmpty;
                                                    }).toList();
                                                    if (priorTurns.isNotEmpty &&
                                                        (priorTurns.last[
                                                                        'user'] ??
                                                                    priorTurns
                                                                            .last[
                                                                        'sender'])
                                                                ?.toString() ==
                                                            'User' &&
                                                        priorTurns
                                                                .last['message']
                                                                ?.toString()
                                                                .trim() ==
                                                            engine.lastPrompt
                                                                .trim()) {
                                                      priorTurns.removeLast();
                                                    }
                                                    final List<
                                                        Map<String,
                                                            dynamic>> recentPrior =
                                                        priorTurns.length > 4
                                                            ? priorTurns
                                                                .sublist(
                                                                priorTurns
                                                                        .length -
                                                                    4,
                                                              )
                                                            : priorTurns;
                                                    final String payload =
                                                        CloudHandoffService
                                                            .buildHandoffPayload(
                                                      userPrompt: engine
                                                          .lastPrompt
                                                          .trim(),
                                                      priorTurns: recentPrior,
                                                      aiFailureText: engine
                                                              .status
                                                              .trim()
                                                              .isNotEmpty
                                                          ? engine.status.trim()
                                                          : null,
                                                    );
                                                    final String outcome =
                                                        await CloudHandoffService
                                                            .handoffToGemini(
                                                      payload: payload,
                                                    );
                                                    if (!context.mounted) {
                                                      return;
                                                    }
                                                    await handleGeminiHandoffOutcome(
                                                      context: context,
                                                      dict: engine.dict,
                                                      outcome: outcome,
                                                      payload: payload,
                                                    );
                                                  },
                                                ),
                                              if (isLlamaUnloaded &&
                                                  supportsNativeSettingsPages)
                                                FilledButton.tonalIcon(
                                                  key: const ValueKey<String>(
                                                    'chat_open_gguf_settings_btn',
                                                  ),
                                                  style: FilledButton.styleFrom(
                                                    backgroundColor:
                                                        scheme.primaryContainer,
                                                    foregroundColor: scheme
                                                        .onPrimaryContainer,
                                                    visualDensity:
                                                        VisualDensity.compact,
                                                    tapTargetSize:
                                                        MaterialTapTargetSize
                                                            .shrinkWrap,
                                                  ),
                                                  icon: const Icon(
                                                    Icons.memory_rounded,
                                                    size: 18,
                                                  ),
                                                  label: Text(
                                                    engine.dict.value(
                                                      "settings_model_llama_title",
                                                    ),
                                                  ),
                                                  onPressed: () {
                                                    HapticFeedback.lightImpact();
                                                    openLlamaModelSettingsPage(
                                                      context,
                                                    );
                                                  },
                                                ),
                                              if (aiCoreUnavailable &&
                                                  !engine.isDemoMode)
                                                FilledButton.tonalIcon(
                                                  key: const ValueKey<String>(
                                                    'chat_try_demo_mode_btn',
                                                  ),
                                                  style: FilledButton.styleFrom(
                                                    backgroundColor:
                                                        scheme.primaryContainer,
                                                    foregroundColor: scheme
                                                        .onPrimaryContainer,
                                                    visualDensity:
                                                        VisualDensity.compact,
                                                    tapTargetSize:
                                                        MaterialTapTargetSize
                                                            .shrinkWrap,
                                                  ),
                                                  icon: const Icon(
                                                    Icons.science_rounded,
                                                    size: 18,
                                                  ),
                                                  label: const Text(
                                                    'Try Demo Mode',
                                                  ),
                                                  onPressed: () {
                                                    HapticFeedback.lightImpact();
                                                    engine.setDemoMode(true);
                                                  },
                                                ),
                                              if (!isLlamaUnloaded &&
                                                  !isRemoteApiUnconfigured)
                                                TextButton.icon(
                                                  style: TextButton.styleFrom(
                                                    foregroundColor:
                                                        scheme.onErrorContainer,
                                                    visualDensity:
                                                        VisualDensity.compact,
                                                    tapTargetSize:
                                                        MaterialTapTargetSize
                                                            .shrinkWrap,
                                                  ),
                                                  icon: const Icon(
                                                    Icons.refresh_rounded,
                                                    size: 18,
                                                  ),
                                                  label: Text(
                                                    engine.dict.value(
                                                      "btn_recheck_status",
                                                    ),
                                                  ),
                                                  onPressed: () {
                                                    HapticFeedback.lightImpact();
                                                    engine.modelDownloadLog
                                                        .clear();
                                                    engine.checkEngine();
                                                  },
                                                ),
                                              if (supportsNativeSettingsPages) ...[
                                                TextButton.icon(
                                                  style: TextButton.styleFrom(
                                                    foregroundColor:
                                                        scheme.onErrorContainer,
                                                    visualDensity:
                                                        VisualDensity.compact,
                                                    tapTargetSize:
                                                        MaterialTapTargetSize
                                                            .shrinkWrap,
                                                  ),
                                                  icon: const Icon(
                                                    Icons.bug_report_outlined,
                                                    size: 18,
                                                  ),
                                                  label: Text(
                                                    engine.dict.value(
                                                      "btn_open_diagnostics",
                                                    ),
                                                  ),
                                                  onPressed: () =>
                                                      openLogsPage(context),
                                                ),
                                                TextButton.icon(
                                                  style: TextButton.styleFrom(
                                                    foregroundColor:
                                                        scheme.onErrorContainer,
                                                    visualDensity:
                                                        VisualDensity.compact,
                                                    tapTargetSize:
                                                        MaterialTapTargetSize
                                                            .shrinkWrap,
                                                  ),
                                                  icon: const Icon(
                                                    Icons.settings_outlined,
                                                    size: 18,
                                                  ),
                                                  label: Text(
                                                    engine.dict
                                                        .value("settings"),
                                                  ),
                                                  onPressed: () =>
                                                      openSettingsPage(context),
                                                ),
                                              ],
                                            ],
                                          ),
                                        ],
                                      ),
                                    ),
                                  ),
                                ),
                              ),
                            VoiceStatusPill(
                              engine: engine,
                              isCompactHeight: isCompactHeight,
                            ),
                            McpMentionStrip(
                              engine: engine,
                              promptFocusNode: _promptFocusNode,
                              isCompactHeight: isCompactHeight,
                              aiCoreUnavailable: aiCoreUnavailable,
                            ),
                            Padding(
                              padding: isCompactHeight
                                  ? const EdgeInsets.symmetric(
                                      vertical: 4,
                                      horizontal: 16,
                                    )
                                  : const EdgeInsets.symmetric(
                                      vertical: 10,
                                      horizontal: 16,
                                    ),
                              child: TextField(
                                focusNode: _promptFocusNode,
                                controller: engine.prompt,
                                autofocus: !aiCoreUnavailable &&
                                    !widget.embedded &&
                                    isCurrentRoute,
                                onChanged: (change) {
                                  engine.scrollChatlog(
                                    const Duration(milliseconds: 250),
                                  );
                                },
                                onTap: aiCoreUnavailable
                                    ? null
                                    : () async {
                                        engine.scrollChatlog(
                                          const Duration(milliseconds: 250),
                                        );
                                        await Future.delayed(
                                          const Duration(milliseconds: 500),
                                        );
                                        engine.scrollChatlog(
                                          const Duration(milliseconds: 500),
                                        );
                                      },
                                readOnly: !isCurrentRoute || aiCoreUnavailable,
                                decoration: InputDecoration(
                                  isDense: true,
                                  contentPadding: !supportsImageAttachment
                                      ? const EdgeInsets.fromLTRB(16, 12, 8, 12)
                                      : null,
                                  prefixIcon: !supportsImageAttachment
                                      ? null
                                      : IconButton(
                                          icon: const Icon(
                                            Icons.add_photo_alternate_outlined,
                                            size: 24,
                                          ),
                                          tooltip:
                                              engine.dict.value("attach_image"),
                                          onPressed: (aiCoreUnavailable ||
                                                  engine.isLoading ||
                                                  engine.isContinuing)
                                              ? null
                                              : () {
                                                  HapticFeedback.lightImpact();
                                                  engine.pickImageAttachment();
                                                },
                                        ),
                                  suffixIcon: (engine.isLoading ||
                                          engine.isContinuing)
                                      ? IconButton(
                                          icon: const Icon(
                                            Icons.stop_rounded,
                                            size: 25,
                                          ),
                                          tooltip: engine.dict
                                              .value("cancel_generate"),
                                          onPressed: () {
                                            HapticFeedback.lightImpact();
                                            engine.cancelGeneration();
                                          },
                                        )
                                      : engine.isSpeechAvailable
                                          ? Row(
                                              mainAxisSize: MainAxisSize.min,
                                              children: [
                                                IconButton(
                                                  key: const ValueKey<String>(
                                                    'chat_voice_mic_btn',
                                                  ),
                                                  icon: Icon(
                                                    engine.isVoiceListening
                                                        ? Icons.mic_rounded
                                                        : Icons
                                                            .mic_none_rounded,
                                                    size: 24,
                                                    color:
                                                        engine.isVoiceListening
                                                            ? scheme.primary
                                                            : null,
                                                  ),
                                                  style: engine.isVoiceListening
                                                      ? IconButton.styleFrom(
                                                          backgroundColor: scheme
                                                              .primaryContainer,
                                                          foregroundColor: scheme
                                                              .onPrimaryContainer,
                                                        )
                                                      : null,
                                                  tooltip: engine
                                                          .isVoiceListening
                                                      ? engine.dict.value(
                                                          "voice_listening")
                                                      : engine.dict
                                                          .value("voice_input"),
                                                  onPressed: aiCoreUnavailable
                                                      ? null
                                                      : () {
                                                          HapticFeedback
                                                              .lightImpact();
                                                          engine
                                                              .toggleVoiceInput();
                                                        },
                                                ),
                                                IconButton(
                                                  icon: const Icon(
                                                    Icons.send_rounded,
                                                    size: 25,
                                                  ),
                                                  tooltip: engine.dict
                                                      .value("generate"),
                                                  onPressed: aiCoreUnavailable
                                                      ? null
                                                      : () {
                                                          HapticFeedback
                                                              .lightImpact();
                                                          engine
                                                              .generateStream();
                                                        },
                                                ),
                                              ],
                                            )
                                          : IconButton(
                                              icon: const Icon(
                                                Icons.send_rounded,
                                                size: 25,
                                              ),
                                              tooltip: engine.dict
                                                  .value("generate"),
                                              onPressed: aiCoreUnavailable
                                                  ? null
                                                  : () {
                                                      HapticFeedback
                                                          .lightImpact();
                                                      engine.generateStream();
                                                    },
                                            ),
                                  border: const OutlineInputBorder(
                                    borderRadius:
                                        BorderRadius.all(Radius.circular(20)),
                                  ),
                                  hintText: isLlamaUnloaded
                                      ? engine.dict
                                          .value("gguf_no_model_loaded")
                                      : isRemoteApiUnconfigured
                                          ? engine.dict.value(
                                              "chat_remote_api_unconfigured_title")
                                          : aiCoreUnavailable
                                              ? engine.dict.value(
                                                  "chat_composer_unavailable_hint")
                                              : engine.dict.value("prompt"),
                                  alignLabelWithHint: true,
                                  helper: ValueListenableBuilder<int>(
                                    valueListenable: engine.streamTick,
                                    builder: (context, _, __) {
                                      return Text(
                                        _buildComposerHelperText(engine),
                                        maxLines: 1,
                                        overflow: TextOverflow.ellipsis,
                                      );
                                    },
                                  ),
                                ),
                                maxLines: 3,
                                minLines: 1,
                              ),
                            ),
                          ],
                        ),
                      ),
                    ],
                  ),
                ),
                    if (kIsWeb && _isDraggingImage && supportsImageAttachment)
                      Positioned.fill(
                        child: IgnorePointer(
                          child: Padding(
                            padding: const EdgeInsets.all(12),
                            child: DecoratedBox(
                              decoration: BoxDecoration(
                                color: scheme.primaryContainer
                                    .withValues(alpha: 0.25),
                                borderRadius: BorderRadius.circular(28),
                                border: Border.all(
                                  color: scheme.primary,
                                  width: 2,
                                ),
                              ),
                              child: Center(
                                child: Material(
                                  color: scheme.primaryContainer,
                                  elevation: 2,
                                  borderRadius: BorderRadius.circular(24),
                                  child: Padding(
                                    padding: const EdgeInsets.symmetric(
                                      horizontal: 20,
                                      vertical: 12,
                                    ),
                                    child: Row(
                                      mainAxisSize: MainAxisSize.min,
                                      children: [
                                        Icon(
                                          Icons.add_photo_alternate_rounded,
                                          color: scheme.onPrimaryContainer,
                                          size: 22,
                                        ),
                                        const SizedBox(width: 10),
                                        Text(
                                          'Drop image to attach',
                                          style: textTheme.titleSmall?.copyWith(
                                            color: scheme.onPrimaryContainer,
                                            fontWeight: FontWeight.w600,
                                          ),
                                        ),
                                      ],
                                    ),
                                  ),
                                ),
                              ),
                            ),
                          ),
                        ),
                      ),
                  ],
                );
              },
            ),
          ),
        );
      },
    );

    if (widget.embedded || widget.onClose != null) {
      return pageContent;
    }

    return PopScope(
      canPop: true,
      onPopInvokedWithResult: (didPop, result) {
        if (!didPop || !mounted) return;
        final engine = readChatController(context);
        _cleanupDraftOnExit(engine);
        if (engine.currentChat == "testing") {
          engine.chats.remove("testing");
        }
        if (!engine.isLoading &&
            !engine.isGenerating &&
            !engine.isContinuing) {
          engine.currentChat = "0";
          engine.context.clear();
          engine.contextSize = 0;
        }
      },
      child: pageContent,
    );
  }
}
