import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:geminilocal/controllers/paios_chat_controller.dart';
import 'package:geminilocal/pages/support/platform_bridge_stub.dart'
    if (dart.library.io) 'package:geminilocal/pages/support/platform_bridge_io.dart';
import 'package:geminilocal/parts/translator.dart';
import 'package:geminilocal/services/cloud_handoff_service.dart';
import 'package:geminilocal/services/toast_service.dart';
import 'package:share_plus/share_plus.dart';

import 'chat_markdown_helpers.dart';

Future<String?> Function(String prompt)? _resolveLocalHandoffNoteGenerator(
  BuildContext context,
) {
  if (kIsWeb) return null;
  final PaiosChatController? controller = maybeReadChatController(context);
  if (controller == null ||
      controller.isLoading ||
      controller.isGenerating ||
      controller.isDemoMode ||
      !controller.backendState.capabilities.supportsIsolatedSubagent) {
    return null;
  }
  return (String prompt) async {
    if (controller.isLoading ||
        controller.isGenerating ||
        controller.isDemoMode) {
      return null;
    }
    try {
      final dynamic result =
          await (controller as dynamic).runIsolatedSubagentPrompt(
        systemInstruction:
            'You are PAIOS, a concise on-device AI assistant handing off a '
            'user question to Cloud Gemini because it goes beyond local '
            'on-device limits. Write only a 1-2 sentence in-character handoff '
            'note in plain text (under 240 characters, no markdown, no quotes) '
            'telling Cloud Gemini what the user needs and why you are '
            'escalating.',
        prompt: prompt,
      );
      if (result is String) {
        final String trimmed = result.trim();
        return trimmed.isEmpty ? null : trimmed;
      }
      return null;
    } catch (_) {
      return null;
    }
  };
}

