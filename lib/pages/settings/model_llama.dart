import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:m3x_ui/m3x_ui.dart' show M3xAdaptiveContentFrame;
import 'package:provider/provider.dart';

import '../../engine.dart';
import '../../services/llama_local_service.dart';
import '../../services/shizuku_service.dart';
import '../support/elements.dart';
import 'hf_explorer.dart';

part 'llama/llama_shizuku_section.dart';
part 'llama/llama_downloads_section.dart';
part 'llama/llama_model_catalog_section.dart';
part 'llama/llama_runtime_tuning_section.dart';
part 'llama/llama_storage_npu_section.dart';

/// Local GGUF (`llama.cpp`) settings page combining hardware status, catalog/downloads, runtime tuning, NPU, and Shizuku RAM reclaim.
class LlamaModelSettingsPage extends StatefulWidget {
  final bool embedded;

  const LlamaModelSettingsPage({super.key, this.embedded = false});

  @override
  State<LlamaModelSettingsPage> createState() => _LlamaModelSettingsPageState();
}

class _LlamaModelSettingsPageState extends State<LlamaModelSettingsPage> {
  ShizukuStatus _shizukuStatus = const ShizukuStatus.unavailable();
  bool _shizukuBusy = false;
  double? _gpuLayerSliderDraft;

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

  bool _isX64Abi(LlamaDeviceInfo? info) {
    final String abi = (info?.abi ?? '').trim().toLowerCase();
    return abi.contains('x86_64') ||
        abi.contains('amd64') ||
        abi == 'x64' ||
        (abi.isEmpty && _isWindows);
  }

  String _cpuModeLabel(AIEngine engine, LlamaDeviceInfo? info) {
    final String abi = (info?.abi ?? '').trim().toLowerCase();
    if (_isX64Abi(info)) {
      return engine.dict.value("gguf_device_x64_cpu_mode");
    }
    if (abi.contains('arm64') ||
        abi.contains('aarch64') ||
        (abi.isEmpty && _isAndroid)) {
      return engine.dict.value("gguf_device_cpu_mode");
    }
    return engine.dict.value("gguf_device_generic_cpu_mode");
  }

