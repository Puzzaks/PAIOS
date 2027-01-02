import 'dart:io';

import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/material.dart';
import 'package:geminilocal/pages/settings/feature_matrix.dart';
import 'package:geminilocal/pages/settings/local_server.dart';
import 'package:geminilocal/pages/settings/logs.dart';
import 'package:geminilocal/pages/settings/prompts.dart';
import 'package:geminilocal/pages/settings/resources.dart';
import 'package:hive_flutter/hive_flutter.dart';
import 'package:provider/provider.dart';
import 'package:url_launcher/url_launcher.dart';
import 'package:in_app_review/in_app_review.dart';
import 'package:m3x/m3x.dart'
    hide
        Cards,
        CardContents,
        Category,
        TextPart,
        text,
        Dictionary,
        AnalyticsService,
        GitHubExplorerPage;
import '../engine.dart';
import 'github_explorer_page.dart';
import 'support/elements.dart';
import 'support/paios_motion_blur.dart';
import 'package:geminilocal/pages/settings/model.dart';
import 'package:geminilocal/pages/settings/doc_explorer.dart';
import 'package:geminilocal/services/doc_service.dart';
import 'package:geminilocal/pages/settings/extensions.dart';
import 'package:geminilocal/pages/settings/storage.dart';
import 'package:geminilocal/pages/settings/keyboard_shortcuts.dart';
import 'package:geminilocal/services/keyboard_shortcuts_service.dart';

/// Top-level detail destinations hosted by `SettingsPage`'s adaptive master-detail shell.
enum SettingsSection {
  model,
  prompts,
  extensions,
  localServer,
  shortcuts,
  storage,
  logs,
  resources,
  featureMatrix,
  github,
  docs,
}

/// Adaptive master-detail Settings hub hosting categorized preferences and nested detail navigation on wide screens.
class SettingsPage extends StatefulWidget {
  final SettingsSection? initialSection;
  final WidgetBuilder? initialDetailSubpageBuilder;
  final String? initialDetailSubpageName;

  const SettingsPage({
    super.key,
    this.initialSection,
    this.initialDetailSubpageBuilder,
    this.initialDetailSubpageName,
  });

  @override
  SettingsPageState createState() => SettingsPageState();
}

/// Tracks nested detail `Navigator` stack depth so `PopScope` pops subpages before leaving `SettingsPage`.
class _SettingsDetailNavObserver extends NavigatorObserver {
  final VoidCallback onStackChanged;

  _SettingsDetailNavObserver({required this.onStackChanged});

  @override
  void didPush(Route<dynamic> route, Route<dynamic>? previousRoute) {
    super.didPush(route, previousRoute);
    onStackChanged();
  }

  @override
  void didPop(Route<dynamic> route, Route<dynamic>? previousRoute) {
    super.didPop(route, previousRoute);
    onStackChanged();
  }

  @override
  void didRemove(Route<dynamic> route, Route<dynamic>? previousRoute) {
    super.didRemove(route, previousRoute);
    onStackChanged();
  }

  @override
  void didReplace({Route<dynamic>? newRoute, Route<dynamic>? oldRoute}) {
    super.didReplace(newRoute: newRoute, oldRoute: oldRoute);
    onStackChanged();
  }
}

class SettingsPageState extends State<SettingsPage> {
  bool _isDefaultAssistant = false;
  bool _hasRequestedReview = false;
  bool _isSyncingOnline = false;
  SettingsSection? _selectedSection;
  WidgetBuilder? _pendingInitialSubpageBuilder;
  String? _pendingInitialSubpageName;
  GlobalKey<NavigatorState> _detailNavKey = GlobalKey<NavigatorState>();
  bool _detailCanPop = false;
  late _SettingsDetailNavObserver _detailNavObserver =
      _SettingsDetailNavObserver(onStackChanged: _syncDetailCanPop);