/// Builds the action bar beneath an AI message (read aloud, copy, share, Cloud Gemini handoff, and perf stats).
Widget buildAiMessageActions({
  required BuildContext context,
  required String aiText,
  required int messageIndex,
  required Dictionary? dict,
  required bool showReadAloud,
  required bool isSpeakingThis,
  required void Function(String rawText, int messageIndex)? onSpeakMessage,
  required VoidCallback? onStopSpeaking,
  required String userPrompt,
  required List<Map<String, dynamic>> priorTurns,
  bool isError = false,
  bool showSubtleHandoff = false,
  String? perfStatsLabel,
}) {
  final scheme = Theme.of(context).colorScheme;
  final bool hasHandoffPrompt = userPrompt.trim().isNotEmpty;
  final bool hasAiText = aiText.trim().isNotEmpty;
  final bool showProactivePill = hasHandoffPrompt &&
      CloudHandoffService.shouldSuggestCloudHandoff(
        aiText: aiText,
        isError: isError,
      );

  final List<Widget> rowButtons = <Widget>[];
  if (showReadAloud) {
    final String tooltip = isSpeakingThis
        ? dictOrDefault(dict, 'voice_stop_speaking', 'Stop speaking')
        : dictOrDefault(dict, 'voice_read_aloud', 'Read aloud');
    rowButtons.add(
      IconButton(
        key: ValueKey<String>('read_aloud_btn_$messageIndex'),
        icon: Icon(
          isSpeakingThis ? Icons.stop_circle_rounded : Icons.volume_up_rounded,
          size: 24,
          color: isSpeakingThis
              ? scheme.primary
              : scheme.onSurfaceVariant.withValues(alpha: 0.78),
        ),
        tooltip: tooltip,
        padding: const EdgeInsets.all(12),
        constraints: const BoxConstraints(minWidth: 48, minHeight: 48),
        style: IconButton.styleFrom(
          tapTargetSize: MaterialTapTargetSize.padded,
          backgroundColor: isSpeakingThis
              ? scheme.primaryContainer.withValues(alpha: 0.55)
              : Colors.transparent,
        ),
        onPressed: () {
          HapticFeedback.lightImpact();
          if (isSpeakingThis) {
            onStopSpeaking?.call();
          } else {
            onSpeakMessage?.call(aiText, messageIndex);
          }
        },
      ),
    );
  }

  if (showSubtleHandoff && hasAiText) {
    rowButtons.add(
      IconButton(
        key: ValueKey<String>('copy_response_btn_$messageIndex'),
        icon: const Icon(Icons.copy_rounded),
        iconSize: 24,
        color: scheme.onSurfaceVariant,
        tooltip: dictOrDefault(
          dict,
          'chat_copy_response',
          'Copy response',
        ),
        padding: const EdgeInsets.all(12),
        constraints: const BoxConstraints(minWidth: 48, minHeight: 48),
        style: IconButton.styleFrom(
          tapTargetSize: MaterialTapTargetSize.padded,
        ),
        onPressed: () async {
          await Clipboard.setData(ClipboardData(text: aiText));
          HapticFeedback.selectionClick();
          if (!context.mounted) return;
          await showAppToast(
            dictOrDefault(
              dict,
              'chat_response_copied',
              'Response copied to clipboard',
            ),
            context: context,
          );
        },
      ),
    );
    rowButtons.add(
      IconButton(
        key: ValueKey<String>('share_message_btn_$messageIndex'),
        icon: const Icon(Icons.share_rounded),
        iconSize: 24,
        color: scheme.onSurfaceVariant,
        tooltip: dictOrDefault(
          dict,
          'chat_share_message',
          'Share message',
        ),
        padding: const EdgeInsets.all(12),
        constraints: const BoxConstraints(minWidth: 48, minHeight: 48),
        style: IconButton.styleFrom(
          tapTargetSize: MaterialTapTargetSize.padded,
        ),
        onPressed: () async {
          HapticFeedback.lightImpact();
          await SharePlus.instance.share(ShareParams(text: aiText));
        },
      ),
    );
  }

  if (hasHandoffPrompt && showSubtleHandoff) {
    rowButtons.add(
      IconButton(
        key: ValueKey<String>('handoff_gemini_btn_$messageIndex'),
        icon: const Icon(Icons.auto_awesome_outlined),
        iconSize: 24,
        color: scheme.onSurfaceVariant,
        tooltip: dictOrDefault(
          dict,
          'handoff_tooltip',
          'Ask Google Gemini',
        ),
        padding: const EdgeInsets.all(12),
        constraints: const BoxConstraints(minWidth: 48, minHeight: 48),
        style: IconButton.styleFrom(
          tapTargetSize: MaterialTapTargetSize.padded,
        ),
        onPressed: () {
          HapticFeedback.lightImpact();
          triggerGeminiHandoff(
            context: context,
            dict: dict,
            userPrompt: userPrompt,
            priorTurns: priorTurns,
            aiFailureText: aiText,
            generateNote: _resolveLocalHandoffNoteGenerator(context),
          );
        },
      ),
    );
  }

  if (rowButtons.isEmpty && !showProactivePill && perfStatsLabel == null) {
    return const SizedBox.shrink();
  }

  return Align(
    alignment: Alignment.centerLeft,
    child: Padding(
      padding: const EdgeInsets.only(left: 6, top: 2, bottom: 2),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          if (perfStatsLabel != null)
            Padding(
              padding: const EdgeInsets.only(left: 6, top: 2, bottom: 2),
              child: Text(
                perfStatsLabel,
                key: ValueKey<String>('ai_perf_stats_$messageIndex'),
                style: Theme.of(context).textTheme.labelSmall?.copyWith(
                      color: scheme.onSurfaceVariant.withValues(alpha: 0.78),
                    ),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
            ),
          if (rowButtons.isNotEmpty)
            Row(
              mainAxisSize: MainAxisSize.min,
              children: rowButtons,
            ),
          if (showProactivePill) ...[
            if (rowButtons.isNotEmpty) const SizedBox(height: 4),
            ActionChip(
              key: ValueKey<String>('handoff_gemini_pill_$messageIndex'),
              avatar: Icon(
                Icons.auto_awesome_rounded,
                size: 16,
                color: scheme.onSecondaryContainer,
              ),
              label: Text(
                dictOrDefault(
                  dict,
                  'handoff_pill_label',
                  'I know a guy… Ask Google Gemini',
                ),
                style: Theme.of(context).textTheme.labelMedium?.copyWith(
                      color: scheme.onSecondaryContainer,
                    ),
              ),
              backgroundColor: scheme.secondaryContainer,
              side: BorderSide.none,
              visualDensity: VisualDensity.compact,
              onPressed: () {
                HapticFeedback.lightImpact();
                triggerGeminiHandoff(
                  context: context,
                  dict: dict,
                  userPrompt: userPrompt,
                  priorTurns: priorTurns,
                  aiFailureText: aiText,
                  generateNote: _resolveLocalHandoffNoteGenerator(context),
                );
              },
            ),
          ],
        ],
      ),
    ),
  );
}

