part of '../intro.dart';

const List<String> _knownSupportedDevices = [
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

/// Branch B onboarding slides for devices without AICore, offering Local GGUF, Demo Mode, and diagnostics.
extension _IntroBranchBSlides on IntroPageState {
  /// Formats a clipboard-ready diagnostic summary of device hardware, AICore state, and recent log events.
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

  // ── BRANCH B: AICORE NOT DETECTED / UNSUPPORTED ───────────────────────────

  /// Assembles the Branch B slide sequence (compatibility catalog, telemetry consent, troubleshooting).
  List<Widget> _buildBranchBSlides(
    BuildContext context,
    AIEngine engine,
    Cards cards,
    ColorScheme scheme,
    TextTheme textTheme,
  ) {
    return [
      // Slide B-1: Compatibility Check & Searchable Catalog
      _buildCompatibilityCatalogSlide(context, engine, cards, scheme, textTheme),

      // Slide B-2: Anonymous Stability & Telemetry (opt-in consent)
      _buildTelemetrySlide(context, engine, cards, scheme, textTheme),

      // Slide B-3: Troubleshooting & Action Buttons + Try Demo Mode
      _buildTroubleshootingSlide(context, engine, cards, scheme, textTheme),
    ];
  }

  /// Slide B-1: Promotes Local GGUF & Demo Mode alongside device hardware info and a searchable supported-device list.
  Widget _buildCompatibilityCatalogSlide(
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

    return M3xAdaptiveSplitHero(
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
              subtitle: engine.modelInfo["osVersion"]?.toString() ?? "Android",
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
                          _setState(() => _deviceSearchQuery = "");
                        },
                      )
                    : null,
                filled: true,
                border: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(16),
                  borderSide: BorderSide.none,
                ),
              ),
              onChanged: (q) => _setState(() => _deviceSearchQuery = q),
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
                        subtitle:
                            engine.dict.value("supported_device_tier_subtitle"),
                      ),
                  ],
          ),
        ],
      ),
    );
  }

  /// Slide B-3: Provides troubleshooting steps, diagnostic copy, docs/GitHub links, and AICore re-check actions.
  Widget _buildTroubleshootingSlide(
    BuildContext context,
    AIEngine engine,
    Cards cards,
    ColorScheme scheme,
    TextTheme textTheme,
  ) {
    return M3xAdaptiveSplitHero(
      heroPane: _buildHeroHeader(
        visual: Icon(Icons.bug_report_rounded, size: 72, color: scheme.primary),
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
    );
  }
}
