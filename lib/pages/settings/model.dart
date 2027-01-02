import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:m3x_ui/m3x_ui.dart' show SliverPageScaffold;
import 'package:provider/provider.dart';

import '../../engine.dart';
import '../../services/llama_local_service.dart';
import '../support/elements.dart';
import '../support/model_selector_dialog.dart';
import 'model_aicore.dart';
import 'model_llama.dart';
import 'model_remote_api.dart';

typedef ModelSettingsPage = ModelSettings;

/// Primary AI & Behavior settings page displaying the active backend card, backend selectors, and generation controls.
class ModelSettings extends StatefulWidget {
  final bool embedded;
  final VoidCallback? onBack;

  const ModelSettings({
    super.key,
    this.embedded = false,
    this.onBack,
  });

  @override
  ModelSettingsState createState() => ModelSettingsState();
}

class ModelSettingsState extends State<ModelSettings> {
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      final engine = context.read<AIEngine>();
      engine.llamaService.refreshStatus();
      if (engine.remoteApiProfiles.isNotEmpty) {
        engine.syncRemoteApiPingTimer();
        unawaited(engine.pingRemoteApiNow(silent: true));
      }
    });
  }
  bool get _isWindows {
    if (kIsWeb) return false;
    try {
      return Platform.isWindows;
    } catch (_) {
      return false;
    }
  }

  bool get _isAndroid {
    if (kIsWeb) return false;
    try {
      return Platform.isAndroid;
    } catch (_) {
      return false;
    }
  }

  String _cpuModeLabel(AIEngine engine, LlamaDeviceInfo? info) {
    final String abi = (info?.abi ?? '').trim().toLowerCase();
    if (abi.contains('x86_64') ||
        abi.contains('amd64') ||
        abi == 'x64' ||
        (abi.isEmpty && _isWindows)) {
      return engine.dict.value("gguf_device_x64_cpu_mode");
    }
    if (abi.contains('arm64') ||
        abi.contains('aarch64') ||
        (abi.isEmpty && _isAndroid)) {
      return engine.dict.value("gguf_device_cpu_mode");
    }
    return engine.dict.value("gguf_device_generic_cpu_mode");
  }

  /// Renders the summary card for the currently active model (AICore, Local GGUF, or Remote API) with hardware badges.
  Widget _buildActiveModelCard(BuildContext context, AIEngine engine) {
    final colorScheme = Theme.of(context).colorScheme;
    final textTheme = Theme.of(context).textTheme;
    final LlamaLocalService llama = engine.llamaService;
    final LlamaDeviceInfo? info = llama.deviceInfo;

    final bool isLlama = engine.isLlamaBackend;
    final bool isRemoteApi = engine.isRemoteApiBackend;
    final bool isG6 = info?.isTensorG6 == true;
    final bool isG4 = !isG6 && info?.isTensorG4 == true;
    final bool kernelsInstalled = info?.kernelsInstalled == true;
    final bool g4KernelsInstalled = info?.g4KernelsInstalled == true;
    final bool npuActive = info?.npuActive == true;
    final bool gpuActive = info?.gpuActive == true;
    final bool isBusy = engine.isSwitchingModelConfig || engine.isLoading;

    final String badgeLabel;
    final Color badgeBg;
    final Color badgeFg;
    final IconData badgeIcon;

    if (isRemoteApi) {
      if (engine.remoteApiReachable == false) {
        badgeLabel = 'Unreachable';
        badgeBg = colorScheme.errorContainer;
        badgeFg = colorScheme.onErrorContainer;
        badgeIcon = Icons.cloud_off_rounded;
      } else if (engine.remoteApiReachable == true) {
        final int? latency = engine.remoteApiPingLatencyMs;
        badgeLabel = latency != null ? 'Online • $latency ms' : 'Online';
        badgeBg = colorScheme.tertiaryContainer;
        badgeFg = colorScheme.onTertiaryContainer;
        badgeIcon = Icons.cloud_done_rounded;
      } else {
        badgeLabel = engine.activeRemoteApiProfile?.name ?? 'Remote API';
        badgeBg = colorScheme.tertiaryContainer;
        badgeFg = colorScheme.onTertiaryContainer;
        badgeIcon = Icons.cloud_outlined;
      }
    } else if (isLlama) {
      if ((isG6 && kernelsInstalled) || (npuActive && isG6)) {
        badgeLabel = engine.dict.value("gguf_device_npu_ready");
        badgeBg = colorScheme.primaryContainer;
        badgeFg = colorScheme.onPrimaryContainer;
        badgeIcon = Icons.bolt_rounded;
      } else if (isG6) {
        badgeLabel = engine.dict.value("gguf_device_npu_need_kernels");
        badgeBg = colorScheme.tertiaryContainer;
        badgeFg = colorScheme.onTertiaryContainer;
        badgeIcon = Icons.memory_rounded;
      } else if ((isG4 && g4KernelsInstalled) || (npuActive && isG4)) {
        badgeLabel = engine.dict.value("gguf_tensor_g4_npu_badge");
        badgeBg = colorScheme.primaryContainer;
        badgeFg = colorScheme.onPrimaryContainer;
        badgeIcon = Icons.bolt_rounded;
      } else if (isG4) {
        badgeLabel = engine.dict.value("gguf_tensor_g4_need_kernels");
        badgeBg = colorScheme.tertiaryContainer;
        badgeFg = colorScheme.onTertiaryContainer;
        badgeIcon = Icons.memory_rounded;
      } else if (gpuActive) {
        badgeLabel = engine.dict.value("gguf_vulkan_ready");
        badgeBg = colorScheme.secondaryContainer;
        badgeFg = colorScheme.onSecondaryContainer;
        badgeIcon = Icons.bolt_rounded;
      } else {
        badgeLabel = _cpuModeLabel(engine, info);
        badgeBg = colorScheme.surfaceContainerHighest;
        badgeFg = colorScheme.onSurfaceVariant;
        badgeIcon = Icons.developer_board_rounded;
      }
    } else {
      if (engine.isNanoV4Active) {
        badgeLabel = engine.dict.value("badge_nano_v4");
        badgeBg = colorScheme.primaryContainer;
        badgeFg = colorScheme.onPrimaryContainer;
        badgeIcon = Icons.auto_awesome;
      } else if (engine.isAICoreBeta) {
        badgeLabel = engine.dict.value("aicore_beta_badge");
        badgeBg = colorScheme.primaryContainer;
        badgeFg = colorScheme.onPrimaryContainer;
        badgeIcon = Icons.auto_awesome;
      } else {
        badgeLabel = engine.dict.value("aicore_stable_badge");
        badgeBg = colorScheme.surfaceContainerHighest;
        badgeFg = colorScheme.onSurfaceVariant;
        badgeIcon = Icons.auto_awesome;
      }
    }

    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 14),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      engine.activeModelName,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        fontWeight: FontWeight.bold,
                        fontSize: 18,
                      ),
                    ),
                    const SizedBox(height: 3),
                    Text(
                      isRemoteApi
                          ? 'Remote OpenAI API (BYOK)'
                          : (isLlama
                              ? engine.dict.value("settings_model_llama_title")
                              : engine.dict.value("settings_model_aicore_title")),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: textTheme.bodySmall?.copyWith(
                        color: colorScheme.onSurfaceVariant,
                      ),
                    ),
                    if (isLlama && (info?.totalRamBytes ?? 0) > 0) ...[
                      const SizedBox(height: 3),
                      Text(
                        '${engine.dict.value("gguf_device_ram")}: ${engine.convertSize(info!.availRamBytes, false)} / ${engine.convertSize(info.totalRamBytes, false)}',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: textTheme.bodySmall?.copyWith(
                          color: info.lowMemory
                              ? colorScheme.error
                              : colorScheme.onSurfaceVariant,
                        ),
                      ),
                    ],
                    if (isLlama && (info?.vramTotalBytes ?? 0) > 0) ...[
                      const SizedBox(height: 3),
                      Text(
                        '${engine.dict.value("gguf_device_free_vram")}: ${engine.convertSize(info!.vramFreeBytes, false)} / ${engine.convertSize(info.vramTotalBytes, false)}',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: textTheme.bodySmall?.copyWith(
                          color: colorScheme.onSurfaceVariant,
                        ),
                      ),
                    ],
                  ],
                ),
              ),
              const SizedBox(width: 8),
              Container(
                padding: const EdgeInsets.symmetric(
                  horizontal: 10,
                  vertical: 5,
                ),
                decoration: BoxDecoration(
                  color: badgeBg,
                  borderRadius: BorderRadius.circular(20),
                ),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(badgeIcon, size: 14, color: badgeFg),
                    const SizedBox(width: 5),
                    Text(
                      badgeLabel,
                      style: textTheme.labelSmall?.copyWith(
                        fontWeight: FontWeight.bold,
                        color: badgeFg,
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
          if (engine.isSwitchingModelConfig) ...[
            const SizedBox(height: 10),
            ClipRRect(
              borderRadius: BorderRadius.circular(8),
              child: const LinearProgressIndicator(minHeight: 3),
            ),
          ],
          const SizedBox(height: 12),
          SizedBox(
            width: double.infinity,
            child: FilledButton.tonalIcon(
              onPressed: isBusy
                  ? null
                  : () {
                      HapticFeedback.lightImpact();
                      showModelSelectorDialog(context, engine);
                    },
              icon: engine.isSwitchingModelConfig
                  ? SizedBox(
                      width: 16,
                      height: 16,
                      child: CircularProgressIndicator(
                        strokeWidth: 2,
                        color: colorScheme.onSecondaryContainer,
                      ),
                    )
                  : Icon(
                      engine.isLoading
                          ? Icons.lock_outline_rounded
                          : Icons.swap_horiz_rounded,
                      size: 18,
                    ),
              label: Text(engine.dict.value("settings_model_switch")),
            ),
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;
    final cards = Cards(context: context);

    return Consumer<AIEngine>(
      builder: (context, engine, child) {
        return SliverPageScaffold(
          title: engine.dict.value("settings_ai"),
          embedded: widget.embedded,
          showBackButton:
              widget.embedded ? false : (widget.onBack != null ? true : null),
          onBack: widget.onBack,
          bottomSpacing: 40,
          children: [
            const SizedBox(height: 12),
            cards.cardGroup([
              _buildActiveModelCard(context, engine),
            ]),
            Category.settings(
              title: engine.dict.value("settings_model_engines"),
              context: context,
            ),
            cards.cardGroup([
              if (_isAndroid)
                CardContents.tapIcon(
                  title: engine.dict.value("settings_model_aicore_title"),
                  subtitle: engine.dict.value("settings_model_aicore_desc"),
                  icon: Icons.auto_awesome_rounded,
                  colorBG: colorScheme.primaryContainer,
                  color: colorScheme.onPrimaryContainer,
                  trailing: Icon(
                    Icons.chevron_right_rounded,
                    color: colorScheme.onSurfaceVariant,
                  ),
                  action: () {
                    HapticFeedback.lightImpact();
                    Navigator.of(context).push(
                      MaterialPageRoute<void>(
                        builder: (_) => AiCoreModelSettingsPage(
                          embedded: widget.embedded,
                        ),
                      ),
                    );
                  },
                ),
              if (_isAndroid || _isWindows)
                CardContents.tapIcon(
                  title: engine.dict.value("settings_model_llama_title"),
                  subtitle: engine.dict.value("settings_model_llama_desc"),
                  icon: Icons.memory_rounded,
                  colorBG: colorScheme.secondaryContainer,
                  color: colorScheme.onSecondaryContainer,
                  trailing: Icon(
                    Icons.chevron_right_rounded,
                    color: colorScheme.onSurfaceVariant,
                  ),
                  action: () {
                    HapticFeedback.lightImpact();
                    Navigator.of(context).push(
                      MaterialPageRoute<void>(
                        builder: (_) => LlamaModelSettingsPage(
                          embedded: widget.embedded,
                        ),
                      ),
                    );
                  },
                ),
              CardContents.tapIcon(
                title: 'Remote OpenAI API (BYOK)',
                subtitle: () {
                  if (engine.remoteApiProfiles.isEmpty) {
                    return 'Google AI Studio, Ollama, LM Studio, OpenRouter, OpenAI';
                  }
                  final String countLabel =
                      '${engine.remoteApiProfiles.length} saved profile${engine.remoteApiProfiles.length == 1 ? '' : 's'}';
                  if (engine.remoteApiReachable == true) {
                    final int? ms = engine.remoteApiPingLatencyMs;
                    return '$countLabel • Online${ms != null ? ' • $ms ms' : ''}';
                  }
                  if (engine.remoteApiReachable == false) {
                    return '$countLabel • Unreachable';
                  }
                  if (engine.isPingingRemoteApi) {
                    return '$countLabel • Checking...';
                  }
                  return countLabel;
                }(),
                icon: engine.remoteApiReachable == false
                    ? Icons.cloud_off_rounded
                    : (engine.remoteApiReachable == true
                        ? Icons.cloud_done_outlined
                        : Icons.cloud_outlined),
                colorBG: engine.remoteApiReachable == false
                    ? colorScheme.errorContainer
                    : colorScheme.tertiaryContainer,
                color: engine.remoteApiReachable == false
                    ? colorScheme.onErrorContainer
                    : colorScheme.onTertiaryContainer,
                trailing: Icon(
                  Icons.chevron_right_rounded,
                  color: colorScheme.onSurfaceVariant,
                ),
                action: () {
                  HapticFeedback.lightImpact();
                  Navigator.of(context).push(
                    MaterialPageRoute<void>(
                      builder: (_) => RemoteApiModelSettingsPage(
                        embedded: widget.embedded,
                      ),
                    ),
                  );
                },
              ),
              if (_isAndroid &&
                  (engine.llamaService.localModels.isNotEmpty ||
                      engine.llamaService.isModelLoaded))
                CardContents.turn(
                  title: 'Background GGUF Fallback (Hybrid)',
                  subtitle:
                      'When Android AICore is active and PAIOS is backgrounded (e.g., LAN server / screen-off), automatically route turns to your loaded Local GGUF model instead of blocking.',
                  action: () {
                    engine.setHybridBackgroundGgufFallback(
                      !engine.hybridBackgroundGgufFallback,
                    );
                  },
                  switcher: (value) {
                    engine.setHybridBackgroundGgufFallback(value);
                  },
                  value: engine.hybridBackgroundGgufFallback,
                ),
            ]),
            Category.settings(
              title: engine.dict.value("settings_generation_defaults"),
              context: context,
            ),
            cards.cardGroup([
              CardContents.addretract(
                title: engine.dict.value("temperature"),
                subtitle: engine.dict
                    .value("temperature_desc")
                    .replaceAll("%value%", engine.temperature.toStringAsFixed(1)),
                actionAdd: () {
                  if (engine.temperature < 0.9) {
                    setState(() {
                      engine.temperature = engine.temperature + 0.1;
                    });
                    engine.saveSettings();
                  }
                },
                actionRetract: () {
                  if (engine.temperature > 0.1) {
                    setState(() {
                      engine.temperature = engine.temperature - 0.1;
                    });
                    engine.saveSettings();
                  }
                },
              ),
              CardContents.turn(
                title: engine.dict.value("add_time"),
                subtitle: engine.dict.value("add_time_desc"),
                action: () {
                  setState(() {
                    engine.addCurrentTimeToRequests =
                        !engine.addCurrentTimeToRequests;
                  });
                  engine.saveSettings();
                },
                switcher: (value) {
                  setState(() {
                    engine.addCurrentTimeToRequests = value;
                  });
                  engine.saveSettings();
                },
                value: engine.addCurrentTimeToRequests,
              ),
              CardContents.turn(
                title: engine.dict.value("add_lang"),
                subtitle: engine.dict.value("add_lang_desc"),
                action: () {
                  setState(() {
                    engine.shareLocale = !engine.shareLocale;
                  });
                  engine.saveSettings();
                },
                switcher: (value) {
                  setState(() {
                    engine.shareLocale = value;
                  });
                  engine.saveSettings();
                },
                value: engine.shareLocale,
              ),
              CardContents.turn(
                title: engine.dict.value("downsample_images"),
                subtitle: engine.dict.value("downsample_images_desc"),
                action: () {
                  setState(() {
                    engine.downsampleImages = !engine.downsampleImages;
                  });
                  engine.saveSettings();
                },
                switcher: (value) {
                  setState(() {
                    engine.downsampleImages = value;
                  });
                  engine.saveSettings();
                },
                value: engine.downsampleImages,
              ),
              if (engine.isActiveBackendThinkingAvailable) ...[
                CardContents.turn(
                  title: engine.dict.value("settings_thinking_mode"),
                  subtitle: engine.dict.value("settings_thinking_mode_desc"),
                  action: () {
                    engine.setEnableThinking(!engine.enableThinking);
                  },
                  switcher: (value) {
                    engine.setEnableThinking(value);
                  },
                  value: engine.enableThinking,
                ),
                if (engine.enableThinking)
                  CardContents.turn(
                    title: engine.dict.value("settings_show_live_thoughts"),
                    subtitle:
                        engine.dict.value("settings_show_live_thoughts_desc"),
                    action: () {
                      engine.setShowLiveThoughts(!engine.showLiveThoughts);
                    },
                    switcher: (value) {
                      engine.setShowLiveThoughts(value);
                    },
                    value: engine.showLiveThoughts,
                  ),
              ],
              CardContents.turn(
                title: engine.dict.value("settings_show_perf_stats"),
                subtitle: engine.dict.value("settings_show_perf_stats_desc"),
                action: () {
                  engine.setShowPerformanceStats(!engine.showPerformanceStats);
                },
                switcher: (value) {
                  engine.setShowPerformanceStats(value);
                },
                value: engine.showPerformanceStats,
              ),
            ]),
            text.info(
              title: engine.dict.value("welcome_available"),
              context: context,
              subtitle: "",
              action: () {},
            ),
          ],
        );
      },
    );
  }
}
