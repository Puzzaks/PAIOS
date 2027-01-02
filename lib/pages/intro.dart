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

part 'intro/intro_shared_slides.dart';
part 'intro/intro_branch_a_slides.dart';
part 'intro/intro_branch_b_slides.dart';

/// Multi-step onboarding flow branching into AICore-supported (Branch A) or fallback/GGUF/Demo (Branch B) slides.
///
/// Gates forward swiping past the model download slide when AICore is supported but weights are not yet available.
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

  static const int _branchAModelSlideIndex = 3;

  @override
  void initState() {
    super.initState();
    _checkAssistantStatus();
    _loadMeshShowcaseData();
  }

  @override
  void dispose() {
    _pageController.dispose();
    _deviceSearchCtrl.dispose();
    super.dispose();
  }

  void _setState(VoidCallback fn) {
    if (mounted) {
      setState(fn);
    }
  }

  /// Loads bundled `mesh_proposals.json` and resolves installed Android app labels for the mesh showcase slide.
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

  Future<void> _checkAssistantStatus() async {
    try {
      final isDef = await Provider.of<AIEngine>(context, listen: false)
          .gemini
          .isDefaultAssistant();
      if (mounted) setState(() => _isDefaultAssistant = isDef);
    } catch (_) {}
  }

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

  bool _isAiCoreSupported(AIEngine engine) {
    return engine.hasAnySupportedModel;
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
}

/// Custom `ClampingScrollPhysics` that blocks forward swiping past `maxPage` while still allowing back-navigation.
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