  void _updateState(VoidCallback fn) {
    if (!mounted) return;
    setState(fn);
  }

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      context.read<AIEngine>().llamaService.refreshStatus();
      if (_isAndroid) {
        _refreshShizukuStatus();
      }
    });
  }

  /// Renders the top hardware/model status card showing loaded GGUF weights, RAM/VRAM usage, and NPU/Vulkan badges.
  Widget _buildStatusHeaderCard({
    required BuildContext context,
    required AIEngine engine,
    required LlamaLocalService llama,
    required LlamaDeviceInfo? info,
    required bool isG6,
    required bool isG4,
    required bool isNpuDevice,
    required bool kernelsInstalled,
    required bool gpuActive,
  }) {
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;
    final textTheme = theme.textTheme;
    final bool isDark = theme.brightness == Brightness.dark;
    final bool isThermalWarm = (info?.thermalStatus ?? 0) >= 2;
    final bool showThinkingBadge =
        llama.isModelLoaded && llama.supportsThinking;
    final bool showVisionBadge = llama.isModelLoaded && llama.supportsVision;
    final bool showSecondaryVulkanBadge = isNpuDevice
        ? (llama.hasVulkanBackend || gpuActive)
        : (!gpuActive && llama.hasVulkanBackend);

    final List<String> hardwareParts = <String>[
      if ((info?.socModel ?? '').trim().isNotEmpty) info!.socModel.trim(),
      if ((info?.deviceModel ?? '').trim().isNotEmpty) info!.deviceModel.trim(),
    ];
    final String hardwareSubtitle = hardwareParts.join(' • ');

    final String statusBadgeLabel = (isG6 && kernelsInstalled)
        ? engine.dict.value("gguf_device_npu_ready")
        : isG6
            ? engine.dict.value("gguf_device_npu_need_kernels")
            : (isG4 && kernelsInstalled)
                ? 'Tensor G4 NPU Ready'
                : isG4
                    ? 'Tensor G4 NPU'
                    : gpuActive
                        ? engine.dict.value("gguf_vulkan_ready")
                        : _cpuModeLabel(engine, info);

    final Color badgeBg = (isNpuDevice && kernelsInstalled)
        ? colorScheme.primaryContainer
        : isNpuDevice
            ? colorScheme.tertiaryContainer
            : gpuActive
                ? colorScheme.secondaryContainer
                : colorScheme.surfaceContainerHighest;
    final Color badgeFg = (isNpuDevice && kernelsInstalled)
        ? colorScheme.onPrimaryContainer
        : isNpuDevice
            ? colorScheme.onTertiaryContainer
            : gpuActive
                ? colorScheme.onSecondaryContainer
                : colorScheme.onSurfaceVariant;
    final IconData badgeIcon = (isNpuDevice && kernelsInstalled)
        ? Icons.bolt_rounded
        : isNpuDevice
            ? Icons.memory_rounded
            : gpuActive
                ? Icons.bolt_rounded
                : Icons.developer_board_rounded;

    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 14),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          LayoutBuilder(
            builder: (context, constraints) {
              final double maxBadgeWidth = constraints.hasBoundedWidth
                  ? constraints.maxWidth * 0.58
                  : 220.0;
              return Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          llama.loadedModelName ??
                              engine.dict.value("gguf_no_model_loaded"),
                          style: const TextStyle(
                            fontWeight: FontWeight.bold,
                            fontSize: 17,
                          ),
                        ),
                        if (hardwareSubtitle.isNotEmpty) ...[
                          const SizedBox(height: 3),
                          Text(
                            hardwareSubtitle,
                            style: textTheme.bodySmall?.copyWith(
                              color: colorScheme.onSurfaceVariant,
                            ),
                          ),
                        ],
                        if ((info?.totalRamBytes ?? 0) > 0) ...[
                          const SizedBox(height: 3),
                          Text(
                            '${engine.dict.value("gguf_device_free_ram")}: ${engine.convertSize(info!.availRamBytes, false)} / ${engine.convertSize(info.totalRamBytes, false)}'
                            '${(engine.config.verboseDebugLogging && info.appPssBytes > 0) ? ' • App: ${engine.convertSize(info.appPssBytes, false)}' : ''}',
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                            style: textTheme.bodySmall?.copyWith(
                              color: info.lowMemory
                                  ? colorScheme.error
                                  : colorScheme.onSurfaceVariant,
                            ),
                          ),
                        ],
                        if ((info?.vramTotalBytes ?? 0) > 0) ...[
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
                  ConstrainedBox(
                    constraints: BoxConstraints(maxWidth: maxBadgeWidth),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.end,
                      mainAxisSize: MainAxisSize.min,
                      children: [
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
                              Flexible(
                                child: Text(
                                  statusBadgeLabel,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: textTheme.labelSmall?.copyWith(
                                    fontWeight: FontWeight.bold,
                                    color: badgeFg,
                                  ),
                                ),
                              ),
                            ],
                          ),
                        ),
                        if (showSecondaryVulkanBadge) ...[
                          const SizedBox(height: 6),
                          Container(
                            key: const ValueKey<String>(
                              'gguf_vulkan_ready_badge',
                            ),
                            padding: const EdgeInsets.symmetric(
                              horizontal: 10,
                              vertical: 5,
                            ),
                            decoration: BoxDecoration(
                              color: colorScheme.secondaryContainer,
                              borderRadius: BorderRadius.circular(20),
                            ),
                            child: Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                Icon(
                                  Icons.bolt_rounded,
                                  size: 14,
                                  color: colorScheme.onSecondaryContainer,
                                ),
                                const SizedBox(width: 5),
                                Flexible(
                                  child: Text(
                                    engine.dict.value("gguf_vulkan_ready"),
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: textTheme.labelSmall?.copyWith(
                                      fontWeight: FontWeight.bold,
                                      color: colorScheme.onSecondaryContainer,
                                    ),
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ],
                        if (showThinkingBadge) ...[
                          const SizedBox(height: 6),
                          Container(
                            key: const ValueKey<String>(
                              'gguf_thinking_mode_badge',
                            ),
                            padding: const EdgeInsets.symmetric(
                              horizontal: 10,
                              vertical: 5,
                            ),
                            decoration: BoxDecoration(
                              color: colorScheme.tertiaryContainer,
                              borderRadius: BorderRadius.circular(20),
                            ),
                            child: Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                Icon(
                                  Icons.psychology_alt_rounded,
                                  size: 14,
                                  color: colorScheme.onTertiaryContainer,
                                ),
                                const SizedBox(width: 5),
                                Flexible(
                                  child: Text(
                                    engine.dict.value("badge_thinking_mode"),
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: textTheme.labelSmall?.copyWith(
                                      fontWeight: FontWeight.w600,
                                      color: colorScheme.onTertiaryContainer,
                                    ),
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ],
                        if (showVisionBadge) ...[
                          const SizedBox(height: 6),
                          Container(
                            key: const ValueKey<String>(
                              'gguf_vision_mode_badge',
                            ),
                            padding: const EdgeInsets.symmetric(
                              horizontal: 10,
                              vertical: 5,
                            ),
                            decoration: BoxDecoration(
                              color: colorScheme.primaryContainer,
                              borderRadius: BorderRadius.circular(20),
                            ),
                            child: Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                Icon(
                                  Icons.visibility_outlined,
                                  size: 14,
                                  color: colorScheme.onPrimaryContainer,
                                ),
                                const SizedBox(width: 5),
                                Flexible(
                                  child: Text(
                                    'Vision',
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: textTheme.labelSmall?.copyWith(
                                      fontWeight: FontWeight.w600,
                                      color: colorScheme.onPrimaryContainer,
                                    ),
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ],
                      ],
                    ),
                  ),
                ],
              );
            },
          ),
          if (isThermalWarm) ...[
            const SizedBox(height: 8),
            Wrap(
              spacing: 8,
              runSpacing: 6,
              children: [
                Container(
                  key: const ValueKey<String>('gguf_thermal_warm_chip'),
                  padding: const EdgeInsets.symmetric(
                    horizontal: 10,
                    vertical: 5,
                  ),
                  decoration: BoxDecoration(
                    color: Colors.amber.withValues(alpha: 0.2),
                    borderRadius: BorderRadius.circular(20),
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(
                        Icons.thermostat_rounded,
                        size: 14,
                        color: isDark
                            ? Colors.amber.shade300
                            : Colors.amber.shade900,
                      ),
                      const SizedBox(width: 5),
                      Flexible(
                        child: Text(
                          engine.dict.value("gguf_thermal_warm"),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: textTheme.labelSmall?.copyWith(
                            fontWeight: FontWeight.w600,
                            color: isDark
                                ? Colors.amber.shade300
                                : Colors.amber.shade900,
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ],
          if (llama.lastError != null &&
              llama.lastError!.trim().isNotEmpty) ...[
            const SizedBox(height: 10),
            Container(
              width: double.infinity,
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
              decoration: BoxDecoration(
                color: colorScheme.errorContainer.withValues(alpha: 0.75),
                borderRadius: BorderRadius.circular(12),
              ),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Icon(
                    Icons.error_outline_rounded,
                    size: 18,
                    color: colorScheme.onErrorContainer,
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      llama.lastError!.trim() == 'insufficient_storage'
                          ? engine.dict.value("gguf_insufficient_storage")
                          : llama.lastError!.trim(),
                      style: textTheme.bodySmall?.copyWith(
                        color: colorScheme.onErrorContainer,
                        fontWeight: FontWeight.w500,
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ],
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final cards = Cards(context: context);

    return Consumer<AIEngine>(
      builder: (context, engine, child) {
        final LlamaLocalService llama = engine.llamaService;
        final LlamaDeviceInfo? info = llama.deviceInfo;

        final bool isG6 = info?.isTensorG6 == true;
        final bool isG4 = !isG6 && info?.isTensorG4 == true;
        final bool isNpuDevice = isG6 || isG4;
        final bool kernelsInstalled = isG6
            ? info?.kernelsInstalled == true
            : (isG4 ? info?.g4KernelsInstalled == true : false);
        final bool anyNpuActive = engine.config.llamaUseNpu &&
            ((info?.isTensorG6 ?? false) || (info?.isTensorG4 ?? false));
        final bool gpuActive = info?.gpuActive == true;
        final bool showVulkanToggle = llama.hasVulkanBackend;
        final bool isDownloadingKernels = llama.isDownloading &&
            (llama.activeDownloadId == 'g6_kernels' ||
                llama.activeDownloadId == 'g4_kernels');
        final bool isDownloadingOtherCustom = llama.isDownloading &&
            !isDownloadingKernels &&
            !LlamaLocalService.curatedPresets
                .any((CuratedGgufPreset p) => p.id == llama.activeDownloadId);

        final Color embeddedBg =
            Theme.of(context).colorScheme.surfaceContainerLowest;
        return Scaffold(
          backgroundColor: widget.embedded ? embeddedBg : null,
          appBar: AppBar(
            backgroundColor: widget.embedded ? embeddedBg : null,
            title: Text(engine.dict.value("settings_model_llama_title")),
          ),
          body: SingleChildScrollView(
            padding: const EdgeInsets.only(bottom: 40),
            child: M3xAdaptiveContentFrame(
              maxWidth: 880.0,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Category.settings(
                    title: engine.dict.value("gguf_section_title"),
                    context: context,
                  ),
                  cards.cardGroup([
                    _buildStatusHeaderCard(
                      context: context,
                      engine: engine,
                      llama: llama,
                      info: info,
                      isG6: isG6,
                      isG4: isG4,
                      isNpuDevice: isNpuDevice,
                      kernelsInstalled: kernelsInstalled,
                      gpuActive: gpuActive,
                    ),
                    ..._buildNpuControls(
                      context: context,
                      engine: engine,
                      llama: llama,
                      isG6: isG6,
                      isNpuDevice: isNpuDevice,
                      kernelsInstalled: kernelsInstalled,
                      isDownloadingKernels: isDownloadingKernels,
                    ),
                    ..._buildRuntimeTuningControls(
                      context: context,
                      engine: engine,
                      llama: llama,
                      info: info,
                      showVulkanToggle: showVulkanToggle,
                    ),
                  ]),
                  if (_isAndroid) ..._buildShizukuSection(context, engine, cards),
                  ..._buildInstalledModelsSection(
                    context: context,
                    engine: engine,
                    llama: llama,
                    cards: cards,
                    info: info,
                    anyNpuActive: anyNpuActive,
                    isDownloadingOtherCustom: isDownloadingOtherCustom,
                  ),
                  ..._buildCuratedPresetsSection(
                    context: context,
                    engine: engine,
                    llama: llama,
                    cards: cards,
                    info: info,
                    anyNpuActive: anyNpuActive,
                  ),
                ],
              ),
            ),
          ),
        );
      },
    );
  }
}
