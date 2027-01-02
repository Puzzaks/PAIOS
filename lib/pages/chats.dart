import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:geminilocal/controllers/paios_chat_controller.dart';
import 'package:geminilocal/controllers/remote_paios_controller.dart';
import 'package:geminilocal/pages/chat.dart';
import 'package:geminilocal/pages/news.dart';
import 'package:geminilocal/pages/support/platform_bridge_stub.dart'
    if (dart.library.io) 'package:geminilocal/pages/support/platform_bridge_io.dart';
import 'package:geminilocal/pages/support/paios_motion_blur.dart';
import 'package:geminilocal/services/keyboard_shortcuts_service.dart';
import 'package:geminilocal/storage/news_repository.dart';
import 'package:m3x_ui/m3x_ui.dart' show M3xAdaptiveMasterDetail;
import 'support/elements.dart';

/// Root adaptive master-detail hub hosting the chat list sidebar alongside active chat, settings, or news panes.
///
/// Keeps `_chatDetailSessionKey` stable when a new `"0"` chat persists on first message to avoid re-animating `ChatPage`.
class ChatsPage extends StatefulWidget {
  const ChatsPage({super.key});
  @override
  ChatsPageState createState() => ChatsPageState();
}

class ChatsPageState extends State<ChatsPage> {
  bool isArchivedExpanded = false;
  bool _isChatOpen = false;
  bool _sidebarCollapsed = false;
  bool _showingNewsInSplit = false;
  String? _settingsForChatKey;
  String _chatDetailSessionKey = '__new_chat__';
  String _lastObservedChatId = '0';
  bool _dismissedWhileGenerating = false;
  VoidCallback? _latestOpenDetail;
  bool _latestIsSplit = false;

  @override
  void initState() {
    super.initState();
    if (supportsNativeSettingsPages) {
      NewsRepository.instance.ensureInitialized();
    }
    PaiosShortcutDispatcher.instance.onNewChat = _handleShortcutNewChat;
    PaiosShortcutDispatcher.instance.onToggleSidebar =
        _handleShortcutToggleSidebar;
    PaiosShortcutDispatcher.instance.onSwitchModel = _handleShortcutSwitchModel;
  }

  @override
  void dispose() {
    if (PaiosShortcutDispatcher.instance.onNewChat == _handleShortcutNewChat) {
      PaiosShortcutDispatcher.instance.onNewChat = null;
    }
    if (PaiosShortcutDispatcher.instance.onToggleSidebar ==
        _handleShortcutToggleSidebar) {
      PaiosShortcutDispatcher.instance.onToggleSidebar = null;
    }
    if (PaiosShortcutDispatcher.instance.onSwitchModel ==
        _handleShortcutSwitchModel) {
      PaiosShortcutDispatcher.instance.onSwitchModel = null;
    }
    super.dispose();
  }

  void _handleShortcutNewChat() {
    if (!mounted) return;
    final engine = maybeReadChatController(context);
    if (engine == null || _isEngineBusy(engine)) return;
    PaiosNavigationHistory.instance.clearForward();
    final bool wasChatOpen = _isChatOpen;
    engine.startNewChat();
    setState(() {
      _isChatOpen = true;
      _showingNewsInSplit = false;
      _settingsForChatKey = null;
      _dismissedWhileGenerating = false;
      _chatDetailSessionKey = '__new_chat__';
      _lastObservedChatId = '0';
    });
    if (!wasChatOpen) {
      _latestOpenDetail?.call();
    }
  }

  void _handleShortcutToggleSidebar() {
    if (!mounted || !_latestIsSplit) return;
    setState(() {
      _sidebarCollapsed = !_sidebarCollapsed;
    });
  }

  void _handleShortcutSwitchModel() {
    if (!mounted) return;
    final engine = maybeReadChatController(context);
    if (engine == null || engine.isSwitchingModelConfig) return;
    if (supportsNativeSettingsPages) {
      openModelSelectorModal(context, engine);
    } else if (engine is RemotePaiosController &&
        !engine.isRemoteDisconnected) {
      _openRemoteModelSelectorModal(context, engine);
    }
  }

  /// Selects and opens an existing saved chat by `chatId` when the engine is not busy in another chat.
  Future<void> _openChatById(String chatId) async {
    if (!mounted) return;
    final engine = maybeReadChatController(context);
    if (engine == null) return;
    if (chatId == '0' || !engine.chats.containsKey(chatId)) return;
    if (_isEngineBusy(engine) && engine.currentChat != chatId) return;
    final bool wasChatOpen = _isChatOpen;
    if (engine.currentChat != chatId) {
      await engine.selectChat(chatId);
    }
    if (!mounted) return;
    setState(() {
      _isChatOpen = true;
      _showingNewsInSplit = false;
      _settingsForChatKey = null;
      _dismissedWhileGenerating = false;
    });
    if (!wasChatOpen) {
      _latestOpenDetail?.call();
    }
  }

  bool _isEngineBusy(PaiosChatController engine) {
    return engine.isLoading || engine.isGenerating || engine.isContinuing;
  }

  bool _isDemoBadgeActive(PaiosChatController engine) {
    if (!engine.isDemoMode) return false;
    return engine.modelInfo.isEmpty || engine.modelInfo["isDemoMode"] == true;
  }

  String _dictValueOrFallback(
    PaiosChatController engine,
    String key,
    String fallback,
  ) {
    final val = engine.dict.value(key).trim();
    if (val.isEmpty ||
        val == 'Loading...' ||
        val == key ||
        val.startsWith('!!!')) {
      return fallback;
    }
    return val;
  }

