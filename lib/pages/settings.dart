import 'dart:io';

import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/material.dart';
import 'package:geminilocal/pages/settings/logs.dart';
import 'package:geminilocal/pages/settings/prompts.dart';
import 'package:geminilocal/pages/settings/resources.dart';
import 'package:geminilocal/storage/file_access_service.dart';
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
import 'package:geminilocal/pages/settings/model.dart';
import 'package:geminilocal/pages/settings/doc_explorer.dart';
import 'package:geminilocal/pages/settings/extensions.dart';

enum SettingsSection {
  model,
  prompts,
  extensions,
  logs,
  resources,
  github,
  docs,
}

class SettingsPage extends StatefulWidget {
  final SettingsSection? initialSection;

  const SettingsPage({super.key, this.initialSection});

  @override
  SettingsPageState createState() => SettingsPageState();
}

class SettingsPageState extends State<SettingsPage> {
  String? _promptDirPath;
  bool _isDefaultAssistant = false;
  bool _hasRequestedReview = false;
  SettingsSection? _selectedSection;

  bool get _isAndroid {
    if (kIsWeb) return false;
    try {
      return Platform.isAndroid;
    } catch (_) {
      return false;
    }
  }

  @override
  void initState() {
    super.initState();
    _selectedSection = widget.initialSection;
    _loadPromptDirPath();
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

  Future<void> _loadPromptDirPath() async {
    try {
      final path = await FileAccessService.getDirectoryDisplayPath();
      if (mounted) setState(() => _promptDirPath = path);
    } catch (_) {}
  }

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
      case SettingsSection.logs:
        return LogsPage(embedded: embedded, onBack: onBack);
      case SettingsSection.resources:
        return SettingsResources(embedded: embedded, onBack: onBack);
      case SettingsSection.github:
        return GitHubExplorerPage(embedded: embedded, onBack: onBack);
      case SettingsSection.docs:
        return DocExplorerPage(embedded: embedded, onBack: onBack);
    }
  }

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
      setState(() => _selectedSection = section);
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
            child: MotionBlurContainer(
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
                  Category.settings(
                    title: engine.dict.value("settings_app"),
                    context: context,
                  ),
                  cards.cardGroup([
                    CardContents.doubleTap(
                      title: engine.dict.value("select_language"),
                      subtitle: engine.dict.value("select_language_auto_long"),
                      icon: Icons.app_settings_alt_rounded,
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
                              child: cards.cardGroup(
                                engine.dict.languages
                                    .map((language) {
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
                                    })
                                    .toList()
                                    .cast<Widget>(),
                              ),
                            ),
                          ),
                        );
                      },
                      secondAction: () async {
                        await engine.dict.setSystemLanguage();
                        if (!mounted) return;
                        setState(() {});
                      },
                    ),
                    CardContents.turn(
                      title: engine.dict.value("error_retry"),
                      subtitle: engine.dict.value("error_retry_desc"),
                      action: () {
                        setState(() {
                          engine.errorRetry = !engine.errorRetry;
                        });
                        engine.saveSettings();
                      },
                      switcher: (value) {
                        setState(() {
                          engine.errorRetry = !engine.errorRetry;
                        });
                        engine.saveSettings();
                      },
                      value: engine.errorRetry,
                    ),
                    CardContents.tapIcon(
                      title: engine.dict.value("extensions"),
                      subtitle: engine.dict.value("extensions_desc"),
                      icon: Icons.extension_rounded,
                      colorBG: scheme.primaryContainer,
                      color: scheme.onPrimaryContainer,
                      selected:
                          isSplit && activeSplitSection == SettingsSection.extensions,
                      action: () => selectSection(SettingsSection.extensions),
                    ),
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
                    CardContents.tapIcon(
                      title: engine.dict.value(
                        engine.analytics
                            ? "logs_with_analytics"
                            : "logs_no_analytics",
                      ),
                      subtitle: "",
                      icon: Icons.checklist_rounded,
                      colorBG: scheme.primaryFixedDim,
                      color: scheme.onPrimaryFixed,
                      selected:
                          isSplit && activeSplitSection == SettingsSection.logs,
                      action: () => selectSection(SettingsSection.logs),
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
                      title: engine.dict.value("doc_explorer_title"),
                      subtitle: engine.dict.value("doc_explorer_desc"),
                      icon: Icons.menu_book_rounded,
                      colorBG: scheme.primaryFixedDim,
                      color: scheme.onPrimaryFixed,
                      selected:
                          isSplit && activeSplitSection == SettingsSection.docs,
                      action: () => selectSection(SettingsSection.docs),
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
                  Category.settings(
                    title: engine.dict.value("settings_ai"),
                    context: context,
                  ),
                  cards.cardGroup([
                    CardContents.tapIcon(
                      title: engine.dict.value("settings_ai"),
                      subtitle: engine.isDemoMode
                          ? 'Demo Mode • Simulated Nano v4'
                          : (engine.isAICoreBeta
                              ? "${engine.dict.value("settings_ai_desc")} (${engine.dict.value("aicore_beta_badge")})"
                              : engine.dict.value("settings_ai_desc")),
                      icon: Icons.auto_awesome_rounded,
                      colorBG: scheme.primaryFixedDim,
                      color: scheme.onPrimaryFixed,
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
                      colorBG: scheme.primaryFixedDim,
                      color: scheme.onPrimaryFixed,
                      selected: isSplit &&
                          activeSplitSection == SettingsSection.prompts,
                      action: () => selectSection(SettingsSection.prompts),
                    ),
                    CardContents.tapIcon(
                      title: engine.dict.value("prompt_dir_title"),
                      subtitle:
                          _promptDirPath ?? engine.dict.value("prompt_dir_none"),
                      icon: Icons.folder_open_rounded,
                      colorBG: scheme.primaryFixedDim,
                      color: scheme.onPrimaryFixed,
                      action: () async {
                        final picked = await FileAccessService.pickDirectory();
                        if (picked != null) {
                          setState(() => _promptDirPath = picked);
                          await engine.promptData.importFromDirectory();
                          engine.notify();
                        }
                      },
                    ),
                  ]),
                  text.info(
                    title: engine.dict.value("prompt_dir_desc"),
                    context: context,
                    subtitle: "",
                    action: () {},
                  ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Consumer<AIEngine>(
      builder: (context, engine, child) {
        final SettingsSection effectiveSection =
            _selectedSection ?? SettingsSection.model;

        return Material(
          color: Theme.of(context).scaffoldBackgroundColor,
          child: M3xAdaptiveMasterDetail(
            hasSelection: _selectedSection != null,
            detailKey: effectiveSection,
            onDetailClosed: () {
              if (mounted) {
                setState(() => _selectedSection = null);
              }
            },
            masterBuilder: (context, isSplit, openDetail) => _buildMasterPane(
              context,
              engine,
              isSplit: isSplit,
              openDetail: openDetail,
            ),
            detailBuilder: (context, isSplit, closeDetail) =>
                KeyedSubtree(
              key: ValueKey<String>('settings_detail_${effectiveSection.name}'),
              child: _buildDetailSection(
                effectiveSection,
                embedded: isSplit,
                onBack: isSplit
                    ? null
                    : () {
                        setState(() => _selectedSection = null);
                        closeDetail();
                      },
              ),
            ),
            emptyDetailBuilder: (context) => KeyedSubtree(
              key: const ValueKey<String>('settings_detail_default_model'),
              child: _buildDetailSection(
                SettingsSection.model,
                embedded: true,
              ),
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

  void _showModulesDialog(BuildContext context, AIEngine engine) {
    final deps = M3x.dependencies;
    SettingsBentoHeader.showDependenciesDialog(
      context,
      title: '${engine.dict.value("installed_packages")} (${deps.length})',
      subtitle: engine.dict.value("installed_packages_desc"),
      workspaceBadge: engine.dict.value("package_workspace"),
      pubBadge: engine.dict.value("package_pub"),
      dependencies: deps,
      onPackageTap: (name, spec, isWorkspace) {
        if (!isWorkspace) {
          launchUrl(
            Uri.parse('https://pub.dev/packages/$name'),
            mode: LaunchMode.externalApplication,
          );
        }
      },
    );
  }
}
