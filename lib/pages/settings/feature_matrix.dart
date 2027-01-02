import 'dart:io';

import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/material.dart';
import 'package:m3x_ui/m3x_ui.dart' show SliverPageScaffold;
import 'package:provider/provider.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../engine.dart';
import '../../services/chat_bubble_service.dart';
import '../../services/llama_local_service.dart';
import '../support/elements.dart';

/// Capability readiness tier rendered as a colored pill in `FeatureMatrixPage`.
enum _CapabilityLevel {
  ready,
  available,
  optional,
  notSupported,
}

/// Open-source attribution entry displayed in the Credits section of `FeatureMatrixPage`.
class _CreditItem {
  final String title;
  final String subtitle;
  final String url;
  final IconData icon;

  const _CreditItem({
    required this.title,
    required this.subtitle,
    required this.url,
    required this.icon,
  });
}

/// Displays live device hardware/runtime capabilities (AICore, GGUF, NPU, Vulkan, Bubbles) and open-source credits.
class FeatureMatrixPage extends StatefulWidget {
  final bool embedded;
  final VoidCallback? onBack;

  const FeatureMatrixPage({
    super.key,
    this.embedded = false,
    this.onBack,
  });

  @override
  State<FeatureMatrixPage> createState() => _FeatureMatrixPageState();
}

class _FeatureMatrixPageState extends State<FeatureMatrixPage> {
  static const List<_CreditItem> _credits = <_CreditItem>[
    _CreditItem(
      title: '@kekko7072 (flutter_local_ai)',
      subtitle:
          'Original inspiration & foundational Android AICore plugin',
      url: 'https://github.com/kekko7072/flutter_local_ai',
      icon: Icons.auto_awesome_rounded,
    ),
    _CreditItem(
      title: 'ggml-org/llama.cpp',
      subtitle:
          'Universal offline Local GGUF CPU & Vulkan inference engine',
      url: 'https://github.com/ggml-org/llama.cpp',
      icon: Icons.memory_rounded,
    ),
    _CreditItem(
      title: '@xThr45hx (pixel-tensor-npu)',
      subtitle:
          'Zero-root Pixel 11 Tensor G6 NPU backend & kernel packs',
      url: 'https://github.com/xThr45hx-npu/pixel-tensor-npu',
      icon: Icons.bolt_rounded,
    ),
    _CreditItem(
      title: 'PAIOS Testing Community',
      subtitle:
          'Telegram & GitHub testers helping battle-test on Pixel 7–11, Samsung, and Windows',
      url: 'https://github.com/Puzzaks/PAIOS',
      icon: Icons.groups_rounded,
    ),
  ];

  bool _isDefaultAssistant = false;
  bool _refreshingHardware = false;

  bool get _isAndroid {
    if (kIsWeb) return false;
    try {
      return Platform.isAndroid;
    } catch (_) {
      return false;
    }
  }

