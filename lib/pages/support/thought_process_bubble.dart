part of 'elements.dart';

/// Collapsible Material 3 pill/card displaying Gemini Nano's reasoning trace
/// above the corresponding assistant response.
class ThoughtProcessBubble extends StatefulWidget {
  final String thought;
  final bool isStreaming;
  final Dictionary? dict;

  const ThoughtProcessBubble({
    super.key,
    required this.thought,
    this.isStreaming = false,
    this.dict,
  });

  @override
  State<ThoughtProcessBubble> createState() => _ThoughtProcessBubbleState();
}

class _ThoughtProcessBubbleState extends State<ThoughtProcessBubble>
    with SingleTickerProviderStateMixin {
  late bool _isExpanded;
  bool _userToggled = false;
  late final AnimationController _pulseController;

  @override
  void initState() {
    super.initState();
    _isExpanded = widget.isStreaming;
    _pulseController = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 1100),
      lowerBound: 0.45,
      upperBound: 1.0,
    );
    if (widget.isStreaming) {
      _pulseController.repeat(reverse: true);
    } else {
      _pulseController.value = 1.0;
    }
  }

  @override
  void didUpdateWidget(covariant ThoughtProcessBubble oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.isStreaming != oldWidget.isStreaming) {
      if (widget.isStreaming) {
        _pulseController.repeat(reverse: true);
      } else {
        _pulseController.stop();
        _pulseController.value = 1.0;
      }
      if (!_userToggled) {
        _isExpanded = widget.isStreaming;
      }
    }
  }

  @override
  void dispose() {
    _pulseController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;
    final dict = widget.dict;

    final String label = widget.isStreaming
        ? text._dictOrDefault(dict, 'thinking_in_progress', 'Thinking...')
        : text._dictOrDefault(dict, 'thought_process', 'Thought process');

    return LayoutBuilder(
      builder: (context, constraints) {
        final double availableWidth =
            constraints.hasBoundedWidth && constraints.maxWidth.isFinite
                ? constraints.maxWidth
                : (MediaQuery.maybeSizeOf(context)?.width ?? 400.0);
        // Reserve left (4) + right (36) padding around the bubble.
        final double innerBudget = (availableWidth - 40.0).clamp(0.0, availableWidth);
        final double maxBubbleWidth = availableWidth < 220.0
            ? innerBudget
            : (availableWidth * 0.80).clamp(180.0, 560.0).clamp(0.0, innerBudget);

        return Align(
          alignment: Alignment.centerLeft,
          child: Padding(
            padding: const EdgeInsets.only(
              left: 4.0,
              right: 36.0,
              top: 2.0,
              bottom: 2.0,
            ),
            child: ConstrainedBox(
              constraints: BoxConstraints(maxWidth: maxBubbleWidth),
              child: AnimatedSize(
                duration: const Duration(milliseconds: 220),
                curve: Curves.easeInOut,
                alignment: Alignment.topLeft,
                child: Material(
                  color: colorScheme.surfaceContainerHighest.withValues(alpha: 0.65),
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(16),
                    side: BorderSide(
                      color: widget.isStreaming
                          ? colorScheme.tertiary.withValues(alpha: 0.45)
                          : colorScheme.outlineVariant.withValues(alpha: 0.45),
                      width: 1,
                    ),
                  ),
                  clipBehavior: Clip.antiAlias,
                  child: InkWell(
                    borderRadius: BorderRadius.circular(16),
                    onTap: () {
                      HapticFeedback.lightImpact();
                      setState(() {
                        _userToggled = true;
                        _isExpanded = !_isExpanded;
                      });
                    },
                    child: Padding(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 12.0,
                        vertical: 8.0,
                      ),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              FadeTransition(
                                opacity: _pulseController,
                                child: Container(
                                  padding: const EdgeInsets.all(5),
                                  decoration: BoxDecoration(
                                    color: colorScheme.tertiaryContainer,
                                    shape: BoxShape.circle,
                                  ),
                                  child: Icon(
                                    Icons.psychology_alt_rounded,
                                    size: 14,
                                    color: colorScheme.onTertiaryContainer,
                                  ),
                                ),
                              ),
                              const SizedBox(width: 8),
                              Flexible(
                                child: FadeTransition(
                                  opacity: _pulseController,
                                  child: Text(
                                    label,
                                    style: theme.textTheme.labelLarge?.copyWith(
                                      fontWeight: FontWeight.w600,
                                      color: colorScheme.onSurfaceVariant,
                                    ),
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                  ),
                                ),
                              ),
                              const SizedBox(width: 4),
                              AnimatedRotation(
                                turns: _isExpanded ? 0.5 : 0.0,
                                duration: const Duration(milliseconds: 200),
                                child: Icon(
                                  Icons.keyboard_arrow_down_rounded,
                                  size: 18,
                                  color: colorScheme.onSurfaceVariant,
                                ),
                              ),
                            ],
                          ),
                          if (_isExpanded) ...[
                            const SizedBox(height: 8),
                            Divider(
                              height: 1,
                              thickness: 1,
                              color: colorScheme.outlineVariant.withValues(alpha: 0.4),
                            ),
                            const SizedBox(height: 8),
                            ConstrainedBox(
                              constraints: const BoxConstraints(maxHeight: 240),
                              child: SingleChildScrollView(
                                child: SelectableText(
                                  widget.thought,
                                  style: theme.textTheme.bodySmall?.copyWith(
                                    color: colorScheme.onSurfaceVariant,
                                    height: 1.4,
                                  ),
                                ),
                              ),
                            ),
                          ],
                        ],
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
        );
      },
    );
  }
}
