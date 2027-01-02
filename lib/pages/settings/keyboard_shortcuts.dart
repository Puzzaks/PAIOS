import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:m3x_ui/m3x_ui.dart'
    show M3xAdaptiveContentFrame, SliverPageScaffold;
import 'package:provider/provider.dart';

import '../../engine.dart';
import '../../services/keyboard_shortcuts_service.dart';
import '../support/elements.dart';

/// Settings page for customizing desktop keyboard shortcuts and Escape-key behavior during generation.
class KeyboardShortcutsSettingsPage extends StatefulWidget {
  final bool embedded;
  final VoidCallback? onBack;

  const KeyboardShortcutsSettingsPage({
    super.key,
    this.embedded = false,
    this.onBack,
  });

  @override
  State<KeyboardShortcutsSettingsPage> createState() =>
      _KeyboardShortcutsSettingsPageState();
}

class _KeyboardShortcutsSettingsPageState
    extends State<KeyboardShortcutsSettingsPage> {
  static final Set<LogicalKeyboardKey> _modifierOnlyKeys = <LogicalKeyboardKey>{
    LogicalKeyboardKey.control,
    LogicalKeyboardKey.controlLeft,
    LogicalKeyboardKey.controlRight,
    LogicalKeyboardKey.shift,
    LogicalKeyboardKey.shiftLeft,
    LogicalKeyboardKey.shiftRight,
    LogicalKeyboardKey.alt,
    LogicalKeyboardKey.altLeft,
    LogicalKeyboardKey.altRight,
    LogicalKeyboardKey.meta,
    LogicalKeyboardKey.metaLeft,
    LogicalKeyboardKey.metaRight,
    LogicalKeyboardKey.capsLock,
    LogicalKeyboardKey.numLock,
    LogicalKeyboardKey.scrollLock,
    LogicalKeyboardKey.fn,
    LogicalKeyboardKey.fnLock,
  };

  String _tr(AIEngine engine, String key, String fallback) {
    final direct = engine.dict.tryValue(key);
    if (direct != null &&
        direct.isNotEmpty &&
        direct != 'Loading...' &&
        direct != key &&
        !direct.startsWith('!!!')) {
      return direct;
    }
    return fallback;
  }

  PaiosShortcutAction? _findConflictingAction(
    AIEngine engine,
    PaiosShortcutAction targetAction,
    PaiosKeyCombo combo,
  ) {
    for (final other in PaiosShortcutAction.values) {
      if (other == targetAction) continue;
      if (engine.config.shortcutFor(other) == combo) {
        return other;
      }
    }
    return null;
  }

  /// Opens the interactive key-capture dialog while temporarily suspending global shortcut dispatch.
  Future<void> _openRemapDialog(
    BuildContext context,
    AIEngine engine,
    PaiosShortcutAction action,
  ) async {
    HapticFeedback.lightImpact();
    PaiosShortcutDispatcher.instance.isCapturingShortcut = true;
    try {
      await showDialog<void>(
        context: context,
        builder: (BuildContext dialogContext) {
          return _ShortcutRemapDialog(
            engine: engine,
            action: action,
            modifierOnlyKeys: _modifierOnlyKeys,
            findConflictingAction: (PaiosKeyCombo combo) =>
                _findConflictingAction(engine, action, combo),
            tr: (String key, String fallback) => _tr(engine, key, fallback),
          );
        },
      );
    } finally {
      PaiosShortcutDispatcher.instance.isCapturingShortcut = false;
    }
  }

  Widget _buildKeycapPill(BuildContext context, String label) {
    final ColorScheme scheme = Theme.of(context).colorScheme;
    final TextTheme textTheme = Theme.of(context).textTheme;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
      decoration: BoxDecoration(
        color: scheme.secondaryContainer,
        borderRadius: BorderRadius.circular(10),
        border: Border.all(
          color: scheme.outlineVariant.withValues(alpha: 0.6),
        ),
      ),
      child: Text(
        label,
        style: textTheme.labelMedium?.copyWith(
          fontFamily: 'monospace',
          fontWeight: FontWeight.w700,
          color: scheme.onSecondaryContainer,
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final ColorScheme scheme = Theme.of(context).colorScheme;
    final TextTheme textTheme = Theme.of(context).textTheme;
    final Cards cards = Cards(context: context);

    return Consumer<AIEngine>(
      builder: (BuildContext context, AIEngine engine, Widget? child) {
        final ChatEscapeBehavior escapeBehavior =
            engine.config.resolvedChatEscapeBehavior;

        return SliverPageScaffold(
          title: engine.dict.value('settings_keyboard_shortcuts'),
          embedded: widget.embedded,
          showBackButton: widget.embedded
              ? false
              : (widget.onBack != null ? true : null),
          onBack: widget.onBack,
          bottomSpacing: 40,
          children: [
            M3xAdaptiveContentFrame(
              maxWidth: 880.0,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Category.settings(
                    title: engine.dict.value('shortcut_escape_section'),
                    context: context,
                  ),
                  cards.cardGroup([
                    Padding(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 20,
                        vertical: 14,
                      ),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            engine.dict.value('shortcut_escape_desc'),
                            style: textTheme.bodyMedium?.copyWith(
                              color: scheme.onSurfaceVariant,
                            ),
                          ),
                          const SizedBox(height: 12),
                          Wrap(
                            spacing: 8,
                            runSpacing: 8,
                            children: [
                              ChoiceChip(
                                label: Text(
                                  engine.dict.value(
                                    'shortcut_escape_stop_first',
                                  ),
                                ),
                                selected: escapeBehavior ==
                                    ChatEscapeBehavior.stopGenerationFirst,
                                onSelected: (bool selected) async {
                                  if (!selected) return;
                                  HapticFeedback.selectionClick();
                                  await engine.config.setChatEscapeBehavior(
                                    ChatEscapeBehavior.stopGenerationFirst,
                                  );
                                },
                              ),
                              ChoiceChip(
                                label: Text(
                                  engine.dict.value(
                                    'shortcut_escape_always_back',
                                  ),
                                ),
                                selected: escapeBehavior ==
                                    ChatEscapeBehavior.alwaysNavigateBack,
                                onSelected: (bool selected) async {
                                  if (!selected) return;
                                  HapticFeedback.selectionClick();
                                  await engine.config.setChatEscapeBehavior(
                                    ChatEscapeBehavior.alwaysNavigateBack,
                                  );
                                },
                              ),
                            ],
                          ),
                        ],
                      ),
                    ),
                  ]),
                  Category.settings(
                    title: engine.dict.value('shortcut_bindings_section'),
                    context: context,
                  ),
                  cards.cardGroup(
                    PaiosShortcutAction.values.map((PaiosShortcutAction action) {
                      final PaiosKeyCombo combo =
                          engine.config.shortcutFor(action);
                      return CardContents.tap(
                        title: engine.dict.value(action.labelKey),
                        subtitle: engine.dict.value('shortcut_tap_to_remap'),
                        trailing: _buildKeycapPill(context, combo.displayLabel),
                        action: () => _openRemapDialog(context, engine, action),
                      );
                    }).toList(growable: false),
                  ),
                  const SizedBox(height: 12),
                  cards.cardGroup([
                    Padding(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 20,
                        vertical: 14,
                      ),
                      child: Row(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Icon(
                            Icons.mouse_rounded,
                            size: 20,
                            color: scheme.primary,
                          ),
                          const SizedBox(width: 12),
                          Expanded(
                            child: Text(
                              engine.dict.value('shortcut_mouse_nav_hint'),
                              style: textTheme.bodySmall?.copyWith(
                                color: scheme.onSurfaceVariant,
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ]),
                  const SizedBox(height: 16),
                  Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 15),
                    child: Align(
                      alignment: Alignment.centerLeft,
                      child: OutlinedButton.icon(
                        onPressed: () async {
                          HapticFeedback.lightImpact();
                          await engine.config.resetAllKeyboardShortcuts();
                        },
                        icon: const Icon(Icons.restore_rounded, size: 18),
                        label: Text(
                          engine.dict.value('shortcut_reset_all'),
                        ),
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ],
        );
      },
    );
  }
}

class _ShortcutRemapDialog extends StatefulWidget {
  final AIEngine engine;
  final PaiosShortcutAction action;
  final Set<LogicalKeyboardKey> modifierOnlyKeys;
  final PaiosShortcutAction? Function(PaiosKeyCombo combo)
      findConflictingAction;
  final String Function(String key, String fallback) tr;

  const _ShortcutRemapDialog({
    required this.engine,
    required this.action,
    required this.modifierOnlyKeys,
    required this.findConflictingAction,
    required this.tr,
  });

  @override
  State<_ShortcutRemapDialog> createState() => _ShortcutRemapDialogState();
}

class _ShortcutRemapDialogState extends State<_ShortcutRemapDialog> {
  final FocusNode _focusNode = FocusNode(debugLabel: 'shortcut_capture_focus');
  PaiosKeyCombo? _captured;

  @override
  void initState() {
    super.initState();
    PaiosShortcutDispatcher.instance.isCapturingShortcut = true;
  }

  @override
  void dispose() {
    PaiosShortcutDispatcher.instance.isCapturingShortcut = false;
    _focusNode.dispose();
    super.dispose();
  }

  KeyEventResult _handleKeyEvent(FocusNode node, KeyEvent event) {
    if (event is! KeyDownEvent) {
      return KeyEventResult.handled;
    }

    final LogicalKeyboardKey key = event.logicalKey;
    if (widget.modifierOnlyKeys.contains(key)) {
      return KeyEventResult.handled;
    }

    final HardwareKeyboard hw = HardwareKeyboard.instance;
    final bool ctrl = hw.isControlPressed;
    final bool shift = hw.isShiftPressed;
    final bool alt = hw.isAltPressed;
    final bool meta = hw.isMetaPressed;

    if (key == LogicalKeyboardKey.escape && !ctrl && !shift && !alt && !meta) {
      if (mounted) {
        Navigator.of(context).pop();
      }
      return KeyEventResult.handled;
    }

    setState(() {
      _captured = PaiosKeyCombo(
        keyId: key.keyId,
        ctrl: ctrl,
        shift: shift,
        alt: alt,
        meta: meta,
      );
    });
    return KeyEventResult.handled;
  }

  @override
  Widget build(BuildContext context) {
    final ColorScheme scheme = Theme.of(context).colorScheme;
    final TextTheme textTheme = Theme.of(context).textTheme;
    final PaiosKeyCombo currentCombo =
        widget.engine.config.shortcutFor(widget.action);
    final PaiosKeyCombo displayedCombo = _captured ?? currentCombo;
    final PaiosShortcutAction? conflictingAction = _captured != null
        ? widget.findConflictingAction(_captured!)
        : null;

    return Focus(
      focusNode: _focusNode,
      autofocus: true,
      onKeyEvent: _handleKeyEvent,
      child: AlertDialog(
        title: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(widget.engine.dict.value('shortcut_press_keys_title')),
            const SizedBox(height: 2),
            Text(
              widget.engine.dict.value(widget.action.labelKey),
              style: textTheme.bodyMedium?.copyWith(
                color: scheme.onSurfaceVariant,
              ),
            ),
          ],
        ),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(
              widget.engine.dict.value('shortcut_press_keys_desc'),
              style: textTheme.bodySmall?.copyWith(
                color: scheme.onSurfaceVariant,
              ),
            ),
            const SizedBox(height: 16),
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
              decoration: BoxDecoration(
                color: _captured != null
                    ? scheme.primaryContainer
                    : scheme.surfaceContainerHighest,
                borderRadius: BorderRadius.circular(14),
                border: Border.all(
                  color: _captured != null
                      ? scheme.primary
                      : scheme.outlineVariant,
                ),
              ),
              alignment: Alignment.center,
              child: Text(
                displayedCombo.displayLabel,
                style: textTheme.titleMedium?.copyWith(
                  fontFamily: 'monospace',
                  fontWeight: FontWeight.w700,
                  color: _captured != null
                      ? scheme.onPrimaryContainer
                      : scheme.onSurfaceVariant,
                ),
              ),
            ),
            if (conflictingAction != null) ...[
              const SizedBox(height: 12),
              Container(
                padding: const EdgeInsets.symmetric(
                  horizontal: 12,
                  vertical: 10,
                ),
                decoration: BoxDecoration(
                  color: scheme.errorContainer,
                  borderRadius: BorderRadius.circular(12),
                ),
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Icon(
                      Icons.warning_amber_rounded,
                      size: 18,
                      color: scheme.onErrorContainer,
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        '${widget.engine.dict.value('shortcut_conflict_warning')} (${widget.engine.dict.value(conflictingAction.labelKey)})',
                        style: textTheme.bodySmall?.copyWith(
                          color: scheme.onErrorContainer,
                          fontWeight: FontWeight.w500,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ],
        ),
        actions: [
          TextButton(
            onPressed: () async {
              await widget.engine.config.resetKeyboardShortcut(widget.action);
              if (context.mounted) {
                Navigator.of(context).pop();
              }
            },
            child: Text(widget.engine.dict.value('shortcut_reset_one')),
          ),
          TextButton(
            onPressed: () => Navigator.of(context).pop(),
            child: Text(widget.tr('cancel', 'Cancel')),
          ),
          FilledButton(
            onPressed: _captured == null
                ? null
                : () async {
                    await widget.engine.config.setKeyboardShortcut(
                      widget.action,
                      _captured!,
                    );
                    if (context.mounted) {
                      Navigator.of(context).pop();
                    }
                  },
            child: Text(widget.tr('save', 'Save')),
          ),
        ],
      ),
    );
  }
}