  void _syncDetailCanPop() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      final bool canPop = _detailNavKey.currentState?.canPop() ?? false;
      if (_detailCanPop != canPop) {
        setState(() => _detailCanPop = canPop);
      }
    });
  }

  void _resetDetailNavigator() {
    _pendingInitialSubpageBuilder = null;
    _pendingInitialSubpageName = null;
    _detailNavKey = GlobalKey<NavigatorState>();
    _detailNavObserver =
        _SettingsDetailNavObserver(onStackChanged: _syncDetailCanPop);
    _detailCanPop = false;
  }

  bool get _isAndroid {
    if (kIsWeb) return false;
    try {
      return Platform.isAndroid;
    } catch (_) {
      return false;
    }
  }

  String _t(AIEngine engine, String key, String fallback) {
    return engine.dict.tryValue(key) ?? fallback;
  }

  String _currentLanguageLabel(AIEngine engine) {
    for (final language in engine.dict.languages) {
      if (language["id"] == engine.dict.locale) {
        final origin = language["origin"]?.toString();
        if (origin != null && origin.isNotEmpty) return origin;
      }
    }
    return engine.dict.locale;
  }

  String _modelSubtitle(AIEngine engine) {
    if (engine.isDemoMode) {
      return 'Demo Mode • Simulated Nano v4';
    }
    if (engine.isRemoteApiBackend) {
      final profile = engine.activeRemoteApiProfile;
      final modelName = engine.activeRemoteApiModelName;
      if (profile != null &&
          profile.name.isNotEmpty &&
          profile.name != modelName) {
        return "$modelName • ${profile.name}";
      }
      if (modelName == 'Remote API') {
        return 'Remote API';
      }
      return "$modelName • Remote API";
    }
    if (engine.isLlamaBackend) {
      return "${engine.activeModelName} • ${engine.dict.value('gguf_backend_llama')}";
    }
    final stageText = engine.activeReleaseStage.toLowerCase() == 'preview'
        ? _t(engine, 'channel_preview', 'Preview')
        : _t(engine, 'channel_stable', 'Stable');
    final base = "${engine.activeModelName} • $stageText";
    if (engine.isAICoreBeta) {
      return "$base (${_t(engine, 'aicore_beta_badge', 'Beta')})";
    }
    return base;
  }

  String _extensionsSubtitle(AIEngine engine) {
    final meshState = engine.enableMesh
        ? _t(engine, 'mesh_status_on', 'Mesh ON')
        : _t(engine, 'mesh_status_off', 'Mesh OFF');
    final toolCount = engine.toolRegistry.tools.length;
    final toolWord = toolCount == 1
        ? _t(engine, 'tool_singular', 'tool')
        : _t(engine, 'tool_plural', 'tools');
    return "$meshState • $toolCount $toolWord";
  }

  String _localServerSubtitle(AIEngine engine) {
    if (engine.localServerRunning) {
      final mode = engine.localServerAllowLan ? 'LAN' : 'USB';
      return "Running on :${engine.localServerPort} ($mode)";
    }
    return _t(engine, 'local_server_stopped', 'Stopped');
  }

  @override
  void initState() {
    super.initState();
    _selectedSection = widget.initialSection;
    _pendingInitialSubpageBuilder = widget.initialDetailSubpageBuilder;
    _pendingInitialSubpageName = widget.initialDetailSubpageName;
    if (_isAndroid) {
      _checkAssistantStatus();
    }
    _checkReviewStatus();
  }

  void _checkReviewStatus() {
    try {
      final box = Hive.box('paios_storage');
      final hasReview =
          box.get('hasRequestedReview', defaultValue: false) == true;
      if (mounted) setState(() => _hasRequestedReview = hasReview);
    } catch (_) {}
  }

  Future<void> _checkAssistantStatus() async {
    try {
      final isDef = await Provider.of<AIEngine>(context, listen: false)
          .gemini
          .isDefaultAssistant();
      if (mounted) setState(() => _isDefaultAssistant = isDef);
    } catch (_) {}
  }

  Future<void> _openPlayStoreReview() async {
    try {
      final box = Hive.box('paios_storage');
      await box.put('hasRequestedReview', true);
      if (mounted) setState(() => _hasRequestedReview = true);
    } catch (_) {}

    try {
      final inAppReview = InAppReview.instance;
      if (await inAppReview.isAvailable()) {
        await inAppReview.requestReview();
      } else {
        await _launchStoreFallback();
      }
    } catch (_) {
      await _launchStoreFallback();
    }
  }

  Future<void> _launchStoreFallback() async {
    final selfPkg = AIEngine.canonicalExtensionId('paios');
    try {
      final marketUri = Uri.parse('market://details?id=$selfPkg');
      final webUri =
          Uri.parse('https://play.google.com/store/apps/details?id=$selfPkg');
      final launched =
          await launchUrl(marketUri, mode: LaunchMode.externalApplication);
      if (!launched) {
        await launchUrl(webUri, mode: LaunchMode.externalApplication);
      }
    } catch (_) {
      try {
        final webUri =
            Uri.parse('https://play.google.com/store/apps/details?id=$selfPkg');
        await launchUrl(webUri, mode: LaunchMode.externalApplication);
      } catch (_) {}
    }
  }

  /// Builds the concrete settings page widget for a given `SettingsSection`.
  Widget _buildDetailSection(
    SettingsSection section, {
    required bool embedded,
    VoidCallback? onBack,
  }) {
    switch (section) {
      case SettingsSection.model:
        return ModelSettings(embedded: embedded, onBack: onBack);
      case SettingsSection.prompts:
        return PromptsPage(embedded: embedded, onBack: onBack);
      case SettingsSection.extensions:
        return ExtensionsSettingsPage(embedded: embedded, onBack: onBack);
      case SettingsSection.localServer:
        return LocalServerSettingsPage(embedded: embedded, onBack: onBack);
      case SettingsSection.shortcuts:
        return KeyboardShortcutsSettingsPage(
          embedded: embedded,
          onBack: onBack,
        );
      case SettingsSection.storage:
        return StorageSettings(embedded: embedded, onBack: onBack);
      case SettingsSection.logs:
        return LogsPage(embedded: embedded, onBack: onBack);
      case SettingsSection.resources:
        return SettingsResources(embedded: embedded, onBack: onBack);
      case SettingsSection.featureMatrix:
        return FeatureMatrixPage(embedded: embedded, onBack: onBack);
      case SettingsSection.github:
        return GitHubExplorerPage(
          initialTab: 1,
          embedded: embedded,
          onBack: onBack,
        );
      case SettingsSection.docs:
        return DocExplorerPage(
          embedded: embedded,
          onBack: onBack,
          initialCategory: DocService.categoryPaiosWiki,
        );
    }
  }

  /// Renders the categorized Settings master list with bento header, quick toggles, and section links.
  Widget _buildMasterPane(
    BuildContext context,
    AIEngine engine, {
    required bool isSplit,
    required VoidCallback openDetail,
  }) {
    final Cards cards = Cards(context: context);
    final ColorScheme scheme = Theme.of(context).colorScheme;
    final SettingsSection activeSplitSection =
        _selectedSection ?? SettingsSection.model;

    void selectSection(SettingsSection section) {
      PaiosNavigationHistory.instance.clearForward();
      setState(() {
        _selectedSection = section;
        _resetDetailNavigator();
      });
      openDetail();
    }

    return Scaffold(
      key: const ValueKey<String>('settings_master_scaffold'),
      body: CustomScrollView(
        slivers: <Widget>[
          SliverAppBar.large(
            scrolledUnderElevation: 0,
            surfaceTintColor: Colors.transparent,
            backgroundColor: scheme.surface,
            leading: Padding(
              padding: const EdgeInsets.only(left: 5),
              child: IconButton(
                tooltip: engine.dict.value("back"),
                onPressed: () {
                  Navigator.maybePop(context);
                },
                icon: const Icon(Icons.arrow_back_rounded),
              ),
            ),
            title: Text(engine.dict.value("settings")),
            pinned: true,
          ),
          SliverToBoxAdapter(
            child: PaiosMotionBlur(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  SettingsBentoHeader(
                    appName: M3x.appName.isNotEmpty
                        ? M3x.appName
                        : engine.dict.value("title"),
                    subtitle: M3x.appDescription,
                    icon: Icons.hexagon_rounded,
                    versionDisplay: M3x.versionDisplay,
                    onVersionTap: () => _showChangelogDialog(context, engine),
                    onModulesTap: () => _showModulesDialog(context, engine),
                  ),
                  // 1. AI & Behavior
                  Category.settings(
                    title: _t(engine, "settings_cat_ai", "AI & Behavior"),
                    context: context,
                  ),
                  cards.cardGroup([
                    CardContents.tapIcon(
                      title: engine.dict.value("settings_ai"),
                      subtitle: _modelSubtitle(engine),
                      icon: Icons.auto_awesome_rounded,
                      colorBG: scheme.primaryContainer,
                      color: scheme.onPrimaryContainer,
                      selected:
                          isSplit && activeSplitSection == SettingsSection.model,
                      action: () => selectSection(SettingsSection.model),
                    ),
                    CardContents.tapIcon(
                      title: engine.dict.value("prompt_manager_title"),
                      subtitle: engine.promptData.getPromptDisplayName(
                        engine.config.defaultPromptId,
                        engine.dict,
                      ),
                      icon: Icons.edit_note_rounded,
                      colorBG: scheme.primaryContainer,
                      color: scheme.onPrimaryContainer,
                      selected: isSplit &&
                          activeSplitSection == SettingsSection.prompts,
                      action: () => selectSection(SettingsSection.prompts),
                    ),
                  ]),
                  // 2. Tools, Mesh & Local API
                  Category.settings(
                    title: _t(
                      engine,
                      "settings_cat_tools_api",
                      "Tools, Mesh & Local API",
                    ),
                    context: context,
                  ),
                  cards.cardGroup([
                    CardContents.tapIcon(
                      title: engine.dict.value("extensions"),
                      subtitle: _extensionsSubtitle(engine),
                      icon: Icons.extension_rounded,
                      colorBG: scheme.primaryContainer,
                      color: scheme.onPrimaryContainer,
                      selected: isSplit &&
                          activeSplitSection == SettingsSection.extensions,
                      action: () => selectSection(SettingsSection.extensions),
                    ),
                    CardContents.tapIcon(
                      title: _t(
                        engine,
                        "local_server_title",
                        _t(engine, "local_server_category", "Local AI Server"),
                      ),
                      subtitle: _localServerSubtitle(engine),
                      icon: Icons.dns_rounded,
                      colorBG: scheme.primaryContainer,
                      color: scheme.onPrimaryContainer,
                      selected: isSplit &&
                          activeSplitSection == SettingsSection.localServer,
                      action: () => selectSection(SettingsSection.localServer),
                    ),
                  ]),
                  // 3. App & System
                  Category.settings(
                    title: _t(engine, "settings_cat_app_system", "App & System"),
                    context: context,
                  ),
                  cards.cardGroup([
                    CardContents.tap(
                      title: engine.dict.value("select_language"),
                      subtitle: _currentLanguageLabel(engine),
                      trailing: Icon(
                        Icons.language_rounded,
                        color: scheme.onSurfaceVariant,
                      ),
                      action: () {
                        showDialog(
                          context: context,
                          builder: (BuildContext dialogContext) => AlertDialog(
                            contentPadding: const EdgeInsets.only(
                              top: 10,
                              bottom: 15,
                            ),
                            titlePadding: const EdgeInsets.only(
                              top: 20,
                              right: 20,
                              left: 20,
                            ),
                            title: Text(engine.dict.value("select_language")),
                            content: SingleChildScrollView(
                              child: cards.cardGroup([
                                CardContents.halfTap(
                                  title: _t(
                                    engine,
                                    "language_system_default",
                                    "System Default (Auto)",
                                  ),
                                  subtitle: "",
                                  action: () async {
                                    await engine.dict.setSystemLanguage();
                                    if (!mounted) return;
                                    setState(() {});
                                    if (!dialogContext.mounted) return;
                                    Navigator.of(dialogContext).pop();
                                  },
                                ),
                                ...engine.dict.languages.map((language) {
                                  return CardContents.halfTap(
                                    title: language["origin"],
                                    subtitle:
                                        language["name"] == language["origin"]
                                            ? ""
                                            : language["name"],
                                    action: () async {
                                      await engine.dict
                                          .saveLanguage(language["id"]);
                                      if (!mounted) return;
                                      setState(() {});
                                      if (!dialogContext.mounted) return;
                                      Navigator.of(dialogContext).pop();
                                    },
                                  );
                                }),
                              ]),
                            ),
                          ),
                        );
                      },
                    ),
                    if (!kIsWeb && Platform.isAndroid)
                      CardContents.turn(
                        title: engine.dict.value("auto_archive_assistant"),
                        subtitle:
                            engine.dict.value("auto_archive_assistant_desc"),
                        action: () {
                          setState(() {
                            engine.autoArchiveAssistantChats =
                                !engine.autoArchiveAssistantChats;
                          });
                          engine.saveSettings();
                        },
                        switcher: (value) {
                          setState(() {
                            engine.autoArchiveAssistantChats = value;
                          });
                          engine.saveSettings();
                        },
                        value: engine.autoArchiveAssistantChats,
                      ),
                    CardContents.turn(
                      title: engine.dict.value('settings_motion_blur_title'),
                      subtitle: engine.dict.value('settings_motion_blur_desc'),
                      action: () async {
                        await engine.setMotionBlurEnabled(
                          !engine.motionBlurEnabled,
                        );
                      },
                      switcher: (value) async {
                        await engine.setMotionBlurEnabled(value);
                      },
                      value: engine.motionBlurEnabled,
                    ),
                    if (engine.motionBlurEnabled)
                      Padding(
                        padding: const EdgeInsets.fromLTRB(16, 12, 16, 8),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Text(
                              engine.dict
                                  .value('settings_motion_blur_intensity')
                                  .replaceAll(
                                    '{percent}',
                                    '${(engine.motionBlurIntensity * 100).round()}',
                                  ),
                              style: Theme.of(context)
                                  .textTheme
                                  .bodyMedium
                                  ?.copyWith(
                                    color: scheme.onSurface,
                                  ),
                            ),
                            Slider(
                              value: engine.motionBlurIntensity
                                  .clamp(0.25, 2.0)
                                  .toDouble(),
                              min: 0.25,
                              max: 2.0,
                              divisions: 7,
                              onChanged: (v) =>
                                  engine.setMotionBlurIntensity(v),
                            ),
                          ],
                        ),
                      ),
                    CardContents.tapIcon(
                      title: engine.dict.value("settings_keyboard_shortcuts"),
                      subtitle:
                          engine.dict.value("settings_keyboard_shortcuts_desc"),
                      icon: Icons.keyboard_rounded,
                      colorBG: scheme.primaryContainer,
                      color: scheme.onPrimaryContainer,
                      selected: isSplit &&
                          activeSplitSection == SettingsSection.shortcuts,
                      action: () => selectSection(SettingsSection.shortcuts),
                    ),
                    if (_isAndroid)
                      CardContents.tapIcon(
                        title: engine.dict.value("storage_settings_title"),
                        subtitle: engine.dict.value("storage_settings_desc"),
                        icon: Icons.storage_rounded,
                        colorBG: scheme.primaryContainer,
                        color: scheme.onPrimaryContainer,
                        selected: isSplit &&
                            activeSplitSection == SettingsSection.storage,
                        action: () => selectSection(SettingsSection.storage),
                      ),
                    if (_isAndroid && !_isDefaultAssistant)
                      CardContents.tapIcon(
                        title: engine.dict.value("set_as_default_assistant"),
                        subtitle:
                            engine.dict.value("set_as_default_assistant_desc"),
                        icon: Icons.assistant_rounded,
                        colorBG: scheme.primaryContainer,
                        color: scheme.onPrimaryContainer,
                        action: () async {
                          await engine.gemini.openAssistantSettings();
                          await Future.delayed(const Duration(seconds: 1));
                          _checkAssistantStatus();
                        },
                      ),
                  ]),
                  // 4. Privacy & Data
                  Category.settings(
                    title: engine.dict.value("settings_cat_privacy_data"),
                    context: context,
                  ),
                  cards.cardGroup([
                    CardContents.turn(
                      title: engine.dict.value("settings_auto_sync_online"),
                      subtitle:
                          engine.dict.value("settings_auto_sync_online_desc"),
                      action: () async {
                        await engine.setAutoSyncOnlineResources(
                          !engine.autoSyncOnlineResources,
                        );
                      },
                      switcher: (value) async {
                        await engine.setAutoSyncOnlineResources(value);
                      },
                      value: engine.autoSyncOnlineResources,
                    ),
                    CardContents.tap(
                      title: engine.dict.value("settings_sync_now"),
                      subtitle: _isSyncingOnline
                          ? engine.dict.value("settings_syncing")
                          : engine.dict.value("settings_sync_now_desc"),
                      trailing: _isSyncingOnline
                          ? const SizedBox(
                              width: 20,
                              height: 20,
                              child: CircularProgressIndicator(strokeWidth: 2),
                            )
                          : Icon(
                              Icons.sync_rounded,
                              color: scheme.onSurfaceVariant,
                            ),
                      action: () async {
                        if (_isSyncingOnline) return;
                        setState(() => _isSyncingOnline = true);
                        try {
                          await engine.syncOnlineResourcesNow();
                          if (!context.mounted) return;
                          ScaffoldMessenger.of(context).showSnackBar(
                            SnackBar(
                              content: Text(
                                engine.dict.value("settings_sync_complete"),
                              ),
                            ),
                          );
                        } catch (_) {
                          if (!context.mounted) return;
                          ScaffoldMessenger.of(context).showSnackBar(
                            SnackBar(
                              content: Text(
                                engine.dict.value("settings_sync_failed"),
                              ),
                            ),
                          );
                        } finally {
                          if (mounted) {
                            setState(() => _isSyncingOnline = false);
                          }
                        }
                      },
                    ),
                    if (_isAndroid)
                      CardContents.turn(
                        title: engine.dict.value("settings_cloud_backup"),
                        subtitle:
                            engine.dict.value("settings_cloud_backup_desc"),
                        action: () async {
                          await engine.setAllowCloudBackup(
                            !engine.allowCloudBackup,
                          );
                        },
                        switcher: (value) async {
                          await engine.setAllowCloudBackup(value);
                        },
                        value: engine.allowCloudBackup,
                      ),
                  ]),
                  // 5. Diagnostics & Resources
                  Category.settings(
                    title: _t(
                      engine,
                      "settings_cat_diagnostics",
                      "Diagnostics & Resources",
                    ),
                    context: context,
                  ),
                  cards.cardGroup([
                    CardContents.tapIcon(
                      title: _t(
                        engine,
                        "logs_privacy_demo",
                        "Logs, Privacy & Demo",
                      ),
                      subtitle: engine.dict.value(
                        engine.analytics
                            ? "logs_with_analytics"
                            : "logs_no_analytics",
                      ),
                      icon: Icons.checklist_rounded,
                      colorBG: scheme.primaryFixedDim,
                      color: scheme.onPrimaryFixed,
                      selected:
                          isSplit && activeSplitSection == SettingsSection.logs,
                      action: () => selectSection(SettingsSection.logs),
                    ),
                    CardContents.tapIcon(
                      title: engine.dict.value("doc_explorer_title"),
                      subtitle: engine.dict.value("doc_explorer_desc"),
                      icon: Icons.menu_book_rounded,
                      colorBG: scheme.primaryFixedDim,
                      color: scheme.onPrimaryFixed,
                      selected:
                          isSplit && activeSplitSection == SettingsSection.docs,
                      action: () => selectSection(SettingsSection.docs),
                    ),
                    CardContents.tapIcon(
                      title: engine.dict.value("gh_repo"),
                      subtitle: engine.dict.value("gh_repo_desc"),
                      icon: Icons.explore_rounded,
                      colorBG: scheme.primaryFixedDim,
                      color: scheme.onPrimaryFixed,
                      selected:
                          isSplit && activeSplitSection == SettingsSection.github,
                      action: () => selectSection(SettingsSection.github),
                    ),
                    CardContents.tapIcon(
                      title: engine.dict.value("settings_resources"),
                      subtitle: engine.dict.value("settings_resources_desc"),
                      icon: Icons.dataset_linked_rounded,
                      colorBG: scheme.primaryFixedDim,
                      color: scheme.onPrimaryFixed,
                      selected: isSplit &&
                          activeSplitSection == SettingsSection.resources,
                      action: () => selectSection(SettingsSection.resources),
                    ),
                    CardContents.tapIcon(
                      title: 'Device Capabilities & Credits',
                      subtitle:
                          'Runtime hardware matrix & open-source contributors',
                      icon: Icons.developer_board_rounded,
                      colorBG: scheme.primaryFixedDim,
                      color: scheme.onPrimaryFixed,
                      selected: isSplit &&
                          activeSplitSection == SettingsSection.featureMatrix,
                      action: () =>
                          selectSection(SettingsSection.featureMatrix),
                    ),
                    if (_isAndroid && !_hasRequestedReview)
                      CardContents.tapIcon(
                        title: engine.dict.value("review_play_store"),
                        subtitle: engine.dict.value("review_play_store_desc"),
                        icon: Icons.star_rate_rounded,
                        colorBG: scheme.primaryFixedDim,
                        color: scheme.onPrimaryFixed,
                        action: _openPlayStoreReview,
                      ),
                  ]),
                  const SizedBox(height: 32),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }

  /// Wraps the active split-pane detail section in an isolated `Navigator` so sub-pages stay inside the detail pane.
  Widget _buildNestedDetailNavigator(SettingsSection section) {
    final WidgetBuilder? initialSubpageBuilder =
        (_pendingInitialSubpageBuilder != null &&
                section == widget.initialSection)
            ? _pendingInitialSubpageBuilder
            : null;
    final String? initialSubpageName = _pendingInitialSubpageName;

    return KeyedSubtree(
      key: ValueKey<String>('settings_detail_nav_${section.name}'),
      child: Navigator(
        key: _detailNavKey,
        observers: [_detailNavObserver],
        onGenerateInitialRoutes:
            (NavigatorState navigator, String initialRoute) {
          final Route<void> baseRoute = MaterialPageRoute<void>(
            settings: RouteSettings(name: 'settings_detail_${section.name}'),
            builder: (BuildContext routeContext) => ColoredBox(
              color: Theme.of(routeContext).colorScheme.surfaceContainerLowest,
              child: _buildDetailSection(
                section,
                embedded: true,
              ),
            ),
          );
          if (initialSubpageBuilder != null) {
            _pendingInitialSubpageBuilder = null;
            _pendingInitialSubpageName = null;
            return <Route<dynamic>>[
              baseRoute,
              MaterialPageRoute<void>(
                settings: RouteSettings(
                  name: initialSubpageName ??
                      'settings_detail_${section.name}_subpage',
                ),
                builder: (BuildContext routeContext) => ColoredBox(
                  color:
                      Theme.of(routeContext).colorScheme.surfaceContainerLowest,
                  child: initialSubpageBuilder(routeContext),
                ),
              ),
            ];
          }
          return <Route<dynamic>>[baseRoute];
        },
      ),
    );
  }

  void _recordClosedDetailSection(SettingsSection section) {
    final NavigatorState? rootNav = Navigator.maybeOf(context);
    PaiosNavigationHistory.instance.recordPopped(
      'settings:${section.name}',
      () {
        if (mounted) {
          setState(() {
            _selectedSection = section;
            _resetDetailNavigator();
          });
        } else if (rootNav != null && rootNav.mounted) {
          rootNav.push(
            MaterialPageRoute<void>(
              builder: (_) => SettingsPage(initialSection: section),
            ),
          );
        }
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    return Consumer<AIEngine>(
      builder: (context, engine, child) {
        final SettingsSection effectiveSection =
            _selectedSection ?? SettingsSection.model;
        final bool canPopNested =
            _detailCanPop && (_detailNavKey.currentState?.canPop() ?? false);

        return PopScope(
          canPop: !canPopNested,
          onPopInvokedWithResult: (bool didPop, Object? result) {
            if (!didPop && (_detailNavKey.currentState?.canPop() ?? false)) {
              _detailNavKey.currentState?.maybePop();
              return;
            }
            if (didPop) {
              final SettingsSection? lastSection = _selectedSection;
              final NavigatorState? rootNav = Navigator.maybeOf(context);
              if (rootNav != null) {
                PaiosNavigationHistory.instance.recordPopped(
                  lastSection != null
                      ? 'settings:${lastSection.name}'
                      : 'settings',
                  () {
                    if (!rootNav.mounted) return;
                    rootNav.push(
                      MaterialPageRoute<void>(
                        builder: (_) =>
                            SettingsPage(initialSection: lastSection),
                      ),
                    );
                  },
                );
              }
            }
          },
          child: Material(
            color: Theme.of(context).scaffoldBackgroundColor,
            child: M3xAdaptiveMasterDetail(
              hasSelection: _selectedSection != null,
              detailKey: effectiveSection,
              onDetailClosed: () {
                if (mounted) {
                  final SettingsSection? previousSection = _selectedSection;
                  if (previousSection != null) {
                    _recordClosedDetailSection(previousSection);
                  }
                  setState(() {
                    _selectedSection = null;
                    _resetDetailNavigator();
                  });
                }
              },
              masterBuilder: (context, isSplit, openDetail) => _buildMasterPane(
                context,
                engine,
                isSplit: isSplit,
                openDetail: openDetail,
              ),
              detailBuilder: (context, isSplit, closeDetail) {
                if (isSplit) {
                  return _buildNestedDetailNavigator(effectiveSection);
                }
                return KeyedSubtree(
                  key: ValueKey<String>(
                    'settings_detail_${effectiveSection.name}',
                  ),
                  child: _buildDetailSection(
                    effectiveSection,
                    embedded: false,
                    onBack: () {
                      final SettingsSection? previousSection = _selectedSection;
                      if (previousSection != null) {
                        _recordClosedDetailSection(previousSection);
                      }
                      setState(() {
                        _selectedSection = null;
                        _resetDetailNavigator();
                      });
                      closeDetail();
                    },
                  ),
                );
              },
              emptyDetailBuilder: (context) =>
                  _buildNestedDetailNavigator(SettingsSection.model),
            ),
          ),
        );
      },
    );
  }

  void _showChangelogDialog(BuildContext context, AIEngine engine) {
    SettingsBentoHeader.showChangelogDialog(
      context,
      title: engine.dict.value("changelog"),
      subtitle: M3x.versionDisplay,
      changelogContent:
          M3x.changelogContent.isNotEmpty ? M3x.changelogContent : null,
      emptyMessage: engine.dict.value("no_changelog"),
      icon: Icons.history_rounded,
    );
  }

  /// Displays a bottom sheet listing all installed Dart/Flutter dependencies and their pub.dev links.
  void _showModulesDialog(BuildContext context, AIEngine engine) {
    final deps = M3x.dependencies;
    final entries = deps.entries.toList()
      ..sort((a, b) => a.key.compareTo(b.key));
    final title = '${engine.dict.value("installed_packages")} (${entries.length})';
    final subtitle = engine.dict.value("installed_packages_desc");
    final workspaceBadge = engine.dict.value("package_workspace");
    final pubBadge = engine.dict.value("package_pub");

    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      showDragHandle: true,
      builder: (sheetContext) {
        final theme = Theme.of(sheetContext);
        final scheme = theme.colorScheme;
        return DraggableScrollableSheet(
          initialChildSize: 0.7,
          minChildSize: 0.4,
          maxChildSize: 0.92,
          expand: false,
          builder: (context, scrollController) {
            return Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Padding(
                  padding: const EdgeInsets.fromLTRB(24, 4, 24, 12),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        title,
                        style: theme.textTheme.titleLarge?.copyWith(
                          fontWeight: FontWeight.bold,
                        ),
                      ),
                      if (subtitle.isNotEmpty) ...[
                        const SizedBox(height: 4),
                        Text(
                          subtitle,
                          style: theme.textTheme.bodyMedium?.copyWith(
                            color: scheme.onSurfaceVariant,
                          ),
                        ),
                      ],
                    ],
                  ),
                ),
                Divider(
                  height: 1,
                  color: scheme.outlineVariant.withValues(alpha: 0.5),
                ),
                Expanded(
                  child: ListView.separated(
                    controller: scrollController,
                    padding: const EdgeInsets.fromLTRB(16, 12, 16, 24),
                    itemCount: entries.length,
                    separatorBuilder: (_, __) => const SizedBox(height: 6),
                    itemBuilder: (context, index) {
                      final entry = entries[index];
                      final String name = entry.key;
                      final String spec = entry.value.trim();
                      final bool isWorkspace =
                          spec.startsWith('path:') || spec == 'workspace';

                      return Material(
                        color: scheme.surfaceContainerLow,
                        borderRadius: BorderRadius.circular(14),
                        child: ListTile(
                          shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(14),
                          ),
                          title: Row(
                            children: [
                              Flexible(
                                child: Text(
                                  name,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: theme.textTheme.bodyLarge?.copyWith(
                                    fontWeight: FontWeight.w600,
                                    fontFamily: 'monospace',
                                  ),
                                ),
                              ),
                              const SizedBox(width: 8),
                              Container(
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 8,
                                  vertical: 2,
                                ),
                                decoration: BoxDecoration(
                                  color: isWorkspace
                                      ? scheme.secondaryContainer
                                      : scheme.primaryContainer,
                                  borderRadius: BorderRadius.circular(8),
                                ),
                                child: Text(
                                  isWorkspace ? workspaceBadge : pubBadge,
                                  style: theme.textTheme.labelSmall?.copyWith(
                                    fontWeight: FontWeight.w600,
                                    color: isWorkspace
                                        ? scheme.onSecondaryContainer
                                        : scheme.onPrimaryContainer,
                                  ),
                                ),
                              ),
                            ],
                          ),
                          subtitle: Padding(
                            padding: const EdgeInsets.only(top: 2),
                            child: Text(
                              spec,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: theme.textTheme.bodySmall?.copyWith(
                                fontFamily: 'monospace',
                                color: scheme.onSurfaceVariant,
                              ),
                            ),
                          ),
                          trailing: isWorkspace
                              ? null
                              : Icon(
                                  Icons.open_in_new_rounded,
                                  size: 18,
                                  color: scheme.primary,
                                ),
                          onTap: isWorkspace
                              ? null
                              : () {
                                  launchUrl(
                                    Uri.parse('https://pub.dev/packages/$name'),
                                    mode: LaunchMode.externalApplication,
                                  );
                                },
                        ),
                      );
                    },
                  ),
                ),
              ],
            );
          },
        );
      },
    );
  }
}
