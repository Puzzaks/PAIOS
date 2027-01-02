part of '../intro.dart';

/// Shared onboarding slide builders and metered-network helpers reused across Branch A and Branch B.
extension _IntroSharedSlides on IntroPageState {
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

  /// Prompts the user for confirmation before downloading large weights over a metered or roaming network.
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

  /// Slide A-1: 100% On-Device Intelligence welcome slide.
  Widget _buildWelcomeSlide(
    AIEngine engine,
    ColorScheme scheme,
    TextTheme textTheme,
  ) {
    return _buildSlideContainer(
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
    );
  }

  /// Shared Telemetry & Privacy Consent slide (Branch A-2 and Branch B-2).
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
                _setState(() => engine.analytics = !engine.analytics);
                if (engine.analytics) {
                  engine.startAnalytics();
                } else {
                  engine.stopAnalytics();
                }
              },
              switcher: (val) {
                _setState(() => engine.analytics = val);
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

  /// Remote configurable slide appended to either onboarding branch.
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
}
