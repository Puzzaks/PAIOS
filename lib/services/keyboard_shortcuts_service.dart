import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

enum PaiosShortcutAction {
  newChat,
  openSettings,
  toggleSidebar,
  switchModel,
  focusComposer,
  navigateBack,
  navigateForward;

  String get id => switch (this) {
    PaiosShortcutAction.newChat => 'new_chat',
    PaiosShortcutAction.openSettings => 'open_settings',
    PaiosShortcutAction.toggleSidebar => 'toggle_sidebar',
    PaiosShortcutAction.switchModel => 'switch_model',
    PaiosShortcutAction.focusComposer => 'focus_composer',
    PaiosShortcutAction.navigateBack => 'navigate_back',
    PaiosShortcutAction.navigateForward => 'navigate_forward',
  };

  String get labelKey => switch (this) {
    PaiosShortcutAction.newChat => 'shortcut_new_chat',
    PaiosShortcutAction.openSettings => 'shortcut_open_settings',
    PaiosShortcutAction.toggleSidebar => 'shortcut_toggle_sidebar',
    PaiosShortcutAction.switchModel => 'shortcut_switch_model',
    PaiosShortcutAction.focusComposer => 'shortcut_focus_composer',
    PaiosShortcutAction.navigateBack => 'shortcut_navigate_back',
    PaiosShortcutAction.navigateForward => 'shortcut_navigate_forward',
  };
}

enum ChatEscapeBehavior {
  stopGenerationFirst,
  alwaysNavigateBack;

  String get storageValue => switch (this) {
    ChatEscapeBehavior.stopGenerationFirst => 'stop_first',
    ChatEscapeBehavior.alwaysNavigateBack => 'always_back',
  };

  static ChatEscapeBehavior fromStorage(String? raw) {
    final normalized = raw?.trim().toLowerCase();
    if (normalized == 'always_back') {
      return ChatEscapeBehavior.alwaysNavigateBack;
    }
    return ChatEscapeBehavior.stopGenerationFirst;
  }
}

@immutable
class PaiosKeyCombo {
  final int keyId;
  final bool ctrl;
  final bool shift;
  final bool alt;
  final bool meta;

  const PaiosKeyCombo({
    required this.keyId,
    this.ctrl = false,
    this.shift = false,
    this.alt = false,
    this.meta = false,
  });

  bool matchesEvent(KeyDownEvent event) {
    if (event.logicalKey.keyId != keyId) return false;
    final hw = HardwareKeyboard.instance;
    return hw.isControlPressed == ctrl &&
        hw.isShiftPressed == shift &&
        hw.isAltPressed == alt &&
        hw.isMetaPressed == meta;
  }

  String get displayLabel {
    final parts = <String>[];
    if (ctrl) parts.add('Ctrl');
    if (alt) parts.add('Alt');
    if (shift) parts.add('Shift');
    if (meta) parts.add('Meta');
    parts.add(_formatKeyLabel(keyId));
    return parts.join(' + ');
  }

  static String _formatKeyLabel(int keyId) {
    if (keyId == LogicalKeyboardKey.arrowLeft.keyId) return 'Left';
    if (keyId == LogicalKeyboardKey.arrowRight.keyId) return 'Right';
    if (keyId == LogicalKeyboardKey.arrowUp.keyId) return 'Up';
    if (keyId == LogicalKeyboardKey.arrowDown.keyId) return 'Down';
    if (keyId == LogicalKeyboardKey.comma.keyId) return ',';
    if (keyId == LogicalKeyboardKey.slash.keyId) return '/';
    if (keyId == LogicalKeyboardKey.backslash.keyId) return r'\';
    if (keyId == LogicalKeyboardKey.escape.keyId) return 'Esc';
    if (keyId == LogicalKeyboardKey.enter.keyId) return 'Enter';
    if (keyId == LogicalKeyboardKey.space.keyId) return 'Space';
    if (keyId == LogicalKeyboardKey.tab.keyId) return 'Tab';
    if (keyId == LogicalKeyboardKey.backspace.keyId) return 'Backspace';
    if (keyId == LogicalKeyboardKey.delete.keyId) return 'Delete';

    final key = LogicalKeyboardKey.findKeyByKeyId(keyId);
    final rawLabel = key?.keyLabel.trim() ?? '';
    if (rawLabel.isNotEmpty) {
      return rawLabel.length == 1 ? rawLabel.toUpperCase() : rawLabel;
    }
    final debugName = key?.debugName?.trim() ?? '';
    if (debugName.isNotEmpty) {
      return debugName;
    }
    return 'Key 0x${keyId.toRadixString(16)}';
  }