  String get _platformLabel {
    if (kIsWeb) return 'Web';
    try {
      if (Platform.isAndroid) return 'Android';
      if (Platform.isWindows) return 'Windows';
      if (Platform.isLinux) return 'Linux';
      if (Platform.isMacOS) return 'macOS';
      if (Platform.isIOS) return 'iOS';
    } catch (_) {}
    return 'Unknown';
  }

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      _refreshLiveCapabilities();
    });
  }

  /// Refreshes live llama.cpp hardware metrics and Android default-assistant status.
  Future<void> _refreshLiveCapabilities() async {
    if (_refreshingHardware) return;
    setState(() => _refreshingHardware = true);
    final engine = Provider.of<AIEngine>(context, listen: false);
    try {
      await engine.llamaService.refreshStatus();
    } catch (_) {}
    if (_isAndroid) {
      try {
        final isDef = await engine.gemini.isDefaultAssistant();
        if (mounted) {
          setState(() => _isDefaultAssistant = isDef);
        }
      } catch (_) {}
    }
    if (mounted) {
      setState(() => _refreshingHardware = false);
    }
  }

  Future<void> _openExternalUrl(String url) async {
    try {
      final uri = Uri.parse(url);
      await launchUrl(uri, mode: LaunchMode.externalApplication);
    } catch (_) {}
  }

  String _cpuArchSummary(LlamaDeviceInfo? info) {
    final abi = (info?.abi ?? '').trim();
    if (abi.isNotEmpty) {
      final lower = abi.toLowerCase();
      if (lower.contains('arm64')) return 'ARM64 ($abi)';
      if (lower.contains('x86_64') || lower.contains('amd64')) {
        return _platformLabel == 'Windows' ? 'Windows x64' : 'x86_64';
      }
      return abi;
    }
    if (!kIsWeb) {
      try {
        if (Platform.isWindows) return 'Windows x64';
        if (Platform.isAndroid) return 'ARM64';
        if (Platform.isLinux) return 'Linux x86_64';
        if (Platform.isMacOS) return 'macOS';
      } catch (_) {}
    }
    return _platformLabel;
  }

  Widget _buildStatusPill(
    BuildContext context,
    _CapabilityLevel level,
    String label,
  ) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final bool isDark = theme.brightness == Brightness.dark;

    final Color bgColor;
    final Color fgColor;
    final IconData icon;

    switch (level) {
      case _CapabilityLevel.ready:
        bgColor = isDark
            ? const Color(0xFF153B24)
            : const Color(0xFFD8F3DF);
        fgColor = isDark
            ? const Color(0xFF8BE2A4)
            : const Color(0xFF146C2E);
        icon = Icons.check_circle_rounded;
      case _CapabilityLevel.available:
        bgColor = isDark
            ? const Color(0xFF153B24)
            : const Color(0xFFD8F3DF);
        fgColor = isDark
            ? const Color(0xFF8BE2A4)
            : const Color(0xFF146C2E);
        icon = Icons.verified_rounded;
      case _CapabilityLevel.optional:
        bgColor = isDark
            ? const Color(0xFF3E2D0F)
            : const Color(0xFFFFF0C7);
        fgColor = isDark
            ? const Color(0xFFFFCF6E)
            : const Color(0xFF8A5A00);
        icon = Icons.tune_rounded;
      case _CapabilityLevel.notSupported:
        bgColor = scheme.surfaceContainerHighest;
        fgColor = scheme.onSurfaceVariant;
        icon = Icons.block_rounded;
    }

    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
      decoration: BoxDecoration(
        color: bgColor,
        borderRadius: BorderRadius.circular(999),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, size: 14, color: fgColor),
          const SizedBox(width: 5),
          Text(
            label,
            style: theme.textTheme.labelSmall?.copyWith(
              color: fgColor,
              fontWeight: FontWeight.w700,
              letterSpacing: 0.2,
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildDeviceSummaryCard(
    BuildContext context,
    AIEngine engine,
    LlamaDeviceInfo? info,
  ) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;

    final String model = (info?.deviceModel ?? '').trim().isNotEmpty
        ? info!.deviceModel.trim()
        : '$_platformLabel Device';
    final String soc = (info?.socModel ?? '').trim().isNotEmpty
        ? info!.socModel.trim()
        : _cpuArchSummary(info);
    final int cores = info?.cpuCores ??
        (!kIsWeb ? Platform.numberOfProcessors : 0);
    final bool hasRam = (info?.totalRamBytes ?? 0) > 0;
    final String ramText = hasRam
        ? '${engine.convertSize(info!.availRamBytes, false)} free / ${engine.convertSize(info.totalRamBytes, false)} total'
        : 'Unavailable';

    return Padding(
      padding: const EdgeInsets.all(18),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Container(
                width: 44,
                height: 44,
                decoration: BoxDecoration(
                  color: scheme.primaryContainer,
                  borderRadius: BorderRadius.circular(14),
                ),
                child: Icon(
                  _isAndroid
                      ? Icons.smartphone_rounded
                      : Icons.computer_rounded,
                  color: scheme.onPrimaryContainer,
                ),
              ),
              const SizedBox(width: 14),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      model,
                      style: theme.textTheme.titleMedium?.copyWith(
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      '$_platformLabel • $soc',
                      style: theme.textTheme.bodyMedium?.copyWith(
                        color: scheme.onSurfaceVariant,
                      ),
                    ),
                  ],
                ),
              ),
              IconButton(
                tooltip: 'Refresh hardware probe',
                onPressed: _refreshingHardware ? null : _refreshLiveCapabilities,
                icon: _refreshingHardware
                    ? const SizedBox(
                        width: 18,
                        height: 18,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      )
                    : const Icon(Icons.refresh_rounded),
              ),
            ],
          ),
          const SizedBox(height: 14),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              _buildMetricChip(
                context,
                icon: Icons.developer_board_rounded,
                label: cores > 0 ? '$cores CPU cores' : 'CPU: ${_cpuArchSummary(info)}',
              ),
              _buildMetricChip(
                context,
                icon: Icons.memory_rounded,
                label: 'RAM: $ramText',
              ),
              if ((info?.abi ?? '').trim().isNotEmpty)
                _buildMetricChip(
                  context,
                  icon: Icons.architecture_rounded,
                  label: info!.abi.trim(),
                ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _buildMetricChip(
    BuildContext context, {
    required IconData icon,
    required String label,
  }) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
      decoration: BoxDecoration(
        color: scheme.surfaceContainerHigh,
        borderRadius: BorderRadius.circular(10),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, size: 15, color: scheme.primary),
          const SizedBox(width: 6),
          Text(
            label,
            style: theme.textTheme.bodySmall?.copyWith(
              color: scheme.onSurface,
              fontWeight: FontWeight.w500,
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildCapabilityRow(
    BuildContext context, {
    required IconData icon,
    required String title,
    required String subtitle,
    required _CapabilityLevel level,
    required String statusLabel,
  }) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 14),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Container(
            width: 38,
            height: 38,
            decoration: BoxDecoration(
              color: scheme.secondaryContainer.withValues(alpha: 0.7),
              borderRadius: BorderRadius.circular(12),
            ),
            child: Icon(
              icon,
              size: 20,
              color: scheme.onSecondaryContainer,
            ),
          ),
          const SizedBox(width: 14),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  crossAxisAlignment: CrossAxisAlignment.center,
                  children: [
                    Expanded(
                      child: Text(
                        title,
                        style: theme.textTheme.titleSmall?.copyWith(
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                    ),
                    const SizedBox(width: 8),
                    _buildStatusPill(context, level, statusLabel),
                  ],
                ),
                const SizedBox(height: 4),
                Text(
                  subtitle,
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: scheme.onSurfaceVariant,
                    height: 1.35,
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  List<Widget> _buildCapabilityRows(
    BuildContext context,
    AIEngine engine,
    LlamaDeviceInfo? info,
  ) {
    final llama = engine.llamaService;

    // 1. Local GGUF (llama.cpp)
    final bool ggufSupported = !kIsWeb;
    final bool vulkanAvailable = info?.vulkanAvailable ?? false;
    final bool isTensorG6 = info?.isTensorG6 ?? false;
    final bool kernelsInstalled = info?.kernelsInstalled ?? false;
    final String cpuDesc = 'CPU: ${_cpuArchSummary(info)}';
    final String gpuDesc = vulkanAvailable
        ? (info?.gpuActive == true ? 'Vulkan GPU: Active' : 'Vulkan GPU: Available')
        : 'Vulkan GPU: Not detected';
    final String npuDesc = isTensorG6
        ? (kernelsInstalled
            ? 'Tensor G6 NPU: Ready'
            : 'Tensor G6 NPU: Kernels not installed')
        : 'Tensor G6 NPU: Not supported on this SoC';
    final _CapabilityLevel ggufLevel;
    final String ggufStatus;
    if (!ggufSupported) {
      ggufLevel = _CapabilityLevel.notSupported;
      ggufStatus = 'Not Supported';
    } else if (llama.isModelLoaded || (info?.libraryLoaded ?? false)) {
      ggufLevel = _CapabilityLevel.ready;
      ggufStatus = 'Ready';
    } else {
      ggufLevel = _CapabilityLevel.available;
      ggufStatus = 'Available';
    }

    // 2. Android AICore
    final _CapabilityLevel aiCoreLevel;
    final String aiCoreStatus;
    final String aiCoreSubtitle;
    if (!_isAndroid) {
      aiCoreLevel = _CapabilityLevel.notSupported;
      aiCoreStatus = 'Not Supported';
      aiCoreSubtitle = 'Android-only system AI service (Gemini Nano via AICore)';
    } else if (engine.hasAnyAvailableModel ||
        (!engine.isLlamaBackend &&
            !engine.isRemoteApiBackend &&
            engine.isAvailable)) {
      aiCoreLevel = _CapabilityLevel.ready;
      aiCoreStatus = 'Ready';
      final stage = engine.activeReleaseStage.isNotEmpty
          ? engine.activeReleaseStage
          : 'stable';
      final betaSuffix = engine.isAICoreBeta ? ' (Beta)' : '';
      aiCoreSubtitle =
          'Active variant: ${engine.activeModelName} • $stage$betaSuffix';
    } else if (engine.hasAnySupportedModel || engine.isAICoreInstalled) {
      aiCoreLevel = _CapabilityLevel.available;
      aiCoreStatus = 'Available';
      aiCoreSubtitle =
          'AICore installed (${engine.aicorePackageVersion}) • Model downloadable in AI settings';
    } else {
      aiCoreLevel = _CapabilityLevel.notSupported;
      aiCoreStatus = 'Not Supported';
      aiCoreSubtitle =
          'AICore / Gemini Nano is not exposed on this device build';
    }

    // 3. Remote OpenAI-Compatible API (BYOK)
    final profiles = engine.remoteApiProfiles;
    final activeProfile = engine.activeRemoteApiProfile;
    final _CapabilityLevel remoteLevel;
    final String remoteStatus;
    final String remoteSubtitle;
    if (engine.isRemoteApiReady && activeProfile != null) {
      remoteLevel = _CapabilityLevel.ready;
      remoteStatus = 'Ready';
      remoteSubtitle =
          '${profiles.length} profile${profiles.length == 1 ? '' : 's'} • Active: ${activeProfile.name} (${engine.activeRemoteApiModelName})';
    } else if (profiles.isNotEmpty) {
      remoteLevel = _CapabilityLevel.available;
      remoteStatus = 'Available';
      remoteSubtitle =
          '${profiles.length} profile${profiles.length == 1 ? '' : 's'} configured • Select a provider in AI & Model settings';
    } else {
      remoteLevel = _CapabilityLevel.optional;
      remoteStatus = 'Optional';
      remoteSubtitle =
          '0 profiles configured • Connect OpenAI, OpenRouter, Ollama, or LAN endpoints';
    }

    // 4. System Digital Assistant & Chat Bubbles
    final _CapabilityLevel assistantLevel;
    final String assistantStatus;
    final String assistantSubtitle;
    if (!_isAndroid) {
      assistantLevel = _CapabilityLevel.notSupported;
      assistantStatus = 'Not Supported';
      assistantSubtitle =
          'Android only • System digital assistant trigger & floating chat bubbles';
    } else {
      assistantLevel = _isDefaultAssistant
          ? _CapabilityLevel.ready
          : _CapabilityLevel.available;
      assistantStatus = _isDefaultAssistant ? 'Ready' : 'Available';
      final bubbleLabel =
          ChatBubbleService.isSupported ? 'Supported' : 'Unavailable';
      assistantSubtitle =
          'Default Assistant: ${_isDefaultAssistant ? 'Active' : 'Not set'} • Chat Bubbles: $bubbleLabel';
    }

    // 5. M3x Inter-App Mesh & Remote MCP
    final int meshToolCount = engine.toolRegistry.tools.length;
    final int mcpCount = engine.mcpServers.length;
    final int enabledMcpCount =
        engine.mcpServers.where((server) => server.enabled).length;
    final bool hasActiveTools = engine.enableMesh || enabledMcpCount > 0;
    final _CapabilityLevel meshLevel =
        hasActiveTools ? _CapabilityLevel.ready : _CapabilityLevel.optional;
    final String meshStatus = hasActiveTools ? 'Ready' : 'Optional';
    final String meshSubtitle =
        'Mesh ${engine.enableMesh ? 'ON' : 'OFF'} ($meshToolCount tool${meshToolCount == 1 ? '' : 's'}) • $mcpCount MCP server${mcpCount == 1 ? '' : 's'} ($enabledMcpCount enabled)';

    // 6. Local OpenAI LAN Server & Offline Web UI
    final bool serverRunning = engine.localServerRunning;
    final int port = engine.localServerPort;
    final bool webUiOn = engine.localAiServer.webUiEnabled;
    final _CapabilityLevel serverLevel =
        serverRunning ? _CapabilityLevel.ready : _CapabilityLevel.optional;
    final String serverStatus = serverRunning ? 'Ready' : 'Optional';
    final String serverSubtitle = serverRunning
        ? 'Running on :$port (${engine.localServerAllowLan ? 'LAN' : 'Localhost'}) • Offline Web UI ${webUiOn ? 'ON' : 'OFF'}'
        : 'Stopped (Port :$port) • Offline Web UI ${webUiOn ? 'Available' : 'Disabled'}';

    return <Widget>[
      _buildCapabilityRow(
        context,
        icon: Icons.memory_rounded,
        title: 'Local GGUF (llama.cpp)',
        subtitle: '$cpuDesc\n$gpuDesc • $npuDesc',
        level: ggufLevel,
        statusLabel: ggufStatus,
      ),
      _buildCapabilityRow(
        context,
        icon: Icons.auto_awesome_rounded,
        title: 'Android AICore',
        subtitle: aiCoreSubtitle,
        level: aiCoreLevel,
        statusLabel: aiCoreStatus,
      ),
      _buildCapabilityRow(
        context,
        icon: Icons.cloud_sync_rounded,
        title: 'Remote OpenAI-Compatible API (BYOK)',
        subtitle: remoteSubtitle,
        level: remoteLevel,
        statusLabel: remoteStatus,
      ),
      _buildCapabilityRow(
        context,
        icon: Icons.assistant_rounded,
        title: 'System Digital Assistant & Chat Bubbles',
        subtitle: assistantSubtitle,
        level: assistantLevel,
        statusLabel: assistantStatus,
      ),
      _buildCapabilityRow(
        context,
        icon: Icons.hub_rounded,
        title: 'M3x Inter-App Mesh & Remote MCP',
        subtitle: meshSubtitle,
        level: meshLevel,
        statusLabel: meshStatus,
      ),
      _buildCapabilityRow(
        context,
        icon: Icons.dns_rounded,
        title: 'Local OpenAI LAN Server & Offline Web UI',
        subtitle: serverSubtitle,
        level: serverLevel,
        statusLabel: serverStatus,
      ),
    ];
  }

  @override
  Widget build(BuildContext context) {
    final cards = Cards(context: context);
    final scheme = Theme.of(context).colorScheme;

    return Consumer<AIEngine>(
      builder: (context, engine, child) {
        return ListenableBuilder(
          listenable: engine.llamaService,
          builder: (context, _) {
            final LlamaDeviceInfo? info = engine.llamaService.deviceInfo;
            return SliverPageScaffold(
              title: 'Device Capabilities & Credits',
              embedded: widget.embedded,
              showBackButton: widget.embedded
                  ? false
                  : (widget.onBack != null ? true : null),
              onBack: widget.onBack,
              bottomSpacing: 40,
              children: [
                Category.settings(
                  title: 'Device & Hardware Capabilities',
                  context: context,
                ),
                cards.cardGroup([
                  _buildDeviceSummaryCard(context, engine, info),
                ]),
                const SizedBox(height: 8),
                cards.cardGroup(
                  _buildCapabilityRows(context, engine, info),
                ),
                Category.settings(
                  title: 'Contributors & Open-Source Credits',
                  context: context,
                ),
                cards.cardGroup(
                  _credits.map((credit) {
                    return CardContents.tapIcon(
                      title: credit.title,
                      subtitle: credit.subtitle,
                      icon: credit.icon,
                      colorBG: scheme.primaryFixedDim,
                      color: scheme.onPrimaryFixed,
                      action: () => _openExternalUrl(credit.url),
                    );
                  }).toList(),
                ),
              ],
            );
          },
        );
      },
    );
  }
}