/// Renders a tappable network image thumbnail that opens a pinch-to-zoom lightbox dialog.
Widget buildRemoteImageThumbnail(
  BuildContext context,
  String imageUrl,
) {
  final scheme = Theme.of(context).colorScheme;
  return GestureDetector(
    onTap: () {
      showDialog<void>(
        context: context,
        builder: (dialogContext) => Dialog(
          backgroundColor: Colors.black87,
          insetPadding: const EdgeInsets.all(16),
          child: Stack(
            alignment: Alignment.center,
            children: [
              InteractiveViewer(
                minScale: 0.5,
                maxScale: 4.0,
                child: Image.network(
                  imageUrl,
                  fit: BoxFit.contain,
                  errorBuilder: (_, __, ___) => Icon(
                    Icons.broken_image_outlined,
                    color: scheme.onSurfaceVariant,
                    size: 48,
                  ),
                ),
              ),
              Positioned(
                top: 8,
                right: 8,
                child: IconButton.filledTonal(
                  icon: const Icon(Icons.close_rounded),
                  onPressed: () => Navigator.of(dialogContext).pop(),
                ),
              ),
            ],
          ),
        ),
      );
    },
    child: ClipRRect(
      borderRadius: BorderRadius.circular(12),
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxHeight: 200),
        child: Image.network(
          imageUrl,
          fit: BoxFit.cover,
          height: 200,
          errorBuilder: (_, __, ___) => Container(
            height: 120,
            width: 160,
            color: scheme.surfaceContainerHighest,
            alignment: Alignment.center,
            child: Icon(
              Icons.broken_image_outlined,
              color: scheme.onSurfaceVariant,
              size: 32,
            ),
          ),
        ),
      ),
    ),
  );
}

/// Wraps an AI chat message bubble with a translucent pointer listener so a
/// clean tap toggles the subtle Cloud Gemini handoff action alongside the
/// bubble's own timestamp metadata without losing the gesture arena.
class TapRevealAiMessage extends StatefulWidget {
  final Widget bubble;
  final Widget Function(BuildContext context, bool isExpanded) actionsBuilder;
  final bool enableTapReveal;
  final Dictionary? dict;

  const TapRevealAiMessage({
    super.key,
    required this.bubble,
    required this.actionsBuilder,
    required this.enableTapReveal,
    this.dict,
  });

  @override
  State<TapRevealAiMessage> createState() => _TapRevealAiMessageState();
}

class _TapRevealAiMessageState extends State<TapRevealAiMessage> {
  bool _isExpanded = false;
  int? _activePointer;
  Offset? _pointerDownPosition;
  Duration? _pointerDownTime;

  void _onPointerDown(PointerDownEvent event) {
    if (!widget.enableTapReveal) return;
    if (_activePointer != null) return;
    if (event.kind == PointerDeviceKind.mouse &&
        event.buttons != kPrimaryMouseButton) {
      return;
    }
    _activePointer = event.pointer;
    _pointerDownPosition = event.position;
    _pointerDownTime = event.timeStamp;
  }

  void _onPointerUp(PointerUpEvent event) {
    if (_activePointer != event.pointer) return;
    final Offset? startPos = _pointerDownPosition;
    final Duration? startTime = _pointerDownTime;
    _resetPointer();
    if (!widget.enableTapReveal || startPos == null || startTime == null) {
      return;
    }
    final double distance = (event.position - startPos).distance;
    final int elapsedMs = (event.timeStamp - startTime).inMilliseconds;
    if (distance < 12.0 && elapsedMs >= 0 && elapsedMs < 400) {
      setState(() {
        _isExpanded = !_isExpanded;
      });
    }
  }

  void _onPointerCancel(PointerCancelEvent event) {
    if (_activePointer == event.pointer) {
      _resetPointer();
    }
  }

  void _resetPointer() {
    _activePointer = null;
    _pointerDownPosition = null;
    _pointerDownTime = null;
  }

  void _toggleExpanded() {
    if (!widget.enableTapReveal) return;
    setState(() {
      _isExpanded = !_isExpanded;
    });
  }

  @override
  Widget build(BuildContext context) {
    final Widget actions = widget.actionsBuilder(context, _isExpanded);
    final String? toggleLabel = widget.enableTapReveal
        ? (widget.dict != null &&
                widget.dict!.value('a11y_toggle_message_actions').isNotEmpty
            ? widget.dict!.value('a11y_toggle_message_actions')
            : 'Toggle message actions')
        : null;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        Semantics(
          button: widget.enableTapReveal,
          label: toggleLabel,
          onTap: widget.enableTapReveal ? _toggleExpanded : null,
          onLongPress: widget.enableTapReveal ? _toggleExpanded : null,
          child: Listener(
            behavior: HitTestBehavior.translucent,
            onPointerDown: _onPointerDown,
            onPointerUp: _onPointerUp,
            onPointerCancel: _onPointerCancel,
            child: widget.bubble,
          ),
        ),
        AnimatedSize(
          duration: const Duration(milliseconds: 180),
          curve: Curves.easeOutCubic,
          alignment: Alignment.topLeft,
          child: actions,
        ),
      ],
    );
  }
}
