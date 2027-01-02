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

  Future<void> _refreshShizukuStatus() async {
    if (!_isAndroid) return;
    final status = await ShizukuService.instance.getStatus();
    if (!mounted) return;
    setState(() {
      _shizukuStatus = status;
    });
    if (mounted) {
      final engine = Provider.of<AIEngine>(context, listen: false);
      unawaited(
        engine.log(
          'shizuku',
          'info',
          'Shizuku status: installed=${status.installed}, binderAlive=${status.binderAlive}, granted=${status.permissionGranted}, uid=${status.uid}, ver=${status.version}',
        ),
      );
    }
  }

  Future<void> _requestShizukuPermission() async {
    if (_shizukuBusy) return;
    setState(() => _shizukuBusy = true);
    try {
      await ShizukuService.instance.requestPermission();
      await _refreshShizukuStatus();
    } finally {
      if (mounted) {
        setState(() => _shizukuBusy = false);
      }
    }
  }

  Future<void> _reclaimBackgroundRam(
    BuildContext context,
    AIEngine engine,
  ) async {
    if (_shizukuBusy) return;
    setState(() => _shizukuBusy = true);
    try {
      final res = await ShizukuService.instance.reclaimBackgroundRam();
      final int beforeMb = (res.availBeforeBytes / (1024 * 1024)).round();
      final int afterMb = (res.availAfterBytes / (1024 * 1024)).round();
      final int freedMb = (res.reclaimedBytes / (1024 * 1024)).round();
      unawaited(
        engine.log(
          'shizuku',
          res.ok ? 'info' : 'warning',
          'Shizuku reclaim_ram: ok=${res.ok}, +$freedMb MB (${beforeMb}MB -> ${afterMb}MB)${res.error != null ? ' err=${res.error}' : ''}',
        ),
      );
      await engine.llamaService.refreshStatus();
      await _refreshShizukuStatus();
      if (!context.mounted) return;
      final String message;
      if (res.ok) {
        if (res.reclaimedBytes > 0) {
          final String freedLabel =
              engine.convertSize(res.reclaimedBytes, false);
          message = engine.dict
              .value('shizuku_reclaim_ram_toast')
              .replaceAll('{amount}', freedLabel);
        } else {
          message = engine.dict.value('shizuku_reclaim_ram_done');
        }
      } else {
        message = engine.dict
            .value('shizuku_action_failed')
            .replaceAll('{error}', res.error ?? 'Unknown error');
      }
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(message)),
      );
    } finally {
      if (mounted) {
        setState(() => _shizukuBusy = false);
      }
    }
  }

  Future<void> _whitelistFromDoze(
    BuildContext context,
    AIEngine engine,
  ) async {
    if (_shizukuBusy) return;
    setState(() => _shizukuBusy = true);
    try {
      final res = await ShizukuService.instance.whitelistFromDoze();
      unawaited(
        engine.log(
          'shizuku',
          res.ok ? 'info' : 'warning',
          'Shizuku doze_whitelist: ok=${res.ok}${res.error != null ? ' err=${res.error}' : ''}',
        ),
      );
      if (!context.mounted) return;
      final String message = res.ok
          ? engine.dict.value('shizuku_doze_whitelist_toast')
          : engine.dict
              .value('shizuku_action_failed')
              .replaceAll('{error}', res.error ?? 'Unknown error');
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(message)),
      );
    } finally {
      if (mounted) {
        setState(() => _shizukuBusy = false);
      }
    }
  }

  List<Widget> _buildShizukuSection(
    BuildContext context,
    AIEngine engine,
    Cards cards,
  ) {
    final colorScheme = Theme.of(context).colorScheme;
    final textTheme = Theme.of(context).textTheme;
    final ShizukuStatus status = _shizukuStatus;

    final String statusText;
    final Color badgeBg;
    final Color badgeFg;
    final IconData statusIcon;

    if (!status.installed) {
      statusText = engine.dict.value('shizuku_status_not_installed');
      badgeBg = colorScheme.surfaceContainerHighest;
      badgeFg = colorScheme.onSurfaceVariant;
      statusIcon = Icons.extension_off_rounded;
    } else if (!status.binderAlive) {
      statusText = engine.dict.value('shizuku_status_not_running');
      badgeBg = colorScheme.surfaceContainerHighest;
      badgeFg = colorScheme.onSurfaceVariant;
      statusIcon = Icons.pause_circle_outline_rounded;
    } else if (!status.permissionGranted) {
      statusText = engine.dict.value('shizuku_status_permission_needed');
      badgeBg = colorScheme.tertiaryContainer;
      badgeFg = colorScheme.onTertiaryContainer;
      statusIcon = Icons.lock_open_rounded;
    } else {
      statusText = engine.dict
          .value('shizuku_status_connected')
          .replaceAll('{uid}', '${status.uid}');
      badgeBg = colorScheme.primaryContainer;
      badgeFg = colorScheme.onPrimaryContainer;
      statusIcon = Icons.verified_user_rounded;
    }

    return <Widget>[
      Category.settings(
        title: engine.dict.value('shizuku_section_title'),
        context: context,
      ),
      cards.cardGroup([
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 14),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Container(
                    padding: const EdgeInsets.all(8),
                    decoration: BoxDecoration(
                      color: badgeBg,
                      borderRadius: BorderRadius.circular(12),
                    ),
                    child: Icon(statusIcon, size: 20, color: badgeFg),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          engine.dict.value('shizuku_status_title'),
                          style: textTheme.titleSmall?.copyWith(
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                        const SizedBox(height: 2),
                        Text(
                          statusText,
                          style: textTheme.bodySmall?.copyWith(
                            color: status.isReady
                                ? colorScheme.primary
                                : colorScheme.onSurfaceVariant,
                            fontWeight: status.isReady
                                ? FontWeight.w600
                                : FontWeight.normal,
                          ),
                        ),
                      ],
                    ),
                  ),
                  IconButton(
                    tooltip: engine.dict.value('shizuku_refresh'),
                    onPressed: _shizukuBusy
                        ? null
                        : () {
                            HapticFeedback.lightImpact();
                            _refreshShizukuStatus();
                          },
                    icon: Icon(
                      Icons.refresh_rounded,
                      color: colorScheme.onSurfaceVariant,
                    ),
                  ),
                ],
              ),
              if (status.binderAlive && !status.permissionGranted) ...[
                const SizedBox(height: 10),
                Align(
                  alignment: Alignment.centerRight,
                  child: FilledButton.tonalIcon(
                    onPressed: _shizukuBusy
                        ? null
                        : () {
                            HapticFeedback.lightImpact();
                            _requestShizukuPermission();
                          },
                    icon: const Icon(Icons.key_rounded, size: 18),
                    label: Text(engine.dict.value('shizuku_grant_permission')),
                  ),
                ),
              ],
            ],
          ),
        ),
        if (status.isReady) ...[
          CardContents.tapIcon(
            title: engine.dict.value('shizuku_reclaim_ram_title'),
            subtitle: engine.dict.value('shizuku_reclaim_ram_desc'),
            icon: Icons.cleaning_services_rounded,
            colorBG: colorScheme.primaryContainer,
            color: colorScheme.onPrimaryContainer,
            trailing: _shizukuBusy
                ? const SizedBox(
                    width: 18,
                    height: 18,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  )
                : Icon(
                    Icons.play_arrow_rounded,
                    color: colorScheme.onSurfaceVariant,
                  ),
            action: () {
              if (_shizukuBusy) return;
              HapticFeedback.lightImpact();
              _reclaimBackgroundRam(context, engine);
            },
          ),
          CardContents.turn(
            title: engine.dict.value('shizuku_auto_reclaim_title'),
            subtitle: engine.dict.value('shizuku_auto_reclaim_desc'),
            action: () async {
              HapticFeedback.selectionClick();
              setState(() {
                engine.config.shizukuAutoReclaimRam =
                    !engine.config.shizukuAutoReclaimRam;
              });
              await engine.config.saveLlamaConfig();
            },
            switcher: (bool value) async {
              HapticFeedback.selectionClick();
              setState(() {
                engine.config.shizukuAutoReclaimRam = value;
              });
              await engine.config.saveLlamaConfig();
            },
            value: engine.config.shizukuAutoReclaimRam,
          ),
          CardContents.tapIcon(
            title: engine.dict.value('shizuku_doze_whitelist_title'),
            subtitle: engine.dict.value('shizuku_doze_whitelist_desc'),
            icon: Icons.battery_saver_rounded,
            colorBG: colorScheme.secondaryContainer,
            color: colorScheme.onSecondaryContainer,
            trailing: Icon(
              Icons.check_circle_outline_rounded,
              color: colorScheme.onSurfaceVariant,
            ),
            action: () {
              if (_shizukuBusy) return;
              HapticFeedback.lightImpact();
              _whitelistFromDoze(context, engine);
            },
          ),
        ],
      ]),
    ];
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
    bool nested = false,
  }) {
    final colorScheme = Theme.of(context).colorScheme;
    final bool hasTotal = llama.downloadTotalBytes > 0;
    final String receivedStr =
        engine.convertSize(llama.downloadReceivedBytes, false);
    final String subtitle;
    if (hasTotal) {
      final String totalStr =
          engine.convertSize(llama.downloadTotalBytes, false);
      final String pctStr =
          '${(llama.downloadProgress * 100).clamp(0, 100).toStringAsFixed(0)}%';
      subtitle = '$receivedStr / $totalStr ($pctStr)';
    } else if (llama.downloadReceivedBytes > 0) {
      subtitle = receivedStr;
    } else {
      subtitle = '';
    }

    final String speedText = llama.downloadBytesPerSec > 0
        ? engine.convertSize(llama.downloadBytesPerSec.round(), true)
        : '';
    final String etaRaw = llama.downloadEtaLabel.trim();
    final String etaText = etaRaw.isNotEmpty
        ? engine.dict.value('gguf_download_eta').replaceAll('{eta}', etaRaw)
        : '';
    final String subsubtitle = <String>[
      if (speedText.isNotEmpty) speedText,
      if (etaText.isNotEmpty) etaText,
    ].join(' • ');

    final Widget content = Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: [
        CardContents.progress(
          title: title ?? llama.activeDownloadName ?? '',
          subtitle: subtitle,
          subsubtitle: subsubtitle,
          progress: hasTotal ? llama.downloadProgress.clamp(0.0, 1.0) : null,
        ),
        Padding(
          padding: const EdgeInsets.only(right: 12, bottom: 6),
          child: Align(
            alignment: Alignment.centerRight,
            child: TextButton.icon(
              style: TextButton.styleFrom(
                visualDensity: VisualDensity.compact,
                tapTargetSize: MaterialTapTargetSize.shrinkWrap,
              ),
              onPressed: () {
                HapticFeedback.lightImpact();
                llama.cancelDownload();
              },
              icon: const Icon(Icons.close_rounded, size: 18),
              label: Text(engine.dict.value('gguf_cancel_download')),
            ),
          ),
        ),
      ],
    );

    if (!nested) return content;

    return Container(
      width: double.infinity,
      decoration: BoxDecoration(
        color: colorScheme.surfaceContainerHighest.withValues(alpha: 0.55),
        borderRadius: BorderRadius.circular(14),
      ),
      child: content,
    );
  }

  Widget _buildQueuedDownloadsSection(
    BuildContext context,
    AIEngine engine,
    LlamaLocalService llama,
  ) {
    final colorScheme = Theme.of(context).colorScheme;
    final textTheme = Theme.of(context).textTheme;
    final List<QueuedGgufDownload> queued = llama.queuedDownloads;
    if (queued.isEmpty) return const SizedBox.shrink();

    return Padding(
      padding: const EdgeInsets.fromLTRB(20, 10, 12, 10),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          Row(
            children: [
              Icon(
                Icons.queue_rounded,
                size: 16,
                color: colorScheme.primary,
              ),
              const SizedBox(width: 6),
              Expanded(
                child: Text(
                  'Queued Downloads (${queued.length})',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: textTheme.labelLarge?.copyWith(
                    fontWeight: FontWeight.w600,
                    color: colorScheme.onSurface,
                  ),
                ),
              ),
              if (queued.length > 1)
                TextButton(
                  style: TextButton.styleFrom(
                    visualDensity: VisualDensity.compact,
                    tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                  ),
                  onPressed: () {
                    HapticFeedback.lightImpact();
                    llama.clearDownloadQueue();
                  },
                  child: Text(engine.dict.value('hf_token_clear')),
                ),
            ],
          ),
          const SizedBox(height: 6),
          for (final QueuedGgufDownload item in queued)
            Builder(
              builder: (BuildContext context) {
                final String rawDisplay = item.displayName;
                final String title =
                    rawDisplay.isNotEmpty ? rawDisplay : item.filename;
                final int shardTotal = item.shardTotal;
                final int shardIndex = item.shardIndex;
                final int expectedBytes = item.expectedBytes;
                final List<String> meta = <String>[
                  if (shardTotal > 1)
                    'part $shardIndex/$shardTotal',
                  if (expectedBytes > 0)
                    engine.convertSize(expectedBytes, false),
                ];
                return Padding(
                  padding: const EdgeInsets.symmetric(vertical: 3),
                  child: Row(
                    children: [
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Text(
                              title,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: textTheme.bodySmall?.copyWith(
                                fontWeight: FontWeight.w500,
                                color: colorScheme.onSurface,
                              ),
                            ),
                            if (meta.isNotEmpty)
                              Text(
                                meta.join(' • '),
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: textTheme.labelSmall?.copyWith(
                                  color: colorScheme.onSurfaceVariant,
                                ),
                              ),
                          ],
                        ),
                      ),
                      IconButton(
                        tooltip: engine.dict.value('gguf_cancel_download'),
                        visualDensity: VisualDensity.compact,
                        onPressed: () {
                          HapticFeedback.lightImpact();
                          llama.cancelQueuedDownload(item.id);
                        },
                        icon: Icon(
                          Icons.close_rounded,
                          size: 18,
                          color: colorScheme.onSurfaceVariant,
                        ),
                      ),
                    ],
                  ),
                );
              },
            ),
        ],
      ),
    );
  }

  String _kvCacheLabel(AIEngine engine, String kvType) {
    switch (kvType) {
      case 'f16':
        return engine.dict.value('gguf_kv_f16');
      case 'q8_0':
        return engine.dict.value('gguf_kv_q8');
      case 'q4_0':
        return engine.dict.value('gguf_kv_q4');
      default:
        return kvType;
    }
  }

  String _formatRamReserveLabel(int reserveMb) {
    if (reserveMb >= 1024) {
      final double gb = reserveMb / 1024.0;
      return reserveMb % 512 == 0
          ? '${gb.toStringAsFixed(1)} GB'
          : '${gb.toStringAsFixed(2)} GB';
    }
    return '$reserveMb MB';
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;
    final textTheme = theme.textTheme;
    final bool isDark = theme.brightness == Brightness.dark;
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
        final bool isThermalWarm = (info?.thermalStatus ?? 0) >= 2;
        final bool showThinkingBadge =
            llama.isModelLoaded && llama.supportsThinking;
        final bool showVisionBadge =
            llama.isModelLoaded && llama.supportsVision;
        final bool showVulkanToggle = llama.hasVulkanBackend;
        final bool showSecondaryVulkanBadge = isNpuDevice
            ? (llama.hasVulkanBackend || gpuActive)
            : (!gpuActive && llama.hasVulkanBackend);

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

        final bool isDownloadingKernels = llama.isDownloading &&
            (llama.activeDownloadId == 'g6_kernels' ||
                llama.activeDownloadId == 'g4_kernels');
        final bool isDownloadingOtherCustom = llama.isDownloading &&
            !isDownloadingKernels &&
            !LlamaLocalService.curatedPresets
                .any((CuratedGgufPreset p) => p.id == llama.activeDownloadId);
        final int rawCores = llama.deviceInfo?.cpuCores ?? 0;
        final int maxCores = (rawCores > 0 ? rawCores : 8).clamp(2, 16);
        final List<int> threadOptions = <int>[
          0,
          for (int t = 2; t <= maxCores; t += 2) t,
        ];

        return Scaffold(
          backgroundColor: widget.embedded ? Colors.transparent : null,
          appBar: AppBar(
            backgroundColor: widget.embedded ? Colors.transparent : null,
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
                  Padding(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 20,
                      vertical: 14,
                    ),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        LayoutBuilder(
                          builder: (context, constraints) {
                            final double maxBadgeWidth =
                                constraints.hasBoundedWidth
                                    ? constraints.maxWidth * 0.58
                                    : 220.0;
                            return Row(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Expanded(
                                  child: Column(
                                    crossAxisAlignment:
                                        CrossAxisAlignment.start,
                                    children: [
                                      Text(
                                        llama.loadedModelName ??
                                            engine.dict
                                                .value("gguf_no_model_loaded"),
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
                                  constraints: BoxConstraints(
                                    maxWidth: maxBadgeWidth,
                                  ),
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
                                          borderRadius:
                                              BorderRadius.circular(20),
                                        ),
                                        child: Row(
                                          mainAxisSize: MainAxisSize.min,
                                          children: [
                                            Icon(
                                              badgeIcon,
                                              size: 14,
                                              color: badgeFg,
                                            ),
                                            const SizedBox(width: 5),
                                            Flexible(
                                              child: Text(
                                                statusBadgeLabel,
                                                maxLines: 1,
                                                overflow: TextOverflow.ellipsis,
                                                style: textTheme.labelSmall
                                                    ?.copyWith(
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
                                            color:
                                                colorScheme.secondaryContainer,
                                            borderRadius:
                                                BorderRadius.circular(20),
                                          ),
                                          child: Row(
                                            mainAxisSize: MainAxisSize.min,
                                            children: [
                                              Icon(
                                                Icons.bolt_rounded,
                                                size: 14,
                                                color: colorScheme
                                                    .onSecondaryContainer,
                                              ),
                                              const SizedBox(width: 5),
                                              Flexible(
                                                child: Text(
                                                  engine.dict.value(
                                                    "gguf_vulkan_ready",
                                                  ),
                                                  maxLines: 1,
                                                  overflow:
                                                      TextOverflow.ellipsis,
                                                  style: textTheme.labelSmall
                                                      ?.copyWith(
                                                    fontWeight: FontWeight.bold,
                                                    color: colorScheme
                                                        .onSecondaryContainer,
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
                                            color:
                                                colorScheme.tertiaryContainer,
                                            borderRadius:
                                                BorderRadius.circular(20),
                                          ),
                                          child: Row(
                                            mainAxisSize: MainAxisSize.min,
                                            children: [
                                              Icon(
                                                Icons.psychology_alt_rounded,
                                                size: 14,
                                                color: colorScheme
                                                    .onTertiaryContainer,
                                              ),
                                              const SizedBox(width: 5),
                                              Flexible(
                                                child: Text(
                                                  engine.dict.value(
                                                    "badge_thinking_mode",
                                                  ),
                                                  maxLines: 1,
                                                  overflow:
                                                      TextOverflow.ellipsis,
                                                  style: textTheme.labelSmall
                                                      ?.copyWith(
                                                    fontWeight: FontWeight.w600,
                                                    color: colorScheme
                                                        .onTertiaryContainer,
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
                                            borderRadius:
                                                BorderRadius.circular(20),
                                          ),
                                          child: Row(
                                            mainAxisSize: MainAxisSize.min,
                                            children: [
                                              Icon(
                                                Icons.visibility_outlined,
                                                size: 14,
                                                color: colorScheme
                                                    .onPrimaryContainer,
                                              ),
                                              const SizedBox(width: 5),
                                              Flexible(
                                                child: Text(
                                                  'Vision',
                                                  maxLines: 1,
                                                  overflow:
                                                      TextOverflow.ellipsis,
                                                  style: textTheme.labelSmall
                                                      ?.copyWith(
                                                    fontWeight: FontWeight.w600,
                                                    color: colorScheme
                                                        .onPrimaryContainer,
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
                              if (isThermalWarm)
                                Container(
                                  key: const ValueKey<String>(
                                    'gguf_thermal_warm_chip',
                                  ),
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
                                          engine.dict
                                              .value("gguf_thermal_warm"),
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
                              color: colorScheme.errorContainer
                                  .withValues(alpha: 0.75),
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
                                    llama.lastError!.trim() ==
                                            'insufficient_storage'
                                        ? engine.dict
                                            .value("gguf_insufficient_storage")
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
                  if (isNpuDevice) ...[
                    CardContents.turn(
                      title: isG6
                          ? engine.dict.value("gguf_npu_toggle")
                          : 'Tensor G4 NPU Acceleration (Experimental)',
                      subtitle: isG6
                          ? engine.dict.value("gguf_npu_toggle_desc")
                          : 'Run quantized GGUF layers on Pixel 9 Tensor G4 NPU (disables Vulkan GPU).',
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
                      padding: const EdgeInsets.symmetric(
                        horizontal: 20,
                        vertical: 12,
                      ),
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
                                      isG6
                                          ? engine.dict
                                              .value("gguf_kernels_title")
                                          : 'Tensor G4 NPU Kernels',
                                      style: textTheme.titleSmall?.copyWith(
                                        fontWeight: FontWeight.w600,
                                      ),
                                    ),
                                    const SizedBox(height: 2),
                                    Text(
                                      kernelsInstalled
                                          ? engine.dict
                                              .value("gguf_kernels_installed")
                                          : engine.dict
                                              .value("gguf_kernels_missing"),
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
                                  child: Text(
                                    engine.dict.value("gguf_cancel_download"),
                                  ),
                                )
                              else if (kernelsInstalled)
                                OutlinedButton.icon(
                                  onPressed: llama.isDownloading
                                      ? null
                                      : () async {
                                          HapticFeedback.lightImpact();
                                          if (isG6) {
                                            await llama.deleteG6NpuKernels();
                                          } else {
                                            await llama.removeG4NpuKernels();
                                          }
                                        },
                                  icon: const Icon(
                                    Icons.delete_outline_rounded,
                                    size: 18,
                                  ),
                                  label: Text(
                                    isG6
                                        ? engine.dict
                                            .value("gguf_kernels_delete")
                                        : 'Remove Kernels',
                                  ),
                                )
                              else
                                FilledButton.tonalIcon(
                                  onPressed: llama.isDownloading
                                      ? null
                                      : () async {
                                          HapticFeedback.lightImpact();
                                          final ok = isG6
                                              ? await llama
                                                  .downloadG6NpuKernels()
                                              : await llama
                                                  .downloadG4NpuKernels();
                                          if (!ok && context.mounted) {
                                            ScaffoldMessenger.of(context)
                                                .showSnackBar(
                                              SnackBar(
                                                content: Text(
                                                  engine.dict.value(
                                                    "gguf_download_failed",
                                                  ),
                                                ),
                                              ),
                                            );
                                          }
                                        },
                                  icon: const Icon(
                                    Icons.download_rounded,
                                    size: 18,
                                  ),
                                  label: Text(
                                    isG6
                                        ? engine.dict
                                            .value("gguf_kernels_download")
                                        : 'Download G4 Kernels',
                                  ),
                                ),
                            ],
                          ),
                          if (isDownloadingKernels) ...[
                            const SizedBox(height: 10),
                            _buildGgufDownloadCardSection(
                              context,
                              engine,
                              llama,
                              title: isG6
                                  ? engine.dict.value("gguf_kernels_title")
                                  : 'Tensor G4 NPU Kernels',
                              nested: true,
                            ),
                          ],
                        ],
                      ),
                    ),
                  ],
                  if (showVulkanToggle) ...[
                    CardContents.turn(
                      title: engine.dict.value("gguf_gpu_toggle"),
                      subtitle: (_isAndroid && !_isX64Abi(info))
                          ? engine.dict.value("gguf_gpu_toggle_desc")
                          : engine.dict.value("gguf_gpu_toggle_desc_desktop"),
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
                    Builder(
                      builder: (BuildContext context) {
                        final int gpuPct = (_gpuLayerSliderDraft ??
                                engine.llamaGpuLayerPercent.toDouble())
                            .round()
                            .clamp(5, 100);
                        return Padding(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 20,
                            vertical: 12,
                          ),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Row(
                                children: [
                                  Expanded(
                                    child: Text(
                                      engine.dict
                                          .value("gguf_gpu_layers_title"),
                                      style: textTheme.titleSmall?.copyWith(
                                        fontWeight: FontWeight.w600,
                                      ),
                                    ),
                                  ),
                                  const SizedBox(width: 8),
                                  Container(
                                    padding: const EdgeInsets.symmetric(
                                      horizontal: 10,
                                      vertical: 3,
                                    ),
                                    decoration: BoxDecoration(
                                      color: engine.llamaUseGpu
                                          ? colorScheme.secondaryContainer
                                          : colorScheme.surfaceContainerHighest,
                                      borderRadius: BorderRadius.circular(12),
                                    ),
                                    child: Text(
                                      '$gpuPct%',
                                      style: textTheme.labelSmall?.copyWith(
                                        fontWeight: FontWeight.w700,
                                        color: engine.llamaUseGpu
                                            ? colorScheme.onSecondaryContainer
                                            : colorScheme.onSurfaceVariant,
                                      ),
                                    ),
                                  ),
                                ],
                              ),
                              const SizedBox(height: 2),
                              Text(
                                engine.dict.value("gguf_gpu_layers_desc"),
                                style: textTheme.bodySmall?.copyWith(
                                  color: colorScheme.onSurfaceVariant,
                                ),
                              ),
                              const SizedBox(height: 4),
                              Slider(
                                value: gpuPct.toDouble(),
                                min: 5,
                                max: 100,
                                divisions: 19,
                                label: '$gpuPct%',
                                onChanged: (double value) {
                                  final int snapped =
                                      ((value / 5).round() * 5).clamp(5, 100);
                                  if (_gpuLayerSliderDraft?.round() !=
                                      snapped) {
                                    HapticFeedback.selectionClick();
                                  }
                                  setState(() {
                                    _gpuLayerSliderDraft = snapped.toDouble();
                                  });
                                },
                                onChangeEnd: (double value) {
                                  final int snapped =
                                      ((value / 5).round() * 5).clamp(5, 100);
                                  setState(() {
                                    _gpuLayerSliderDraft = null;
                                  });
                                  engine.setLlamaGpuLayerPercent(snapped);
                                },
                              ),
                            ],
                          ),
                        );
                      },
                    ),
                  ],
                  Padding(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 20,
                      vertical: 12,
                    ),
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
                          children: const <int>[
                            2048,
                            4096,
                            8192,
                            16384,
                            32768,
                            65536,
                          ].map((int ctx) {
                            final bool selected =
                                engine.llamaContextSize == ctx;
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
                  Padding(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 20,
                      vertical: 12,
                    ),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          engine.dict.value("gguf_kv_cache_title"),
                          style: textTheme.titleSmall?.copyWith(
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                        const SizedBox(height: 2),
                        Text(
                          engine.dict.value("gguf_kv_cache_desc"),
                          style: textTheme.bodySmall?.copyWith(
                            color: colorScheme.onSurfaceVariant,
                          ),
                        ),
                        const SizedBox(height: 8),
                        Wrap(
                          spacing: 8,
                          runSpacing: 6,
                          children: const <String>['f16', 'q8_0', 'q4_0']
                              .map((String kvType) {
                            final bool selected =
                                engine.llamaKvCacheType == kvType;
                            return ChoiceChip(
                              label: Text(_kvCacheLabel(engine, kvType)),
                              selected: selected,
                              onSelected: (_) {
                                HapticFeedback.selectionClick();
                                engine.setLlamaKvCacheType(kvType);
                              },
                            );
                          }).toList(),
                        ),
                      ],
                    ),
                  ),
                  Builder(
                    builder: (BuildContext context) {
                      final int reserveMb =
                          engine.config.llamaRamReserveMb.clamp(0, 4096);
                      final String reserveLabel =
                          _formatRamReserveLabel(reserveMb);
                      final bool isLowReserve = reserveMb < 1024;
                      return Padding(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 20,
                          vertical: 12,
                        ),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Row(
                              children: [
                                Expanded(
                                  child: Text(
                                    engine.dict
                                        .value("gguf_ram_reserve_title"),
                                    style: textTheme.titleSmall?.copyWith(
                                      fontWeight: FontWeight.w600,
                                    ),
                                  ),
                                ),
                                const SizedBox(width: 8),
                                Container(
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 10,
                                    vertical: 3,
                                  ),
                                  decoration: BoxDecoration(
                                    color: isLowReserve
                                        ? colorScheme.errorContainer
                                        : colorScheme.secondaryContainer,
                                    borderRadius: BorderRadius.circular(12),
                                  ),
                                  child: Text(
                                    reserveLabel,
                                    style: textTheme.labelSmall?.copyWith(
                                      fontWeight: FontWeight.w700,
                                      color: isLowReserve
                                          ? colorScheme.onErrorContainer
                                          : colorScheme.onSecondaryContainer,
                                    ),
                                  ),
                                ),
                              ],
                            ),
                            const SizedBox(height: 2),
                            Text(
                              '${engine.dict.value("gguf_ram_reserve_desc")} ($reserveLabel)',
                              style: textTheme.bodySmall?.copyWith(
                                color: colorScheme.onSurfaceVariant,
                              ),
                            ),
                            const SizedBox(height: 4),
                            Slider(
                              key: const ValueKey<String>(
                                'gguf_ram_reserve_slider',
                              ),
                              value: reserveMb.toDouble(),
                              min: 0,
                              max: 4096,
                              divisions: 16,
                              label: reserveLabel,
                              onChanged: (double value) {
                                HapticFeedback.selectionClick();
                                engine.setLlamaRamReserveMb(value.round());
                              },
                            ),
                            if (isLowReserve) ...[
                              const SizedBox(height: 6),
                              Container(
                                key: const ValueKey<String>(
                                  'gguf_ram_reserve_low_warning_box',
                                ),
                                width: double.infinity,
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 12,
                                  vertical: 10,
                                ),
                                decoration: BoxDecoration(
                                  color: colorScheme.errorContainer,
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
                                        engine.dict.value(
                                          "gguf_ram_reserve_low_warning",
                                        ),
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
                    },
                  ),
                  Padding(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 20,
                      vertical: 12,
                    ),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          engine.dict.value("gguf_threads_title"),
                          style: textTheme.titleSmall?.copyWith(
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                        const SizedBox(height: 8),
                        Wrap(
                          spacing: 8,
                          runSpacing: 6,
                          children: threadOptions.map((int threads) {
                            final bool selected =
                                engine.llamaThreads == threads;
                            final String label = threads == 0
                                ? engine.dict.value("gguf_threads_auto")
                                : '$threads';
                            return ChoiceChip(
                              label: Text(label),
                              selected: selected,
                              onSelected: (_) {
                                HapticFeedback.selectionClick();
                                engine.setLlamaThreads(threads);
                              },
                            );
                          }).toList(),
                        ),
                      ],
                    ),
                  ),
                ]),
                if (_isAndroid) ..._buildShizukuSection(context, engine, cards),
                Category.settings(
                  title: engine.dict.value("gguf_installed_models"),
                  context: context,
                ),
                cards.cardGroup([
                  if (isDownloadingOtherCustom)
                    _buildGgufDownloadCardSection(context, engine, llama),
                  if (llama.queuedDownloads.isNotEmpty)
                    _buildQueuedDownloadsSection(context, engine, llama),
                  if (llama.localModels.isEmpty &&
                      !isDownloadingOtherCustom &&
                      llama.queuedDownloads.isEmpty)
                    Padding(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 20,
                        vertical: 14,
                      ),
                      child: Text(
                        engine.dict.value("gguf_no_models"),
                        style: textTheme.bodyMedium?.copyWith(
                          color: colorScheme.onSurfaceVariant,
                        ),
                      ),
                    )
                  else
                    for (final LocalGgufModel model in llama.localModels)
                      Builder(
                        builder: (BuildContext context) {
                          final RamFitLevel localRamFit = llama.evaluateRamFit(
                            model.sizeBytes,
                            nCtx: engine.llamaContextSize,
                            kvCacheType: engine.llamaKvCacheType,
                            ramReserveMb: engine.config.llamaRamReserveMb,
                            npuMode: anyNpuActive,
                            isG4Npu: info?.g4NpuSupported == true,
                            modelName: model.name,
                          );
                          return Padding(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 20,
                              vertical: 12,
                            ),
                            child: Row(
                              children: [
                                Expanded(
                                  child: Column(
                                    crossAxisAlignment:
                                        CrossAxisAlignment.start,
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
                                      Wrap(
                                        spacing: 8,
                                        runSpacing: 4,
                                        crossAxisAlignment:
                                            WrapCrossAlignment.center,
                                        children: [
                                          Text(
                                            engine.convertSize(
                                              model.sizeBytes,
                                              false,
                                            ),
                                            style: textTheme.bodySmall?.copyWith(
                                              color:
                                                  colorScheme.onSurfaceVariant,
                                            ),
                                          ),
                                          _buildRamFitBadge(
                                            context,
                                            engine,
                                            localRamFit,
                                          ),
                                      if (model.hasVision)
                                        Container(
                                          padding: const EdgeInsets.symmetric(
                                            horizontal: 8,
                                            vertical: 2,
                                          ),
                                          decoration: BoxDecoration(
                                            color:
                                                colorScheme.tertiaryContainer,
                                            borderRadius:
                                                BorderRadius.circular(10),
                                          ),
                                          child: Row(
                                            mainAxisSize: MainAxisSize.min,
                                            children: [
                                              Icon(
                                                Icons.visibility_outlined,
                                                size: 12,
                                                color: colorScheme
                                                    .onTertiaryContainer,
                                              ),
                                              const SizedBox(width: 3),
                                              Text(
                                                'Vision',
                                                style: textTheme.labelSmall
                                                    ?.copyWith(
                                                  color: colorScheme
                                                      .onTertiaryContainer,
                                                  fontWeight: FontWeight.w600,
                                                ),
                                              ),
                                            ],
                                          ),
                                        ),
                                      if (model.isSplit)
                                        Container(
                                          padding: const EdgeInsets.symmetric(
                                            horizontal: 8,
                                            vertical: 2,
                                          ),
                                          decoration: BoxDecoration(
                                            color: model.isComplete
                                                ? colorScheme.secondaryContainer
                                                : colorScheme.errorContainer,
                                            borderRadius:
                                                BorderRadius.circular(10),
                                          ),
                                          child: Row(
                                            mainAxisSize: MainAxisSize.min,
                                            children: [
                                              if (!model.isComplete) ...[
                                                Icon(
                                                  Icons.warning_amber_rounded,
                                                  size: 12,
                                                  color: colorScheme
                                                      .onErrorContainer,
                                                ),
                                                const SizedBox(width: 3),
                                              ],
                                              Text(
                                                model.isComplete
                                                    ? '${model.shardCount} parts'
                                                    : '${model.shardCount}/${model.expectedShardCount} parts · Incomplete',
                                                style: textTheme.labelSmall
                                                    ?.copyWith(
                                                  color: model.isComplete
                                                      ? colorScheme
                                                          .onSecondaryContainer
                                                      : colorScheme
                                                          .onErrorContainer,
                                                  fontWeight: FontWeight.w600,
                                                ),
                                              ),
                                            ],
                                          ),
                                        ),
                                      if (llama.isModelLoaded &&
                                          llama.loadedModelPath == model.path)
                                        Container(
                                          padding: const EdgeInsets.symmetric(
                                            horizontal: 8,
                                            vertical: 2,
                                          ),
                                          decoration: BoxDecoration(
                                            color: colorScheme.primaryContainer,
                                            borderRadius:
                                                BorderRadius.circular(10),
                                          ),
                                          child: Text(
                                            engine.dict.value("gguf_loaded"),
                                            style:
                                                textTheme.labelSmall?.copyWith(
                                              color: colorScheme
                                                  .onPrimaryContainer,
                                              fontWeight: FontWeight.w600,
                                            ),
                                          ),
                                        ),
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
                                        final ok = await engine
                                            .loadLlamaModel(model.path);
                                        if (!ok && context.mounted) {
                                          ScaffoldMessenger.of(context)
                                              .showSnackBar(
                                            SnackBar(
                                              content: Text(
                                                engine.dict
                                                    .value("gguf_load_failed"),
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
                      );
                        },
                      ),
                  CardContents.tapIcon(
                    title: engine.dict.value("gguf_import_file"),
                    subtitle: "",
                    icon: Icons.file_open_rounded,
                    colorBG: colorScheme.primaryFixedDim,
                    color: colorScheme.onPrimaryFixed,
                    action: () async {
                      HapticFeedback.lightImpact();
                      final String? importedPath =
                          await llama.importLocalGguf();
                      if (importedPath != null &&
                          importedPath.isNotEmpty &&
                          context.mounted) {
                        final ok = await engine.loadLlamaModel(importedPath);
                        if (!ok && context.mounted) {
                          ScaffoldMessenger.of(context).showSnackBar(
                            SnackBar(
                              content: Text(
                                engine.dict.value("gguf_load_failed"),
                              ),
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
                  for (final CuratedGgufPreset preset
                      in LlamaLocalService.curatedPresets)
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
                          kvCacheType: engine.llamaKvCacheType,
                          ramReserveMb: engine.config.llamaRamReserveMb,
                          npuMode: anyNpuActive,
                          isG4Npu: info?.g4NpuSupported == true,
                          modelName: preset.name,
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
                                      crossAxisAlignment:
                                          CrossAxisAlignment.start,
                                      children: [
                                        Wrap(
                                          spacing: 8,
                                          runSpacing: 4,
                                          crossAxisAlignment:
                                              WrapCrossAlignment.center,
                                          children: [
                                            Text(
                                              preset.name,
                                              style: textTheme.titleSmall
                                                  ?.copyWith(
                                                fontWeight: FontWeight.w600,
                                              ),
                                            ),
                                            Text(
                                              preset.sizeLabel,
                                              style: textTheme.labelSmall
                                                  ?.copyWith(
                                                color: colorScheme.primary,
                                                fontWeight: FontWeight.w600,
                                              ),
                                            ),
                                            _buildRamFitBadge(
                                              context,
                                              engine,
                                              ramFit,
                                            ),
                                          ],
                                        ),
                                        const SizedBox(height: 3),
                                        Text(
                                          engine.dict
                                              .value(preset.descriptionKey),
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
                                            child: Text(
                                              engine.dict.value("gguf_loaded"),
                                            ),
                                          )
                                        : FilledButton.tonal(
                                            onPressed: llama.isLoadingModel
                                                ? null
                                                : () async {
                                                    HapticFeedback
                                                        .lightImpact();
                                                    final ok = await engine
                                                        .loadLlamaModel(
                                                      installed!.path,
                                                    );
                                                    if (!ok &&
                                                        context.mounted) {
                                                      ScaffoldMessenger.of(
                                                        context,
                                                      ).showSnackBar(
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
                                                  ? engine.dict
                                                      .value("gguf_loading")
                                                  : engine.dict
                                                      .value("gguf_load"),
                                            ),
                                          )
                                  else if (!isDownloadingThis)
                                    FilledButton.tonalIcon(
                                      onPressed: llama.isDownloading
                                          ? null
                                          : () async {
                                              HapticFeedback.lightImpact();
                                              final String? path = await llama
                                                  .downloadPreset(preset);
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
                                                  SnackBar(
                                                    content: Text(errMsg),
                                                  ),
                                                );
                                              }
                                            },
                                      icon: const Icon(
                                        Icons.download_rounded,
                                        size: 18,
                                      ),
                                      label: Text(
                                        engine.dict.value("gguf_download"),
                                      ),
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
                                  nested: true,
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
                          builder: (_) => HfExplorerPage(
                            embedded: widget.embedded,
                          ),
                        ),
                      );
                    },
                  ),
                ]),
              ],
            ),
            ),
          ),
        );
      },
    );
  }
}
