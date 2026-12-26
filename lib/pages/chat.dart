import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:geminilocal/controllers/paios_chat_controller.dart';
import 'package:geminilocal/pages/support/platform_bridge_stub.dart'
    if (dart.library.io) 'package:geminilocal/pages/support/platform_bridge_io.dart';
import 'package:geminilocal/services/chat_bubble_service.dart';
import 'package:geminilocal/services/cloud_handoff_service.dart';
import 'package:geminilocal/services/web_image_picker.dart';
import 'package:geminilocal/pages/support/paios_motion_blur.dart';
import 'package:m3x_ui/m3x_ui.dart' show M3xAdaptiveContentFrame;
import 'support/elements.dart';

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

  @override
  void initState() {
    super.initState();
    _promptFocusNode = FocusNode(onKeyEvent: _handlePromptKeyEvent);
    if (kIsWeb) {
      _webImageDropHandle = registerWebImageDropAndPaste(
        onImage: (PickedWebImage image) {
          if (!mounted) return;
          final engine = readChatController(context);
          final bool unavailable =
              !engine.isAiCoreAvailable && !engine.isDemoMode;
          if (unavailable || engine.isLoading || engine.isContinuing) {
            return;
          }
          engine.pendingImageBytes = image.bytes;
          engine.pendingImageName = image.name;
        },
        onDragStateChanged: (bool isDragging) {
          if (!mounted || _isDraggingImage == isDragging) return;
          setState(() {
            _isDraggingImage = isDragging;
          });
        },
      );
    }
  }

  @override
  void dispose() {
    _webImageDropHandle?.dispose();
    _webImageDropHandle = null;
    _promptFocusNode.dispose();
    super.dispose();
  }

  KeyEventResult _handlePromptKeyEvent(FocusNode node, KeyEvent event) {
    if (!_isDesktopPlatform) return KeyEventResult.ignored;
    if (event is! KeyDownEvent) return KeyEventResult.ignored;
    if (event.logicalKey != LogicalKeyboardKey.enter &&
        event.logicalKey != LogicalKeyboardKey.numpadEnter) {
      return KeyEventResult.ignored;
    }
    if (HardwareKeyboard.instance.isShiftPressed) {
      return KeyEventResult.ignored;
    }
    final engine = readChatController(context);
    final bool busy = engine.isLoading || engine.isContinuing;
    final bool unavailable = !engine.isAiCoreAvailable && !engine.isDemoMode;
    if (busy || unavailable) {
      return KeyEventResult.handled;
    }
    if (engine.prompt.text.trim().isNotEmpty ||
        engine.pendingImageBytes != null) {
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

  static final RegExp _mentionTokenPattern = RegExp(r'(?:^|\s)@([^\s@]*)$');

  String _slugifyMentionToken(String raw) {
    return raw
        .trim()
        .toLowerCase()
        .replaceAll(RegExp(r'[^a-z0-9]+'), '-')
        .replaceAll(RegExp(r'^-+|-+$'), '');
  }

  void _insertMcpMention(
    PaiosChatController engine, {
    required int mentionStart,
    required int cursor,
    required ({String id, String name, String description}) server,
  }) {
    final String text = engine.prompt.text;
    if (mentionStart < 0 || cursor < mentionStart || cursor > text.length) {
      return;
    }
    final String trimmedName = server.name.trim();
    final String mentionHandle =
        trimmedName.isEmpty || RegExp(r'\s').hasMatch(trimmedName)
            ? server.id
            : trimmedName;
    final String insertion = '@$mentionHandle ';
    final String nextText = text.replaceRange(mentionStart, cursor, insertion);
    final int nextCursor = mentionStart + insertion.length;
    HapticFeedback.selectionClick();
    engine.prompt.value = TextEditingValue(
      text: nextText,
      selection: TextSelection.collapsed(offset: nextCursor),
    );
    if (!_promptFocusNode.hasFocus) {
      _promptFocusNode.requestFocus();
    }
  }

  Widget _buildMcpMentionStrip(
    BuildContext context,
    PaiosChatController engine,
    ColorScheme scheme,
    TextTheme textTheme,
    bool isCompactHeight,
    bool aiCoreUnavailable,
  ) {
    if (aiCoreUnavailable ||
        engine.isLoading ||
        engine.isGenerating ||
        engine.isContinuing) {
      return const SizedBox.shrink();
    }
    final List<({String id, String name, String description})> targets =
        engine.enabledMcpMentionTargets;
    if (targets.isEmpty) {
      return const SizedBox.shrink();
    }

    return ValueListenableBuilder<TextEditingValue>(
      valueListenable: engine.prompt,
      builder: (context, value, _) {
        final TextSelection selection = value.selection;
        if (!selection.isValid || !selection.isCollapsed) {
          return const SizedBox.shrink();
        }
        final int cursor = selection.baseOffset;
        final String text = value.text;
        if (cursor <= 0 || cursor > text.length) {
          return const SizedBox.shrink();
        }
        final String prefix = text.substring(0, cursor);
        final RegExpMatch? match = _mentionTokenPattern.firstMatch(prefix);
        if (match == null) {
          return const SizedBox.shrink();
        }

        final String query = match.group(1) ?? '';
        final int mentionStart = cursor - query.length - 1;
        if (mentionStart < 0 || text[mentionStart] != '@') {
          return const SizedBox.shrink();
        }

        final String normalizedQuery = query.toLowerCase();
        final String slugQuery = _slugifyMentionToken(query);
        final List<({String id, String name, String description})> matches =
            normalizedQuery.isEmpty
                ? targets
                : targets.where((server) {
                    final String idLower = server.id.toLowerCase();
                    final String nameLower = server.name.toLowerCase();
                    final String nameSlug = _slugifyMentionToken(server.name);
                    return idLower.contains(normalizedQuery) ||
                        nameLower.contains(normalizedQuery) ||
                        nameSlug.contains(normalizedQuery) ||
                        (slugQuery.isNotEmpty && nameSlug.contains(slugQuery));
                  }).toList(growable: false);

        if (matches.isEmpty) {
          return const SizedBox.shrink();
        }

        return Padding(
          padding: EdgeInsets.fromLTRB(
            16,
            isCompactHeight ? 2 : 4,
            16,
            0,
          ),
          child: Align(
            alignment: Alignment.centerLeft,
            child: SingleChildScrollView(
              key: const ValueKey<String>('chat_mcp_mention_strip'),
              scrollDirection: Axis.horizontal,
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  for (int i = 0; i < matches.length; i++) ...[
                    if (i > 0) const SizedBox(width: 8),
                    ActionChip(
                      key: ValueKey<String>(
                        'chat_mcp_mention_chip_${matches[i].id}',
                      ),
                      avatar: Icon(
                        Icons.hub_outlined,
                        size: 16,
                        color: scheme.onSecondaryContainer,
                      ),
                      label: Text('@${matches[i].name}'),
                      labelStyle: textTheme.labelMedium?.copyWith(
                        color: scheme.onSecondaryContainer,
                        fontWeight: FontWeight.w500,
                      ),
                      tooltip: matches[i].description.trim().isNotEmpty
                          ? matches[i].description
                          : null,
                      visualDensity: VisualDensity.compact,
                      materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
                      backgroundColor:
                          scheme.secondaryContainer.withValues(alpha: 0.65),
                      side: BorderSide(color: scheme.outlineVariant),
                      onPressed: () => _insertMcpMention(
                        engine,
                        mentionStart: mentionStart,
                        cursor: cursor,
                        server: matches[i],
                      ),
                    ),
                  ],
                ],
              ),
            ),
          ),
        );
      },
    );
  }

  ({int processed, int total})? _activeLlamaPrefill(
    PaiosChatController engine,
  ) {
    if (!engine.isLoading) return null;
    try {
      final dynamic dyn = engine;
      if (dyn.isLlamaBackend != true) return null;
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

  Widget _buildLlamaPrefillStrip(
    BuildContext context,
    PaiosChatController engine,
    ColorScheme scheme,
    TextTheme textTheme,
    bool isCompactHeight,
  ) {
    final prefill = _activeLlamaPrefill(engine);
    if (prefill == null) {
      return const SizedBox.shrink();
    }
    final double progress = (prefill.processed / prefill.total).clamp(0.0, 1.0);
    return Padding(
      padding: EdgeInsets.fromLTRB(
        isCompactHeight ? 16 : 20,
        isCompactHeight ? 4 : 6,
        isCompactHeight ? 16 : 20,
        0,
      ),
      child: Material(
        key: const ValueKey<String>('chat_llama_prefill_strip'),
        color: scheme.secondaryContainer.withValues(alpha: 0.7),
        borderRadius: BorderRadius.circular(14),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                children: [
                  Icon(
                    Icons.memory_rounded,
                    size: 15,
                    color: scheme.onSecondaryContainer,
                  ),
                  const SizedBox(width: 6),
                  Expanded(
                    child: Text(
                      '${engine.dict.value('gguf_reading_prompt')} ${prefill.processed} / ${prefill.total}',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: textTheme.labelMedium?.copyWith(
                        color: scheme.onSecondaryContainer,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 6),
              ClipRRect(
                borderRadius: BorderRadius.circular(6),
                child: LinearProgressIndicator(
                  value: progress,
                  minHeight: 4,
                  backgroundColor:
                      scheme.onSecondaryContainer.withValues(alpha: 0.14),
                  valueColor: AlwaysStoppedAnimation<Color>(scheme.primary),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildVoiceStatusPill(
    BuildContext context,
    PaiosChatController engine,
    ColorScheme scheme,
    TextTheme textTheme,
    bool isCompactHeight,
  ) {
    if (!engine.isSpeechAvailable ||
        (!engine.isVoiceListening && !engine.isVoiceSpeaking)) {
      return const SizedBox.shrink();
    }

    final bool listening = engine.isVoiceListening;
    final double normalizedRms =
        ((engine.voiceRmsDb + 2.0) / 12.0).clamp(0.18, 1.0);
    const List<double> barScales = <double>[0.45, 0.8, 1.0, 0.72, 0.5];

    return Padding(
      padding: EdgeInsets.fromLTRB(
        isCompactHeight ? 16 : 20,
        isCompactHeight ? 4 : 8,
        isCompactHeight ? 16 : 20,
        0,
      ),
      child: Material(
        key: ValueKey<String>(
          listening ? 'voice_listening_pill' : 'voice_speaking_pill',
        ),
        color: listening
            ? scheme.primaryContainer
            : scheme.secondaryContainer,
        borderRadius: BorderRadius.circular(20),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 6),
          child: Row(
            children: [
              if (listening) ...[
                Row(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.center,
                  children: [
                    for (final scale in barScales)
                      AnimatedContainer(
                        duration: const Duration(milliseconds: 90),
                        margin: const EdgeInsets.symmetric(horizontal: 1.5),
                        width: 3,
                        height: (6 + (16 * normalizedRms * scale))
                            .clamp(6.0, 22.0),
                        decoration: BoxDecoration(
                          color: scheme.onPrimaryContainer,
                          borderRadius: BorderRadius.circular(2),
                        ),
                      ),
                  ],
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: Text(
                    engine.dict.value('voice_listening'),
                    style: textTheme.labelLarge?.copyWith(
                      color: scheme.onPrimaryContainer,
                      fontWeight: FontWeight.w600,
                    ),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
                IconButton(
                  key: const ValueKey<String>('voice_cancel_btn'),
                  icon: Icon(
                    Icons.close_rounded,
                    size: 20,
                    color: scheme.onPrimaryContainer,
                  ),
                  tooltip: MaterialLocalizations.of(context).cancelButtonLabel,
                  visualDensity: VisualDensity.compact,
                  onPressed: () {
                    HapticFeedback.lightImpact();
                    engine.cancelVoiceInput();
                  },
                ),
                IconButton(
                  key: const ValueKey<String>('voice_stop_listening_btn'),
                  icon: Icon(
                    Icons.stop_circle_rounded,
                    size: 22,
                    color: scheme.onPrimaryContainer,
                  ),
                  tooltip: engine.dict.value('voice_input'),
                  visualDensity: VisualDensity.compact,
                  onPressed: () {
                    HapticFeedback.lightImpact();
                    engine.stopVoiceInput();
                  },
                ),
              ] else ...[
                Icon(
                  Icons.volume_up_rounded,
                  size: 20,
                  color: scheme.onSecondaryContainer,
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: Text(
                    engine.dict.value('voice_speaking'),
                    style: textTheme.labelLarge?.copyWith(
                      color: scheme.onSecondaryContainer,
                      fontWeight: FontWeight.w600,
                    ),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
                TextButton.icon(
                  key: const ValueKey<String>('voice_stop_speaking_pill_btn'),
                  style: TextButton.styleFrom(
                    foregroundColor: scheme.onSecondaryContainer,
                    visualDensity: VisualDensity.compact,
                    tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                  ),
                  icon: const Icon(Icons.stop_circle_rounded, size: 18),
                  label: Text(engine.dict.value('voice_stop_speaking')),
                  onPressed: () {
                    HapticFeedback.lightImpact();
                    engine.stopSpeaking();
                  },
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }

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
        final statusStr = engine.modelInfo["status"]?.toString().toLowerCase();
        final availableVal = engine.modelInfo["available"];
        final statusCodeVal = engine.modelInfo["statusCode"];
        final bool modelReportedUnavailable = engine.modelInfo.isNotEmpty &&
            (statusStr == "unavailable" ||
                availableVal == false ||
                availableVal?.toString().toLowerCase() == "false" ||
                statusCodeVal == 0 ||
                statusCodeVal?.toString() == "0");
        final bool isLlamaActive = () {
          if (kIsWeb) return false;
          try {
            final dynamic dyn = engine;
            if (dyn.isLlamaBackend == true) {
              final dynamic llama = dyn.llamaService;
              return llama.isModelLoaded == true ||
                  llama.isLoadingModel == true;
            }
          } catch (_) {}
          return false;
        }();
        final bool aiCoreUnavailable = !engine.isAiCoreAvailable ||
            (!isLlamaActive && modelReportedUnavailable);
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

        return Scaffold(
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
                      showChatSettingsSheet(context);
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
                            color: Theme.of(context).colorScheme.onPrimaryFixed,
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
                                                    children: [
                                                      ...tWid.chatlog(
                                                        conversation:
                                                            engine.context,
                                                        context: context,
                                                        aiChunk:
                                                            engine.responseText,
                                                        aiThoughtChunk: engine
                                                            .currentThoughtChunk,
                                                        lastUser:
                                                            engine.lastPrompt,
                                                        pendingUserImagePath:
                                                            engine.lastImagePath,
                                                        dict: engine.dict,
                                                        isLoading:
                                                            engine.isLoading,
                                                        isError:
                                                            engine.isError,
                                                        isContinuing: engine
                                                                .isContinuing &&
                                                            engine.isLoading,
                                                        assistantAuthor: engine
                                                            .assistantAuthorLabel,
                                                        userAuthor: engine.dict
                                                            .value(
                                                                "chat_author_you"),
                                                        streamingMessageTime: engine
                                                            .streamingMessageTime,
                                                        streamingUserMessageTime:
                                                            engine
                                                                .streamingUserMessageTime,
                                                        isSpeechAvailable: engine
                                                            .isSpeechAvailable,
                                                        isVoiceSpeaking: engine
                                                            .isVoiceSpeaking,
                                                        speakingMessageIndex:
                                                            engine
                                                                .speakingMessageIndex,
                                                        onSpeakMessage:
                                                            (rawText, idx) =>
                                                                engine
                                                                    .speakMessage(
                                                          rawText,
                                                          messageIndex: idx,
                                                        ),
                                                        onStopSpeaking: () =>
                                                            engine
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
                            if (engine.pendingImageBytes != null)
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
                                                aiCoreUnavailable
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
                                                      aiCoreUnavailable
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
                                                      aiCoreUnavailable
                                                          ? engine.dict.value(
                                                              "chat_aicore_unavailable_desc")
                                                          : (engine.status
                                                                  .isNotEmpty
                                                              ? engine.status
                                                              : engine.dict.value(
                                                                  "chat_aicore_unavailable_desc")),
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
                            _buildVoiceStatusPill(
                              context,
                              engine,
                              scheme,
                              textTheme,
                              isCompactHeight,
                            ),
                            _buildLlamaPrefillStrip(
                              context,
                              engine,
                              scheme,
                              textTheme,
                              isCompactHeight,
                            ),
                            _buildMcpMentionStrip(
                              context,
                              engine,
                              scheme,
                              textTheme,
                              isCompactHeight,
                              aiCoreUnavailable,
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
                                  prefixIcon: IconButton(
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
                                  hintText: aiCoreUnavailable
                                      ? engine.dict.value(
                                          "chat_composer_unavailable_hint")
                                      : engine.dict.value("prompt"),
                                  alignLabelWithHint: true,
                                  helperText: (engine.isLoading ||
                                              engine.isGenerating) &&
                                          (engine.status
                                                  .startsWith('Routing ') ||
                                              engine.status
                                                  .startsWith('Calling ') ||
                                              engine.status
                                                  .startsWith('Distilling '))
                                      ? engine.status
                                      : engine.isLoading &&
                                              !(engine.responseText == "")
                                      ? engine.dict
                                          .value("generating_hint")
                                          .replaceAll(
                                            "%seconds%",
                                            ((engine.cumulativeGenerationMs +
                                                        (engine
                                                                .responseGenerationTimeMs ??
                                                            0)) /
                                                    1000)
                                                .toStringAsFixed(2),
                                          )
                                          .replaceAll(
                                            "%tokens%",
                                            (engine.cumulativeTokenCount +
                                                    (engine
                                                            .responseTokenCount ??
                                                        0))
                                                .toString(),
                                          )
                                          .replaceAll(
                                            "%tokenspersec%",
                                            engine.cumulativeGenerationMs +
                                                        (engine
                                                                .responseGenerationTimeMs ??
                                                            0) >
                                                    0
                                                ? ((engine.cumulativeTokenCount +
                                                            (engine
                                                                    .responseTokenCount ??
                                                                0)) /
                                                        ((engine.cumulativeGenerationMs +
                                                                (engine
                                                                        .responseGenerationTimeMs ??
                                                                    0)) /
                                                            1000))
                                                    .toStringAsFixed(2)
                                                : "0",
                                          )
                                      : engine.responseText == ""
                                          ? engine.dict.value("no_context_yet")
                                          : engine.dict
                                              .value("generated_hint")
                                              .replaceAll(
                                                "%seconds%",
                                                ((engine.cumulativeGenerationMs +
                                                            (engine
                                                                    .responseGenerationTimeMs ??
                                                                0)) /
                                                        1000)
                                                    .toStringAsFixed(2),
                                              )
                                              .replaceAll(
                                                "%tokens%",
                                                (engine.cumulativeTokenCount +
                                                        (engine
                                                                .responseTokenCount ??
                                                            0))
                                                    .toString(),
                                              )
                                              .replaceAll(
                                                "%tokenspersec%",
                                                engine.cumulativeGenerationMs +
                                                            (engine
                                                                    .responseGenerationTimeMs ??
                                                                0) >
                                                        0
                                                    ? ((engine.cumulativeTokenCount +
                                                                (engine
                                                                        .responseTokenCount ??
                                                                    0)) /
                                                            ((engine.cumulativeGenerationMs +
                                                                    (engine
                                                                            .responseGenerationTimeMs ??
                                                                        0)) /
                                                                1000))
                                                        .toStringAsFixed(2)
                                                    : "0",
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
                    if (kIsWeb && _isDraggingImage)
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