  Map<String, dynamic> toJson() => <String, dynamic>{
    'keyId': keyId,
    'ctrl': ctrl,
    'shift': shift,
    'alt': alt,
    'meta': meta,
  };

  static PaiosKeyCombo? fromJson(dynamic raw) {
    if (raw is! Map) return null;
    final rawKeyId = raw['keyId'];
    final int? parsedKeyId = rawKeyId is int
        ? rawKeyId
        : int.tryParse(rawKeyId?.toString() ?? '');
    if (parsedKeyId == null) return null;
    return PaiosKeyCombo(
      keyId: parsedKeyId,
      ctrl: raw['ctrl'] == true,
      shift: raw['shift'] == true,
      alt: raw['alt'] == true,
      meta: raw['meta'] == true,
    );
  }

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) return true;
    return other is PaiosKeyCombo &&
        other.keyId == keyId &&
        other.ctrl == ctrl &&
        other.shift == shift &&
        other.alt == alt &&
        other.meta == meta;
  }

  @override
  int get hashCode => Object.hash(keyId, ctrl, shift, alt, meta);

  @override
  String toString() => displayLabel;
}

class PaiosShortcutDefaults {
  PaiosShortcutDefaults._();

  static final Map<PaiosShortcutAction, PaiosKeyCombo> defaults =
      Map<PaiosShortcutAction, PaiosKeyCombo>.unmodifiable(
        <PaiosShortcutAction, PaiosKeyCombo>{
          PaiosShortcutAction.newChat: PaiosKeyCombo(
            keyId: LogicalKeyboardKey.keyN.keyId,
            ctrl: true,
          ),
          PaiosShortcutAction.openSettings: PaiosKeyCombo(
            keyId: LogicalKeyboardKey.comma.keyId,
            ctrl: true,
          ),
          PaiosShortcutAction.toggleSidebar: PaiosKeyCombo(
            keyId: LogicalKeyboardKey.keyB.keyId,
            ctrl: true,
          ),
          PaiosShortcutAction.switchModel: PaiosKeyCombo(
            keyId: LogicalKeyboardKey.keyK.keyId,
            ctrl: true,
          ),
          PaiosShortcutAction.focusComposer: PaiosKeyCombo(
            keyId: LogicalKeyboardKey.slash.keyId,
            ctrl: true,
          ),
          PaiosShortcutAction.navigateBack: PaiosKeyCombo(
            keyId: LogicalKeyboardKey.arrowLeft.keyId,
            alt: true,
          ),
          PaiosShortcutAction.navigateForward: PaiosKeyCombo(
            keyId: LogicalKeyboardKey.arrowRight.keyId,
            alt: true,
          ),
        },
      );
}

class PaiosShortcutDispatcher {
  PaiosShortcutDispatcher._();

  static final PaiosShortcutDispatcher instance = PaiosShortcutDispatcher._();

  /// Set to `true` while a remap dialog is open so global hotkeys pause during
  /// key capture.
  bool isCapturingShortcut = false;

  VoidCallback? onNewChat;
  VoidCallback? onToggleSidebar;
  VoidCallback? onSwitchModel;
  VoidCallback? onFocusComposer;
}

class PaiosNavigationHistory {
  PaiosNavigationHistory._();

  static final PaiosNavigationHistory instance = PaiosNavigationHistory._();

  static const int maxEntries = 20;

  final List<({String label, VoidCallback replay})> _forwardStack =
      <({String label, VoidCallback replay})>[];
  bool _isReplayingForward = false;

  void recordPopped(String label, VoidCallback replay) {
    if (_isReplayingForward) return;
    _forwardStack.add((label: label, replay: replay));
    if (_forwardStack.length > maxEntries) {
      _forwardStack.removeAt(0);
    }
  }

  void clearForward() {
    if (_isReplayingForward) return;
    _forwardStack.clear();
  }

  bool get canGoForward => _forwardStack.isNotEmpty;

  bool goForward() {
    if (_forwardStack.isEmpty) return false;
    final entry = _forwardStack.removeLast();
    _isReplayingForward = true;
    try {
      entry.replay();
    } finally {
      _isReplayingForward = false;
    }
    return true;
  }
}
