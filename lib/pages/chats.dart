import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:geminilocal/controllers/paios_chat_controller.dart';
import 'package:geminilocal/controllers/remote_paios_controller.dart';
import 'package:geminilocal/pages/chat.dart';
import 'package:geminilocal/pages/news.dart';
import 'package:geminilocal/pages/support/platform_bridge_stub.dart'
    if (dart.library.io) 'package:geminilocal/pages/support/platform_bridge_io.dart';
import 'package:geminilocal/pages/support/paios_motion_blur.dart';
import 'package:geminilocal/storage/news_repository.dart';
import 'package:m3x_ui/m3x_ui.dart' show M3xAdaptiveMasterDetail;
import 'support/elements.dart';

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

  @override
  void initState() {
    super.initState();
    if (supportsNativeSettingsPages) {
      NewsRepository.instance.ensureInitialized();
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

  String _modelVersionChipLabel(PaiosChatController engine) {
    if (_isDemoBadgeActive(engine)) {
      return 'Demo • Nano Sim';
    }
    if (engine is RemotePaiosController) {
      if (engine.inferenceBackend == 'llama_cpp') {
        final String? remoteLlamaName = engine.llamaModelName?.trim();
        if (remoteLlamaName != null && remoteLlamaName.isNotEmpty) {
          return remoteLlamaName;
        }
        return _dictValueOrFallback(
          engine,
          'gguf_no_model_loaded',
          'Local GGUF',
        );
      }
    } else {
      try {
        final dynamic dynEngine = engine;
        final dynamic llamaService = dynEngine.llamaService;
        if (llamaService?.isLoadingModel == true) {
          return _dictValueOrFallback(engine, 'gguf_loading', 'Loading…');
        }
        // NOTE: `isLlamaBackend` is an extension getter on AIEngine and cannot
        // be invoked on `dynamic` (throws NoSuchMethodError). Read the real
        // instance field `config.inferenceBackend` instead.
        final String? backend = dynEngine.config?.inferenceBackend as String?;
        if (backend == 'remote_api') {
          try {
            final String? remoteModel =
                dynEngine.config?.remoteApiActiveModelId as String?;
            if (remoteModel != null && remoteModel.trim().isNotEmpty) {
              return remoteModel.trim();
            }
          } catch (_) {}
          return 'Remote API';
        }
        final bool isLlamaBackend = backend == 'llama_cpp';
        if (isLlamaBackend) {
          final String? loadedName = llamaService?.loadedModelName as String?;
          if (loadedName != null && loadedName.trim().isNotEmpty) {
            return loadedName.trim();
          }
          return _dictValueOrFallback(
            engine,
            'gguf_no_model_loaded',
            'Local GGUF',
          );
        }
      } catch (_) {
        // Non-native controllers do not expose local llamaService/config fields.
      }
    }
    final version = engine.modelInfo["version"]?.toString().trim();
    if (version != null && version.isNotEmpty && version != "null") {
      return version;
    }
    final status = engine.modelInfo["status"]?.toString().toLowerCase();
    final available = engine.modelInfo["available"];
    final statusCode = engine.modelInfo["statusCode"];
    final bool isUnavailable = !engine.isAiCoreAvailable ||
        status == "unavailable" ||
        available == false ||
        available?.toString().toLowerCase() == "false" ||
        (engine.modelInfo.isNotEmpty &&
            (statusCode == 0 || statusCode?.toString() == "0"));
    if (isUnavailable) {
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
                                    final idLower = id.toLowerCase();
                                    final bool isActive = isGguf
                                        ? (remote.inferenceBackend ==
                                                'llama_cpp' &&
                                            (model['loaded'] == true ||
                                                (activeLlamaName.isNotEmpty &&
                                                    idLower ==
                                                        activeLlamaName) ||
                                                (activeVersion.isNotEmpty &&
                                                    idLower == activeVersion)))
                                        : (remote.inferenceBackend !=
                                                'llama_cpp' &&
                                            activeVersion.isNotEmpty &&
                                            idLower == activeVersion);
                                    return ListTile(
                                      leading: Icon(
                                        isGguf
                                            ? Icons.memory_rounded
                                            : Icons.auto_awesome_rounded,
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
                                            : remote.dict
                                                .value("gguf_backend_aicore"),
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

  bool _shouldShowLocalGgufSetupBanner(PaiosChatController engine) {
    if (!supportsNativeSettingsPages) return false;
    bool isLlamaModelLoaded = false;
    bool isLlamaLoading = false;
    bool isRealAiCoreReady = false;
    try {
      final dynamic dynEngine = engine;
      final String? backend = dynEngine.config?.inferenceBackend as String?;
      if (backend == 'remote_api') {
        bool remoteReady = false;
        try {
          remoteReady = dynEngine.isRemoteApiReady == true;
        } catch (_) {
          final String activeProfileId =
              (dynEngine.config?.remoteApiActiveProfileId as String? ?? '')
                  .trim();
          final String activeModelId =
              (dynEngine.config?.remoteApiActiveModelId as String? ?? '')
                  .trim();
          if (activeProfileId.isNotEmpty) {
            final dynamic rawProfiles = dynEngine.config?.remoteApiProfiles;
            if (rawProfiles is List) {
              for (final dynamic item in rawProfiles) {
                if (item is Map &&
                    (item['id'] ?? '').toString().trim() == activeProfileId) {
                  final String fallbackModel =
                      (item['defaultModel'] ?? '').toString().trim();
                  remoteReady =
                      activeModelId.isNotEmpty || fallbackModel.isNotEmpty;
                  break;
                }
              }
            }
          }
        }
        if (remoteReady) {
          return false;
        }
      }
      isLlamaModelLoaded = dynEngine.llamaService?.isModelLoaded == true;
      isLlamaLoading = dynEngine.llamaService?.isLoadingModel == true;
      if (isLlamaModelLoaded || isLlamaLoading) {
        return false;
      }
      if (engine.isDemoMode) {
        // In Demo Mode `isAvailable` is forced true for the simulator, so real
        // AICore is not ready and the user should still be offered Local GGUF.
        return true;
      }
      if (dynEngine.isInitialized == false && dynEngine.isInitializing == true) {
        return false;
      }
      final bool isAvailable = dynEngine.isAvailable is bool
          ? dynEngine.isAvailable as bool
          : engine.isAiCoreAvailable;
      isRealAiCoreReady = isAvailable && engine.isAiCoreAvailable;
    } catch (_) {
      return false;
    }
    return !isRealAiCoreReady;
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
        secondAction: _isEngineBusy(engine)
            ? () {}
            : () async {
                if (isSplit) {
                  if (engine.currentChat != key) {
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
                if (engine.currentChat != key) {
                  await engine.selectChat(key);
                }
                if (!context.mounted) return;
                await showChatSettingsSheet(context);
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
              },
              masterBuilder: (context, isSplit, openDetail) {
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
