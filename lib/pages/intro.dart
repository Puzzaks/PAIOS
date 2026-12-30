import 'dart:async';
import 'dart:convert';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:provider/provider.dart';
import 'package:url_launcher/url_launcher.dart';
import 'package:m3x/m3x.dart' show M3x;
import 'settings/doc_explorer.dart';
import 'package:geminilocal/pages/support/paios_motion_blur.dart';
import 'package:m3x_ui/m3x_ui.dart'
    show ChoiceCard, M3xAdaptiveContentFrame, M3xAdaptiveSplitHero;
import '../engine.dart';
import '../storage/intro_slide_repository.dart';
import 'github_explorer_page.dart';
import 'settings.dart';
import 'settings/logs.dart';
import 'support/elements.dart';

class IntroPage extends StatefulWidget {
  const IntroPage({super.key});

  @override
  IntroPageState createState() => IntroPageState();
}

class IntroPageState extends State<IntroPage> {
  final PageController _pageController = PageController();
  int _currentPage = 0;
  int _latestSpeed = 0;
  bool _isDefaultAssistant = false;
  bool _everSawAiCoreSupported = false;
  String _deviceSearchQuery = "";
  final TextEditingController _deviceSearchCtrl = TextEditingController();
  List<Map<String, dynamic>> _meshProposals = [];
  Map<String, String> _meshAppLabels = {};

  static const List<String> _knownSupportedDevices = [
    "Google Pixel 9",
    "Google Pixel 9 Pro",
    "Google Pixel 9 Pro XL",
    "Google Pixel 9 Pro Fold",
    "Google Pixel 8",
    "Google Pixel 8 Pro",
    "Google Pixel 8a",
    "Samsung Galaxy S25",
    "Samsung Galaxy S25+",
    "Samsung Galaxy S25 Ultra",
    "Samsung Galaxy S24",
    "Samsung Galaxy S24+",
    "Samsung Galaxy S24 Ultra",
    "Samsung Galaxy Z Fold6",
    "Samsung Galaxy Z Flip6",
    "Motorola Razr 50 Ultra",
    "Motorola Razr+ (2024)",
    "Xiaomi 14T Pro",
    "Xiaomi 15",
  ];

  @override
  void initState() {
    super.initState();
    _checkAssistantStatus();
    _loadMeshShowcaseData();
  }

  Future<void> _loadMeshShowcaseData() async {
    final engine = Provider.of<AIEngine>(context, listen: false);
    List<Map<String, dynamic>> proposals = [];
    try {
      final jsonStr =
          await rootBundle.loadString('assets/data/mesh_proposals.json');
      final decoded = jsonDecode(jsonStr);
      if (decoded is List) {
        proposals = decoded.whereType<Map<String, dynamic>>().toList();
      }
    } catch (_) {}

    final Map<String, String> labels = {};
    final Set<String> pkgsToResolve = {
      for (final p in proposals)
        if ((p['package']?.toString() ?? '').isNotEmpty)
          AIEngine.canonicalExtensionId(p['package']!.toString()),
      for (final t in engine.toolRegistry.tools)
        if (AIEngine.canonicalToolExtensionId(t).isNotEmpty &&
            AIEngine.canonicalToolExtensionId(t) !=
                AIEngine.canonicalExtensionId('paios'))
          AIEngine.canonicalToolExtensionId(t),
    };
    for (final pkg in pkgsToResolve) {
      try {
        final label = await engine.meshClient.getAppLabel(pkg);
        if (label != null && label.trim().isNotEmpty) {
          labels[pkg] = label.trim();
        }
      } catch (_) {}
    }

    if (mounted) {
      setState(() {
        _meshProposals = proposals;
        _meshAppLabels = labels;
      });
    }
  }

  IconData _iconForMeshProposal(String? iconName) {
    switch (iconName) {
      case 'dns_rounded':
        return Icons.dns_rounded;
      case 'alert':
        return Icons.notifications_active_rounded;
      case 'camera_alt_rounded':
        return Icons.camera_alt_rounded;
      case 'calculate_rounded':
        return Icons.calculate_rounded;
      case 'tune_rounded':
        return Icons.tune_rounded;
      case 'widgets_rounded':
        return Icons.widgets_rounded;
      case 'record_voice_over_rounded':
        return Icons.record_voice_over_rounded;
      case 'mic_rounded':
        return Icons.mic_rounded;
      default:
        return Icons.extension_rounded;
    }
  }

  String _labelForExtension(String pkgOrApp) {
    final canon = AIEngine.canonicalExtensionId(pkgOrApp);
    final label = _meshAppLabels[canon];
    if (label != null && label.isNotEmpty) return label;
    for (final p in _meshProposals) {
      if (AIEngine.canonicalExtensionId(p['package']?.toString() ?? '') ==
              canon &&
          p['name'] != null) {
        return p['name'].toString();
      }
    }
    final parts = canon.split('.');
    if (parts.isNotEmpty && parts.last.isNotEmpty) {
      return parts.last;
    }
    return pkgOrApp;
  }

