part of '../intro.dart';

/// Branch A onboarding slides for AICore-supported devices (assistant setup, model download, prompt, mesh, server).
extension _IntroBranchASlides on IntroPageState {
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

  /// Estimates smoothed download speed from the last 2–3 `modelDownloadLog` samples.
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

  // ── BRANCH A: SUPPORTED / READY / DOWNLOADING ─────────────────────────────

  /// Assembles the full Branch A slide sequence for devices with AICore support.
  List<Widget> _buildBranchASlides(
    BuildContext context,
    AIEngine engine,
    Cards cards,
    ColorScheme scheme,
    TextTheme textTheme,
  ) {
    return [
      // Slide A-1: 100% On-Device Intelligence
      _buildWelcomeSlide(engine, scheme, textTheme),

      // Slide A-2: Anonymous Stability & Telemetry
      _buildTelemetrySlide(context, engine, cards, scheme, textTheme),

      // Slide A-3: Default Assistant Setup
      _buildAssistantSetupSlide(engine, cards, scheme, textTheme),

      // Slide A-4: Preparing / Ready / Downloadable / Checking Gemini Nano
      _buildGeminiNanoModelSlide(context, engine, cards, scheme, textTheme),

      // Slide A-5: Choose Default Prompt
      _buildDefaultPromptSlide(engine, scheme, textTheme),

      // Slide A-6: Local Agentic Mesh & Tool Calling
      _buildAgenticMeshSlide(context, engine, cards, scheme, textTheme),

      // Slide A-7: Local AI Server, Offline Web UI & Ambient Mode
      _buildLocalServerSlide(context, engine, cards, scheme, textTheme),
    ];
  }

  Widget _buildAssistantSetupSlide(
    AIEngine engine,
    Cards cards,
    ColorScheme scheme,
    TextTheme textTheme,
  ) {
    return M3xAdaptiveSplitHero(
      heroPane: _buildHeroHeader(
        visual: Icon(Icons.assistant_rounded, size: 72, color: scheme.primary),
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
    );
  }

  /// Slide A-4: Displays Gemini Nano readiness, download progress, metered-network warning, or GGUF fallback.
  Widget _buildGeminiNanoModelSlide(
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

    return M3xAdaptiveSplitHero(
      heroPane: _buildHeroHeader(
        visual: Icon(Icons.psychology_rounded, size: 72, color: scheme.primary),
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
    );
  }

  Widget _buildDefaultPromptSlide(
    AIEngine engine,
    ColorScheme scheme,
    TextTheme textTheme,
  ) {
    return M3xAdaptiveSplitHero(
      heroPane: _buildHeroHeader(
        visual: Icon(Icons.psychology_rounded, size: 72, color: scheme.primary),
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
            final desc =
                engine.promptData.getPromptDisplayDescription(id, engine.dict);
            final isSelected = engine.config.defaultPromptId == id;
            return Padding(
              padding: const EdgeInsets.only(bottom: 8),
              child: ChoiceCard(
                icon: _iconForPrompt(id),
                title: name,
                subtitle: desc,
                selected: isSelected,
                onTap: () async {
                  _setState(() => engine.config.defaultPromptId = id);
                  await engine.saveSettings();
                  await engine.syncActivePersonaToNative();
                },
              ),
            );
          }),
        ],
      ),
    );
  }

  /// Slide A-6: Showcases available Agentic Mesh partner apps and any currently detected external tools.
  Widget _buildAgenticMeshSlide(
    BuildContext context,
    AIEngine engine,
    Cards cards,
    ColorScheme scheme,
    TextTheme textTheme,
  ) {
    return M3xAdaptiveSplitHero(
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
                  tool.name != 'query_local_ai' && tool.name != 'get_ai_status')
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
    );
  }

  Widget _buildLocalServerSlide(
    BuildContext context,
    AIEngine engine,
    Cards cards,
    ColorScheme scheme,
    TextTheme textTheme,
  ) {
    return M3xAdaptiveSplitHero(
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
    );
  }
}