  /// Computes the compact label displayed in the top model-selector chip for the active backend/demo state.
  String _modelVersionChipLabel(PaiosChatController engine) {
    if (_isDemoBadgeActive(engine)) {
      return 'Demo • Nano Sim';
    }
    final state = engine.backendState;
    final String activeName = state.activeModelName.trim();
    if (state.isRemoteApi) {
      return activeName.isNotEmpty ? activeName : 'Remote API';
    }
    if (state.isLlama) {
      if (activeName.isNotEmpty) {
        return activeName;
      }
      if (state.isReady) {
        return _dictValueOrFallback(engine, 'gguf_loading', 'Loading…');
      }
      return _dictValueOrFallback(
        engine,
        'gguf_no_model_loaded',
        'Local GGUF',
      );
    }
    final version = engine.modelInfo["version"]?.toString().trim();
    if (version != null && version.isNotEmpty && version != "null") {
      return version;
    }
    if (!state.isReady) {
      return engine.dict.value("aicore_unavailable");
    }
    return engine.dict.value("loading");
  }

  Widget _buildModelSelectorChip(
    PaiosChatController engine,
    ColorScheme scheme, {
    required VoidCallback? onPressed,
  }) {
    final bool isDemoBadgeActive = _isDemoBadgeActive(engine);
    return ActionChip(
      tooltip: engine.dict.value("model_selector_title"),
      onPressed: onPressed,
      label: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Flexible(
            child: Text.rich(
              TextSpan(
                children: [
                  if (isDemoBadgeActive)
                    WidgetSpan(
                      alignment: PlaceholderAlignment.middle,
                      child: Padding(
                        padding: const EdgeInsets.only(right: 4),
                        child: Icon(
                          Icons.science_rounded,
                          size: 14,
                          color: scheme.onTertiaryContainer,
                        ),
                      ),
                    ),
                  TextSpan(
                    text: _modelVersionChipLabel(engine),
                  ),
                ],
              ),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: isDemoBadgeActive
                  ? TextStyle(
                      color: scheme.onTertiaryContainer,
                      fontWeight: FontWeight.w600,
                    )
                  : null,
            ),
          ),
          const SizedBox(width: 2),
          if (engine.isSwitchingModelConfig)
            const SizedBox(
              width: 14,
              height: 14,
              child: CircularProgressIndicator(
                strokeWidth: 2,
              ),
            )
          else
            Icon(
              Icons.keyboard_arrow_down_rounded,
              size: 16,
              color: isDemoBadgeActive ? scheme.onTertiaryContainer : null,
            ),
        ],
      ),
      labelPadding: const EdgeInsets.symmetric(horizontal: 5),
      visualDensity: VisualDensity.compact,
      materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
      backgroundColor: isDemoBadgeActive
          ? scheme.tertiaryContainer
          : scheme.surfaceContainerHigh,
      surfaceTintColor: Colors.transparent,
      elevation: 0,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(20),
        side: const BorderSide(color: Colors.transparent),
      ),
    );
  }

  /// Opens the remote-controller bottom sheet for switching models and thinking mode over the local web UI.
  Future<void> _openRemoteModelSelectorModal(
    BuildContext context,
    RemotePaiosController remote,
  ) async {
    remote.fetchModels();
    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      showDragHandle: true,
      builder: (BuildContext sheetContext) {
        return ListenableBuilder(
          listenable: remote,
          builder: (BuildContext ctx, _) {
            final scheme = Theme.of(ctx).colorScheme;
            final textTheme = Theme.of(ctx).textTheme;
            final allModels = remote.availableModels;
            final concreteModels = allModels
                .where((m) => (m['id'] ?? '').toString().trim() != 'paios-local')
                .toList();
            final models =
                concreteModels.isNotEmpty ? concreteModels : allModels;
            final activeVersion =
                (remote.modelInfo['version'] ?? '').toString().trim().toLowerCase();
            final activeLlamaName =
                (remote.llamaModelName ?? '').trim().toLowerCase();
            final bool busy =
                remote.isSwitchingModelConfig || remote.isGenerating;
            final bool showThinkingToggle =
                remote.thinkingAvailable || activeVersion.isNotEmpty;

            return SafeArea(
              top: false,
              child: ConstrainedBox(
                constraints: BoxConstraints(
                  maxHeight: MediaQuery.sizeOf(ctx).height * 0.75,
                ),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Padding(
                      padding: const EdgeInsets.fromLTRB(20, 4, 20, 12),
                      child: Row(
                        children: [
                          Expanded(
                            child: Text(
                              remote.dict.value("model_selector_title"),
                              style: textTheme.titleLarge?.copyWith(
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                          ),
                          if (remote.isFetchingModels ||
                              remote.isSwitchingModelConfig)
                            const SizedBox(
                              width: 18,
                              height: 18,
                              child: CircularProgressIndicator(strokeWidth: 2),
                            ),
                        ],
                      ),
                    ),
                    if (remote.isGenerating)
                      Padding(
                        padding: const EdgeInsets.fromLTRB(20, 0, 20, 12),
                        child: Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 12,
                            vertical: 8,
                          ),
                          decoration: BoxDecoration(
                            color: scheme.surfaceContainerHighest,
                            borderRadius: BorderRadius.circular(12),
                          ),
                          child: Text(
                            remote.dict.value("model_selector_locked_generating"),
                            style: textTheme.bodySmall?.copyWith(
                              color: scheme.onSurfaceVariant,
                            ),
                          ),
                        ),
                      ),
                    Flexible(
                      child: SingleChildScrollView(
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            if (remote.isFetchingModels && models.isEmpty)
                              const Padding(
                                padding: EdgeInsets.symmetric(vertical: 28),
                                child: Center(
                                  child: CircularProgressIndicator(),
                                ),
                              )
                            else if (models.isEmpty)
                              Padding(
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 20,
                                  vertical: 20,
                                ),
                                child: Text(
                                  remote.dict.value(
                                    "model_selector_none_available",
                                  ),
                                  style: textTheme.bodyMedium?.copyWith(
                                    color: scheme.onSurfaceVariant,
                                  ),
                                ),
                              )
                            else
                              for (final model in models)
                                Builder(
                                  builder: (context) {
                                    final id =
                                        (model['id'] ?? '').toString().trim();
                                    final ownedBy = (model['owned_by'] ?? '')
                                        .toString()
                                        .trim();
                                    final isGguf =
                                        ownedBy == 'paios-llama-cpp';
                                    final isRemoteApi =
                                        ownedBy == 'paios-remote-api';
                                    final remoteState = remote.backendState;
                                    final activeModelLower = remoteState
                                        .activeModelName
                                        .trim()
                                        .toLowerCase();
                                    final idLower = id.toLowerCase();
                                    final bool isActive = isGguf
                                        ? (remoteState.isLlama &&
                                            (model['loaded'] == true ||
                                                (activeModelLower.isNotEmpty &&
                                                    idLower ==
                                                        activeModelLower) ||
                                                (activeLlamaName.isNotEmpty &&
                                                    idLower ==
                                                        activeLlamaName) ||
                                                (activeVersion.isNotEmpty &&
                                                    idLower == activeVersion)))
                                        : isRemoteApi
                                            ? (remoteState.isRemoteApi &&
                                                (model['loaded'] == true ||
                                                    (activeModelLower
                                                            .isNotEmpty &&
                                                        idLower ==
                                                            activeModelLower) ||
                                                    (activeVersion.isNotEmpty &&
                                                        idLower ==
                                                            activeVersion)))
                                            : (remoteState.isAiCore &&
                                                activeVersion.isNotEmpty &&
                                                idLower == activeVersion);
                                    return ListTile(
                                      leading: Icon(
                                        isGguf
                                            ? Icons.memory_rounded
                                            : (isRemoteApi
                                                ? Icons.cloud_outlined
                                                : Icons.auto_awesome_rounded),
                                        color: isActive
                                            ? scheme.primary
                                            : scheme.onSurfaceVariant,
                                      ),
                                      title: Text(
                                        id,
                                        maxLines: 1,
                                        overflow: TextOverflow.ellipsis,
                                        style: TextStyle(
                                          fontWeight: isActive
                                              ? FontWeight.w600
                                              : FontWeight.normal,
                                        ),
                                      ),
                                      subtitle: Text(
                                        isGguf
                                            ? remote.dict
                                                .value("gguf_backend_llama")
                                            : (isRemoteApi
                                                ? 'Remote API'
                                                : remote.dict.value(
                                                    "gguf_backend_aicore")),
                                        maxLines: 1,
                                        overflow: TextOverflow.ellipsis,
                                      ),
                                      trailing: isActive
                                          ? Container(
                                              padding:
                                                  const EdgeInsets.symmetric(
                                                horizontal: 10,
                                                vertical: 4,
                                              ),
                                              decoration: BoxDecoration(
                                                color:
                                                    scheme.primaryContainer,
                                                borderRadius:
                                                    BorderRadius.circular(12),
                                              ),
                                              child: Text(
                                                remote.dict.value(
                                                  "model_selector_active",
                                                ),
                                                style: textTheme.labelSmall
                                                    ?.copyWith(
                                                  color: scheme
                                                      .onPrimaryContainer,
                                                  fontWeight: FontWeight.w600,
                                                ),
                                              ),
                                            )
                                          : null,
                                      enabled: !busy,
                                      onTap: busy || isActive
                                          ? null
                                          : () => remote.selectRemoteModel(
                                                id,
                                                ownedBy: ownedBy,
                                              ),
                                    );
                                  },
                                ),
                            if (showThinkingToggle) ...[
                              const Divider(height: 16),
                              SwitchListTile(
                                secondary: Icon(
                                  Icons.psychology_rounded,
                                  color: remote.enableThinking
                                      ? scheme.primary
                                      : scheme.onSurfaceVariant,
                                ),
                                title: Text(
                                  remote.dict.value("thinking_mode"),
                                ),
                                subtitle: Text(
                                  remote.dict.value("thinking_mode_desc"),
                                ),
                                value: remote.enableThinking,
                                onChanged: busy
                                    ? null
                                    : (bool value) =>
                                        remote.setRemoteEnableThinking(value),
                              ),
                            ],
                            const SizedBox(height: 12),
                          ],
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            );
          },
        );
      },
    );
  }

  int _chatMessageCount(dynamic chat) {
    if (chat is! Map) return 0;
    final cachedCount = chat["messageCount"];
    if (cachedCount is int) return cachedCount;
    final rawHistory = chat["history"];
    if (rawHistory is String && rawHistory.isNotEmpty) {
      try {
        final decoded = jsonDecode(rawHistory);
        if (decoded is List) return decoded.length;
      } catch (_) {}
    } else if (rawHistory is List) {
      return rawHistory.length;
    }
    return 0;
  }

  /// Returns true when the native app should promote Local GGUF setup (e.g. AICore unavailable or Demo Mode).
  bool _shouldShowLocalGgufSetupBanner(PaiosChatController engine) {
    if (!supportsNativeSettingsPages) return false;
    final state = engine.backendState;
    if ((state.isRemoteApi || state.isLlama) && state.isReady) {
      return false;
    }
    if (engine.isDemoMode) {
      // In Demo Mode `isAvailable` is forced true for the simulator, so real
      // AICore is not ready and the user should still be offered Local GGUF.
      return true;
    }
    try {
      final dynamic dynEngine = engine;
      if (dynEngine.isInitialized == false && dynEngine.isInitializing == true) {
        return false;
      }
    } catch (_) {}
    return !state.isReady;
  }

  Widget _buildLocalGgufSetupBanner(
    BuildContext context,
    PaiosChatController engine,
  ) {
    final scheme = Theme.of(context).colorScheme;
    final textTheme = Theme.of(context).textTheme;
    return Padding(
      padding: const EdgeInsets.fromLTRB(15, 10, 15, 6),
      child: Card(
        key: const ValueKey<String>('chats_local_gguf_setup_banner'),
        margin: EdgeInsets.zero,
        elevation: 0,
        color: scheme.secondaryContainer,
        clipBehavior: Clip.hardEdge,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(20),
          side: BorderSide(
            color: scheme.outlineVariant.withValues(alpha: 0.5),
          ),
        ),
        child: InkWell(
          onTap: () {
            openLlamaModelSettingsPage(context);
          },
          child: Padding(
            padding: const EdgeInsets.all(16),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Container(
                  width: 40,
                  height: 40,
                  decoration: BoxDecoration(
                    color: scheme.primary.withValues(alpha: 0.14),
                    borderRadius: BorderRadius.circular(12),
                  ),
                  child: Icon(
                    Icons.memory_rounded,
                    color: scheme.primary,
                    size: 22,
                  ),
                ),
                const SizedBox(width: 14),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        engine.dict.value("intro_gguf_fallback_title"),
                        style: textTheme.titleSmall?.copyWith(
                          color: scheme.onSecondaryContainer,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                      const SizedBox(height: 4),
                      Text(
                        engine.dict.value("intro_gguf_fallback_desc"),
                        style: textTheme.bodySmall?.copyWith(
                          color: scheme.onSecondaryContainer
                              .withValues(alpha: 0.85),
                          height: 1.35,
                        ),
                      ),
                      const SizedBox(height: 10),
                      Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Icon(
                            Icons.tune_rounded,
                            size: 16,
                            color: scheme.primary,
                          ),
                          const SizedBox(width: 6),
                          Flexible(
                            child: Text(
                              engine.dict.value("intro_gguf_fallback_cta"),
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: textTheme.labelLarge?.copyWith(
                                color: scheme.primary,
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                          ),
                          const SizedBox(width: 4),
                          Icon(
                            Icons.arrow_forward_rounded,
                            size: 16,
                            color: scheme.primary,
                          ),
                        ],
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildDisconnectedBanner(
    BuildContext context,
    PaiosChatController engine,
  ) {
    final scheme = Theme.of(context).colorScheme;
    final textTheme = Theme.of(context).textTheme;
    return Material(
      color: scheme.errorContainer,
      child: SafeArea(
        bottom: false,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
          child: Row(
            children: [
              Icon(
                Icons.cloud_off_rounded,
                size: 18,
                color: scheme.onErrorContainer,
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Text(
                  'Disconnected from PAIOS — reopen PAIOS on your phone',
                  style: textTheme.bodySmall?.copyWith(
                    color: scheme.onErrorContainer,
                    fontWeight: FontWeight.w500,
                  ),
                ),
              ),
              const SizedBox(width: 8),
              FilledButton.tonal(
                style: FilledButton.styleFrom(
                  backgroundColor: scheme.error,
                  foregroundColor: scheme.onError,
                  visualDensity: VisualDensity.compact,
                  tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                ),
                onPressed: () => engine.reconnectRemote(),
                child: const Text('Reconnect'),
              ),
            ],
          ),
        ),
      ),
    );
  }

  /// Renders the split-pane welcome/empty state when no chat, settings view, or news feed is open.
  Widget _buildEmptyDetailPane(
    BuildContext context,
    PaiosChatController engine,
  ) {
    final scheme = Theme.of(context).colorScheme;
    final textTheme = Theme.of(context).textTheme;

    return Stack(
      key: const ValueKey<String>('chats_empty_detail_pane'),
      children: [
        if (_sidebarCollapsed)
          Positioned(
            top: 12,
            left: 12,
            child: IconButton.filledTonal(
              tooltip: 'Show chat list',
              icon: Transform.flip(
                flipX: true,
                child: const Icon(Icons.view_sidebar_outlined),
              ),
              onPressed: () => setState(() => _sidebarCollapsed = false),
            ),
          ),
        Center(
          child: SingleChildScrollView(
            padding: const EdgeInsets.all(32),
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 440),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Container(
                    width: 84,
                    height: 84,
                    decoration: BoxDecoration(
                      color: scheme.primaryContainer,
                      borderRadius: BorderRadius.circular(28),
                    ),
                    padding: const EdgeInsets.all(16),
                    child: Image.asset(
                      'assets/images/logo.png',
                      fit: BoxFit.contain,
                      errorBuilder: (_, __, ___) => Icon(
                        Icons.auto_awesome_rounded,
                        size: 44,
                        color: scheme.onPrimaryContainer,
                      ),
                    ),
                  ),
                  const SizedBox(height: 20),
                  Text(
                    engine.dict.value("title"),
                    style: textTheme.headlineSmall?.copyWith(
                      fontWeight: FontWeight.bold,
                    ),
                    textAlign: TextAlign.center,
                  ),
                  const SizedBox(height: 10),
                  Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 12,
                      vertical: 6,
                    ),
                    decoration: BoxDecoration(
                      color: engine.isDemoMode
                          ? scheme.tertiaryContainer
                          : scheme.secondaryContainer,
                      borderRadius: BorderRadius.circular(16),
                    ),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(
                          engine.isDemoMode
                              ? Icons.science_rounded
                              : Icons.memory_rounded,
                          size: 16,
                          color: engine.isDemoMode
                              ? scheme.onTertiaryContainer
                              : scheme.onSecondaryContainer,
                        ),
                        const SizedBox(width: 6),
                        Text(
                          _modelVersionChipLabel(engine),
                          style: textTheme.labelMedium?.copyWith(
                            fontWeight: FontWeight.w600,
                            color: engine.isDemoMode
                                ? scheme.onTertiaryContainer
                                : scheme.onSecondaryContainer,
                          ),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(height: 16),
                  Text(
                    engine.dict.value("welcome"),
                    style: textTheme.bodyMedium?.copyWith(
                      color: scheme.onSurfaceVariant,
                      height: 1.45,
                    ),
                    textAlign: TextAlign.center,
                  ),
                  const SizedBox(height: 24),
                  FilledButton.icon(
                    key: const ValueKey<String>('empty_detail_new_chat_btn'),
                    icon: const Icon(Icons.add_rounded),
                    label: Text(engine.dict.value("new_chat")),
                    onPressed: _isEngineBusy(engine)
                        ? null
                        : () {
                            PaiosNavigationHistory.instance.clearForward();
                            engine.startNewChat();
                            setState(() {
                              _isChatOpen = true;
                              _showingNewsInSplit = false;
                              _settingsForChatKey = null;
                              _dismissedWhileGenerating = false;
                              _chatDetailSessionKey = '__new_chat__';
                              _lastObservedChatId = '0';
                            });
                          },
                  ),
                ],
              ),
            ),
          ),
        ),
      ],
    );
  }

  /// Builds the master chat list scaffold with pinned, active, and collapsible archived sections.
  Widget _buildMasterPane(
    BuildContext context,
    PaiosChatController engine, {
    required bool isSplit,
    required bool hasActiveChat,
    required VoidCallback openDetail,
  }) {
    final Cards cards = Cards(context: context);
    final ColorScheme scheme = Theme.of(context).colorScheme;

    Widget chatCard(dynamic chat, String key) {
      final String? rawName = chat["name"]?.toString();
      final String displayTitle = (rawName == null || rawName.isEmpty)
          ? engine.dict.value("loading")
          : (rawName == "Still loading"
              ? engine.dict.value("generating_title")
              : rawName);
      final bool isSelectedCard =
          isSplit && !_showingNewsInSplit && hasActiveChat && engine.currentChat == key;
      final String cardSubtitle = (engine.isLoading && engine.currentChat == key)
          ? engine.dict
              .value("generating_hint")
              .replaceAll(
                "%seconds%",
                ((engine.responseGenerationTimeMs ?? 10) / 1000)
                    .toStringAsFixed(2),
              )
              .replaceAll(
                "%tokens%",
                (engine.responseTokenCount ?? 0).toString(),
              )
              .replaceAll(
                "%tokenspersec%",
                ((engine.responseTokenCount ?? 0) /
                        ((engine.responseGenerationTimeMs ?? 10) / 1000))
                    .toStringAsFixed(2),
              )
          : "${engine.dict.value("updated")} ${formatTimeAgo(chat["updated"], engine.dict)}, ${engine.dict.value("messages")}: ${_chatMessageCount(chat)}";
      final VoidCallback cardAction =
          (_isEngineBusy(engine) && engine.currentChat != key)
              ? () {}
              : () async {
                  PaiosNavigationHistory.instance.clearForward();
                  if (engine.currentChat != key) {
                    await engine.selectChat(key);
                  }
                  if (!mounted) return;
                  setState(() {
                    _isChatOpen = true;
                    _showingNewsInSplit = false;
                    _settingsForChatKey = null;
                    _dismissedWhileGenerating = false;
                  });
                  openDetail();
                };

      if (!supportsNativeSettingsPages) {
        return CardContents.tap(
          title: displayTitle,
          subtitle: cardSubtitle,
          selected: isSelectedCard,
          action: cardAction,
        );
      }

      return CardContents.doubleTap(
        title: displayTitle,
        subtitle: cardSubtitle,
        selected: isSelectedCard,
        action: cardAction,
        icon: Icons.tune_rounded,
        secondAction: () async {
          PaiosNavigationHistory.instance.clearForward();
          final bool busy = _isEngineBusy(engine);
          if (isSplit) {
            if (!busy && engine.currentChat != key) {
              await engine.selectChat(key);
            } else {
              engine.chats[key] = engine.chats[key] ?? {};
            }
            if (!mounted) return;
            setState(() {
              _isChatOpen = true;
              _showingNewsInSplit = false;
              _settingsForChatKey = key;
              _dismissedWhileGenerating = false;
            });
            openDetail();
            return;
          }
          if (!busy && engine.currentChat != key) {
            await engine.selectChat(key);
          } else {
            engine.chats[key] = engine.chats[key] ?? {};
          }
          if (!context.mounted) return;
          await showChatSettingsSheet(context, chatId: key);
        },
      );
    }

    int getChatUpdated(dynamic key) {
      final chat = engine.chats[key];
      if (chat is Map && chat["updated"] != null) {
        final u = chat["updated"];
        if (u is int) return u;
        if (u is String) return int.tryParse(u) ?? 0;
      }
      return 0;
    }

    final allValidKeys = engine.chats.keys
        .where((k) => k != "testing" && k != "0")
        .map((k) => k.toString())
        .toList()
      ..sort((a, b) => getChatUpdated(b).compareTo(getChatUpdated(a)));

    final pinnedChatKeys = allValidKeys.where((key) {
      final chat = engine.chats[key];
      return (chat is Map && (chat["pinned"] ?? false) == true);
    }).toList();

    final otherChatKeys = allValidKeys.where((key) {
      final chat = engine.chats[key];
      final isPinned = chat is Map && (chat["pinned"] ?? false) == true;
      final isArchived = chat is Map && (chat["isArchived"] ?? false) == true;
      return !isPinned && !isArchived;
    }).toList();

    final archivedChatKeys = allValidKeys.where((key) {
      final chat = engine.chats[key];
      final isPinned = chat is Map && (chat["pinned"] ?? false) == true;
      final isArchived = chat is Map && (chat["isArchived"] ?? false) == true;
      return !isPinned && isArchived;
    }).toList();

    return Scaffold(
      key: const ValueKey<String>('chats_master_scaffold'),
      floatingActionButton: FloatingActionButton.extended(
        icon: const Icon(Icons.add_rounded),
        materialTapTargetSize: MaterialTapTargetSize.padded,
        isExtended: true,
        label: Text(engine.dict.value("new_chat")),
        enableFeedback: true,
        tooltip: engine.dict.value("new_chat"),
        onPressed: _isEngineBusy(engine)
            ? () {}
            : () {
                PaiosNavigationHistory.instance.clearForward();
                engine.startNewChat();
                setState(() {
                  _isChatOpen = true;
                  _showingNewsInSplit = false;
                  _settingsForChatKey = null;
                  _dismissedWhileGenerating = false;
                  _chatDetailSessionKey = '__new_chat__';
                  _lastObservedChatId = '0';
                });
                openDetail();
              },
      ),
      body: CustomScrollView(
        slivers: <Widget>[
          SliverAppBar.large(
            scrolledUnderElevation: 0,
            surfaceTintColor: Colors.transparent,
            backgroundColor: scheme.surface,
            automaticallyImplyLeading: false,
            leadingWidth: 0,
            titleSpacing: 16,
            title: Row(
              crossAxisAlignment: CrossAxisAlignment.center,
              children: [
                Text(engine.dict.value("title")),
                Flexible(
                  child: Padding(
                    padding: const EdgeInsets.only(left: 10),
                    child: _buildModelSelectorChip(
                      engine,
                      scheme,
                      onPressed: supportsNativeSettingsPages
                          ? (engine.isSwitchingModelConfig
                              ? null
                              : () {
                                  openModelSelectorModal(context, engine);
                                })
                          : ((engine is RemotePaiosController &&
                                  !engine.isSwitchingModelConfig &&
                                  !engine.isRemoteDisconnected)
                              ? () {
                                  _openRemoteModelSelectorModal(
                                    context,
                                    engine,
                                  );
                                }
                              : null),
                    ),
                  ),
                ),
              ],
            ),
            actions: [
              if (supportsNativeSettingsPages) ...[
                ListenableBuilder(
                  listenable: NewsRepository.instance,
                  builder: (BuildContext context, Widget? _) {
                    final int unread = NewsRepository.instance.unreadCount;
                    return IconButton(
                      isSelected: isSplit && _showingNewsInSplit,
                      onPressed: () {
                        if (isSplit) {
                          setState(() {
                            _showingNewsInSplit = true;
                            _settingsForChatKey = null;
                          });
                          openDetail();
                        } else {
                          openNewsPage(context);
                        }
                      },
                      tooltip: 'News & Updates',
                      icon: Badge(
                        isLabelVisible: unread > 0,
                        label: Text('$unread'),
                        child: const Icon(Icons.campaign_outlined),
                      ),
                      selectedIcon: Badge(
                        isLabelVisible: unread > 0,
                        label: Text('$unread'),
                        child: const Icon(Icons.campaign_rounded),
                      ),
                    );
                  },
                ),
                IconButton(
                  onPressed: () => openArchivedChatsPage(context),
                  tooltip: engine.dict.value("archived_chats"),
                  icon: Badge(
                    isLabelVisible: archivedChatKeys.isNotEmpty,
                    label: Text(archivedChatKeys.length.toString()),
                    child: const Icon(Icons.archive_outlined),
                  ),
                ),
                IconButton(
                  onPressed: () => openSettingsPage(context),
                  tooltip: engine.dict.value("settings"),
                  icon: const Icon(Icons.settings_rounded),
                ),
              ],
            ],
            pinned: true,
          ),
          SliverSafeArea(
            top: false,
            bottom: false,
            right: !isSplit,
            sliver: SliverToBoxAdapter(
              child: PaiosMotionBlur(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    if (_shouldShowLocalGgufSetupBanner(engine))
                      _buildLocalGgufSetupBanner(context, engine),
                    if (engine.isLoading && engine.currentChat == "0")
                      Category.settings(
                        title: engine.dict.value("new_chat"),
                        context: context,
                      ),
                    if (engine.isLoading && engine.currentChat == "0")
                      cards.cardGroup([
                        CardContents.tap(
                          selected: isSplit &&
                              !_showingNewsInSplit &&
                              hasActiveChat &&
                              engine.currentChat == "0",
                          action: () {
                            PaiosNavigationHistory.instance.clearForward();
                            setState(() {
                              _isChatOpen = true;
                              _showingNewsInSplit = false;
                              _settingsForChatKey = null;
                              _dismissedWhileGenerating = false;
                            });
                            openDetail();
                          },
                        title: engine.dict.value("loading"),
                        subtitle: engine.dict
                            .value("generating_hint")
                            .replaceAll(
                              "%seconds%",
                              ((engine.responseGenerationTimeMs ?? 10) / 1000)
                                  .toStringAsFixed(2),
                            )
                            .replaceAll(
                              "%tokens%",
                              (engine.responseTokenCount ?? 0).toString(),
                            )
                            .replaceAll(
                              "%tokenspersec%",
                              ((engine.responseTokenCount ?? 0) /
                                      ((engine.responseGenerationTimeMs ??
                                              10) /
                                          1000))
                                  .toStringAsFixed(2),
                            ),
                      ),
                    ]),
                  if (pinnedChatKeys.isNotEmpty) ...[
                    Category.settings(
                      title: engine.dict.value("pinned_chats"),
                      context: context,
                    ),
                    cards.cardGroup(
                      pinnedChatKeys.map((key) {
                        Map chat = engine.chats[key] ??
                            {
                              "name": engine.dict.value("new_chat"),
                              "tokens": "0",
                              "history": "[]",
                              "created": DateTime.now()
                                  .millisecondsSinceEpoch
                                  .toString(),
                              "updated": DateTime.now()
                                  .millisecondsSinceEpoch
                                  .toString(),
                            };
                        return chatCard(chat, key);
                      }).toList(),
                    ),
                  ],
                  if (otherChatKeys.isNotEmpty) ...[
                    Category.settings(
                      title: engine.dict.value(
                        pinnedChatKeys.isNotEmpty ? "other_chats" : "your_chats",
                      ),
                      context: context,
                    ),
                    cards.cardGroup(
                      otherChatKeys.map((key) {
                        Map chat = engine.chats[key] ??
                            {
                              "name": engine.dict.value("new_chat"),
                              "tokens": "0",
                              "history": "[]",
                              "created": DateTime.now()
                                  .millisecondsSinceEpoch
                                  .toString(),
                              "updated": DateTime.now()
                                  .millisecondsSinceEpoch
                                  .toString(),
                            };
                        return chatCard(chat, key);
                      }).toList(),
                    ),
                  ],
                  if (archivedChatKeys.isNotEmpty) ...[
                    Category.settings(
                      title:
                          "${engine.dict.value("archived")} (${archivedChatKeys.length})",
                      context: context,
                    ),
                    cards.cardGroup([
                      CardContents.doubleTap(
                        title: engine.dict.value("archived_chats"),
                        subtitle:
                            "${archivedChatKeys.length} ${engine.dict.value("chats")}",
                        icon: isArchivedExpanded
                            ? Icons.keyboard_arrow_up_rounded
                            : Icons.keyboard_arrow_down_rounded,
                        action: () {
                          setState(() {
                            isArchivedExpanded = !isArchivedExpanded;
                          });
                        },
                        secondAction: () {
                          setState(() {
                            isArchivedExpanded = !isArchivedExpanded;
                          });
                        },
                      ),
                      if (isArchivedExpanded)
                        ...archivedChatKeys.map((key) {
                          Map chat = engine.chats[key] ??
                              {
                                "name": engine.dict.value("new_chat"),
                                "tokens": "0",
                                "history": "[]",
                                "created": DateTime.now()
                                    .millisecondsSinceEpoch
                                    .toString(),
                                "updated": DateTime.now()
                                    .millisecondsSinceEpoch
                                    .toString(),
                              };
                          return chatCard(chat, key);
                        }),
                    ]),
                  ],
                  text.info(
                    title: _isEngineBusy(engine)
                        ? engine.dict.value("still_generating")
                        : engine.dict
                            .value(
                              engine.chats.isEmpty ? "no_chats" : "chats_desc",
                            )
                            .replaceAll(
                              "%chatnum%",
                              engine.chats.length.toString(),
                            ),
                    subtitle: engine.chats.isEmpty
                        ? engine.dict.value("new_chat")
                        : "",
                    action: engine.chats.isNotEmpty
                        ? () {}
                        : _isEngineBusy(engine)
                            ? () {}
                            : () {
                                PaiosNavigationHistory.instance.clearForward();
                                engine.startNewChat();
                                setState(() {
                                  _isChatOpen = true;
                                  _showingNewsInSplit = false;
                                  _settingsForChatKey = null;
                                  _dismissedWhileGenerating = false;
                                  _chatDetailSessionKey = '__new_chat__';
                                  _lastObservedChatId = '0';
                                });
                                openDetail();
                              },
                    context: context,
                  ),
                  const SizedBox(height: 75),
                ],
              ),
            ),
          ),
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final engine = watchChatController(context);
    final String currentId = engine.currentChat;
    if (_isChatOpen && _lastObservedChatId == '0' && currentId != '0') {
      // Active new chat was just persisted on its first message/answer; keep
      // _chatDetailSessionKey stable so AnimatedSwitcher does not re-animate ChatPage.
      _lastObservedChatId = currentId;
    } else if (currentId != _lastObservedChatId) {
      _lastObservedChatId = currentId;
      _chatDetailSessionKey = currentId != '0' ? currentId : '__new_chat__';
    }

    final bool hasEngineChat = !_dismissedWhileGenerating &&
        currentId != "0" &&
        engine.chats.containsKey(currentId);
    final bool hasValidSettingsChat = supportsNativeSettingsPages &&
        _settingsForChatKey != null &&
        (_settingsForChatKey == "0" ||
            engine.chats.containsKey(_settingsForChatKey));
    final String? activeSettingsKey =
        hasValidSettingsChat ? _settingsForChatKey : null;
    final bool showingNews =
        supportsNativeSettingsPages && _showingNewsInSplit;
    final bool hasActiveChat =
        _isChatOpen || hasEngineChat || activeSettingsKey != null || showingNews;
    final Object detailKey = showingNews
        ? const ValueKey<String>('chats_detail_news')
        : (activeSettingsKey != null
            ? ValueKey<String>('chat_settings_$activeSettingsKey')
            : ValueKey<String>(_chatDetailSessionKey));

    return Material(
      color: Theme.of(context).scaffoldBackgroundColor,
      child: Column(
        children: [
          if (engine.isRemoteDisconnected)
            _buildDisconnectedBanner(context, engine),
          Expanded(
            child: M3xAdaptiveMasterDetail(
              hasSelection: hasActiveChat,
              detailKey: detailKey,
              masterCollapsed: _sidebarCollapsed,
              onDetailClosed: () {
                if (!mounted) return;
                final bool wasOpen = _isChatOpen || hasEngineChat;
                final String closedChatId = engine.currentChat;
                final bool busy = _isEngineBusy(engine);
                setState(() {
                  _isChatOpen = false;
                  _showingNewsInSplit = false;
                  _settingsForChatKey = null;
                  _dismissedWhileGenerating = busy;
                });
                if (!busy) {
                  engine.currentChat = "0";
                  engine.context.clear();
                  engine.contextSize = 0;
                }
                if (wasOpen &&
                    closedChatId != "0" &&
                    closedChatId != "testing" &&
                    engine.chats.containsKey(closedChatId)) {
                  PaiosNavigationHistory.instance.recordPopped(
                    'chat_$closedChatId',
                    () => _openChatById(closedChatId),
                  );
                }
              },
              masterBuilder: (context, isSplit, openDetail) {
                _latestIsSplit = isSplit;
                _latestOpenDetail = openDetail;
                if (!isSplit) {
                  return _buildMasterPane(
                    context,
                    engine,
                    isSplit: false,
                    hasActiveChat: hasActiveChat,
                    openDetail: openDetail,
                  );
                }
                return ScaffoldMessenger(
                  child: Builder(
                    builder: (masterContext) => _buildMasterPane(
                      masterContext,
                      engine,
                      isSplit: true,
                      hasActiveChat: hasActiveChat,
                      openDetail: openDetail,
                    ),
                  ),
                );
              },
              detailBuilder: (context, isSplit, closeDetail) {
                final Widget detail = showingNews
                    ? NewsPage(
                        embedded: true,
                        onClose: () {
                          if (!mounted) return;
                          setState(() => _showingNewsInSplit = false);
                          if (!isSplit) {
                            closeDetail();
                          }
                        },
                      )
                    : (isSplit &&
                            activeSettingsKey != null &&
                            supportsNativeSettingsPages)
                        ? buildChatSettingsView(
                            chatId: activeSettingsKey,
                            embedded: true,
                            onClose: () {
                              if (!mounted) return;
                              setState(() {
                                _settingsForChatKey = null;
                                if (engine.currentChat != "0" &&
                                    !engine.chats
                                        .containsKey(engine.currentChat)) {
                                  _isChatOpen = false;
                                  engine.currentChat = "0";
                                  engine.context.clear();
                                  engine.contextSize = 0;
                                }
                              });
                            },
                          )
                        : ChatPage(
                            embedded: isSplit,
                            onClose: () {
                              final String closedChatId = engine.currentChat;
                              final bool busy = _isEngineBusy(engine);
                              setState(() {
                                _isChatOpen = false;
                                _showingNewsInSplit = false;
                                _settingsForChatKey = null;
                                _dismissedWhileGenerating = busy;
                              });
                              if (!busy) {
                                engine.currentChat = "0";
                                engine.context.clear();
                                engine.contextSize = 0;
                              }
                              if (closedChatId != "0" &&
                                  closedChatId != "testing" &&
                                  engine.chats.containsKey(closedChatId)) {
                                PaiosNavigationHistory.instance.recordPopped(
                                  'chat_$closedChatId',
                                  () => _openChatById(closedChatId),
                                );
                              }
                              closeDetail();
                            },
                            isSidebarCollapsed: _sidebarCollapsed,
                            onToggleSidebar: isSplit
                                ? () => setState(
                                      () => _sidebarCollapsed =
                                          !_sidebarCollapsed,
                                    )
                                : null,
                            onOpenChatSettings: (isSplit &&
                                    supportsNativeSettingsPages)
                                ? () {
                                    final targetKey = engine.currentChat;
                                    engine.chats[targetKey] =
                                        engine.chats[targetKey] ?? {};
                                    setState(() {
                                      _isChatOpen = true;
                                      _showingNewsInSplit = false;
                                      _settingsForChatKey = targetKey;
                                    });
                                  }
                                : null,
                          );
                return isSplit ? ScaffoldMessenger(child: detail) : detail;
              },
              emptyDetailBuilder: (context) =>
                  _buildEmptyDetailPane(context, engine),
            ),
          ),
        ],
      ),
    );
  }
}
