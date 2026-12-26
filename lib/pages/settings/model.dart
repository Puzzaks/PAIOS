import 'dart:io';

import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:provider/provider.dart';
import 'package:m3x_ui/m3x_ui.dart' show SliverPageScaffold;
import '../../engine.dart';
import '../../services/llama_local_service.dart';
import '../support/elements.dart';
import '../support/model_selector_dialog.dart';
import 'hf_explorer.dart';

typedef ModelSettingsPage = ModelSettings;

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
      context.read<AIEngine>().llamaService.refreshStatus();
    });
  }

  bool get _isAndroid {
    if (kIsWeb) return false;
    try {
      return Platform.isAndroid;
    } catch (_) {
      return false;
    }
  }

  String _stageLabel(AIEngine engine, String stage) {
    return stage.toLowerCase() == 'preview'
        ? engine.dict.value('channel_preview')
        : engine.dict.value('channel_stable');
  }

  String _prefLabel(AIEngine engine, String pref) {
    return pref.toLowerCase() == 'fast'
        ? engine.dict.value('pref_fast')
        : engine.dict.value('pref_full');
  }

  String _resolveVersionDisplay(AIEngine engine) {
    final rawVersion = engine.modelInfo["version"]?.toString().trim();
    if (rawVersion != null &&
        rawVersion.isNotEmpty &&
        rawVersion != "null" &&
        rawVersion.toLowerCase() != "unknown") {
      return rawVersion;
    }
    final rawStatus =
        engine.modelInfo["status"]?.toString().trim().toLowerCase();
    final rawStatusCode = engine.modelInfo["statusCode"]?.toString().trim();
    if (rawStatus == "1" ||
        rawStatus == "downloadable" ||
        rawStatusCode == "1" ||
        engine.modelFeatureStatus == "downloadable") {
      return engine.dict.value("model_status_downloadable");
    }
    if (rawStatus == "2" ||
        rawStatus == "downloading" ||
        rawStatusCode == "2" ||
        engine.modelFeatureStatus == "downloading" ||
        engine.isDownloadingModel) {
      return engine.dict.value("model_status_downloading");
    }
    final aicoreVersion = engine.modelInfo["aicoreVersion"]?.toString().trim();
    if (aicoreVersion != null &&
        aicoreVersion.isNotEmpty &&
        aicoreVersion != "null" &&
        aicoreVersion.toLowerCase() != "unknown") {
      return aicoreVersion;
    }
    return "Gemini Nano";
  }

  Widget _buildFeatureBadge(
    BuildContext context, {
    required IconData icon,
    required String label,
    bool highlight = false,
  }) {
    final colorScheme = Theme.of(context).colorScheme;
    final bg = highlight
        ? colorScheme.tertiaryContainer
        : colorScheme.surfaceContainerHighest;
    final fg = highlight
        ? colorScheme.onTertiaryContainer
        : colorScheme.onSurfaceVariant;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
      decoration: BoxDecoration(
        color: bg,
        borderRadius: BorderRadius.circular(12),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, size: 14, color: fg),
          const SizedBox(width: 5),
          Text(
            label,
            style: Theme.of(context).textTheme.labelSmall?.copyWith(
                  fontWeight: FontWeight.w600,
                  color: fg,
                ),
          ),
        ],
      ),
    );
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

  String _variantNameForDownload(
    AIEngine engine,
    PaiosVariantDownloadState dl,
  ) {
    for (final v in engine.modelVariants) {
      if (v.releaseStage == dl.releaseStage &&
          v.preference == dl.preference) {
        return v.internalModelName;
      }
    }
    return '${dl.releaseStage}-${dl.preference}';
  }

  Widget _buildBackgroundDownloadCardSection(
    BuildContext context,
    AIEngine engine,
    PaiosVariantDownloadState dl,
  ) {
    final colorScheme = Theme.of(context).colorScheme;
    final textTheme = Theme.of(context).textTheme;
    final bool hasTotal = dl.totalBytes > 0;
    final String pctText =
        hasTotal ? '${(dl.progress * 100).toStringAsFixed(0)}%' : '';
    final String remainingSize = engine.convertSize(dl.remainingBytes, false);
    final String speedText = dl.bytesPerSec > 0
        ? engine.convertSize(dl.bytesPerSec.round(), true)
        : '';
    final String metricsText = speedText.isNotEmpty
        ? _dictTemplateOrFallback(
            engine,
            'model_download_speed_remaining',
            '{speed} • {remaining} remaining',
          )
            .replaceAll('{speed}', speedText)
            .replaceAll('{remaining}', remainingSize)
        : _dictTemplateOrFallback(
            engine,
            'model_download_remaining',
            '{remaining} remaining',
          ).replaceAll('{remaining}', remainingSize);

    return Container(
      width: double.infinity,
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
      decoration: BoxDecoration(
        color: colorScheme.surfaceContainerHighest.withValues(alpha: 0.7),
        borderRadius: BorderRadius.circular(12),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: [
          Row(
            children: [
              Expanded(
                child: Text(
                  _variantNameForDownload(engine, dl),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: textTheme.labelMedium?.copyWith(
                    fontWeight: FontWeight.w600,
                    color: colorScheme.onSurface,
                  ),
                ),
              ),
              if (pctText.isNotEmpty) ...[
                const SizedBox(width: 8),
                Text(
                  pctText,
                  style: textTheme.labelSmall?.copyWith(
                    fontWeight: FontWeight.w600,
                    color: colorScheme.primary,
                  ),
                ),
              ],
            ],
          ),
          const SizedBox(height: 6),
          ClipRRect(
            borderRadius: BorderRadius.circular(8),
            child: LinearProgressIndicator(
              value: hasTotal ? dl.progress : null,
              minHeight: 4,
            ),
          ),
          if (hasTotal) ...[
            const SizedBox(height: 4),
            Text(
              metricsText,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: textTheme.labelSmall?.copyWith(
                color: colorScheme.onSurfaceVariant,
              ),
            ),
          ],
        ],
      ),
    );
  }

  Widget _buildRamFitBadge(
    BuildContext context,
    AIEngine engine,
    RamFitLevel fit,
  ) {
    if (fit == RamFitLevel.unknown) return const SizedBox.shrink();
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;
    final bool isDark = theme.brightness == Brightness.dark;

    final Color bg;
    final Color fg;
    final IconData icon;
    final String label;

    switch (fit) {
      case RamFitLevel.fits:
        bg = Colors.green.withValues(alpha: 0.16);
        fg = isDark ? Colors.green.shade300 : Colors.green.shade800;
        icon = Icons.check_circle_outline_rounded;
        label = engine.dict.value('gguf_ram_fits');
        break;
      case RamFitLevel.tight:
        bg = Colors.amber.withValues(alpha: 0.2);
        fg = isDark ? Colors.amber.shade300 : Colors.amber.shade900;
        icon = Icons.warning_amber_rounded;
        label = engine.dict.value('gguf_ram_tight');
        break;
      case RamFitLevel.mayOom:
        bg = colorScheme.errorContainer;
        fg = colorScheme.onErrorContainer;
        icon = Icons.error_outline_rounded;
        label = engine.dict.value('gguf_ram_oom');
        break;
      case RamFitLevel.unknown:
        return const SizedBox.shrink();
    }

    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
      decoration: BoxDecoration(
        color: bg,
        borderRadius: BorderRadius.circular(10),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, size: 12, color: fg),
          const SizedBox(width: 4),
          Flexible(
            child: Text(
              label,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: theme.textTheme.labelSmall?.copyWith(
                fontWeight: FontWeight.w600,
                color: fg,
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildGgufDownloadCardSection(
    BuildContext context,
    AIEngine engine,
    LlamaLocalService llama, {
    String? title,
  }) {
    final colorScheme = Theme.of(context).colorScheme;
    final textTheme = Theme.of(context).textTheme;
    final bool hasTotal = llama.downloadTotalBytes > 0;
    final String pctText = hasTotal
        ? '${(llama.downloadProgress * 100).clamp(0, 100).toStringAsFixed(0)}%'
        : '';
    final String remainingSize =
        engine.convertSize(llama.downloadRemainingBytes, false);
    final String speedText = llama.downloadBytesPerSec > 0
        ? engine.convertSize(llama.downloadBytesPerSec.round(), true)
        : '';
    final String metricsText;
    if (hasTotal) {
      metricsText = speedText.isNotEmpty
          ? engine.dict
              .value('model_download_speed_remaining')
              .replaceAll('{speed}', speedText)
              .replaceAll('{remaining}', remainingSize)
          : engine.dict
              .value('model_download_remaining')
              .replaceAll('{remaining}', remainingSize);
    } else if (speedText.isNotEmpty) {
      metricsText =
          '${engine.convertSize(llama.downloadReceivedBytes, false)} • $speedText';
    } else if (llama.downloadReceivedBytes > 0) {
      metricsText = engine.convertSize(llama.downloadReceivedBytes, false);
    } else {
      metricsText = '';
    }

    return Container(
      width: double.infinity,
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
      decoration: BoxDecoration(
        color: colorScheme.surfaceContainerHighest.withValues(alpha: 0.7),
        borderRadius: BorderRadius.circular(12),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: [
          Row(
            children: [
              Expanded(
                child: Text(
                  title ?? llama.activeDownloadName ?? '',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: textTheme.labelMedium?.copyWith(
                    fontWeight: FontWeight.w600,
                    color: colorScheme.onSurface,
                  ),
                ),
              ),
              if (pctText.isNotEmpty) ...[
                const SizedBox(width: 8),
                Text(
                  pctText,
                  style: textTheme.labelSmall?.copyWith(
                    fontWeight: FontWeight.w600,
                    color: colorScheme.primary,
                  ),
                ),
              ],
              const SizedBox(width: 6),
              TextButton(
                style: TextButton.styleFrom(
                  visualDensity: VisualDensity.compact,
                  tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                  padding: const EdgeInsets.symmetric(horizontal: 8),
                ),
                onPressed: () {
                  HapticFeedback.lightImpact();
                  llama.cancelDownload();
                },
                child: Text(engine.dict.value('gguf_cancel_download')),
              ),
            ],
          ),
          const SizedBox(height: 6),
          ClipRRect(
            borderRadius: BorderRadius.circular(8),
            child: LinearProgressIndicator(
              value: hasTotal ? llama.downloadProgress.clamp(0.0, 1.0) : null,
              minHeight: 4,
            ),
          ),
          if (metricsText.isNotEmpty) ...[
            const SizedBox(height: 4),
            Text(
              metricsText,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: textTheme.labelSmall?.copyWith(
                color: colorScheme.onSurfaceVariant,
              ),
            ),
          ],
        ],
      ),
    );
  }

  List<Widget> _buildGgufSection(
    BuildContext context,
    AIEngine engine,
    Cards cards,
  ) {
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;
    final textTheme = theme.textTheme;
    final bool isDark = theme.brightness == Brightness.dark;
    final LlamaLocalService llama = engine.llamaService;
    final LlamaDeviceInfo? info = llama.deviceInfo;

    final bool isG6 = info?.isTensorG6 == true;
    final bool kernelsInstalled = info?.kernelsInstalled == true;
    final bool gpuActive = info?.gpuActive == true;
    final bool isThermalWarm = (info?.thermalStatus ?? 0) >= 2;

    final List<String> hardwareParts = <String>[
      if ((info?.socModel ?? '').trim().isNotEmpty) info!.socModel.trim(),
      if ((info?.deviceModel ?? '').trim().isNotEmpty)
        info!.deviceModel.trim(),
    ];
    final String hardwareSubtitle = hardwareParts.join(' • ');

    final String statusBadgeLabel = (isG6 && kernelsInstalled)
        ? engine.dict.value("gguf_device_npu_ready")
        : isG6
            ? engine.dict.value("gguf_device_npu_need_kernels")
            : gpuActive
                ? engine.dict.value("gguf_vulkan_ready")
                : engine.dict.value("gguf_device_cpu_mode");

    final Color badgeBg = (isG6 && kernelsInstalled)
        ? colorScheme.primaryContainer
        : isG6
            ? colorScheme.tertiaryContainer
            : gpuActive
                ? colorScheme.secondaryContainer
                : colorScheme.surfaceContainerHighest;
    final Color badgeFg = (isG6 && kernelsInstalled)
        ? colorScheme.onPrimaryContainer
        : isG6
            ? colorScheme.onTertiaryContainer
            : gpuActive
                ? colorScheme.onSecondaryContainer
                : colorScheme.onSurfaceVariant;
    final IconData badgeIcon = (isG6 && kernelsInstalled)
        ? Icons.bolt_rounded
        : isG6
            ? Icons.memory_rounded
            : gpuActive
                ? Icons.bolt_rounded
                : Icons.developer_board_rounded;

    final bool isDownloadingKernels =
        llama.isDownloading && llama.activeDownloadId == 'g6_kernels';
    final bool isDownloadingOtherCustom = llama.isDownloading &&
        !isDownloadingKernels &&
        !LlamaLocalService.curatedPresets
            .any((CuratedGgufPreset p) => p.id == llama.activeDownloadId);

    return <Widget>[
      Category.settings(
        title: engine.dict.value("gguf_section_title"),
        context: context,
      ),
      cards.cardGroup([
        Padding(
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
                          statusBadgeLabel,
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
              if ((isG6 && gpuActive) || isThermalWarm) ...[
                const SizedBox(height: 8),
                Wrap(
                  spacing: 8,
                  runSpacing: 6,
                  children: [
                    if (isG6 && gpuActive)
                      Container(
                        key: const ValueKey<String>('gguf_vulkan_ready_badge'),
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
                    if (isThermalWarm)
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
                  padding: const EdgeInsets.symmetric(
                    horizontal: 12,
                    vertical: 10,
                  ),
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
        ),
        if (isG6) ...[
          CardContents.turn(
            title: engine.dict.value("gguf_npu_toggle"),
            subtitle: engine.dict.value("gguf_npu_toggle_desc"),
            action: () {
              HapticFeedback.selectionClick();
              engine.setLlamaUseNpu(!engine.llamaUseNpu);
            },
            switcher: (value) {
              HapticFeedback.selectionClick();
              engine.setLlamaUseNpu(value);
            },
            value: engine.llamaUseNpu,
          ),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 12),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            engine.dict.value("gguf_kernels_title"),
                            style: textTheme.titleSmall?.copyWith(
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                          const SizedBox(height: 2),
                          Text(
                            kernelsInstalled
                                ? engine.dict.value("gguf_kernels_installed")
                                : engine.dict.value("gguf_kernels_missing"),
                            style: textTheme.bodySmall?.copyWith(
                              color: colorScheme.onSurfaceVariant,
                            ),
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(width: 8),
                    if (isDownloadingKernels)
                      TextButton(
                        onPressed: () {
                          HapticFeedback.lightImpact();
                          llama.cancelDownload();
                        },
                        child: Text(engine.dict.value("gguf_cancel_download")),
                      )
                    else if (kernelsInstalled)
                      OutlinedButton.icon(
                        onPressed: llama.isDownloading
                            ? null
                            : () async {
                                HapticFeedback.lightImpact();
                                await llama.deleteG6NpuKernels();
                              },
                        icon: const Icon(Icons.delete_outline_rounded, size: 18),
                        label: Text(engine.dict.value("gguf_kernels_delete")),
                      )
                    else
                      FilledButton.tonalIcon(
                        onPressed: llama.isDownloading
                            ? null
                            : () async {
                                HapticFeedback.lightImpact();
                                final ok = await llama.downloadG6NpuKernels();
                                if (!ok && context.mounted) {
                                  ScaffoldMessenger.of(context).showSnackBar(
                                    SnackBar(
                                      content: Text(
                                        engine.dict.value("gguf_download_failed"),
                                      ),
                                    ),
                                  );
                                }
                              },
                        icon: const Icon(Icons.download_rounded, size: 18),
                        label: Text(engine.dict.value("gguf_kernels_download")),
                      ),
                  ],
                ),
                if (isDownloadingKernels) ...[
                  const SizedBox(height: 10),
                  _buildGgufDownloadCardSection(
                    context,
                    engine,
                    llama,
                    title: engine.dict.value("gguf_kernels_title"),
                  ),
                ],
              ],
            ),
          ),
        ],
        if (engine.llamaService.hasVulkanBackend &&
            (!isG6 || !engine.llamaUseNpu))
          CardContents.turn(
            title: engine.dict.value("gguf_gpu_toggle"),
            subtitle: engine.dict.value("gguf_gpu_toggle_desc"),
            action: () {
              HapticFeedback.selectionClick();
              engine.setLlamaUseGpu(!engine.llamaUseGpu);
            },
            switcher: (value) {
              HapticFeedback.selectionClick();
              engine.setLlamaUseGpu(value);
            },
            value: engine.llamaUseGpu,
          ),
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 12),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                engine.dict.value("gguf_context_size"),
                style: textTheme.titleSmall?.copyWith(
                  fontWeight: FontWeight.w600,
                ),
              ),
              const SizedBox(height: 8),
              Wrap(
                spacing: 8,
                runSpacing: 6,
                children:
                    const <int>[2048, 4096, 8192, 16384, 32768].map((int ctx) {
                  final bool selected = engine.llamaContextSize == ctx;
                  return ChoiceChip(
                    label: Text('$ctx'),
                    selected: selected,
                    onSelected: (_) {
                      HapticFeedback.selectionClick();
                      engine.setLlamaContextSize(ctx);
                    },
                  );
                }).toList(),
              ),
            ],
          ),
        ),
      ]),
      Category.settings(
        title: engine.dict.value("gguf_installed_models"),
        context: context,
      ),
      cards.cardGroup([
        if (isDownloadingOtherCustom)
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 12),
            child: _buildGgufDownloadCardSection(context, engine, llama),
          ),
        if (llama.localModels.isEmpty && !isDownloadingOtherCustom)
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 14),
            child: Text(
              engine.dict.value("gguf_no_models"),
              style: textTheme.bodyMedium?.copyWith(
                color: colorScheme.onSurfaceVariant,
              ),
            ),
          )
        else
          for (final LocalGgufModel model in llama.localModels)
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 12),
              child: Row(
                children: [
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          model.name,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: textTheme.titleSmall?.copyWith(
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                        const SizedBox(height: 2),
                        Row(
                          children: [
                            Text(
                              engine.convertSize(model.sizeBytes, false),
                              style: textTheme.bodySmall?.copyWith(
                                color: colorScheme.onSurfaceVariant,
                              ),
                            ),
                            if (llama.isModelLoaded &&
                                llama.loadedModelPath == model.path) ...[
                              const SizedBox(width: 8),
                              Container(
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 8,
                                  vertical: 2,
                                ),
                                decoration: BoxDecoration(
                                  color: colorScheme.primaryContainer,
                                  borderRadius: BorderRadius.circular(10),
                                ),
                                child: Text(
                                  engine.dict.value("gguf_loaded"),
                                  style: textTheme.labelSmall?.copyWith(
                                    color: colorScheme.onPrimaryContainer,
                                    fontWeight: FontWeight.w600,
                                  ),
                                ),
                              ),
                            ],
                          ],
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(width: 8),
                  if (llama.isModelLoaded &&
                      llama.loadedModelPath == model.path)
                    OutlinedButton(
                      onPressed: llama.isLoadingModel
                          ? null
                          : () async {
                              HapticFeedback.lightImpact();
                              await engine.unloadLlamaModel();
                            },
                      child: Text(engine.dict.value("gguf_unload")),
                    )
                  else
                    FilledButton.tonal(
                      onPressed: llama.isLoadingModel
                          ? null
                          : () async {
                              HapticFeedback.lightImpact();
                              final ok =
                                  await engine.loadLlamaModel(model.path);
                              if (!ok && context.mounted) {
                                ScaffoldMessenger.of(context).showSnackBar(
                                  SnackBar(
                                    content: Text(
                                      engine.dict.value("gguf_load_failed"),
                                    ),
                                  ),
                                );
                              }
                            },
                      child: Text(
                        llama.isLoadingModel
                            ? engine.dict.value("gguf_loading")
                            : engine.dict.value("gguf_load"),
                      ),
                    ),
                  IconButton(
                    tooltip: engine.dict.value("gguf_delete"),
                    onPressed: llama.isLoadingModel
                        ? null
                        : () async {
                            HapticFeedback.lightImpact();
                            await llama.deleteLocalModel(model.path);
                          },
                    icon: Icon(
                      Icons.delete_outline_rounded,
                      color: colorScheme.onSurfaceVariant,
                    ),
                  ),
                ],
              ),
            ),
        CardContents.tapIcon(
          title: engine.dict.value("gguf_import_file"),
          subtitle: "",
          icon: Icons.file_open_rounded,
          colorBG: colorScheme.primaryFixedDim,
          color: colorScheme.onPrimaryFixed,
          action: () async {
            HapticFeedback.lightImpact();
            final String? importedPath = await llama.importLocalGguf();
            if (importedPath != null &&
                importedPath.isNotEmpty &&
                context.mounted) {
              final ok = await engine.loadLlamaModel(importedPath);
              if (!ok && context.mounted) {
                ScaffoldMessenger.of(context).showSnackBar(
                  SnackBar(
                    content: Text(engine.dict.value("gguf_load_failed")),
                  ),
                );
              }
            }
          },
        ),
      ]),
      Category.settings(
        title: engine.dict.value("gguf_presets_title"),
        context: context,
      ),
      cards.cardGroup([
        for (final CuratedGgufPreset preset in LlamaLocalService.curatedPresets)
          Builder(
            builder: (BuildContext context) {
              LocalGgufModel? installed;
              for (final m in llama.localModels) {
                if (m.name == preset.filename ||
                    m.path.endsWith('/${preset.filename}') ||
                    m.path.endsWith('\\${preset.filename}')) {
                  installed = m;
                  break;
                }
              }
              final bool isDownloadingThis = llama.isDownloading &&
                  llama.activeDownloadId == preset.id;
              final bool isLoadedThis = installed != null &&
                  llama.isModelLoaded &&
                  llama.loadedModelPath == installed.path;
              final RamFitLevel ramFit = llama.evaluateRamFit(
                preset.approxBytes,
                nCtx: engine.llamaContextSize,
              );

              return Padding(
                padding: const EdgeInsets.symmetric(
                  horizontal: 20,
                  vertical: 12,
                ),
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
                              Wrap(
                                spacing: 8,
                                runSpacing: 4,
                                crossAxisAlignment: WrapCrossAlignment.center,
                                children: [
                                  Text(
                                    preset.name,
                                    style: textTheme.titleSmall?.copyWith(
                                      fontWeight: FontWeight.w600,
                                    ),
                                  ),
                                  Text(
                                    preset.sizeLabel,
                                    style: textTheme.labelSmall?.copyWith(
                                      color: colorScheme.primary,
                                      fontWeight: FontWeight.w600,
                                    ),
                                  ),
                                  _buildRamFitBadge(context, engine, ramFit),
                                ],
                              ),
                              const SizedBox(height: 3),
                              Text(
                                engine.dict.value(preset.descriptionKey),
                                style: textTheme.bodySmall?.copyWith(
                                  color: colorScheme.onSurfaceVariant,
                                ),
                              ),
                            ],
                          ),
                        ),
                        const SizedBox(width: 8),
                        if (installed != null)
                          isLoadedThis
                              ? FilledButton.tonal(
                                  onPressed: null,
                                  child: Text(engine.dict.value("gguf_loaded")),
                                )
                              : FilledButton.tonal(
                                  onPressed: llama.isLoadingModel
                                      ? null
                                      : () async {
                                          HapticFeedback.lightImpact();
                                          final ok = await engine
                                              .loadLlamaModel(installed!.path);
                                          if (!ok && context.mounted) {
                                            ScaffoldMessenger.of(context)
                                                .showSnackBar(
                                              SnackBar(
                                                content: Text(
                                                  engine.dict.value(
                                                    "gguf_load_failed",
                                                  ),
                                                ),
                                              ),
                                            );
                                          }
                                        },
                                  child: Text(
                                    llama.isLoadingModel
                                        ? engine.dict.value("gguf_loading")
                                        : engine.dict.value("gguf_load"),
                                  ),
                                )
                        else if (!isDownloadingThis)
                          FilledButton.tonalIcon(
                            onPressed: llama.isDownloading
                                ? null
                                : () async {
                                    HapticFeedback.lightImpact();
                                    final String? path =
                                        await llama.downloadPreset(preset);
                                    if (path == null &&
                                        context.mounted &&
                                        llama.lastError != null &&
                                        llama.lastError!.isNotEmpty) {
                                      final String errMsg =
                                          llama.lastError ==
                                                  'insufficient_storage'
                                              ? engine.dict.value(
                                                  "gguf_insufficient_storage",
                                                )
                                              : engine.dict.value(
                                                  "gguf_download_failed",
                                                );
                                      ScaffoldMessenger.of(context)
                                          .showSnackBar(
                                        SnackBar(content: Text(errMsg)),
                                      );
                                    }
                                  },
                            icon: const Icon(Icons.download_rounded, size: 18),
                            label: Text(engine.dict.value("gguf_download")),
                          ),
                      ],
                    ),
                    if (isDownloadingThis) ...[
                      const SizedBox(height: 10),
                      _buildGgufDownloadCardSection(
                        context,
                        engine,
                        llama,
                        title: preset.name,
                      ),
                    ],
                  ],
                ),
              );
            },
          ),
        CardContents.tapIcon(
          title: engine.dict.value("hf_search_button"),
          subtitle: engine.dict.value("hf_search_title"),
          icon: Icons.travel_explore_rounded,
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
                builder: (_) => const HfExplorerPage(),
              ),
            );
          },
        ),
      ]),
    ];
  }

  @override
  Widget build(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;
    final cards = Cards(context: context);

    return Consumer<AIEngine>(builder: (context, engine, child) {
      final String activeStageText =
          _stageLabel(engine, engine.activeReleaseStage);
      final String activePrefText =
          _prefLabel(engine, engine.activePreference);
      final String requestedStage =
          engine.modelInfo["requestedReleaseStage"]?.toString() ??
              engine.modelReleaseStage;
      final String requestedPref =
          engine.modelInfo["requestedPreference"]?.toString() ??
              engine.modelPreference;
      final String? statusCodeStr =
          engine.modelInfo["statusCode"]?.toString().trim();
      final PaiosVariantDownloadState? activeDlState =
          engine.downloadStateFor(requestedStage, requestedPref) ??
              engine.downloadStateFor(
                engine.activeReleaseStage,
                engine.activePreference,
              );
      final List<PaiosVariantDownloadState> activeBackgroundDownloads =
          engine.variantDownloads.values
              .where((d) => d.isDownloading)
              .toList();
      final bool isDownloading = engine.modelFeatureStatus == 'downloading' ||
          engine.modelFeatureStatus == '2' ||
          statusCodeStr == '2' ||
          (activeDlState?.isDownloading ?? false);
      final bool showDownloadAction =
          engine.modelFeatureStatus == 'downloadable' ||
              engine.modelFeatureStatus == '1' ||
              statusCodeStr == '1' ||
              isDownloading;
      PaiosModelVariant? activeVariant;
      for (final variant in engine.selectorModelVariants) {
        if (variant.isActive) {
          activeVariant = variant;
          break;
        }
      }
      if (activeVariant == null) {
        for (final variant in engine.modelVariants) {
          if (variant.isActive) {
            activeVariant = variant;
            break;
          }
        }
      }
      final String activeSelectorName = activeVariant?.internalModelName ??
          "$activeStageText • $activePrefText";

      final bool isDemoInfo = engine.isDemoMode &&
          (engine.modelInfo.isEmpty || engine.modelInfo["isDemoMode"] == true);

      return SliverPageScaffold(
        title: engine.dict.value("settings_ai"),
        embedded: widget.embedded,
        showBackButton:
            widget.embedded ? false : (widget.onBack != null ? true : null),
        onBack: widget.onBack,
        bottomSpacing: 40,
        children: [
          Category.settings(
            title: engine.dict.value("gguf_backend_section"),
            context: context,
          ),
          cards.cardGroup([
            CardContents.tap(
              title: engine.dict.value("gguf_backend_aicore"),
              subtitle: engine.dict.value("gguf_backend_aicore_desc"),
              trailing: Icon(
                !engine.isLlamaBackend
                    ? Icons.radio_button_checked_rounded
                    : Icons.radio_button_unchecked_rounded,
                color: !engine.isLlamaBackend
                    ? colorScheme.primary
                    : colorScheme.onSurfaceVariant,
              ),
              action: () {
                HapticFeedback.selectionClick();
                engine.setInferenceBackend('aicore');
              },
            ),
            CardContents.tap(
              title: engine.dict.value("gguf_backend_llama"),
              subtitle: engine.dict.value("gguf_backend_llama_desc"),
              trailing: Icon(
                engine.isLlamaBackend
                    ? Icons.radio_button_checked_rounded
                    : Icons.radio_button_unchecked_rounded,
                color: engine.isLlamaBackend
                    ? colorScheme.primary
                    : colorScheme.onSurfaceVariant,
              ),
              action: () {
                HapticFeedback.selectionClick();
                engine.setInferenceBackend('llama_cpp');
              },
            ),
          ]),
          if (engine.isLlamaBackend) ..._buildGgufSection(context, engine, cards),
          if (!engine.isLlamaBackend) ...[
            Category.settings(
              title: engine.dict.value("aicore_channel"),
              context: context,
            ),
            cards.cardGroup([
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 14),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              isDemoInfo
                                  ? '${engine.activeModelName} (Demo Sim)'
                                  : engine.activeModelName,
                              style: const TextStyle(
                                fontWeight: FontWeight.bold,
                                fontSize: 18,
                              ),
                            ),
                            const SizedBox(height: 2),
                            Text(
                              "${engine.dict.value("version")}: ${_resolveVersionDisplay(engine)}",
                              style: TextStyle(
                                color: colorScheme.onSurfaceVariant,
                                fontSize: 14,
                              ),
                            ),
                            const SizedBox(height: 2),
                            Text(
                              engine.dict
                                  .value("active_model_config")
                                  .replaceAll("%stage%", activeStageText)
                                  .replaceAll("%pref%", activePrefText),
                              style: Theme.of(context)
                                  .textTheme
                                  .bodySmall
                                  ?.copyWith(
                                    color: colorScheme.onSurfaceVariant,
                                  ),
                            ),
                          ],
                        ),
                      ),
                      const SizedBox(width: 8),
                      Chip(
                        avatar: isDemoInfo
                            ? Icon(
                                Icons.science_rounded,
                                size: 16,
                                color: colorScheme.onTertiaryContainer,
                              )
                            : ((engine.isAICoreBeta || engine.isNanoV4Active)
                                ? Icon(
                                    Icons.auto_awesome,
                                    size: 16,
                                    color: colorScheme.onPrimaryContainer,
                                  )
                                : null),
                        label: Text(
                          isDemoInfo
                              ? 'Demo Sim'
                              : (engine.isNanoV4Active
                                  ? engine.dict.value("badge_nano_v4")
                                  : (engine.isAICoreBeta
                                      ? engine.dict.value("aicore_beta_badge")
                                      : engine.dict
                                          .value("aicore_stable_badge"))),
                          style: TextStyle(
                            fontWeight: FontWeight.bold,
                            color: isDemoInfo
                                ? colorScheme.onTertiaryContainer
                                : ((engine.isAICoreBeta ||
                                        engine.isNanoV4Active)
                                    ? colorScheme.onPrimaryContainer
                                    : colorScheme.onSurfaceVariant),
                          ),
                        ),
                        labelPadding: const EdgeInsets.symmetric(horizontal: 4),
                        visualDensity: VisualDensity.compact,
                        materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
                        backgroundColor: isDemoInfo
                            ? colorScheme.tertiaryContainer
                            : ((engine.isAICoreBeta || engine.isNanoV4Active)
                                ? colorScheme.primaryContainer
                                : colorScheme.surfaceContainerHighest),
                        surfaceTintColor: Colors.transparent,
                        elevation: 0,
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(20),
                          side: const BorderSide(color: Colors.transparent),
                        ),
                      ),
                    ],
                  ),
                  if (engine.isNanoV4Active ||
                      engine.isSystemPromptAvailable ||
                      engine.isThinkingModeAvailable ||
                      engine.isCachingAvailable) ...[
                    const SizedBox(height: 10),
                    Wrap(
                      spacing: 6,
                      runSpacing: 6,
                      children: [
                        if (engine.isSystemPromptAvailable)
                          _buildFeatureBadge(
                            context,
                            icon: Icons.tune_rounded,
                            label: engine.dict.value("badge_system_prompt"),
                          ),
                        if (engine.isThinkingModeAvailable ||
                            engine.isNanoV4Active)
                          _buildFeatureBadge(
                            context,
                            icon: Icons.psychology_alt_rounded,
                            label: engine.dict.value("badge_thinking_mode"),
                            highlight: true,
                          ),
                        if (engine.isCachingAvailable)
                          _buildFeatureBadge(
                            context,
                            icon: Icons.bolt_rounded,
                            label: engine.dict.value("badge_caching"),
                          ),
                      ],
                    ),
                  ],
                  if (engine.isAiCoreFeatureNotFoundError) ...[
                    const SizedBox(height: 10),
                    Container(
                      width: double.infinity,
                      padding: const EdgeInsets.symmetric(
                        horizontal: 12,
                        vertical: 10,
                      ),
                      decoration: BoxDecoration(
                        color:
                            colorScheme.errorContainer.withValues(alpha: 0.75),
                        borderRadius: BorderRadius.circular(12),
                      ),
                      child: Row(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Icon(
                            Icons.warning_amber_rounded,
                            size: 18,
                            color: colorScheme.onErrorContainer,
                          ),
                          const SizedBox(width: 8),
                          Expanded(
                            child: Text(
                              engine.dict.value("aicore_error_606_hint"),
                              style: Theme.of(context)
                                  .textTheme
                                  .bodySmall
                                  ?.copyWith(
                                    color: colorScheme.onErrorContainer,
                                    fontWeight: FontWeight.w500,
                                  ),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ],
                  if (!engine.isDemoMode && engine.fellBackToStable) ...[
                    const SizedBox(height: 10),
                    Container(
                      width: double.infinity,
                      padding: const EdgeInsets.symmetric(
                        horizontal: 12,
                        vertical: 10,
                      ),
                      decoration: BoxDecoration(
                        color: colorScheme.secondaryContainer
                            .withValues(alpha: 0.7),
                        borderRadius: BorderRadius.circular(12),
                      ),
                      child: Row(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Icon(
                            Icons.info_outline_rounded,
                            size: 18,
                            color: colorScheme.onSecondaryContainer,
                          ),
                          const SizedBox(width: 8),
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(
                                  engine.dict.value("preview_fallback_note"),
                                  style: Theme.of(context)
                                      .textTheme
                                      .bodySmall
                                      ?.copyWith(
                                        color: colorScheme.onSecondaryContainer,
                                        fontWeight: FontWeight.w500,
                                      ),
                                ),
                                const SizedBox(height: 2),
                                Text(
                                  engine.dict
                                      .value("requested_model_config")
                                      .replaceAll(
                                        "%stage%",
                                        _stageLabel(engine, requestedStage),
                                      )
                                      .replaceAll(
                                        "%pref%",
                                        _prefLabel(engine, requestedPref),
                                      ),
                                  style: Theme.of(context)
                                      .textTheme
                                      .labelSmall
                                      ?.copyWith(
                                        color: colorScheme.onSecondaryContainer
                                            .withValues(alpha: 0.85),
                                      ),
                                ),
                              ],
                            ),
                          ),
                        ],
                      ),
                    ),
                  ],
                  if (showDownloadAction) ...[
                    const SizedBox(height: 12),
                    SizedBox(
                      width: double.infinity,
                      child: FilledButton.tonalIcon(
                        onPressed: isDownloading
                            ? null
                            : () {
                                HapticFeedback.lightImpact();
                                engine.downloadVariant(
                                  requestedStage,
                                  requestedPref,
                                );
                              },
                        icon: isDownloading
                            ? SizedBox(
                                width: 16,
                                height: 16,
                                child: CircularProgressIndicator(
                                  strokeWidth: 2,
                                  color: colorScheme.onSecondaryContainer,
                                ),
                              )
                            : const Icon(Icons.download_rounded, size: 18),
                        label: Text(
                          isDownloading
                              ? engine.dict.value("downloading_preview_model")
                              : engine.dict.value("download_preview_model"),
                        ),
                      ),
                    ),
                  ],
                  if (activeBackgroundDownloads.isNotEmpty) ...[
                    for (final dl in activeBackgroundDownloads) ...[
                      const SizedBox(height: 10),
                      _buildBackgroundDownloadCardSection(
                        context,
                        engine,
                        dl,
                      ),
                    ],
                  ],
                  if (engine.isSwitchingModelConfig) ...[
                    const SizedBox(height: 10),
                    ClipRRect(
                      borderRadius: BorderRadius.circular(8),
                      child: const LinearProgressIndicator(minHeight: 3),
                    ),
                  ],
                ],
              ),
            ),
            CardContents.tap(
              title: engine.dict.value("model_selector_title"),
              subtitle: engine.isLoading
                  ? "${engine.assistantAuthorLabel} • $activeSelectorName\n${engine.dict.value("model_selector_locked_generating")}"
                  : "${engine.assistantAuthorLabel} • $activeSelectorName",
              trailing: engine.isSwitchingModelConfig
                  ? const SizedBox(
                      width: 18,
                      height: 18,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    )
                  : engine.isLoading
                      ? Icon(
                          Icons.lock_outline_rounded,
                          color: colorScheme.onSurfaceVariant,
                        )
                      : Icon(
                          Icons.chevron_right_rounded,
                          color: colorScheme.onSurfaceVariant,
                        ),
              action: (engine.isSwitchingModelConfig || engine.isLoading)
                  ? () {}
                  : () {
                      HapticFeedback.lightImpact();
                      showModelSelectorDialog(context, engine);
                    },
            ),
            if (_isAndroid) ...[
              CardContents.tapIcon(
                title: engine.dict.tryValue("open_aicore_play_store") ??
                    "Google AICore on Play Store",
                subtitle: engine.dict.value("in_play_store"),
                icon: Icons.android_rounded,
                colorBG: colorScheme.primaryFixedDim,
                color: colorScheme.onPrimaryFixed,
                action: () async {
                  engine.gemini.openAICorePlayStore();
                },
              ),
              CardContents.tapIcon(
                title: engine.dict.value("aicore_dev_settings"),
                subtitle: engine.dict.value("aicore_dev_settings_desc"),
                icon: Icons.developer_mode_rounded,
                colorBG: colorScheme.primaryFixedDim,
                color: colorScheme.onPrimaryFixed,
                action: () async {
                  engine.gemini.openAICoreDevSettings();
                },
              ),
              if (!engine.isAICoreBeta)
                CardContents.tapIcon(
                  title: engine.dict.value("join_aicore_beta"),
                  subtitle: engine.dict.value("join_aicore_beta_desc"),
                  icon: Icons.science_rounded,
                  colorBG: colorScheme.primaryFixedDim,
                  color: colorScheme.onPrimaryFixed,
                  action: () async {
                    engine.gemini.openAICoreBetaProgram();
                  },
                ),
            ],
          ]),
          ],
          Category.settings(
            title: engine.dict.tryValue("settings_generation_defaults") ??
                "Generation defaults",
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
            if (engine.isNanoV4Active || engine.isThinkingModeAvailable) ...[
              CardContents.turn(
                title: engine.dict.tryValue("settings_thinking_mode") ??
                    "Thinking mode",
                subtitle: engine.dict.tryValue("settings_thinking_mode_desc") ??
                    "Enable on-device reasoning before answering (Gemini Nano v4). Turn off for faster responses.",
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
                  title: engine.dict.tryValue("settings_show_live_thoughts") ??
                      "Show live thoughts",
                  subtitle: engine.dict
                          .tryValue("settings_show_live_thoughts_desc") ??
                      "Display the model's reasoning trace in real time while generating.",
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
              title: engine.dict.tryValue("settings_show_perf_stats") ??
                  "Show performance stats",
              subtitle: engine.dict.tryValue("settings_show_perf_stats_desc") ??
                  "Display TTFT, decode speed (tok/s), and token count beneath completed AI replies.",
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
    });
  }
}