  Widget _buildMeteredNetworkNotice(
    AIEngine engine,
    ColorScheme scheme,
    TextTheme textTheme,
  ) {
    return Container(
      color: scheme.secondaryContainer.withValues(alpha: 0.45),
      padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 10),
      child: Row(
        children: [
          Icon(
            Icons.wifi_off_rounded,
            size: 18,
            color: scheme.onSecondaryContainer,
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Text(
              engine.dict.value('waiting_network'),
              style: textTheme.bodySmall?.copyWith(
                color: scheme.onSecondaryContainer,
                fontWeight: FontWeight.w500,
              ),
            ),
          ),
        ],
      ),
    );
  }

  Future<bool> _confirmMeteredDownloadIfNeeded(AIEngine engine) async {
    final net = await engine.getNetworkStatus();
    final bool isRoaming = net['isRoaming'] == true;
    final bool isMetered = net['isMetered'] == true;
    if (!isMetered && !isRoaming) return true;
    if (!mounted) return false;
    final bool? confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: Text(engine.dict.value('metered_download_title')),
        content: Text(
          engine.dict.value(
            isRoaming
                ? 'metered_download_roaming_desc'
                : 'metered_download_desc',
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(false),
            child: Text(engine.dict.value('cancel')),
          ),
          FilledButton(
            onPressed: () => Navigator.of(dialogContext).pop(true),
            child: Text(engine.dict.value('download_anyway')),
          ),
        ],
      ),
    );
    return confirmed == true;
  }

  @override
  void dispose() {
    _pageController.dispose();
    _deviceSearchCtrl.dispose();
    super.dispose();
  }

  Future<void> _checkAssistantStatus() async {
    try {
      final isDef = await Provider.of<AIEngine>(context, listen: false)
          .gemini
          .isDefaultAssistant();
      if (mounted) setState(() => _isDefaultAssistant = isDef);
    } catch (_) {}
  }

  static const int _branchAModelSlideIndex = 3;

  void _nextPage(int totalSlides, {bool blockForward = false}) {
    if (blockForward) return;
    if (_currentPage < totalSlides - 1) {
      _pageController.nextPage(
        duration: const Duration(milliseconds: 380),
        curve: Curves.easeInOutCubic,
      );
    } else {
      _finish();
    }
  }

  Future<void> _finish() async {
    final engine = Provider.of<AIEngine>(context, listen: false);
    if (engine.hasAnySupportedModel && !engine.hasAnyAvailableModel) {
      return;
    }
    await engine.endFirstLaunch();
  }

  Future<void> _enterDemoMode(AIEngine engine) async {
    HapticFeedback.lightImpact();
    await engine.setDemoMode(true);
    await engine.endFirstLaunch();
  }

  Future<void> _enterLocalGgufMode(AIEngine engine) async {
    HapticFeedback.lightImpact();
    await engine.setInferenceBackend('llama_cpp');
    await engine.endFirstLaunch();
  }

  String _calcSpeed(List log, AIEngine engine) {
    if (log.length > 1) {
      int lastSize = int.tryParse(log[log.length - 1]["value"].toString()) ?? 0;
      int lastTime =
          (((log[log.length - 1]["time"] as int? ?? 0) + 1) / 1000).toInt();
      int prevSize = int.tryParse(log[log.length - 2]["value"].toString()) ?? 0;
      int prevTime =
          ((log[log.length - 2]["time"] as int? ?? 0) / 1000).toInt();

      if (lastTime == prevTime || lastSize == prevSize) {
        return engine.convertSize(_latestSpeed, true);
      }
      int speed = ((lastSize - prevSize) / (lastTime - prevTime)).toInt();
      if (log.length > 2) {
        int anotherSize =
            int.tryParse(log[log.length - 3]["value"].toString()) ?? 0;
        int anotherTime =
            ((log[log.length - 3]["time"] as int? ?? 0) / 1000).toInt();
        if (prevSize == anotherSize || prevTime == anotherTime) {
          return engine.convertSize(_latestSpeed, true);
        }
        int lastSpeed =
            ((prevSize - anotherSize) / (prevTime - anotherTime)).toInt();
        int avgSpeed = ((speed + lastSpeed) / 2).toInt();
        if (avgSpeed < 100) {
          return engine.convertSize(_latestSpeed, true);
        } else {
          _latestSpeed = avgSpeed;
          return engine.convertSize(avgSpeed, true);
        }
      } else {
        if (speed < 100) {
          return engine.convertSize(_latestSpeed, true);
        } else {
          _latestSpeed = speed;
          return engine.convertSize(speed, true);
        }
      }
    } else {
      return engine.convertSize(_latestSpeed, true);
    }
  }

  String _generateDiagnosticReport(AIEngine engine) {
    final now = DateTime.now().toUtc().toIso8601String();
    final appVersionText = M3x.versionDisplay.isNotEmpty
        ? M3x.versionDisplay
        : (M3x.appVersion.isNotEmpty ? M3x.appVersion : 'Unknown');
    return '''--- PAIOS Diagnostic Report ---
Timestamp: $now
App Version: $appVersionText
Device Model: ${engine.modelInfo['deviceModel'] ?? 'Unknown Android Device'}
OS Version: ${engine.modelInfo['osVersion'] ?? 'Android'}
AICore Installed: ${engine.modelInfo['aicoreInstalled'] ?? 'false'}
AICore Version: ${engine.modelInfo['aicoreVersion'] ?? 'Unknown'}
AICore Beta: ${engine.modelInfo['isBeta'] ?? 'false'}
AICore Status: ${engine.modelInfo['status'] ?? 'Unavailable'}
Model Version: ${engine.modelInfo['version'] ?? 'Unknown'}
Agentic Mesh Enabled: ${engine.config.enableMesh}
Analytics Enabled: ${engine.analytics}
Active Persona: ${engine.config.defaultPromptId}
Model Log Events:
${engine.modelDownloadLog.take(8).map((l) => '  - ${l['status']}=${l['info']}=${l['value']}').join('\n')}
--------------------------------''';
  }

  bool _isAiCoreSupported(AIEngine engine) {
    return engine.hasAnySupportedModel;
  }

  String _dictTemplateOrFallback(
    AIEngine engine,
    String key,
    String fallback,
  ) {
    final val = engine.dict.value(key);
    if (val.isEmpty ||
        val == 'Loading...' ||
        val == key ||
        val.startsWith('!!!')) {
      return fallback;
    }
    return val;
  }

  PaiosVariantDownloadState? _activeOnboardingDownload(AIEngine engine) {
    PaiosVariantDownloadState? fallback;
    for (final state in engine.variantDownloads.values) {
      if (!state.isDownloading) continue;
      if (state.releaseStage == 'stable') return state;
      fallback ??= state;
    }
    return fallback;
  }

  PaiosModelVariant? _defaultStableVariant(AIEngine engine) {
    PaiosModelVariant? fallback;
    for (final v in engine.modelVariants) {
      if (v.isUnavailable) continue;
      if (v.releaseStage == 'stable') return v;
      fallback ??= v;
    }
    return fallback;
  }

  IconData _iconForPrompt(String id) {
    switch (id) {
      case "pirate":
        return Icons.sailing_rounded;
      case "concise":
        return Icons.short_text_rounded;
      case "creative":
        return Icons.auto_fix_high_rounded;
      default:
        return Icons.psychology_rounded;
    }
  }

  Widget _buildHeroHeader({
    required Widget visual,
    required String title,
    String? description,
    Color? titleColor,
    required ColorScheme scheme,
    required TextTheme textTheme,
  }) {
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.center,
      children: [
        visual,
        const SizedBox(height: 24),
        Text(
          title,
          style: textTheme.headlineSmall?.copyWith(
            fontWeight: FontWeight.bold,
            color: titleColor,
          ),
          textAlign: TextAlign.center,
        ),
        if (description != null && description.isNotEmpty) ...[
          const SizedBox(height: 12),
          Text(
            description,
            style: textTheme.bodyLarge?.copyWith(
              color: scheme.onSurfaceVariant,
              height: 1.45,
            ),
            textAlign: TextAlign.center,
          ),
        ],
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    return Consumer<AIEngine>(builder: (context, engine, child) {
      final scheme = Theme.of(context).colorScheme;
      final textTheme = Theme.of(context).textTheme;
      final cards = Cards(context: context);
      final bool rawSupported = _isAiCoreSupported(engine);
      if (rawSupported) {
        _everSawAiCoreSupported = true;
      }
      final bool waitingInitialProbe = engine.isInitialAiCoreProbing &&
          engine.modelInfo.isEmpty &&
          engine.modelDownloadLog.isEmpty;
      final bool isSupported =
          rawSupported || _everSawAiCoreSupported || waitingInitialProbe;

      // Build slides list according to active branch
      final List<Widget> slides = isSupported
          ? _buildBranchASlides(context, engine, cards, scheme, textTheme)
          : _buildBranchBSlides(context, engine, cards, scheme, textTheme);

      // Append configurable remote slides
      final remoteSlides = engine.introSlideData.getSlidesForBranch(isSupported);
      for (final rSlide in remoteSlides) {
        slides.add(_buildRemoteSlide(context, engine, rSlide, scheme, textTheme));
      }

      final totalSlides = slides.length;
      final int safeCurrentPage = totalSlides > 0
          ? _currentPage.clamp(0, totalSlides - 1)
          : 0;
      if (safeCurrentPage != _currentPage) {
        _currentPage = safeCurrentPage;
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (!mounted) return;
          if (_pageController.hasClients) {
            _pageController.jumpToPage(safeCurrentPage);
          }
        });
      }
      final isLastSlide = totalSlides == 0 || safeCurrentPage >= totalSlides - 1;
      final bool requiresModelDownload =
          isSupported && !engine.hasAnyAvailableModel;
      final bool isBlockedAtModelSlide =
          requiresModelDownload && safeCurrentPage >= _branchAModelSlideIndex;

      return Scaffold(
        body: SafeArea(
          child: Column(
            children: [
              // Top PageView
              Expanded(
                child: PaiosMotionBlur(
                  child: PageView(
                    controller: _pageController,
                    physics: requiresModelDownload
                        ? const _ForwardGatedPageScrollPhysics(
                            maxPage: _branchAModelSlideIndex,
                          )
                        : null,
                    onPageChanged: (i) {
                      final int clamped =
                          totalSlides > 0 ? i.clamp(0, totalSlides - 1) : 0;
                      if (requiresModelDownload &&
                          clamped > _branchAModelSlideIndex) {
                        setState(() => _currentPage = _branchAModelSlideIndex);
                        WidgetsBinding.instance.addPostFrameCallback((_) {
                          if (!mounted || !_pageController.hasClients) return;
                          _pageController.animateToPage(
                            _branchAModelSlideIndex,
                            duration: const Duration(milliseconds: 220),
                            curve: Curves.easeOutCubic,
                          );
                        });
                        return;
                      }
                      setState(() => _currentPage = clamped);
                    },
                    children: slides,
                  ),
                ),
              ),

              // Animated pill dots
              Padding(
                padding: const EdgeInsets.only(bottom: 12, top: 4),
                child: Row(
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: List.generate(totalSlides, (i) {
                    final bool active = safeCurrentPage == i;
                    return AnimatedContainer(
                      duration: const Duration(milliseconds: 300),
                      curve: Curves.easeOutCubic,
                      margin: const EdgeInsets.symmetric(horizontal: 4),
                      width: active ? 24 : 8,
                      height: 8,
                      decoration: BoxDecoration(
                        borderRadius: BorderRadius.circular(4),
                        color: active
                            ? scheme.primary
                            : scheme.onSurfaceVariant.withValues(alpha: 0.3),
                      ),
                    );
                  }),
                ),
              ),

              if (requiresModelDownload &&
                  (isLastSlide || safeCurrentPage == 3))
                M3xAdaptiveContentFrame(
                  maxWidth: 1080,
                  compactPadding: EdgeInsets.zero,
                  mediumPadding: EdgeInsets.zero,
                  expandedPadding: EdgeInsets.zero,
                  child: Padding(
                    padding: const EdgeInsets.fromLTRB(24, 0, 24, 8),
                    child: Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 12,
                        vertical: 8,
                      ),
                      decoration: BoxDecoration(
                        color: scheme.secondaryContainer,
                        borderRadius: BorderRadius.circular(12),
                      ),
                      child: Row(
                        children: [
                          Icon(
                            Icons.download_for_offline_rounded,
                            size: 18,
                            color: scheme.onSecondaryContainer,
                          ),
                          const SizedBox(width: 8),
                          Expanded(
                            child: Text(
                              _dictTemplateOrFallback(
                                engine,
                                'onboarding_download_required',
                                'Download the default Gemini Nano model to continue.',
                              ),
                              style: textTheme.bodySmall?.copyWith(
                                color: scheme.onSecondaryContainer,
                                fontWeight: FontWeight.w500,
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),

              // Bottom action bar
              M3xAdaptiveContentFrame(
                maxWidth: 1080,
                compactPadding: EdgeInsets.zero,
                mediumPadding: EdgeInsets.zero,
                expandedPadding: EdgeInsets.zero,
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(24, 4, 24, 20),
                  child: Row(
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    children: [
                      Flexible(
                        child: !isLastSlide && !requiresModelDownload
                            ? TextButton(
                                onPressed: () {
                                  _pageController.animateToPage(
                                    totalSlides - 1,
                                    duration: const Duration(milliseconds: 400),
                                    curve: Curves.easeInOutCubic,
                                  );
                                },
                                child: Text(
                                  engine.dict.value("intro_skip"),
                                  overflow: TextOverflow.ellipsis,
                                ),
                              )
                            : isLastSlide && requiresModelDownload
                                ? TextButton.icon(
                                    key: const ValueKey<String>(
                                      'intro_bottom_gguf_fallback_btn',
                                    ),
                                    style: TextButton.styleFrom(
                                      padding: const EdgeInsets.symmetric(
                                        horizontal: 10,
                                      ),
                                    ),
                                    onPressed: () =>
                                        _enterLocalGgufMode(engine),
                                    icon: const Icon(
                                      Icons.offline_bolt_rounded,
                                      size: 18,
                                    ),
                                    label: Text(
                                      engine.dict
                                          .value('intro_gguf_fallback_cta'),
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                    ),
                                  )
                                : const SizedBox(width: 72),
                      ),
                      const SizedBox(width: 8),
                      Flexible(
                        child: !isLastSlide
                            ? FilledButton(
                                onPressed: isBlockedAtModelSlide
                                    ? null
                                    : () => _nextPage(
                                          totalSlides,
                                          blockForward: isBlockedAtModelSlide,
                                        ),
                                child: Text(
                                  engine.dict.value("intro_next"),
                                  overflow: TextOverflow.ellipsis,
                                ),
                              )
                            : FilledButton.icon(
                                onPressed:
                                    requiresModelDownload ? null : _finish,
                                icon: const Icon(Icons.check_rounded),
                                label: Text(
                                  engine.dict.value("intro_get_started"),
                                  overflow: TextOverflow.ellipsis,
                                ),
                              ),
                      ),
                    ],
                  ),
                ),
              ),
            ],
          ),
        ),
      );
    });
  }

  Widget _buildTelemetrySlide(
    BuildContext context,
    AIEngine engine,
    Cards cards,
    ColorScheme scheme,
    TextTheme textTheme,
  ) {
    return M3xAdaptiveSplitHero(
      heroPane: _buildHeroHeader(
        visual:
            Icon(Icons.query_stats_rounded, size: 72, color: scheme.primary),
        title: engine.dict.value("intro_telemetry_title"),
        description: engine.dict.value("intro_telemetry_desc"),
        scheme: scheme,
        textTheme: textTheme,
      ),
      contentPane: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          cards.cardGroup([
            CardContents.turn(
              title: engine.dict.value("allow_anonymous_usage"),
              subtitle: engine.dict.value("allow_anonymous_usage_desc"),
              value: engine.analytics,
              action: () {
                setState(() => engine.analytics = !engine.analytics);
                if (engine.analytics) {
                  engine.startAnalytics();
                } else {
                  engine.stopAnalytics();
                }
              },
              switcher: (val) {
                setState(() => engine.analytics = val);
                if (val) {
                  engine.startAnalytics();
                } else {
                  engine.stopAnalytics();
                }
              },
            ),
          ]),
          const SizedBox(height: 12),
          text.infoShort(
            title: engine.dict.value("telemetry_privacy_guarantee"),
            subtitle: "",
            action: () {},
            context: context,
          ),
        ],
      ),
    );
  }

  // ── BRANCH A: SUPPORTED / READY / DOWNLOADING ─────────────────────────────

  List<Widget> _buildBranchASlides(
    BuildContext context,
    AIEngine engine,
    Cards cards,
    ColorScheme scheme,
    TextTheme textTheme,
  ) {
    final bool isModelReady = engine.hasAnyAvailableModel ||
        engine.isAvailable ||
        (engine.modelDownloadLog.isNotEmpty &&
            engine.modelDownloadLog.last["status"] == "Available");
    final PaiosVariantDownloadState? activeDownload =
        isModelReady ? null : _activeOnboardingDownload(engine);
    final PaiosModelVariant? stableVariant = _defaultStableVariant(engine);
    final bool isDownloadable = !isModelReady &&
        activeDownload == null &&
        stableVariant != null &&
        stableVariant.isDownloadable;
    final bool isChecking = !isModelReady &&
        activeDownload == null &&
        !isDownloadable &&
        engine.modelInfo.isEmpty &&
        engine.modelDownloadLog.isEmpty;

    final String slideA4Title = isModelReady
        ? _dictTemplateOrFallback(
            engine,
            'intro_gemini_nano_ready_title',
            'Gemini Nano Ready',
          )
        : isDownloadable
            ? _dictTemplateOrFallback(
                engine,
                'intro_gemini_nano_downloadable_title',
                'Download Gemini Nano',
              )
            : isChecking
                ? _dictTemplateOrFallback(
                    engine,
                    'intro_gemini_nano_checking_title',
                    'Checking Model Status',
                  )
                : engine.dict.value("intro_gemini_nano_title");

    final String slideA4Desc = isModelReady
        ? _dictTemplateOrFallback(
            engine,
            'intro_gemini_nano_ready_desc',
            'On-device AI weights are already installed and ready to use.',
          )
        : isDownloadable
            ? _dictTemplateOrFallback(
                engine,
                'intro_gemini_nano_downloadable_desc',
                'Gemini Nano is supported and ready to download onto your device.',
              )
            : isChecking
                ? _dictTemplateOrFallback(
                    engine,
                    'intro_gemini_nano_checking_desc',
                    'Inspecting on-device AICore model availability...',
                  )
                : engine.dict.value("intro_gemini_nano_desc");

    return [
      // Slide A-1: 100% On-Device Intelligence
      _buildSlideContainer(
        child: _buildHeroHeader(
          visual: Image.asset(
            'assets/images/logo.png',
            width: 84,
            height: 84,
            errorBuilder: (ctx, err, stack) => Icon(
              Icons.psychology_rounded,
              size: 84,
              color: scheme.primary,
            ),
          ),
          title: engine.dict.value("intro_mind_on_device_title"),
          description: engine.dict.value("intro_mind_on_device_desc"),
          scheme: scheme,
          textTheme: textTheme,
        ),
      ),

      // Slide A-2: Anonymous Stability & Telemetry
      _buildTelemetrySlide(context, engine, cards, scheme, textTheme),

      // Slide A-3: Default Assistant Setup
      M3xAdaptiveSplitHero(
        heroPane: _buildHeroHeader(
          visual:
              Icon(Icons.assistant_rounded, size: 72, color: scheme.primary),
          title: engine.dict.value("intro_assistant_title"),
          description: engine.dict.value("intro_assistant_desc"),
          scheme: scheme,
          textTheme: textTheme,
        ),
        contentPane: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            cards.cardGroup([
              if (!_isDefaultAssistant)
                CardContents.tapIcon(
                  title: engine.dict.value("intro_assistant_action"),
                  subtitle: engine.dict.value("set_as_default_assistant_desc"),
                  icon: Icons.assistant_rounded,
                  colorBG: scheme.primaryContainer,
                  color: scheme.onPrimaryContainer,
                  action: () async {
                    await engine.gemini.openAssistantSettings();
                    await Future.delayed(const Duration(seconds: 1));
                    _checkAssistantStatus();
                  },
                )
              else
                CardContents.static(
                  title: engine.dict.value("default_assistant_active"),
                  subtitle: engine.dict.value("default_assistant_active_desc"),
                ),
            ]),
            const SizedBox(height: 16),
            Text(
              engine.dict.value("intro_assistant_later"),
              style: textTheme.bodySmall?.copyWith(
                color: scheme.onSurfaceVariant,
              ),
              textAlign: TextAlign.center,
            ),
          ],
        ),
      ),

      // Slide A-4: Preparing / Ready / Downloadable / Checking Gemini Nano
      M3xAdaptiveSplitHero(
        heroPane: _buildHeroHeader(
          visual:
              Icon(Icons.psychology_rounded, size: 72, color: scheme.primary),
          title: slideA4Title,
          description: slideA4Desc,
          scheme: scheme,
          textTheme: textTheme,
        ),
        contentPane: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Category.settings(
              title: engine.dict.value("settings_status"),
              context: context,
            ),
            cards.cardGroup([
              if (isModelReady)
                CardContents.tapIcon(
                  title: _dictTemplateOrFallback(
                    engine,
                    'intro_gemini_nano_ready_title',
                    'Gemini Nano Ready',
                  ),
                  subtitle: engine.modelInfo["version"] == null
                      ? _dictTemplateOrFallback(
                          engine,
                          'intro_gemini_nano_ready_status',
                          'Model is available',
                        )
                      : engine.dict
                          .value("model_available")
                          .replaceAll("%s", engine.modelInfo["version"].toString()),
                  icon: Icons.check_circle_rounded,
                  colorBG: scheme.primaryContainer,
                  color: scheme.primary,
                  action: () {},
                )
              else if (activeDownload != null) ...[
                if (activeDownload.totalBytes > 0)
                  CardContents.progress(
                    title: engine.dict.value("downloading_model"),
                    subtitle:
                        "${engine.convertSize(activeDownload.bytesDownloaded, false)} / ${engine.convertSize(activeDownload.totalBytes, false)} (${(activeDownload.progress * 100).toStringAsFixed(1)}%)",
                    subsubtitle: activeDownload.bytesPerSec > 0
                        ? _dictTemplateOrFallback(
                            engine,
                            'model_download_speed_remaining',
                            '{speed} • {remaining} remaining',
                          )
                            .replaceAll(
                              '{speed}',
                              engine.convertSize(
                                activeDownload.bytesPerSec.round(),
                                true,
                              ),
                            )
                            .replaceAll(
                              '{remaining}',
                              engine.convertSize(
                                activeDownload.remainingBytes,
                                false,
                              ),
                            )
                        : _dictTemplateOrFallback(
                            engine,
                            'model_download_remaining',
                            '{remaining} remaining',
                          ).replaceAll(
                            '{remaining}',
                            engine.convertSize(
                              activeDownload.remainingBytes,
                              false,
                            ),
                          ),
                    progress: activeDownload.progress,
                  )
                else
                  CardContents.progress(
                    title: engine.dict.value("downloading_model"),
                    subtitle: engine.dict.value("aicore_background_download"),
                    subsubtitle: "",
                    progress: null,
                  ),
                if (engine.isNetworkMetered || engine.isNetworkRoaming)
                  _buildMeteredNetworkNotice(engine, scheme, textTheme),
              ] else if (engine.modelDownloadLog.isNotEmpty &&
                  engine.modelDownloadLog.last["status"] == "Error")
                CardContents.doubleTap(
                  title: engine.dict.value("model_unavailable_title"),
                  subtitle: engine.isAiCoreFeatureNotFoundError
                      ? engine.dict.value("aicore_error_606_hint")
                      : engine.dict.value("whoops"),
                  action: () async => engine.gemini.openAICorePlayStore(),
                  secondAction: () {
                    engine.modelDownloadLog.clear();
                    engine.checkEngine();
                  },
                  icon: Icons.refresh_rounded,
                )
              else if (engine.modelDownloadLog.isNotEmpty &&
                  engine.modelDownloadLog.last["status"] == "Download" &&
                  engine.modelDownloadLog.last["info"] != "Error") ...[
                if ((int.tryParse(
                            engine.modelDownloadLog.last["value"].toString()) ??
                        0) >
                    0)
                  CardContents.progress(
                    title: engine.dict
                        .value(engine.modelDownloadLog.last["info"].toString()),
                    subtitle:
                        "${engine.convertSize(int.parse(engine.modelDownloadLog.last["value"].toString()), false)} / ${engine.convertSize(engine.usualModelSize, false)} (${((int.parse(engine.modelDownloadLog.last["value"].toString()) / engine.usualModelSize) * 100).toStringAsFixed(1)}%)",
                    subsubtitle:
                        engine.modelDownloadLog.last["info"] == "waiting_network"
                            ? ""
                            : _calcSpeed(engine.modelDownloadLog, engine),
                    progress: (int.parse(
                            engine.modelDownloadLog.last["value"].toString()) /
                        engine.usualModelSize),
                  )
                else
                  CardContents.progress(
                    title: engine.dict
                        .value(engine.modelDownloadLog.last["info"].toString()),
                    subtitle: engine.dict.value("aicore_background_download"),
                    subsubtitle: "",
                    progress: 0.0,
                  ),
              ] else if (isDownloadable) ...[
                CardContents.tapIcon(
                  title: _dictTemplateOrFallback(
                    engine,
                    'onboarding_download_model',
                    'Download default model',
                  ),
                  subtitle: stableVariant.internalModelName,
                  icon: Icons.download_rounded,
                  colorBG: scheme.primaryContainer,
                  color: scheme.onPrimaryContainer,
                  action: () async {
                    HapticFeedback.lightImpact();
                    final bool confirmed =
                        await _confirmMeteredDownloadIfNeeded(engine);
                    if (!confirmed) return;
                    engine.downloadVariant(
                      stableVariant.releaseStage,
                      stableVariant.preference,
                    );
                  },
                ),
                if (engine.isNetworkMetered || engine.isNetworkRoaming)
                  _buildMeteredNetworkNotice(engine, scheme, textTheme),
              ] else if (isChecking)
                CardContents.progress(
                  title: _dictTemplateOrFallback(
                    engine,
                    'checking_model_status',
                    'Checking model status...',
                  ),
                  subtitle: _dictTemplateOrFallback(
                    engine,
                    'intro_gemini_nano_checking_desc',
                    'Inspecting on-device AICore model availability...',
                  ),
                  subsubtitle: "",
                  progress: null,
                )
              else if (engine.modelDownloadLog.isEmpty)
                CardContents.progress(
                  title: engine.dict.value("downloading_model"),
                  subtitle: engine.dict.value("aicore_background_download"),
                  subsubtitle: "",
                  progress: null,
                ),
              if (engine.isAiCoreFeatureNotFoundError)
                CardContents.static(
                  title: engine.dict.value("aicore_status"),
                  subtitle: engine.dict.value("aicore_error_606_hint"),
                ),
              CardContents.tap(
                title: engine.dict.value(
                  engine.analytics ? "logs_with_analytics" : "logs_no_analytics",
                ),
                subtitle: "",
                action: () {
                  Navigator.push(
                    context,
                    MaterialPageRoute(
                      builder: (context) => const LogsPage(),
                      settings: const RouteSettings(name: 'LogsPage'),
                    ),
                  );
                },
              ),
            ]),
            if (!isModelReady) ...[
              const SizedBox(height: 12),
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 12),
                child: OutlinedButton.icon(
                  key: const ValueKey<String>(
                    'intro_branch_a_gguf_fallback_btn',
                  ),
                  icon: const Icon(Icons.offline_bolt_rounded, size: 18),
                  label: Text(
                    engine.dict.value('intro_use_local_gguf_instead'),
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                  ),
                  onPressed: () => _enterLocalGgufMode(engine),
                ),
              ),
            ],
            const SizedBox(height: 12),
            if (!isModelReady &&
                engine.modelDownloadLog.isNotEmpty &&
                engine.modelDownloadLog.last["info"] == "downloading_model")
              text.infoShort(
                title: engine.dict.value("welcome_gtfo"),
                subtitle: "",
                action: () {},
                context: context,
              ),
          ],
        ),
      ),

      // Slide A-5: Choose Default Prompt
      M3xAdaptiveSplitHero(
        heroPane: _buildHeroHeader(
          visual:
              Icon(Icons.psychology_rounded, size: 72, color: scheme.primary),
          title: engine.dict.value("intro_prompt_title"),
          description: engine.dict.value("intro_prompt_desc"),
          scheme: scheme,
          textTheme: textTheme,
        ),
        contentPane: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            ...engine.promptData.defaultPrompts.values.map((prompt) {
              final id = prompt["id"]?.toString() ?? "";
              final name =
                  engine.promptData.getPromptDisplayName(id, engine.dict);
              final desc = engine.promptData
                  .getPromptDisplayDescription(id, engine.dict);
              final isSelected = engine.config.defaultPromptId == id;
              return Padding(
                padding: const EdgeInsets.only(bottom: 8),
                child: ChoiceCard(
                  icon: _iconForPrompt(id),
                  title: name,
                  subtitle: desc,
                  selected: isSelected,
                  onTap: () async {
                    setState(() => engine.config.defaultPromptId = id);
                    await engine.saveSettings();
                    await engine.syncActivePersonaToNative();
                  },
                ),
              );
            }),
          ],
        ),
      ),

      // Slide A-6: Local Agentic Mesh & Tool Calling
      M3xAdaptiveSplitHero(
        heroPane: _buildHeroHeader(
          visual: Icon(Icons.hub_rounded, size: 72, color: scheme.primary),
          title: engine.dict.value("intro_mesh_title"),
          description: engine.dict.value("intro_mesh_desc"),
          scheme: scheme,
          textTheme: textTheme,
        ),
        contentPane: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Category.settings(
              title: engine.dict.value("mesh_ecosystem_showcase"),
              context: context,
            ),
            cards.cardGroup([
              ..._meshProposals
                  .where((p) =>
                      (p['status']?.toString().toLowerCase() ?? '') ==
                      'available')
                  .toList()
                  .asMap()
                  .entries
                  .map((entry) {
                final idx = entry.key;
                final p = entry.value;
                final pkg = p['package']?.toString() ?? '';
                final title = (pkg.isNotEmpty
                        ? _meshAppLabels[AIEngine.canonicalExtensionId(pkg)]
                        : null) ??
                    p['name']?.toString() ??
                    pkg;
                final desc = p['description']?.toString() ?? '';
                final url = p['url']?.toString();
                final usePrimary = idx.isEven;
                return CardContents.tapIcon(
                  title: title,
                  subtitle: desc,
                  icon: _iconForMeshProposal(p['icon']?.toString()),
                  colorBG: usePrimary
                      ? scheme.primaryContainer
                      : scheme.secondaryContainer,
                  color: usePrimary
                      ? scheme.onPrimaryContainer
                      : scheme.onSecondaryContainer,
                  action: () async {
                    if (url != null && url.trim().isNotEmpty) {
                      await launchUrl(
                        Uri.parse(url.trim()),
                        mode: LaunchMode.externalApplication,
                      );
                    } else if (pkg.isNotEmpty) {
                      await launchUrl(
                        Uri.parse('market://details?id=$pkg'),
                        mode: LaunchMode.externalApplication,
                      );
                    }
                  },
                );
              }),
              CardContents.tapIcon(
                title: engine.dict.value("mesh_control_title"),
                subtitle: engine.dict.value("mesh_control_desc"),
                icon: Icons.tune_rounded,
                colorBG: scheme.surfaceContainerHighest,
                color: scheme.onSurfaceVariant,
                action: () {},
              ),
            ]),
            if (engine.toolRegistry.tools
                .where((tool) =>
                    tool.name != 'query_local_ai' &&
                    tool.name != 'get_ai_status')
                .isNotEmpty) ...[
              const SizedBox(height: 20),
              Category.settings(
                title: engine.dict.value("mesh_detected_tools"),
                context: context,
              ),
              cards.cardGroup([
                ...engine.toolRegistry.tools
                    .where((tool) =>
                        tool.name != 'query_local_ai' &&
                        tool.name != 'get_ai_status')
                    .map((tool) {
                  final extId = AIEngine.canonicalToolExtensionId(tool);
                  final appLabel = extId.isEmpty
                      ? engine.dict.value("mesh_local_badge")
                      : _labelForExtension(extId).toUpperCase();
                  return CardContents.static(
                    title: tool.name,
                    subtitle: "[$appLabel] ${tool.description}",
                  );
                }),
              ]),
            ],
            const SizedBox(height: 12),
            cards.cardGroup([
              CardContents.tapIcon(
                colorBG: scheme.primaryFixedDim,
                color: scheme.onPrimaryFixed,
                title: engine.dict.value("mesh_dev_docs"),
                subtitle: "${engine.config.githubRepoUrl}#agentic-mesh",
                icon: Icons.open_in_new_rounded,
                action: () => launchUrl(
                  Uri.parse("${engine.config.githubRepoUrl}#agentic-mesh"),
                  mode: LaunchMode.externalApplication,
                ),
              ),
            ]),
          ],
        ),
      ),

      // Slide A-7: Local AI Server, Offline Web UI & Ambient Mode
      M3xAdaptiveSplitHero(
        heroPane: _buildHeroHeader(
          visual: Icon(Icons.dns_rounded, size: 72, color: scheme.primary),
          title: engine.dict.value("intro_local_server_title"),
          description: engine.dict.value("intro_local_server_desc"),
          scheme: scheme,
          textTheme: textTheme,
        ),
        contentPane: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            cards.cardGroup([
              CardContents.tapIcon(
                title: engine.dict.value("intro_local_server_api_title"),
                subtitle: engine.dict.value("intro_local_server_api_desc"),
                icon: Icons.api_rounded,
                colorBG: scheme.primaryContainer,
                color: scheme.onPrimaryContainer,
                action: () {},
              ),
              CardContents.tapIcon(
                title: engine.dict.value("intro_local_server_webui_title"),
                subtitle: engine.dict.value("intro_local_server_webui_desc"),
                icon: Icons.web_rounded,
                colorBG: scheme.secondaryContainer,
                color: scheme.onSecondaryContainer,
                action: () {},
              ),
              CardContents.tapIcon(
                title: engine.dict.value("intro_local_server_ambient_title"),
                subtitle: engine.dict.value("intro_local_server_ambient_desc"),
                icon: Icons.nights_stay_rounded,
                colorBG: scheme.tertiaryContainer,
                color: scheme.onTertiaryContainer,
                action: () {},
              ),
            ]),
            const SizedBox(height: 12),
            text.infoShort(
              title: engine.dict.value("intro_local_server_opt_in_note"),
              subtitle: "",
              action: () {},
              context: context,
            ),
          ],
        ),
      ),
    ];
  }

  // ── BRANCH B: AICORE NOT DETECTED / UNSUPPORTED ───────────────────────────

  List<Widget> _buildBranchBSlides(
    BuildContext context,
    AIEngine engine,
    Cards cards,
    ColorScheme scheme,
    TextTheme textTheme,
  ) {
    final filteredDevices = _deviceSearchQuery.trim().isEmpty
        ? _knownSupportedDevices
        : _knownSupportedDevices
            .where((d) =>
                d.toLowerCase().contains(_deviceSearchQuery.toLowerCase()))
            .toList();

    return [
      // Slide B-1: Compatibility Check & Searchable Catalog
      M3xAdaptiveSplitHero(
        heroPane: _buildHeroHeader(
          visual:
              Icon(Icons.phonelink_erase_rounded, size: 72, color: scheme.error),
          title: engine.dict.value("intro_aicore_unsupported_title"),
          titleColor: scheme.error,
          description: engine.dict.value("intro_aicore_unsupported_desc"),
          scheme: scheme,
          textTheme: textTheme,
        ),
        contentPane: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 12),
              child: Card(
                key: const ValueKey<String>('intro_gguf_fallback_card'),
                elevation: 0,
                margin: EdgeInsets.zero,
                color: scheme.primaryContainer,
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(20),
                ),
                child: Padding(
                  padding: const EdgeInsets.all(16),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Icon(
                            Icons.offline_bolt_rounded,
                            size: 22,
                            color: scheme.onPrimaryContainer,
                          ),
                          const SizedBox(width: 10),
                          Expanded(
                            child: Text(
                              engine.dict.value("intro_gguf_fallback_title"),
                              style: textTheme.titleMedium?.copyWith(
                                fontWeight: FontWeight.bold,
                                color: scheme.onPrimaryContainer,
                              ),
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 8),
                      Text(
                        engine.dict.value("intro_gguf_fallback_desc"),
                        style: textTheme.bodyMedium?.copyWith(
                          color: scheme.onPrimaryContainer,
                          height: 1.4,
                        ),
                      ),
                      const SizedBox(height: 12),
                      SizedBox(
                        width: double.infinity,
                        child: FilledButton.icon(
                          key: const ValueKey<String>(
                            'intro_gguf_fallback_cta_btn',
                          ),
                          onPressed: () => _enterLocalGgufMode(engine),
                          icon: const Icon(
                            Icons.download_for_offline_rounded,
                            size: 18,
                          ),
                          label: Text(
                            engine.dict.value("intro_gguf_fallback_cta"),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
            const SizedBox(height: 12),
            cards.cardGroup([
              CardContents.tapIcon(
                title: 'Try Demo Mode (Simulated AI)',
                subtitle:
                    'Explore PAIOS right now with simulated streaming responses, thinking blocks, and sample chats.',
                icon: Icons.science_rounded,
                colorBG: scheme.tertiaryContainer,
                color: scheme.onTertiaryContainer,
                action: () => _enterDemoMode(engine),
              ),
            ]),
            Category.settings(
              title: engine.dict.value("device_hardware_info"),
              context: context,
            ),
            cards.cardGroup([
              CardContents.static(
                title: engine.dict.value("your_device"),
                subtitle: engine.modelInfo["deviceModel"]?.toString() ??
                    engine.dict.value("unknown_android_device"),
              ),
              CardContents.static(
                title: engine.dict.value("os_version"),
                subtitle:
                    engine.modelInfo["osVersion"]?.toString() ?? "Android",
              ),
              CardContents.static(
                title: engine.dict.value("aicore_status"),
                subtitle: engine.isAiCoreFeatureNotFoundError
                    ? engine.dict.value("aicore_error_606_hint")
                    : (engine.modelInfo["aicoreInstalled"] == true ||
                            engine.modelInfo["aicoreInstalled"]
                                    ?.toString()
                                    .toLowerCase() ==
                                "true")
                        ? engine.dict.value("aicore_installed_inactive")
                        : engine.dict.value("aicore_unavailable"),
              ),
            ]),
            const SizedBox(height: 16),
            Category.settings(
              title: engine.dict.value("supported_devices_catalog"),
              context: context,
            ),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 4),
              child: TextField(
                controller: _deviceSearchCtrl,
                decoration: InputDecoration(
                  hintText: engine.dict.value("search_devices"),
                  prefixIcon: const Icon(Icons.search_rounded),
                  suffixIcon: _deviceSearchQuery.isNotEmpty
                      ? IconButton(
                          icon: const Icon(Icons.clear_rounded),
                          onPressed: () {
                            _deviceSearchCtrl.clear();
                            setState(() => _deviceSearchQuery = "");
                          },
                        )
                      : null,
                  filled: true,
                  border: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(16),
                    borderSide: BorderSide.none,
                  ),
                ),
                onChanged: (q) => setState(() => _deviceSearchQuery = q),
              ),
            ),
            const SizedBox(height: 8),
            cards.cardGroup(
              filteredDevices.isEmpty
                  ? [
                      CardContents.static(
                        title: engine.dict.value("no_matching_devices"),
                        subtitle: _deviceSearchQuery.trim(),
                      ),
                    ]
                  : [
                      for (final device in filteredDevices.take(4))
                        CardContents.static(
                          title: device,
                          subtitle: engine.dict
                              .value("supported_device_tier_subtitle"),
                        ),
                    ],
            ),
          ],
        ),
      ),

      // Slide B-2: Anonymous Stability & Telemetry (opt-in consent)
      _buildTelemetrySlide(context, engine, cards, scheme, textTheme),

      // Slide B-3: Troubleshooting & Action Buttons + Try Demo Mode
      M3xAdaptiveSplitHero(
        heroPane: _buildHeroHeader(
          visual:
              Icon(Icons.bug_report_rounded, size: 72, color: scheme.primary),
          title: engine.dict.value("intro_troubleshooting_title"),
          scheme: scheme,
          textTheme: textTheme,
        ),
        contentPane: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            cards.cardGroup([
              if (engine.isAiCoreFeatureNotFoundError)
                CardContents.static(
                  title: engine.dict.value("aicore_status"),
                  subtitle: engine.dict.value("aicore_error_606_hint"),
                ),
              CardContents.static(
                title: engine.dict.value("troubleshooting_step_1_title"),
                subtitle: engine.dict.value("troubleshooting_tip_1"),
              ),
              CardContents.static(
                title: engine.dict.value("troubleshooting_step_2_title"),
                subtitle: engine.dict.value("troubleshooting_tip_2"),
              ),
              CardContents.static(
                title: engine.dict.value("troubleshooting_step_3_title"),
                subtitle: engine.dict.value("troubleshooting_tip_3"),
              ),
            ]),
            const SizedBox(height: 20),
            Category.settings(
              title: engine.dict.value("intro_actions_category"),
              context: context,
            ),
            cards.cardGroup([
              // 0. Try Demo Mode (Simulated AI)
              CardContents.tapIcon(
                title: 'Try Demo Mode (Simulated AI)',
                subtitle:
                    'Launch PAIOS immediately with simulated Gemini Nano v4 streaming and showcase conversations.',
                icon: Icons.science_rounded,
                colorBG: scheme.tertiaryContainer,
                color: scheme.onTertiaryContainer,
                action: () => _enterDemoMode(engine),
              ),

              // 1. Copy Diagnostic Report
              CardContents.tapIcon(
                title: engine.dict.value("btn_copy_diagnostic"),
                subtitle: engine.dict.value("btn_copy_diagnostic_desc"),
                icon: Icons.copy_all_rounded,
                colorBG: scheme.primaryContainer,
                color: scheme.onPrimaryContainer,
                action: () async {
                  final report = _generateDiagnosticReport(engine);
                  await Clipboard.setData(ClipboardData(text: report));
                  if (!context.mounted) return;
                  ScaffoldMessenger.of(context).showSnackBar(
                    SnackBar(
                      content: Text(engine.dict.value("diagnostic_copied")),
                      duration: const Duration(seconds: 3),
                    ),
                  );
                },
              ),

              // 2. Open In-App Docs Explorer
              CardContents.tapIcon(
                title: engine.dict.value("btn_open_docs"),
                subtitle: engine.dict.value("btn_open_docs_desc"),
                icon: Icons.menu_book_rounded,
                colorBG: scheme.primaryFixedDim,
                color: scheme.onPrimaryFixed,
                action: () {
                  Navigator.push(
                    context,
                    MaterialPageRoute(
                      builder: (context) => const DocExplorerPage(),
                      settings: const RouteSettings(name: 'DocExplorerPage'),
                    ),
                  );
                },
              ),

              // 3. Open In-App GitHub Explorer
              CardContents.tapIcon(
                title: engine.dict.value("btn_open_github"),
                subtitle: engine.dict.value("btn_open_github_desc"),
                icon: Icons.explore_rounded,
                colorBG: scheme.primaryFixedDim,
                color: scheme.onPrimaryFixed,
                action: () {
                  Navigator.push(
                    context,
                    MaterialPageRoute(
                      builder: (context) => const GitHubExplorerPage(),
                      settings: const RouteSettings(name: 'GitHubExplorerPage'),
                    ),
                  );
                },
              ),

              // 4. Create Issue on GitHub
              CardContents.tapIcon(
                title: engine.dict.value("btn_create_issue"),
                subtitle: "${engine.config.githubRepoUrl}/issues/new",
                icon: Icons.add_circle_outline_rounded,
                colorBG: scheme.primaryFixedDim,
                color: scheme.onPrimaryFixed,
                action: () => launchUrl(
                  Uri.parse("${engine.config.githubRepoUrl}/issues/new"),
                  mode: LaunchMode.externalApplication,
                ),
              ),

              // 5. Re-check AICore Status
              CardContents.tapIcon(
                title: engine.dict.value("btn_recheck_status"),
                subtitle: engine.dict.value("btn_recheck_status_desc"),
                icon: Icons.refresh_rounded,
                colorBG: scheme.tertiaryContainer,
                color: scheme.onTertiaryContainer,
                action: () {
                  engine.modelDownloadLog.clear();
                  engine.checkEngine();
                },
              ),

              // 6. Open Settings
              CardContents.tapIcon(
                title: engine.dict.value("btn_open_settings"),
                subtitle: engine.dict.value("settings_app"),
                icon: Icons.settings_rounded,
                colorBG: scheme.secondaryContainer,
                color: scheme.onSecondaryContainer,
                action: () {
                  Navigator.push(
                    context,
                    MaterialPageRoute(
                      builder: (context) => const SettingsPage(),
                      settings: const RouteSettings(name: 'SettingsPage'),
                    ),
                  );
                },
              ),

              // 7. Continue to App (Explore Settings, Docs, History)
              CardContents.tapIcon(
                title: engine.dict.value("btn_continue_to_app"),
                subtitle: engine.dict.value("btn_continue_to_app_desc"),
                icon: Icons.arrow_forward_rounded,
                colorBG: scheme.primaryContainer,
                color: scheme.onPrimaryContainer,
                action: _finish,
              ),
            ]),
          ],
        ),
      ),
    ];
  }

  // ── REMOTE CONFIGURABLE SLIDE ─────────────────────────────────────────────

  Widget _buildRemoteSlide(
    BuildContext context,
    AIEngine engine,
    Map<String, dynamic> slide,
    ColorScheme scheme,
    TextTheme textTheme,
  ) {
    final icon = IntroSlideRepository.getIcon(slide['icon']?.toString());
    final titleKey = slide['title_key']?.toString() ?? "";
    final descKey = slide['desc_key']?.toString() ?? "";
    final actionLabelKey = slide['action_label_key']?.toString() ?? "learn_more";
    final isCommunity = slide['id'] == 'open_source_community' ||
        titleKey == 'intro_slide_community_title';
    final actionUrl = isCommunity
        ? engine.config.githubRepoUrl
        : slide['action_url']?.toString();

    final title = isCommunity
        ? engine.dict.value("intro_slide_community_title")
        : (engine.dict.value(titleKey).isNotEmpty
            ? engine.dict.value(titleKey)
            : (slide['title']?.toString() ?? ""));
    final desc = engine.dict.value(descKey);
    final actionLabel = isCommunity
        ? engine.dict.value("gh_repo")
        : (engine.dict.value(actionLabelKey).isNotEmpty
            ? engine.dict.value(actionLabelKey)
            : engine.dict.value("tap_to_open"));

    return _buildSlideContainer(
      child: Column(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          Icon(icon, size: 72, color: scheme.primary),
          const SizedBox(height: 28),
          Text(
            title.isNotEmpty ? title : (slide['title']?.toString() ?? ""),
            style:
                textTheme.headlineSmall?.copyWith(fontWeight: FontWeight.bold),
            textAlign: TextAlign.center,
          ),
          const SizedBox(height: 16),
          Text(
            desc.isNotEmpty ? desc : (slide['description']?.toString() ?? ""),
            style: textTheme.bodyLarge?.copyWith(
              color: scheme.onSurfaceVariant,
              height: 1.5,
            ),
            textAlign: TextAlign.center,
          ),
          if (actionUrl != null && actionUrl.isNotEmpty) ...[
            const SizedBox(height: 32),
            FilledButton.icon(
              icon: const Icon(Icons.open_in_new_rounded, size: 20),
              label: Text(
                actionLabel.isNotEmpty
                    ? actionLabel
                    : engine.dict.value("tap_to_open"),
              ),
              onPressed: () => launchUrl(
                Uri.parse(actionUrl),
                mode: LaunchMode.externalApplication,
              ),
            ),
          ],
        ],
      ),
    );
  }

  // ── SLIDE CONTAINER HELPER ────────────────────────────────────────────────

  Widget _buildSlideContainer({required Widget child}) {
    return Center(
      child: SingleChildScrollView(
        padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 20),
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 620),
          child: child,
        ),
      ),
    );
  }
}

class _ForwardGatedPageScrollPhysics extends ClampingScrollPhysics {
  final int? maxPage;

  const _ForwardGatedPageScrollPhysics({
    this.maxPage,
    super.parent,
  });

  @override
  _ForwardGatedPageScrollPhysics applyTo(ScrollPhysics? ancestor) {
    return _ForwardGatedPageScrollPhysics(
      maxPage: maxPage,
      parent: buildParent(ancestor),
    );
  }

  @override
  double applyBoundaryConditions(ScrollMetrics position, double value) {
    final int? limit = maxPage;
    if (limit != null && position.viewportDimension > 0) {
      final double maxAllowed = limit * position.viewportDimension;
      if (maxAllowed <= position.pixels && position.pixels < value) {
        return value - position.pixels;
      }
      if (position.pixels < maxAllowed && maxAllowed < value) {
        return value - maxAllowed;
      }
    }
    return super.applyBoundaryConditions(position, value);
  }
}
