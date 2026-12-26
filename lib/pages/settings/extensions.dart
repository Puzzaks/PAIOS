import 'dart:convert';
import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:m3x_mesh/m3x_mesh.dart';
import 'package:geminilocal/pages/support/paios_motion_blur.dart';
import 'package:m3x_ui/m3x_ui.dart' show M3xAdaptiveContentFrame;
import 'package:provider/provider.dart';
import 'package:url_launcher/url_launcher.dart';
import '../../engine.dart';
import '../../services/internal_tools_service.dart';
import 'package:geminilocal/services/mcp_client_service.dart';
import 'package:geminilocal/services/mcp_oauth_service.dart';
import '../support/elements.dart';

class ExtensionsSettingsPage extends StatefulWidget {
  final bool embedded;
  final VoidCallback? onBack;

  const ExtensionsSettingsPage({
    super.key,
    this.embedded = false,
    this.onBack,
  });

  @override
  State<ExtensionsSettingsPage> createState() => _ExtensionsSettingsPageState();
}

class _ExtensionsSettingsPageState extends State<ExtensionsSettingsPage> {
  bool _isLoading = true;
  List<String> _connectedPackages = [];
  Map<String, List<M3xTool>> _groupedTools = {};
  Map<String, String> _appLabels = {};
  List<Map<String, dynamic>> _allProposals = [];

  String _t(AIEngine engine, String key, String fallback) {
    return engine.dict.tryValue(key) ?? fallback;
  }

  Future<void> _refreshExtensions() async {
    HapticFeedback.lightImpact();
    final engine = Provider.of<AIEngine>(context, listen: false);
    await engine.ensureMeshToolsDiscovered(forceRefresh: true);
    if (!mounted) return;
    await _loadData();
  }

  Widget _buildInternalModuleTile(
    BuildContext context,
    AIEngine engine,
    ColorScheme scheme,
    InternalExtensionModule mod,
  ) {
    final isEnabled = engine.isExtensionEnabled(mod.id);
    final modTools = _toolsForInternalModule(engine, mod);
    final toolNamesSummary = mod.toolNames.join(', ');
    final iconData = _resolveInternalIcon(mod.id);
    final isSearchModule = mod.id == InternalToolsService.moduleSearch;
    final parsedSearchHost = Uri.tryParse(engine.searxngInstanceUrl)?.host;
    final activeSearxngLabel = engine.searxngInstanceUrl.isEmpty
        ? engine.dict.value('searxng_instance_auto_badge')
        : (parsedSearchHost != null && parsedSearchHost.isNotEmpty
            ? parsedSearchHost
            : engine.searxngInstanceUrl);

    return MergeSemantics(
      child: InkWell(
        onTap: isSearchModule
            ? () => _openSearxngPicker(context, engine)
            : () => _showExtensionDetails(
                  context,
                  mod.id,
                  modTools,
                  isEnabled,
                  customTitle: mod.localizedTitle(engine.dict),
                  customIcon: iconData,
                ),
        child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 12),
        child: Row(
          children: [
            Container(
              width: 40,
              height: 40,
              decoration: BoxDecoration(
                color: isEnabled
                    ? scheme.primaryContainer
                    : scheme.surfaceContainerHighest,
                borderRadius: BorderRadius.circular(12),
              ),
              child: Icon(
                iconData,
                color: isEnabled
                    ? scheme.onPrimaryContainer
                    : scheme.onSurfaceVariant,
                size: 22,
              ),
            ),
            const SizedBox(width: 14),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Flexible(
                        child: Text(
                          mod.localizedTitle(engine.dict),
                          style: const TextStyle(
                            fontWeight: FontWeight.bold,
                            fontSize: 16,
                          ),
                          overflow: TextOverflow.ellipsis,
                        ),
                      ),
                      if (mod.requiresInternet) ...[
                        const SizedBox(width: 8),
                        Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 8,
                            vertical: 2,
                          ),
                          decoration: BoxDecoration(
                            color: scheme.tertiaryContainer,
                            borderRadius: BorderRadius.circular(8),
                          ),
                          child: Text(
                            engine.dict.value("online_badge"),
                            style: TextStyle(
                              color: scheme.onTertiaryContainer,
                              fontSize: 11,
                              fontWeight: FontWeight.bold,
                            ),
                          ),
                        ),
                      ],
                    ],
                  ),
                  const SizedBox(height: 2),
                  Text(
                    mod.localizedDescription(engine.dict),
                    style: TextStyle(
                      color: scheme.onSurfaceVariant,
                      fontSize: 13,
                    ),
                  ),
                  const SizedBox(height: 2),
                  Text(
                    "${mod.tools.length} ${mod.tools.length == 1 ? engine.dict.value("tool_singular") : engine.dict.value("tool_plural")} · $toolNamesSummary${isSearchModule ? " · $activeSearxngLabel" : ""}",
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      color: scheme.outline,
                      fontSize: 12,
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(width: 8),
            Switch(
              value: isSearchModule
                  ? (isEnabled && engine.searxngInstanceUrl.trim().isNotEmpty)
                  : isEnabled,
              onChanged: (val) async {
                if (isSearchModule &&
                    val &&
                    engine.searxngInstanceUrl.trim().isEmpty) {
                  _openSearxngPicker(context, engine);
                  return;
                }
                await engine.setExtensionEnabled(mod.id, val);
                if (!mounted) return;
                setState(() {});
              },
            ),
          ],
        ),
      ),
      ),
    );
  }

  void _openSearxngPicker(BuildContext context, AIEngine engine) {
    final scheme = Theme.of(context).colorScheme;
    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      backgroundColor: scheme.surface,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(28)),
      ),
      builder: (bottomSheetContext) => const _SearxngInstancePickerSheet(),
    );
  }

  Widget _buildMcpServerTile(
    BuildContext context,
    AIEngine engine,
    ColorScheme scheme,
    McpServerConfig server,
  ) {
    final isEnabled = server.enabled;
    final hasError =
        server.lastError != null && server.lastError!.trim().isNotEmpty;
    final desc = server.description.trim();
    final toolUnit = server.tools.length == 1
        ? engine.dict.value("tool_singular")
        : engine.dict.value("tool_plural");
    final toolsSummary =
        "${server.enabledTools.length}/${server.tools.length} $toolUnit";

    return MergeSemantics(
      child: InkWell(
        onTap: () => _showMcpServerDetails(context, server.id),
        child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 12),
        child: Row(
          children: [
            Container(
              width: 40,
              height: 40,
              decoration: BoxDecoration(
                color: isEnabled
                    ? scheme.primaryContainer
                    : scheme.surfaceContainerHighest,
                borderRadius: BorderRadius.circular(12),
              ),
              child: Icon(
                Icons.hub_rounded,
                color: isEnabled
                    ? scheme.onPrimaryContainer
                    : scheme.onSurfaceVariant,
                size: 22,
              ),
            ),
            const SizedBox(width: 14),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Flexible(
                        child: Text(
                          server.name,
                          style: const TextStyle(
                            fontWeight: FontWeight.bold,
                            fontSize: 16,
                          ),
                          overflow: TextOverflow.ellipsis,
                        ),
                      ),
                      const SizedBox(width: 8),
                      Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 8,
                          vertical: 2,
                        ),
                        decoration: BoxDecoration(
                          color: hasError
                              ? scheme.errorContainer
                              : scheme.tertiaryContainer,
                          borderRadius: BorderRadius.circular(8),
                        ),
                        child: Text(
                          hasError
                              ? engine.dict.value("mcp_sync_error")
                              : engine.dict.value("online_badge"),
                          style: TextStyle(
                            color: hasError
                                ? scheme.onErrorContainer
                                : scheme.onTertiaryContainer,
                            fontSize: 11,
                            fontWeight: FontWeight.bold,
                          ),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 2),
                  Text(
                    desc.isNotEmpty ? desc : server.url,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      color: scheme.onSurfaceVariant,
                      fontSize: 13,
                    ),
                  ),
                  const SizedBox(height: 2),
                  Text(
                    desc.isNotEmpty
                        ? "$toolsSummary • ${server.url}"
                        : toolsSummary,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      color: scheme.outline,
                      fontSize: 12,
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(width: 8),
            Switch(
              value: isEnabled,
              onChanged: (val) async {
                HapticFeedback.selectionClick();
                await engine.toggleMcpServer(server.id, val);
                if (mounted) setState(() {});
              },
            ),
          ],
        ),
      ),
      ),
    );
  }

  void _openAddMcpServerPage(BuildContext context) {
    Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => const _AddMcpServerPage(),
      ),
    );
  }

  void _showMcpServerDetails(BuildContext context, String serverId) {
    final scheme = Theme.of(context).colorScheme;
    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      backgroundColor: scheme.surface,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(28)),
      ),
      builder: (bottomSheetContext) => _McpServerDetailsSheet(
        serverId: serverId,
      ),
    );
  }

  @override
  void initState() {
    super.initState();
    _loadData();
  }

  String _proposalPackage(Map<String, dynamic> p) =>
      ((p['package']?.toString().trim().isNotEmpty ?? false) ? p['package'] : p['packageName'])?.toString().trim() ?? '';

  static const String _speechPackageId = 'page.puzzak.speech';

  bool _isSpeechPackage(String pkg) =>
      AIEngine.canonicalExtensionId(pkg) ==
      AIEngine.canonicalExtensionId(_speechPackageId);

  Map<String, dynamic>? _findProposal(String pkg) {
    final canon = AIEngine.canonicalExtensionId(pkg);
    for (final p in _allProposals) {
      if (AIEngine.canonicalExtensionId(_proposalPackage(p)) == canon) {
        return p;
      }
    }
    return null;
  }

  IconData _resolveIcon(String? iconName) {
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

  IconData _resolveInternalIcon(String moduleId) {
    switch (moduleId) {
      case InternalToolsService.moduleDocs:
        return Icons.menu_book_rounded;
      case InternalToolsService.moduleDevice:
        return Icons.battery_charging_full_rounded;
      case InternalToolsService.moduleWikipedia:
        return Icons.public_rounded;
      case InternalToolsService.moduleSearch:
        return Icons.travel_explore_rounded;
      case InternalToolsService.moduleWeather:
        return Icons.wb_sunny_rounded;
      default:
        return Icons.extension_rounded;
    }
  }

  List<M3xTool> _toolsForInternalModule(
    AIEngine engine,
    InternalExtensionModule mod,
  ) {
    return mod.tools
        .map(
          (spec) =>
              engine.toolRegistry.get(spec.name) ??
              M3xTool(
                name: spec.name,
                app: spec.app,
                packageName: mod.id,
                description: spec.description,
                parameters: spec.parameters,
              ),
        )
        .toList(growable: false);
  }

  String _formatPackageTitle(String pkg) {
    final canon = AIEngine.canonicalExtensionId(pkg);
    final resolvedLabel = _appLabels[canon];
    if (resolvedLabel != null && resolvedLabel.isNotEmpty) {
      return resolvedLabel;
    }
    final proposalName = _findProposal(canon)?['name']?.toString();
    if (proposalName != null && proposalName.trim().isNotEmpty) {
      return proposalName.trim();
    }
    final parts = canon.split('.');
    if (parts.isNotEmpty) {
      final last = parts.last.trim();
      if (last.isNotEmpty) {
        return last[0].toUpperCase() + last.substring(1);
      }
    }
    return pkg;
  }

  Future<void> _loadData() async {
    setState(() => _isLoading = true);
    final engine = Provider.of<AIEngine>(context, listen: false);

    // 1. Load proposals
    List<Map<String, dynamic>> proposals = [];
    try {
      final jsonStr = await rootBundle.loadString('assets/data/mesh_proposals.json');
      final decoded = jsonDecode(jsonStr);
      if (decoded is List) {
        proposals = decoded.cast<Map<String, dynamic>>();
      }
    } catch (_) {}

    // 2. Discover installed apps & tools
    List<String> apps = [];
    List<M3xTool> tools = [];
    try {
      apps = await engine.meshClient.listMeshApps();
    } catch (_) {}

    try {
      tools = await engine.meshClient.discoverInstalledTools();
    } catch (_) {}

    final selfPkg = AIEngine.canonicalExtensionId('paios');
    final mcpPkg = AIEngine.canonicalExtensionId('paios_mcp');
    final Map<String, List<M3xTool>> grouped = {};
    for (final t in tools) {
      final rawPkg = (t.packageName != null && t.packageName!.trim().isNotEmpty)
          ? t.packageName!
          : (t.app ?? 'unknown');
      final appPkg = AIEngine.canonicalExtensionId(rawPkg);
      if (appPkg == selfPkg || appPkg == mcpPkg) continue;
      grouped.putIfAbsent(appPkg, () => []).add(t);
    }

    // Include registered tools from engine.toolRegistry
    for (final t in engine.toolRegistry.tools) {
      final rawPkg = (t.packageName != null && t.packageName!.trim().isNotEmpty)
          ? t.packageName!
          : (t.app ?? 'unknown');
      final appPkg = AIEngine.canonicalExtensionId(rawPkg);
      if (appPkg == selfPkg || appPkg == mcpPkg) continue;
      if (!grouped.containsKey(appPkg)) {
        grouped[appPkg] = [t];
      } else if (!grouped[appPkg]!.any((existing) => existing.name == t.name)) {
        grouped[appPkg]!.add(t);
      }
    }

    // Canonicalize apps list and merge
    final canonicalApps = apps.map((a) => AIEngine.canonicalExtensionId(a)).toSet();
    final Set<String> allPkgs = {...canonicalApps, ...grouped.keys}
      ..removeWhere((p) => p == selfPkg || p == mcpPkg);

    // Also verify whether each proposal in mesh_proposals.json is installed via native package manager
    for (final p in proposals) {
      final pkg = _proposalPackage(p);
      if (pkg.isNotEmpty) {
        final canon = AIEngine.canonicalExtensionId(pkg);
        if (!allPkgs.contains(canon)) {
          final isInst = await engine.isPackageInstalled(pkg);
          if (isInst) {
            allPkgs.add(canon);
          }
        }
      }
    }

    // Ensure Speech Services appears in Connected Extensions when detected
    final speechCanon = AIEngine.canonicalExtensionId(_speechPackageId);
    if (engine.isSpeechAvailable && !allPkgs.contains(speechCanon)) {
      allPkgs.add(speechCanon);
    }

    // Exclude discovered M3x Mesh apps that expose 0 tools, while keeping
    // apps with registered tools and Speech Services when installed.
    allPkgs.removeWhere((pkg) {
      if (_isSpeechPackage(pkg)) return false;
      final pkgTools = grouped[pkg];
      return pkgTools == null || pkgTools.isEmpty;
    });

    // 3. Dynamically resolve human-readable app labels via Android PackageManager
    final Map<String, String> labels = {};
    for (final pkg in allPkgs) {
      try {
        final label = await engine.meshClient.getAppLabel(pkg);
        if (label != null && label.trim().isNotEmpty) {
          labels[pkg] = label.trim();
        }
      } catch (_) {}
    }

    if (mounted) {
      setState(() {
        _allProposals = proposals;
        _connectedPackages = allPkgs.toList();
        _groupedTools = grouped;
        _appLabels = labels;
        _isLoading = false;
      });
    }
  }

  Future<void> _openStoreOrRepo(
    String pkg,
    String? fallbackUrl, {
    String? githubUrl,
    bool tryMarket = true,
  }) async {
    final engine = Provider.of<AIEngine>(context, listen: false);
    final canon = AIEngine.canonicalExtensionId(pkg);
    final String appVersion =
        engine.promptEngine.appInfo['version']?.toString().toLowerCase() ?? '';
    final bool isGitHubFlavor = appVersion.contains('-github');
    final bool isFDroidFlavor = appVersion.contains('-fdroid');
    final String? trimmedGitHub =
        (githubUrl != null && githubUrl.trim().isNotEmpty)
            ? githubUrl.trim()
            : null;
    final String? trimmedUrl =
        (fallbackUrl != null && fallbackUrl.trim().isNotEmpty)
            ? fallbackUrl.trim()
            : null;

    if (isGitHubFlavor) {
      final String? targetUrl = trimmedGitHub ?? trimmedUrl;
      if (targetUrl != null) {
        try {
          await launchUrl(
            Uri.parse(targetUrl),
            mode: LaunchMode.externalApplication,
          );
          return;
        } catch (_) {}
      }
    }

    if (isFDroidFlavor) {
      if (tryMarket) {
        try {
          final launched = await launchUrl(
            Uri.parse('market://details?id=$canon'),
            mode: LaunchMode.externalApplication,
          );
          if (launched) return;
        } catch (_) {}
      }
      final String? targetUrl = trimmedGitHub ?? trimmedUrl;
      if (targetUrl != null) {
        try {
          await launchUrl(
            Uri.parse(targetUrl),
            mode: LaunchMode.externalApplication,
          );
          return;
        } catch (_) {}
      }
    }

    if (tryMarket) {
      final marketUri = Uri.parse('market://details?id=$canon');
      try {
        final launched = await launchUrl(
          marketUri,
          mode: LaunchMode.externalApplication,
        );
        if (launched) return;
      } catch (_) {}
    }

    if (trimmedUrl == null) return;
    try {
      await launchUrl(
        Uri.parse(trimmedUrl),
        mode: LaunchMode.externalApplication,
      );
    } catch (_) {}
  }

  void _showExtensionDetails(
    BuildContext context,
    String pkg,
    List<M3xTool> tools,
    bool isEnabled, {
    String? customTitle,
    IconData? customIcon,
  }) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final engine = Provider.of<AIEngine>(context, listen: false);

    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      backgroundColor: scheme.surface,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(28)),
      ),
      builder: (bottomSheetContext) {
        return DraggableScrollableSheet(
          expand: false,
          initialChildSize: 0.65,
          minChildSize: 0.4,
          maxChildSize: 0.9,
          builder: (context, scrollController) {
            return Column(
              children: [
                const SizedBox(height: 12),
                Container(
                  width: 36,
                  height: 4,
                  decoration: BoxDecoration(
                    color: scheme.onSurfaceVariant.withValues(alpha: 0.4),
                    borderRadius: BorderRadius.circular(2),
                  ),
                ),
                Padding(
                  padding: const EdgeInsets.fromLTRB(24, 20, 24, 12),
                  child: Row(
                    children: [
                      Container(
                        width: 48,
                        height: 48,
                        decoration: BoxDecoration(
                          color: scheme.primaryContainer,
                          borderRadius: BorderRadius.circular(16),
                        ),
                        child: Icon(
                          customIcon ??
                              _resolveIcon(_findProposal(pkg)?['icon']?.toString()),
                          color: scheme.onPrimaryContainer,
                          size: 26,
                        ),
                      ),
                      const SizedBox(width: 16),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              customTitle ?? _formatPackageTitle(pkg),
                              style: theme.textTheme.titleMedium?.copyWith(
                                fontWeight: FontWeight.bold,
                              ),
                            ),
                            Text(
                              pkg,
                              style: theme.textTheme.bodySmall?.copyWith(
                                color: scheme.onSurfaceVariant,
                              ),
                            ),
                          ],
                        ),
                      ),
                      Container(
                        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                        decoration: BoxDecoration(
                          color: isEnabled ? scheme.primaryContainer : scheme.surfaceContainerHighest,
                          borderRadius: BorderRadius.circular(12),
                        ),
                        child: Text(
                          isEnabled
                              ? engine.dict.value("extension_active")
                              : engine.dict.value("extension_disabled"),
                          style: theme.textTheme.labelSmall?.copyWith(
                            color: isEnabled ? scheme.onPrimaryContainer : scheme.onSurfaceVariant,
                            fontWeight: FontWeight.bold,
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
                const Divider(height: 1),
                Expanded(
                  child: ListView(
                    controller: scrollController,
                    padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 16),
                    children: [
                      if (_isSpeechPackage(pkg) &&
                          (engine.isSpeechAvailable ||
                              _connectedPackages.contains(AIEngine.canonicalExtensionId(pkg)))) ...[
                        Padding(
                          padding: const EdgeInsets.only(bottom: 16),
                          child: FilledButton.tonalIcon(
                            key: const ValueKey<String>('open_speech_services_sheet_btn'),
                            onPressed: () {
                              HapticFeedback.lightImpact();
                              engine.openSpeechServicesApp();
                            },
                            icon: const Icon(Icons.open_in_new_rounded),
                            label: Text(engine.dict.value('voice_open_speech_services')),
                          ),
                        ),
                      ],
                      Padding(
                        padding: const EdgeInsets.only(bottom: 12),
                        child: Text(
                          "${engine.dict.value("tools_count")} (${tools.length})",
                          style: theme.textTheme.titleSmall?.copyWith(
                            color: scheme.primary,
                            fontWeight: FontWeight.bold,
                          ),
                        ),
                      ),
                      if (tools.isEmpty)
                        Padding(
                          padding: const EdgeInsets.all(24.0),
                          child: Center(
                            child: Text(
                              engine.dict.value("no_tool_schemas"),
                              style: TextStyle(color: scheme.onSurfaceVariant),
                            ),
                          ),
                        )
                      else
                        ...tools.map((tool) {
                          final props = (tool.parameters['properties'] is Map)
                              ? (tool.parameters['properties'] as Map)
                              : const {};
                          final reqList = (tool.parameters['required'] is List)
                              ? (tool.parameters['required'] as List)
                              : const [];

                          return Container(
                            margin: const EdgeInsets.only(bottom: 12),
                            decoration: BoxDecoration(
                              color: scheme.surfaceContainerLow,
                              borderRadius: BorderRadius.circular(16),
                              border: Border.all(color: scheme.outlineVariant.withValues(alpha: 0.5)),
                            ),
                            padding: const EdgeInsets.all(16),
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Row(
                                  children: [
                                    Icon(Icons.build_circle_rounded, size: 20, color: scheme.primary),
                                    const SizedBox(width: 8),
                                    Expanded(
                                      child: Text(
                                        tool.name,
                                        style: theme.textTheme.titleSmall?.copyWith(
                                          fontWeight: FontWeight.bold,
                                          fontFamily: 'monospace',
                                        ),
                                      ),
                                    ),
                                    Container(
                                      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
                                      decoration: BoxDecoration(
                                        color: scheme.secondaryContainer,
                                        borderRadius: BorderRadius.circular(8),
                                      ),
                                      child: Text(
                                        engine.dict.value("tool_live"),
                                        style: theme.textTheme.labelSmall?.copyWith(
                                          color: scheme.onSecondaryContainer,
                                          fontSize: 10,
                                        ),
                                      ),
                                    ),
                                  ],
                                ),
                                if (tool.description.isNotEmpty) ...[
                                  const SizedBox(height: 6),
                                  Text(
                                    tool.description,
                                    style: theme.textTheme.bodyMedium?.copyWith(
                                      color: scheme.onSurfaceVariant,
                                    ),
                                  ),
                                ],
                                const SizedBox(height: 12),
                                Text(
                                  engine.dict.value("parameters_schema"),
                                  style: theme.textTheme.labelSmall?.copyWith(
                                    fontWeight: FontWeight.bold,
                                    color: scheme.onSurfaceVariant,
                                  ),
                                ),
                                const SizedBox(height: 6),
                                if (props.isEmpty)
                                  Text(
                                    engine.dict.value("no_parameters"),
                                    style: theme.textTheme.bodySmall?.copyWith(
                                      color: scheme.onSurfaceVariant,
                                      fontStyle: FontStyle.italic,
                                    ),
                                  )
                                else
                                  Container(
                                    width: double.infinity,
                                    padding: const EdgeInsets.all(10),
                                    decoration: BoxDecoration(
                                      color: scheme.surfaceContainerHigh,
                                      borderRadius: BorderRadius.circular(10),
                                    ),
                                    child: Column(
                                      crossAxisAlignment: CrossAxisAlignment.start,
                                      children: props.entries.map((entry) {
                                        final propName = entry.key.toString();
                                        final propDetails = entry.value is Map ? entry.value as Map : {};
                                        final propType = propDetails['type']?.toString() ?? 'any';
                                        final propDesc = propDetails['description']?.toString() ?? '';
                                        final isReq = reqList.contains(propName);

                                        return Padding(
                                          padding: const EdgeInsets.symmetric(vertical: 4),
                                          child: Row(
                                            crossAxisAlignment: CrossAxisAlignment.start,
                                            children: [
                                              Text(
                                                propName,
                                                style: theme.textTheme.bodySmall?.copyWith(
                                                  fontWeight: FontWeight.bold,
                                                  fontFamily: 'monospace',
                                                  color: scheme.primary,
                                                ),
                                              ),
                                              const SizedBox(width: 6),
                                              Text(
                                                "($propType)",
                                                style: theme.textTheme.bodySmall?.copyWith(
                                                  color: scheme.onSurfaceVariant,
                                                  fontSize: 11,
                                                ),
                                              ),
                                              if (isReq) ...[
                                                const SizedBox(width: 4),
                                                Text(
                                                  "*",
                                                  style: TextStyle(
                                                    color: scheme.error,
                                                    fontWeight: FontWeight.bold,
                                                  ),
                                                ),
                                              ],
                                              if (propDesc.isNotEmpty) ...[
                                                const SizedBox(width: 8),
                                                Expanded(
                                                  child: Text(
                                                    propDesc,
                                                    style: theme.textTheme.bodySmall?.copyWith(
                                                      color: scheme.onSurfaceVariant,
                                                    ),
                                                  ),
                                                ),
                                              ],
                                            ],
                                          ),
                                        );
                                      }).toList(),
                                    ),
                                  ),
                              ],
                            ),
                          );
                        }),
                    ],
                  ),
                ),
              ],
            );
          },
        );
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    return PopScope(
      canPop: true,
      child: LayoutBuilder(
        builder: (context, constraints) {
          final cards = Cards(context: context);
          return Consumer<AIEngine>(
            builder: (context, engine, child) {
              final scheme = Theme.of(context).colorScheme;

              // Filter proposals: SKIP any proposal whose package is already connected
              final uninstalledProposals = _allProposals.where((p) {
                final pkg = _proposalPackage(p);
                if (pkg.isEmpty) return false;
                final canon = AIEngine.canonicalExtensionId(pkg);
                return !_connectedPackages.contains(canon) && !_groupedTools.containsKey(canon);
              }).toList();

              final Widget? leadingWidget = widget.embedded
                  ? null
                  : Padding(
                      padding: const EdgeInsets.only(left: 5),
                      child: IconButton(
                        tooltip:
                            MaterialLocalizations.of(context).backButtonTooltip,
                        onPressed:
                            widget.onBack ?? () => Navigator.pop(context),
                        icon: const Icon(Icons.arrow_back_rounded),
                      ),
                    );

              final offlineBuiltInModules = InternalToolsService.modules
                  .where((m) => !m.requiresInternet)
                  .toList(growable: false);
              final onlineBuiltInModules = InternalToolsService.modules
                  .where((m) => m.requiresInternet)
                  .toList(growable: false);

              final List<Widget> appBarActions = [
                IconButton(
                  onPressed: _isLoading ? null : _refreshExtensions,
                  tooltip: _t(engine, "refresh", "Refresh"),
                  icon: const Icon(Icons.refresh_rounded),
                ),
              ];

              return Scaffold(
                backgroundColor: widget.embedded ? Colors.transparent : null,
                body: CustomScrollView(
                  slivers: [
                    if (widget.embedded)
                      SliverAppBar(
                        surfaceTintColor: Colors.transparent,
                        backgroundColor: Colors.transparent,
                        automaticallyImplyLeading: false,
                        toolbarHeight: 56,
                        title: Text(
                          engine.dict.value("extensions"),
                          style: Theme.of(context)
                              .textTheme
                              .titleLarge
                              ?.copyWith(fontWeight: FontWeight.w600),
                        ),
                        actions: appBarActions,
                        pinned: true,
                      )
                    else
                      SliverAppBar.large(
                        surfaceTintColor: Colors.transparent,
                        automaticallyImplyLeading: false,
                        leading: leadingWidget,
                        title: Text(engine.dict.value("extensions")),
                        actions: appBarActions,
                        pinned: true,
                      ),
                    SliverToBoxAdapter(
                      child: PaiosMotionBlur(
                        child: M3xAdaptiveContentFrame(
                          maxWidth: 880,
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                            // Section 1: Agentic Mesh
                            Category.settings(
                              title: _t(
                                engine,
                                "settings_agentic_mesh",
                                "Agentic Mesh",
                              ),
                              context: context,
                            ),
                            cards.cardGroup([
                              CardContents.turn(
                                title: engine.dict.value("enable_mesh"),
                                subtitle: engine.dict.value("enable_mesh_desc"),
                                action: () {
                                  setState(() {
                                    engine.enableMesh = !engine.enableMesh;
                                  });
                                  engine.saveSettings();
                                },
                                switcher: (val) {
                                  setState(() {
                                    engine.enableMesh = val;
                                  });
                                  engine.saveSettings();
                                },
                                value: engine.enableMesh,
                              ),
                              CardContents.turn(
                                title: engine.dict.value("allow_all_extensions"),
                                subtitle: engine.dict.value("allow_all_extensions_desc"),
                                action: () async {
                                  final newVal = !engine.allowAllNewExtensions;
                                  await engine.setAllowAllNewExtensions(newVal);
                                  setState(() {});
                                },
                                switcher: (val) async {
                                  await engine.setAllowAllNewExtensions(val);
                                  setState(() {});
                                },
                                value: engine.allowAllNewExtensions,
                              ),
                            ]),

                            // Section 2a: Built-in Offline Tools
                            Category.settings(
                              title: _t(
                                engine,
                                "extensions_builtin_offline",
                                "Built-in Offline Tools",
                              ),
                              context: context,
                            ),
                            Padding(
                              padding: const EdgeInsets.fromLTRB(20, 0, 20, 8),
                              child: Text(
                                engine.dict.value("built_in_extensions_desc"),
                                style: TextStyle(
                                  color: scheme.onSurfaceVariant,
                                  fontSize: 13,
                                  height: 1.35,
                                ),
                              ),
                            ),
                            cards.cardGroup(
                              offlineBuiltInModules
                                  .map(
                                    (mod) => _buildInternalModuleTile(
                                      context,
                                      engine,
                                      scheme,
                                      mod,
                                    ),
                                  )
                                  .toList(),
                            ),

                            // Section 2b: Online Lookup Tools
                            Category.settings(
                              title: _t(
                                engine,
                                "extensions_builtin_online",
                                "Online Lookup Tools",
                              ),
                              context: context,
                            ),
                            cards.cardGroup(
                              onlineBuiltInModules
                                  .map(
                                    (mod) => _buildInternalModuleTile(
                                      context,
                                      engine,
                                      scheme,
                                      mod,
                                    ),
                                  )
                                  .toList(),
                            ),

                            // Section 2c: Remote MCP Servers (Online)
                            Category.settings(
                              title: engine.dict.value("mcp_servers_section"),
                              context: context,
                            ),
                            cards.cardGroup([
                              ...engine.mcpServers.map(
                                (server) => _buildMcpServerTile(
                                  context,
                                  engine,
                                  scheme,
                                  server,
                                ),
                              ),
                              CardContents.tapIcon(
                                title: engine.dict.value("mcp_add_server"),
                                subtitle:
                                    engine.dict.value("mcp_add_server_desc"),
                                action: () => _openAddMcpServerPage(context),
                                icon: Icons.add_circle_outline_rounded,
                                color: scheme.onPrimaryContainer,
                                colorBG: scheme.primaryContainer,
                              ),
                            ]),
                            text.infoShort(
                              title: engine.dict.value("mcp_online_note"),
                              subtitle: "",
                              action: () {},
                              context: context,
                            ),

                            // Section 3: Connected Extensions
                            Category.settings(
                              title: engine.dict.value("connected_extensions"),
                              context: context,
                            ),
                            if (_isLoading)
                              cards.cardGroup([
                                Padding(
                                  padding: const EdgeInsets.all(24.0),
                                  child: Center(
                                    child: CircularProgressIndicator(),
                                  ),
                                ),
                              ])
                            else if (_connectedPackages.isEmpty)
                              cards.cardGroup([
                                CardContents.static(
                                  title: engine.dict.value("no_connected_extensions"),
                                  subtitle: engine.dict.value("no_connected_extensions_desc"),
                                ),
                              ])
                            else
                              Opacity(
                                opacity: engine.enableMesh ? 1.0 : 0.48,
                                child: cards.cardGroup(
                                  _connectedPackages.map((pkg) {
                                    final tools = _groupedTools[pkg] ?? [];
                                    final isEnabled = engine.isExtensionEnabled(pkg);
                                    final title = _formatPackageTitle(pkg);
                                    final iconData = _resolveIcon(
                                      _findProposal(pkg)?['icon']?.toString(),
                                    );

                                    return MergeSemantics(
                                      child: InkWell(
                                        onTap: () => _showExtensionDetails(context, pkg, tools, isEnabled),
                                        child: Padding(
                                        padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 12),
                                        child: Row(
                                          children: [
                                            Container(
                                              width: 40,
                                              height: 40,
                                              decoration: BoxDecoration(
                                                color: isEnabled ? scheme.primaryContainer : scheme.surfaceContainerHighest,
                                                borderRadius: BorderRadius.circular(12),
                                              ),
                                              child: Icon(
                                                iconData,
                                                color: isEnabled ? scheme.onPrimaryContainer : scheme.onSurfaceVariant,
                                                size: 22,
                                              ),
                                            ),
                                            const SizedBox(width: 14),
                                            Expanded(
                                              child: Column(
                                                crossAxisAlignment: CrossAxisAlignment.start,
                                                children: [
                                                  Text(
                                                    title,
                                                    style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 16),
                                                  ),
                                                  const SizedBox(height: 2),
                                                  Text(
                                                    "${tools.length} ${tools.length == 1 ? engine.dict.value("tool_singular") : engine.dict.value("tool_plural")} • $pkg",
                                                    style: TextStyle(
                                                      color: scheme.onSurfaceVariant,
                                                      fontSize: 13,
                                                    ),
                                                  ),
                                                ],
                                              ),
                                            ),
                                            if (_isSpeechPackage(pkg) &&
                                                (engine.isSpeechAvailable ||
                                                    _connectedPackages.contains(AIEngine.canonicalExtensionId(pkg))))
                                              IconButton(
                                                key: const ValueKey<String>('open_speech_services_card_btn'),
                                                icon: const Icon(Icons.open_in_new_rounded),
                                                tooltip: engine.dict.value("voice_open_speech_services"),
                                                onPressed: () {
                                                  HapticFeedback.lightImpact();
                                                  engine.openSpeechServicesApp();
                                                },
                                              ),
                                            Switch(
                                              value: isEnabled,
                                              onChanged: (val) async {
                                                await engine.setExtensionEnabled(pkg, val);
                                                setState(() {});
                                              },
                                            ),
                                          ],
                                        ),
                                      ),
                                      ),
                                    );
                                  }).toList(),
                                ),
                              ),

                            // Section 3: Works with PAIOS
                            if (uninstalledProposals.isNotEmpty) ...[
                              Category.settings(
                                title: engine.dict.value("works_with_paios"),
                                context: context,
                              ),
                              cards.cardGroup(
                                uninstalledProposals.map((proposal) {
                                  final name = proposal['name']?.toString() ?? '';
                                  final desc = proposal['description']?.toString() ?? '';
                                  final pkg = _proposalPackage(proposal);
                                  final status = proposal['status']?.toString() ?? 'Proposal';
                                  final iconName = proposal['icon']?.toString();
                                  final iconData = _resolveIcon(iconName);
                                  final isAvailable = status.toLowerCase() == 'available';

                                  return InkWell(
                                    onTap: () => _openStoreOrRepo(
                                      pkg,
                                      proposal['url']?.toString(),
                                      githubUrl: proposal['githubUrl']?.toString(),
                                      tryMarket: isAvailable,
                                    ),
                                    child: Padding(
                                      padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 14),
                                      child: Row(
                                        crossAxisAlignment: CrossAxisAlignment.start,
                                        children: [
                                          Container(
                                            width: 40,
                                            height: 40,
                                            decoration: BoxDecoration(
                                              color: isAvailable ? scheme.secondaryContainer : scheme.surfaceContainerHighest,
                                              borderRadius: BorderRadius.circular(12),
                                            ),
                                            child: Icon(
                                              iconData,
                                              color: isAvailable ? scheme.onSecondaryContainer : scheme.onSurfaceVariant,
                                              size: 22,
                                            ),
                                          ),
                                          const SizedBox(width: 14),
                                          Expanded(
                                            child: Column(
                                              crossAxisAlignment: CrossAxisAlignment.start,
                                              children: [
                                                Row(
                                                  children: [
                                                    Expanded(
                                                      child: Text(
                                                        name,
                                                        style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 16),
                                                      ),
                                                    ),
                                                    Container(
                                                      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
                                                      decoration: BoxDecoration(
                                                        color: isAvailable ? scheme.primaryContainer : scheme.surfaceContainerHigh,
                                                        borderRadius: BorderRadius.circular(8),
                                                      ),
                                                      child: Text(
                                                        status,
                                                        style: TextStyle(
                                                          color: isAvailable ? scheme.onPrimaryContainer : scheme.onSurfaceVariant,
                                                          fontSize: 11,
                                                          fontWeight: FontWeight.bold,
                                                        ),
                                                      ),
                                                    ),
                                                  ],
                                                ),
                                                const SizedBox(height: 4),
                                                Text(
                                                  desc,
                                                  style: TextStyle(
                                                    color: scheme.onSurfaceVariant,
                                                    fontSize: 13,
                                                  ),
                                                ),
                                                const SizedBox(height: 4),
                                                Row(
                                                  children: [
                                                    Text(
                                                      pkg,
                                                      style: TextStyle(
                                                        color: scheme.outline,
                                                        fontSize: 11,
                                                        fontFamily: 'monospace',
                                                      ),
                                                    ),
                                                    const Spacer(),
                                                    Icon(
                                                      Icons.open_in_new_rounded,
                                                      size: 16,
                                                      color: scheme.primary,
                                                    ),
                                                  ],
                                                ),
                                              ],
                                            ),
                                          ),
                                        ],
                                      ),
                                    ),
                                  );
                                }).toList(),
                              ),
                            ],

                            const SizedBox(height: 32),
                            Padding(
                              padding: const EdgeInsets.symmetric(horizontal: 24.0),
                              child: Text(
                                engine.dict.value("extensions_ipc_footer"),
                                style: TextStyle(
                                  color: scheme.onSurfaceVariant.withValues(alpha: 0.7),
                                  fontSize: 12,
                                  height: 1.4,
                                ),
                                textAlign: TextAlign.center,
                              ),
                            ),
                            const SizedBox(height: 40),
                          ],
                        ),
                      ),
                    ),
                  ),
                  ],
                ),
              );
            },
          );
        },
      ),
    );
  }
}

class _AddMcpServerPage extends StatefulWidget {
  final McpServerConfig? existingServer;

  const _AddMcpServerPage({this.existingServer});

  @override
  State<_AddMcpServerPage> createState() => _AddMcpServerPageState();
}

class _AddMcpServerPageState extends State<_AddMcpServerPage> {
  static const List<({String label, String url})> _presets = [
    (label: 'You.com', url: 'https://api.you.com/mcp/free'),
    (label: 'PromptQuorum', url: 'https://www.promptquorum.com/api/mcp'),
    (label: 'DeepWiki', url: 'https://mcp.deepwiki.com/mcp'),
  ];

  final TextEditingController _urlController = TextEditingController();
  final TextEditingController _nameController = TextEditingController();
  final TextEditingController _tokenController = TextEditingController();
  final TextEditingController _apiKeyNameController = TextEditingController();
  final TextEditingController _apiKeyValueController = TextEditingController();
  final TextEditingController _oauthClientIdController =
      TextEditingController();
  final TextEditingController _oauthAuthUrlController = TextEditingController();
  final TextEditingController _oauthTokenUrlController =
      TextEditingController();
  final TextEditingController _oauthScopeController = TextEditingController();

  McpAuthType _authType = McpAuthType.none;
  McpApiKeyLocation _apiKeyLocation = McpApiKeyLocation.header;
  bool _isConnecting = false;
  bool _isAuthorizingOAuth = false;
  bool _obscureToken = true;
  bool _obscureApiKeyValue = true;
  bool _allowInsecureLanHttp = false;
  bool _hasUnsavedOAuthTokens = false;
  String _lastNormalizedUrl = '';
  String? _oauthEphemeralClientId;
  String? _oauthClientSecret;
  String? _oauthAccessToken;
  String? _oauthRefreshToken;
  DateTime? _oauthTokenExpiresAt;
  String? _errorMessage;

  bool get _isEditing => widget.existingServer != null;

  bool get _isBusy => _isConnecting || _isAuthorizingOAuth;

  bool get _isOAuthTokenExpired =>
      _oauthTokenExpiresAt != null &&
      !DateTime.now().isBefore(_oauthTokenExpiresAt!);

  bool get _hasOAuthRefreshToken =>
      _oauthRefreshToken != null && _oauthRefreshToken!.trim().isNotEmpty;

  bool get _isOAuthExpiredWithoutRefresh =>
      _oauthAccessToken != null &&
      _oauthAccessToken!.trim().isNotEmpty &&
      _isOAuthTokenExpired &&
      !_hasOAuthRefreshToken;

  bool get _hasOAuthToken =>
      _oauthAccessToken != null &&
      _oauthAccessToken!.trim().isNotEmpty &&
      (!_isOAuthTokenExpired || _hasOAuthRefreshToken);

  String? get _effectiveOAuthClientId {
    final manual = _oauthClientIdController.text.trim();
    if (manual.isNotEmpty) return manual;
    final ephemeral = _oauthEphemeralClientId?.trim();
    return (ephemeral != null && ephemeral.isNotEmpty) ? ephemeral : null;
  }

  String _t(AIEngine engine, String key, String fallback) {
    return engine.dict.tryValue(key) ?? fallback;
  }

  @override
  void initState() {
    super.initState();
    final existing = widget.existingServer;
    if (existing != null) {
      _nameController.text = existing.name;
      _urlController.text = existing.url;
      _lastNormalizedUrl = _normalizePresetUrl(existing.url);
      _authType = existing.authType;
      _allowInsecureLanHttp = existing.allowInsecureLanHttp;
      if (existing.bearerToken != null) {
        _tokenController.text = existing.bearerToken!;
      }
      if (existing.apiKeyName != null) {
        _apiKeyNameController.text = existing.apiKeyName!;
      }
      if (existing.apiKeyValue != null) {
        _apiKeyValueController.text = existing.apiKeyValue!;
      }
      _apiKeyLocation = existing.apiKeyLocation;
      if (existing.oauthClientId != null &&
          existing.oauthClientId!.trim().isNotEmpty) {
        if (McpOAuthService.isEphemeralLoopbackClientId(
          existing.oauthClientId,
        )) {
          _oauthEphemeralClientId = existing.oauthClientId!.trim();
        } else {
          _oauthClientIdController.text = existing.oauthClientId!.trim();
        }
      }
      _oauthClientSecret = existing.oauthClientSecret;
      if (existing.oauthAuthorizationEndpoint != null) {
        _oauthAuthUrlController.text = existing.oauthAuthorizationEndpoint!;
      }
      if (existing.oauthTokenEndpoint != null) {
        _oauthTokenUrlController.text = existing.oauthTokenEndpoint!;
      }
      if (existing.oauthScope != null) {
        _oauthScopeController.text = existing.oauthScope!;
      }
      _oauthAccessToken = existing.oauthAccessToken;
      _oauthRefreshToken = existing.oauthRefreshToken;
      _oauthTokenExpiresAt = existing.oauthTokenExpiresAt;
    }
  }

  void _clearOAuthStateForUrlChange() {
    _oauthAccessToken = null;
    _oauthRefreshToken = null;
    _oauthTokenExpiresAt = null;
    _oauthClientSecret = null;
    _oauthEphemeralClientId = null;
    _hasUnsavedOAuthTokens = false;
    _allowInsecureLanHttp = false;
    _oauthClientIdController.clear();
    _oauthAuthUrlController.clear();
    _oauthTokenUrlController.clear();
    _oauthScopeController.clear();
  }

  String? _validateAuthTransportSecurity(
    AIEngine engine,
    String trimmedUrl,
    McpAuthType authType,
  ) {
    if (!McpClientService.isInsecureAuthUrl(
      trimmedUrl,
      authType,
      allowPrivateLan: _allowInsecureLanHttp,
    )) {
      return null;
    }
    final host = Uri.tryParse(trimmedUrl)?.host ?? '';
    if (McpClientService.isPrivateLanHost(host)) {
      return engine.dict.value("mcp_insecure_http_lan_error");
    }
    return engine.dict.value("mcp_insecure_http_public_error");
  }

  Future<void> _confirmDiscardUnsavedOAuth(AIEngine engine) async {
    final discard = await showDialog<bool>(
      context: context,
      builder: (dialogContext) {
        final scheme = Theme.of(dialogContext).colorScheme;
        return AlertDialog(
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(24),
          ),
          title: Text(engine.dict.value("mcp_oauth_discard_title")),
          content: Text(engine.dict.value("mcp_oauth_discard_desc")),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(dialogContext).pop(false),
              child: Text(engine.dict.value("mcp_cancel")),
            ),
            FilledButton(
              style: FilledButton.styleFrom(
                backgroundColor: scheme.error,
                foregroundColor: scheme.onError,
              ),
              onPressed: () => Navigator.of(dialogContext).pop(true),
              child: Text(engine.dict.value("mcp_oauth_discard_action")),
            ),
          ],
        );
      },
    );
    if (discard == true && mounted) {
      setState(() => _hasUnsavedOAuthTokens = false);
      Navigator.of(context).pop();
    }
  }

  @override
  void dispose() {
    _urlController.dispose();
    _nameController.dispose();
    _tokenController.dispose();
    _apiKeyNameController.dispose();
    _apiKeyValueController.dispose();
    _oauthClientIdController.dispose();
    _oauthAuthUrlController.dispose();
    _oauthTokenUrlController.dispose();
    _oauthScopeController.dispose();
    super.dispose();
  }

  static String _normalizePresetUrl(String raw) {
    final trimmed = raw.trim();
    if (trimmed.isEmpty) return '';
    final uri = Uri.tryParse(trimmed);
    if (uri != null && uri.hasScheme && uri.host.isNotEmpty) {
      final normalized = uri
          .replace(
            scheme: uri.scheme.toLowerCase(),
            host: uri.host.toLowerCase(),
          )
          .toString();
      return normalized.replaceFirst(RegExp(r'/+$'), '');
    }
    return trimmed.toLowerCase().replaceFirst(RegExp(r'/+$'), '');
  }

  bool _isValidHttpUrl(String raw) {
    final trimmed = raw.trim();
    if (trimmed.isEmpty) return false;
    final uri = Uri.tryParse(trimmed);
    if (uri == null) return false;
    final scheme = uri.scheme.toLowerCase();
    return (scheme == 'http' || scheme == 'https') && uri.host.isNotEmpty;
  }

  InputDecoration _fieldDecoration(
    ColorScheme scheme, {
    String? labelText,
    required String hintText,
    Widget? suffixIcon,
  }) {
    return InputDecoration(
      labelText: labelText,
      hintText: hintText,
      filled: true,
      fillColor: scheme.surfaceContainer,
      border: OutlineInputBorder(
        borderRadius: BorderRadius.circular(15),
        borderSide: BorderSide.none,
      ),
      enabledBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(15),
        borderSide: BorderSide(
          color: scheme.outlineVariant.withValues(alpha: 0.5),
        ),
      ),
      focusedBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(15),
        borderSide: BorderSide(color: scheme.primary, width: 2),
      ),
      suffixIcon: suffixIcon,
    );
  }

  Future<bool> _startOAuthFlow(AIEngine engine) async {
    final trimmedUrl = _urlController.text.trim();
    if (!_isValidHttpUrl(trimmedUrl)) {
      setState(() {
        _errorMessage = engine.dict.value("mcp_server_url_invalid");
      });
      return false;
    }

    final securityError = _validateAuthTransportSecurity(
      engine,
      trimmedUrl,
      McpAuthType.oauth,
    );
    if (securityError != null) {
      setState(() {
        _errorMessage = securityError;
      });
      return false;
    }

    if (kIsWeb) {
      setState(() {
        _errorMessage = _t(
          engine,
          "mcp_oauth_web_unsupported",
          "Browser OAuth sign-in is not supported on web.",
        );
      });
      return false;
    }

    setState(() {
      _isAuthorizingOAuth = true;
      _errorMessage = null;
    });

    try {
      final trimmedClientId = _oauthClientIdController.text.trim();
      final trimmedAuthUrl = _oauthAuthUrlController.text.trim();
      final trimmedTokenUrl = _oauthTokenUrlController.text.trim();
      final trimmedScope = _oauthScopeController.text.trim();

      final result = await McpOAuthService.authorize(
        mcpUrl: trimmedUrl,
        clientId: trimmedClientId.isEmpty ? null : trimmedClientId,
        clientSecret: _oauthClientSecret,
        authorizationEndpoint: trimmedAuthUrl.isEmpty ? null : trimmedAuthUrl,
        tokenEndpoint: trimmedTokenUrl.isEmpty ? null : trimmedTokenUrl,
        scope: trimmedScope.isEmpty ? null : trimmedScope,
      );

      if (!mounted) return false;
      HapticFeedback.mediumImpact();

      final returnedClientId = result.clientId?.trim();
      final isEphemeral = result.isEphemeralClient ||
          McpOAuthService.isEphemeralLoopbackClientId(returnedClientId);

      setState(() {
        _isAuthorizingOAuth = false;
        _authType = McpAuthType.oauth;
        _oauthAccessToken = result.accessToken;
        _oauthRefreshToken = result.refreshToken;
        _oauthTokenExpiresAt = result.expiresAt;
        if (returnedClientId != null && returnedClientId.isNotEmpty) {
          if (isEphemeral) {
            _oauthEphemeralClientId = returnedClientId;
          } else {
            _oauthEphemeralClientId = null;
            _oauthClientIdController.text = returnedClientId;
          }
        }
        _oauthClientSecret = result.clientSecret ?? _oauthClientSecret;
        if (result.authorizationEndpoint.trim().isNotEmpty) {
          _oauthAuthUrlController.text = result.authorizationEndpoint.trim();
        }
        if (result.tokenEndpoint.trim().isNotEmpty) {
          _oauthTokenUrlController.text = result.tokenEndpoint.trim();
        }
        if (result.scope != null && result.scope!.trim().isNotEmpty) {
          _oauthScopeController.text = result.scope!.trim();
        }
      });

      if (_isEditing) {
        final existing = widget.existingServer!;
        final trimmedName = _nameController.text.trim();
        final effectiveClientId = _effectiveOAuthClientId;
        final updatedAuthUrl = _oauthAuthUrlController.text.trim();
        final updatedTokenUrl = _oauthTokenUrlController.text.trim();
        final updatedScope = _oauthScopeController.text.trim();
        final updated = McpServerConfig(
          id: existing.id,
          name: trimmedName.isEmpty ? existing.name : trimmedName,
          url: trimmedUrl,
          authType: McpAuthType.oauth,
          bearerToken: null,
          apiKeyName: null,
          apiKeyValue: null,
          apiKeyLocation: _apiKeyLocation,
          oauthClientId: effectiveClientId,
          oauthClientSecret: _oauthClientSecret,
          oauthAuthorizationEndpoint:
              updatedAuthUrl.isNotEmpty ? updatedAuthUrl : null,
          oauthTokenEndpoint:
              updatedTokenUrl.isNotEmpty ? updatedTokenUrl : null,
          oauthScope: updatedScope.isNotEmpty ? updatedScope : null,
          oauthAccessToken: _oauthAccessToken,
          oauthRefreshToken: _oauthRefreshToken,
          oauthTokenExpiresAt: _oauthTokenExpiresAt,
          allowInsecureLanHttp: _allowInsecureLanHttp,
          enabled: existing.enabled,
          description: existing.description,
          tools: existing.tools,
          lastSyncedAt: existing.lastSyncedAt,
          lastError: null,
        );
        await engine.updateMcpServer(updated, rediscover: false);
        if (mounted) {
          setState(() => _hasUnsavedOAuthTokens = false);
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(
              content: Text(engine.dict.value("mcp_oauth_saved")),
              duration: const Duration(seconds: 2),
            ),
          );
        }
      } else {
        setState(() => _hasUnsavedOAuthTokens = true);
      }

      return true;
    } on McpOAuthException catch (e) {
      if (!mounted) return false;
      setState(() {
        _isAuthorizingOAuth = false;
        _errorMessage = e.message;
      });
      return false;
    } catch (e) {
      if (!mounted) return false;
      setState(() {
        _isAuthorizingOAuth = false;
        _errorMessage = e.toString();
      });
      return false;
    }
  }

  Future<void> _submit(AIEngine engine) async {
    final trimmedUrl = _urlController.text.trim();
    if (!_isValidHttpUrl(trimmedUrl)) {
      setState(() {
        _errorMessage = engine.dict.value("mcp_server_url_invalid");
      });
      return;
    }

    final securityError = _validateAuthTransportSecurity(
      engine,
      trimmedUrl,
      _authType,
    );
    if (securityError != null) {
      setState(() {
        _errorMessage = securityError;
      });
      return;
    }

    final trimmedApiKeyName = _apiKeyNameController.text.trim();
    final trimmedApiKeyValue = _apiKeyValueController.text.trim();
    if (_authType == McpAuthType.apiKey &&
        (trimmedApiKeyName.isEmpty || trimmedApiKeyValue.isEmpty)) {
      setState(() {
        _errorMessage = _t(
          engine,
          "mcp_api_key_required",
          "Please enter both API key name and value.",
        );
      });
      return;
    }

    if (_authType == McpAuthType.oauth && !_hasOAuthToken) {
      final authorized = await _startOAuthFlow(engine);
      if (!authorized || !mounted) return;
    }

    final trimmedName = _nameController.text.trim();
    final trimmedToken = _tokenController.text.trim();
    final effectiveClientId = _effectiveOAuthClientId;
    final trimmedAuthUrl = _oauthAuthUrlController.text.trim();
    final trimmedTokenUrl = _oauthTokenUrlController.text.trim();
    final trimmedScope = _oauthScopeController.text.trim();

    setState(() {
      _isConnecting = true;
      _errorMessage = null;
    });

    try {
      final bearerToken =
          _authType == McpAuthType.bearer && trimmedToken.isNotEmpty
              ? trimmedToken
              : null;
      final apiKeyName =
          _authType == McpAuthType.apiKey && trimmedApiKeyName.isNotEmpty
              ? trimmedApiKeyName
              : null;
      final apiKeyValue =
          _authType == McpAuthType.apiKey && trimmedApiKeyValue.isNotEmpty
              ? trimmedApiKeyValue
              : null;
      final oauthClientId =
          _authType == McpAuthType.oauth ? effectiveClientId : null;
      final oauthClientSecret =
          _authType == McpAuthType.oauth ? _oauthClientSecret : null;
      final oauthAuthEndpoint =
          _authType == McpAuthType.oauth && trimmedAuthUrl.isNotEmpty
              ? trimmedAuthUrl
              : null;
      final oauthTokenEndpoint =
          _authType == McpAuthType.oauth && trimmedTokenUrl.isNotEmpty
              ? trimmedTokenUrl
              : null;
      final oauthScope =
          _authType == McpAuthType.oauth && trimmedScope.isNotEmpty
              ? trimmedScope
              : null;
      final oauthAccessToken =
          _authType == McpAuthType.oauth ? _oauthAccessToken : null;
      final oauthRefreshToken =
          _authType == McpAuthType.oauth ? _oauthRefreshToken : null;
      final oauthTokenExpiresAt =
          _authType == McpAuthType.oauth ? _oauthTokenExpiresAt : null;

      if (_isEditing) {
        final existing = widget.existingServer!;
        final updated = McpServerConfig(
          id: existing.id,
          name: trimmedName.isEmpty ? existing.name : trimmedName,
          url: trimmedUrl,
          authType: _authType,
          bearerToken: bearerToken,
          apiKeyName: apiKeyName,
          apiKeyValue: apiKeyValue,
          apiKeyLocation: _apiKeyLocation,
          oauthClientId: oauthClientId,
          oauthClientSecret: oauthClientSecret,
          oauthAuthorizationEndpoint: oauthAuthEndpoint,
          oauthTokenEndpoint: oauthTokenEndpoint,
          oauthScope: oauthScope,
          oauthAccessToken: oauthAccessToken,
          oauthRefreshToken: oauthRefreshToken,
          oauthTokenExpiresAt: oauthTokenExpiresAt,
          allowInsecureLanHttp: _allowInsecureLanHttp,
          enabled: existing.enabled,
          description: existing.description,
          tools: existing.tools,
          lastSyncedAt: existing.lastSyncedAt,
          lastError: null,
        );
        await engine.updateMcpServer(updated, rediscover: true);
      } else {
        await engine.addMcpServer(
          url: trimmedUrl,
          name: trimmedName.isEmpty ? null : trimmedName,
          authType: _authType,
          bearerToken: bearerToken,
          apiKeyName: apiKeyName,
          apiKeyValue: apiKeyValue,
          apiKeyLocation: _apiKeyLocation,
          oauthClientId: oauthClientId,
          oauthClientSecret: oauthClientSecret,
          oauthAuthorizationEndpoint: oauthAuthEndpoint,
          oauthTokenEndpoint: oauthTokenEndpoint,
          oauthScope: oauthScope,
          oauthAccessToken: oauthAccessToken,
          oauthRefreshToken: oauthRefreshToken,
          oauthTokenExpiresAt: oauthTokenExpiresAt,
        );
      }

      if (!mounted) return;
      _hasUnsavedOAuthTokens = false;
      HapticFeedback.mediumImpact();
      Navigator.of(context).pop();
    } on McpException catch (e) {
      if (!mounted) return;
      setState(() {
        _isConnecting = false;
        _errorMessage = e.message;
      });
    } on McpOAuthException catch (e) {
      if (!mounted) return;
      setState(() {
        _isConnecting = false;
        _errorMessage = e.message;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _isConnecting = false;
        _errorMessage = e.toString();
      });
    }
  }

  Widget _buildAuthTypeChip(
    McpAuthType type,
    String label,
    IconData icon,
  ) {
    final selected = _authType == type;
    return ChoiceChip(
      avatar: Icon(icon, size: 18),
      label: Text(label),
      selected: selected,
      onSelected: _isBusy
          ? null
          : (isSelected) {
              if (!isSelected) return;
              HapticFeedback.selectionClick();
              setState(() {
                _authType = type;
                _errorMessage = null;
              });
            },
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final isDark = theme.brightness == Brightness.dark;
    final successColor =
        isDark ? Colors.green.shade300 : Colors.green.shade700;

    return Consumer<AIEngine>(
      builder: (context, engine, _) {
        final existingUrls = engine.mcpServers
            .map((s) => _normalizePresetUrl(s.url))
            .toSet();
        final availablePresets = _isEditing
            ? const <({String label, String url})>[]
            : _presets
                .where(
                  (p) => !existingUrls.contains(_normalizePresetUrl(p.url)),
                )
                .toList(growable: false);
        final canSubmit =
            !_isBusy && _isValidHttpUrl(_urlController.text.trim());
        final pageTitle = _isEditing
            ? _t(engine, "mcp_edit_server", "Edit MCP Server")
            : engine.dict.value("mcp_add_server");
        final primaryActionLabel = _isConnecting
            ? engine.dict.value("mcp_connecting")
            : _isAuthorizingOAuth
                ? _t(engine, "mcp_oauth_signing_in", "Signing in...")
                : _isEditing
                    ? _t(engine, "mcp_save_changes", "Save & Reconnect")
                    : engine.dict.value("mcp_connect_discover");

        return PopScope(
          canPop: !_hasUnsavedOAuthTokens,
          onPopInvokedWithResult: (didPop, _) async {
            if (didPop) return;
            await _confirmDiscardUnsavedOAuth(engine);
          },
          child: Scaffold(
            body: CustomScrollView(
              slivers: [
                SliverAppBar.large(
                  surfaceTintColor: Colors.transparent,
                  pinned: true,
                  leading: Padding(
                    padding: const EdgeInsetsDirectional.only(start: 5),
                    child: IconButton(
                      tooltip:
                          MaterialLocalizations.of(context).backButtonTooltip,
                      icon: const Icon(Icons.arrow_back_rounded),
                      onPressed: _isBusy
                          ? null
                          : () {
                              if (_hasUnsavedOAuthTokens) {
                                _confirmDiscardUnsavedOAuth(engine);
                              } else {
                                Navigator.pop(context);
                              }
                            },
                    ),
                  ),
                title: Text(pageTitle),
                actions: [
                  IconButton(
                    tooltip: primaryActionLabel,
                    icon: _isBusy
                        ? const SizedBox(
                            width: 20,
                            height: 20,
                            child: CircularProgressIndicator(strokeWidth: 2),
                          )
                        : const Icon(Icons.check_rounded),
                    onPressed: canSubmit ? () => _submit(engine) : null,
                  ),
                ],
              ),
              SliverToBoxAdapter(
                child: M3xAdaptiveContentFrame(
                  maxWidth: 880,
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Category.settings(
                        title: engine.dict.tryValue("mcp_server_info") ??
                            "Server info",
                        context: context,
                      ),
                      Padding(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 15,
                          vertical: 4,
                        ),
                        child: TextField(
                          controller: _nameController,
                          enabled: !_isBusy,
                          decoration: _fieldDecoration(
                            scheme,
                            hintText: engine.dict.value("mcp_server_name_label"),
                          ),
                        ),
                      ),
                      const SizedBox(height: 4),
                      Padding(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 15,
                          vertical: 4,
                        ),
                        child: TextField(
                          controller: _urlController,
                          enabled: !_isBusy,
                          keyboardType: TextInputType.url,
                          autocorrect: false,
                          onChanged: (value) => setState(() {
                            final normalized = _normalizePresetUrl(value);
                            if (normalized != _lastNormalizedUrl) {
                              _lastNormalizedUrl = normalized;
                              _clearOAuthStateForUrlChange();
                            }
                            if (_errorMessage != null) {
                              _errorMessage = null;
                            }
                          }),
                          decoration: _fieldDecoration(
                            scheme,
                            hintText: engine.dict.value("mcp_server_url_hint"),
                            suffixIcon: _isBusy
                                ? const Padding(
                                    padding: EdgeInsets.all(14),
                                    child: SizedBox(
                                      width: 18,
                                      height: 18,
                                      child: CircularProgressIndicator(
                                        strokeWidth: 2,
                                      ),
                                    ),
                                  )
                                : (_urlController.text.isNotEmpty
                                    ? IconButton(
                                        icon: const Icon(Icons.clear_rounded),
                                        onPressed: () {
                                          setState(() {
                                            _urlController.clear();
                                            _lastNormalizedUrl = '';
                                            _clearOAuthStateForUrlChange();
                                            _errorMessage = null;
                                          });
                                        },
                                      )
                                    : null),
                          ),
                        ),
                      ),
                      if (availablePresets.isNotEmpty)
                        SingleChildScrollView(
                          scrollDirection: Axis.horizontal,
                          child: Padding(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 15,
                              vertical: 8,
                            ),
                            child: Wrap(
                              spacing: 8,
                              clipBehavior: Clip.none,
                              direction: Axis.horizontal,
                              children: availablePresets.map((preset) {
                                return ActionChip(
                                  avatar: const Icon(
                                    Icons.auto_awesome_rounded,
                                    size: 16,
                                  ),
                                  label: Text(preset.label),
                                  onPressed: _isBusy
                                      ? null
                                      : () {
                                          HapticFeedback.selectionClick();
                                          setState(() {
                                            _nameController.text = preset.label;
                                            _urlController.text = preset.url;
                                            _lastNormalizedUrl =
                                                _normalizePresetUrl(preset.url);
                                            _clearOAuthStateForUrlChange();
                                            _authType = McpAuthType.none;
                                            _errorMessage = null;
                                          });
                                        },
                                );
                              }).toList(),
                            ),
                          ),
                        ),
                      const SizedBox(height: 8),
                      text.infoShort(
                        title: engine.dict.value("mcp_online_note"),
                        subtitle: "",
                        action: () {},
                        context: context,
                      ),
                      Category.settings(
                        title: engine.dict.tryValue("mcp_auth_section") ??
                            "Authentication",
                        context: context,
                      ),
                      Padding(
                        padding: const EdgeInsets.fromLTRB(18, 0, 18, 6),
                        child: Text(
                          _t(engine, "mcp_auth_type_label", "Auth type"),
                          style: theme.textTheme.labelMedium?.copyWith(
                            color: scheme.onSurfaceVariant,
                          ),
                        ),
                      ),
                      Padding(
                        padding: const EdgeInsets.fromLTRB(15, 0, 15, 8),
                        child: Wrap(
                          spacing: 8,
                          runSpacing: 8,
                          children: [
                            _buildAuthTypeChip(
                              McpAuthType.none,
                              _t(engine, "mcp_auth_none", "None"),
                              Icons.lock_open_rounded,
                            ),
                            _buildAuthTypeChip(
                              McpAuthType.bearer,
                              _t(engine, "mcp_auth_bearer", "Bearer"),
                              Icons.vpn_key_rounded,
                            ),
                            _buildAuthTypeChip(
                              McpAuthType.apiKey,
                              _t(engine, "mcp_auth_api_key", "API Key"),
                              Icons.key_rounded,
                            ),
                            _buildAuthTypeChip(
                              McpAuthType.oauth,
                              _t(engine, "mcp_auth_oauth", "OAuth 2.0"),
                              Icons.verified_user_rounded,
                            ),
                          ],
                        ),
                      ),
                      if (_authType == McpAuthType.bearer)
                        Padding(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 15,
                            vertical: 4,
                          ),
                          child: TextField(
                            controller: _tokenController,
                            enabled: !_isBusy,
                            obscureText: _obscureToken,
                            autocorrect: false,
                            onChanged: (_) {
                              if (_errorMessage != null) {
                                setState(() => _errorMessage = null);
                              }
                            },
                            decoration: _fieldDecoration(
                              scheme,
                              labelText:
                                  engine.dict.value("mcp_server_token_label"),
                              hintText: engine.dict
                                      .tryValue("mcp_server_token_hint") ??
                                  engine.dict.value("mcp_server_token_label"),
                              suffixIcon: IconButton(
                                onPressed: _isBusy
                                    ? null
                                    : () => setState(
                                          () => _obscureToken = !_obscureToken,
                                        ),
                                icon: Icon(
                                  _obscureToken
                                      ? Icons.visibility_rounded
                                      : Icons.visibility_off_rounded,
                                ),
                              ),
                            ),
                          ),
                        ),
                      if (_authType == McpAuthType.apiKey) ...[
                        Padding(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 15,
                            vertical: 4,
                          ),
                          child: TextField(
                            controller: _apiKeyNameController,
                            enabled: !_isBusy,
                            autocorrect: false,
                            onChanged: (_) {
                              if (_errorMessage != null) {
                                setState(() => _errorMessage = null);
                              }
                            },
                            decoration: _fieldDecoration(
                              scheme,
                              labelText: _t(
                                engine,
                                "mcp_api_key_name_label",
                                "Key name",
                              ),
                              hintText: _t(
                                engine,
                                "mcp_api_key_name_hint",
                                "e.g. X-API-Key or api-key",
                              ),
                            ),
                          ),
                        ),
                        const SizedBox(height: 4),
                        Padding(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 15,
                            vertical: 4,
                          ),
                          child: TextField(
                            controller: _apiKeyValueController,
                            enabled: !_isBusy,
                            obscureText: _obscureApiKeyValue,
                            autocorrect: false,
                            onChanged: (_) {
                              if (_errorMessage != null) {
                                setState(() => _errorMessage = null);
                              }
                            },
                            decoration: _fieldDecoration(
                              scheme,
                              labelText: _t(
                                engine,
                                "mcp_api_key_value_label",
                                "Key value",
                              ),
                              hintText: _t(
                                engine,
                                "mcp_api_key_value_hint",
                                "Enter API key",
                              ),
                              suffixIcon: IconButton(
                                onPressed: _isBusy
                                    ? null
                                    : () => setState(
                                          () => _obscureApiKeyValue =
                                              !_obscureApiKeyValue,
                                        ),
                                icon: Icon(
                                  _obscureApiKeyValue
                                      ? Icons.visibility_rounded
                                      : Icons.visibility_off_rounded,
                                ),
                              ),
                            ),
                          ),
                        ),
                        Padding(
                          padding: const EdgeInsets.fromLTRB(18, 10, 18, 6),
                          child: Text(
                            _t(engine, "mcp_api_key_add_to_label", "Add to"),
                            style: theme.textTheme.labelMedium?.copyWith(
                              color: scheme.onSurfaceVariant,
                            ),
                          ),
                        ),
                        Padding(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 15,
                            vertical: 2,
                          ),
                          child: SizedBox(
                            width: double.infinity,
                            child: SegmentedButton<McpApiKeyLocation>(
                              segments: [
                                ButtonSegment<McpApiKeyLocation>(
                                  value: McpApiKeyLocation.header,
                                  icon: const Icon(Icons.http_rounded, size: 18),
                                  label: Text(
                                    _t(
                                      engine,
                                      "mcp_api_key_add_to_header",
                                      "Header",
                                    ),
                                  ),
                                ),
                                ButtonSegment<McpApiKeyLocation>(
                                  value: McpApiKeyLocation.query,
                                  icon: const Icon(Icons.link_rounded, size: 18),
                                  label: Text(
                                    _t(
                                      engine,
                                      "mcp_api_key_add_to_query",
                                      "Query Params",
                                    ),
                                  ),
                                ),
                              ],
                              selected: <McpApiKeyLocation>{_apiKeyLocation},
                              onSelectionChanged: _isBusy
                                  ? null
                                  : (selection) {
                                      HapticFeedback.selectionClick();
                                      setState(() {
                                        _apiKeyLocation = selection.first;
                                        _errorMessage = null;
                                      });
                                    },
                            ),
                          ),
                        ),
                      ],
                      if (_authType == McpAuthType.oauth)
                        Padding(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 15,
                            vertical: 4,
                          ),
                          child: Container(
                            decoration: BoxDecoration(
                              color: scheme.surfaceContainerLow,
                              borderRadius: BorderRadius.circular(16),
                              border: Border.all(
                                color: scheme.outlineVariant
                                    .withValues(alpha: 0.5),
                              ),
                            ),
                            padding: const EdgeInsets.all(14),
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(
                                  _t(
                                    engine,
                                    "mcp_oauth_desc",
                                    "Sign in through your browser using OAuth 2.0.",
                                  ),
                                  style: theme.textTheme.bodySmall?.copyWith(
                                    color: scheme.onSurfaceVariant,
                                    height: 1.35,
                                  ),
                                ),
                                const SizedBox(height: 10),
                                Row(
                                  children: [
                                    Icon(
                                      _hasOAuthToken
                                          ? Icons.check_circle_rounded
                                          : _isOAuthExpiredWithoutRefresh
                                              ? Icons.warning_amber_rounded
                                              : Icons.info_outline_rounded,
                                      size: 18,
                                      color: _hasOAuthToken
                                          ? successColor
                                          : _isOAuthExpiredWithoutRefresh
                                              ? scheme.error
                                              : scheme.onSurfaceVariant,
                                    ),
                                    const SizedBox(width: 8),
                                    Expanded(
                                      child: Text(
                                        _hasOAuthToken
                                            ? _t(
                                                engine,
                                                "mcp_oauth_connected",
                                                "Signed in",
                                              )
                                            : _isOAuthExpiredWithoutRefresh
                                                ? engine.dict.value(
                                                    "mcp_oauth_expired_reauth",
                                                  )
                                                : _t(
                                                    engine,
                                                    "mcp_oauth_not_connected",
                                                    "Not signed in",
                                                  ),
                                        style: theme.textTheme.bodyMedium
                                            ?.copyWith(
                                          color: _hasOAuthToken
                                              ? successColor
                                              : _isOAuthExpiredWithoutRefresh
                                                  ? scheme.error
                                                  : scheme.onSurfaceVariant,
                                          fontWeight: (_hasOAuthToken ||
                                                  _isOAuthExpiredWithoutRefresh)
                                              ? FontWeight.w600
                                              : FontWeight.normal,
                                        ),
                                      ),
                                    ),
                                  ],
                                ),
                                if (_hasUnsavedOAuthTokens) ...[
                                  const SizedBox(height: 10),
                                  Container(
                                    padding: const EdgeInsets.all(10),
                                    decoration: BoxDecoration(
                                      color: scheme.tertiaryContainer,
                                      borderRadius: BorderRadius.circular(12),
                                    ),
                                    child: Row(
                                      crossAxisAlignment:
                                          CrossAxisAlignment.start,
                                      children: [
                                        Icon(
                                          Icons.save_outlined,
                                          size: 18,
                                          color: scheme.onTertiaryContainer,
                                        ),
                                        const SizedBox(width: 8),
                                        Expanded(
                                          child: Text(
                                            engine.dict.value(
                                              "mcp_oauth_unsaved_banner",
                                            ),
                                            style: theme.textTheme.bodySmall
                                                ?.copyWith(
                                              color: scheme.onTertiaryContainer,
                                            ),
                                          ),
                                        ),
                                      ],
                                    ),
                                  ),
                                ],
                                const SizedBox(height: 12),
                                SizedBox(
                                  width: double.infinity,
                                  child: FilledButton.tonalIcon(
                                    onPressed: _isBusy
                                        ? null
                                        : () => _startOAuthFlow(engine),
                                    icon: _isAuthorizingOAuth
                                        ? const SizedBox(
                                            width: 16,
                                            height: 16,
                                            child: CircularProgressIndicator(
                                              strokeWidth: 2,
                                            ),
                                          )
                                        : const Icon(
                                            Icons.login_rounded,
                                            size: 18,
                                          ),
                                    label: Text(
                                      _isAuthorizingOAuth
                                          ? _t(
                                              engine,
                                              "mcp_oauth_signing_in",
                                              "Signing in...",
                                            )
                                          : (_hasOAuthToken ||
                                                  _isOAuthExpiredWithoutRefresh)
                                              ? _t(
                                                  engine,
                                                  "mcp_oauth_reauthenticate",
                                                  "Re-authenticate",
                                                )
                                              : _t(
                                                  engine,
                                                  "mcp_oauth_sign_in",
                                                  "Sign in with Browser",
                                                ),
                                    ),
                                  ),
                                ),
                                const SizedBox(height: 4),
                                Theme(
                                  data: theme.copyWith(
                                    dividerColor: Colors.transparent,
                                  ),
                                  child: ExpansionTile(
                                    tilePadding: EdgeInsets.zero,
                                    childrenPadding:
                                        const EdgeInsets.only(top: 8),
                                    title: Text(
                                      _t(
                                        engine,
                                        "mcp_oauth_advanced",
                                        "Advanced OAuth settings",
                                      ),
                                      style:
                                          theme.textTheme.labelLarge?.copyWith(
                                        color: scheme.onSurfaceVariant,
                                      ),
                                    ),
                                    children: [
                                      TextField(
                                        controller: _oauthClientIdController,
                                        enabled: !_isBusy,
                                        autocorrect: false,
                                        decoration: _fieldDecoration(
                                          scheme,
                                          labelText: _t(
                                            engine,
                                            "mcp_oauth_client_id_label",
                                            "Client ID (optional)",
                                          ),
                                          hintText: _t(
                                            engine,
                                            "mcp_oauth_client_id_label",
                                            "Client ID (optional)",
                                          ),
                                        ),
                                      ),
                                      const SizedBox(height: 8),
                                      TextField(
                                        controller: _oauthAuthUrlController,
                                        enabled: !_isBusy,
                                        keyboardType: TextInputType.url,
                                        autocorrect: false,
                                        decoration: _fieldDecoration(
                                          scheme,
                                          labelText: _t(
                                            engine,
                                            "mcp_oauth_auth_url_label",
                                            "Authorization URL (optional)",
                                          ),
                                          hintText: _t(
                                            engine,
                                            "mcp_oauth_auth_url_label",
                                            "Authorization URL (optional)",
                                          ),
                                        ),
                                      ),
                                      const SizedBox(height: 8),
                                      TextField(
                                        controller: _oauthTokenUrlController,
                                        enabled: !_isBusy,
                                        keyboardType: TextInputType.url,
                                        autocorrect: false,
                                        decoration: _fieldDecoration(
                                          scheme,
                                          labelText: _t(
                                            engine,
                                            "mcp_oauth_token_url_label",
                                            "Token URL (optional)",
                                          ),
                                          hintText: _t(
                                            engine,
                                            "mcp_oauth_token_url_label",
                                            "Token URL (optional)",
                                          ),
                                        ),
                                      ),
                                      const SizedBox(height: 8),
                                      TextField(
                                        controller: _oauthScopeController,
                                        enabled: !_isBusy,
                                        autocorrect: false,
                                        decoration: _fieldDecoration(
                                          scheme,
                                          labelText: _t(
                                            engine,
                                            "mcp_oauth_scope_label",
                                            "Scope (optional)",
                                          ),
                                          hintText: _t(
                                            engine,
                                            "mcp_oauth_scope_label",
                                            "Scope (optional)",
                                          ),
                                        ),
                                      ),
                                    ],
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ),
                      if (_authType != McpAuthType.none &&
                          McpClientService.isInsecureAuthUrl(
                            _urlController.text.trim(),
                            _authType,
                            allowPrivateLan: false,
                          ) &&
                          McpClientService.isPrivateLanHost(
                            Uri.tryParse(_urlController.text.trim())?.host ??
                                '',
                          ))
                        Padding(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 15,
                            vertical: 4,
                          ),
                          child: Container(
                            decoration: BoxDecoration(
                              color: scheme.surfaceContainerLow,
                              borderRadius: BorderRadius.circular(16),
                              border: Border.all(
                                color: scheme.outlineVariant
                                    .withValues(alpha: 0.5),
                              ),
                            ),
                            child: SwitchListTile(
                              value: _allowInsecureLanHttp,
                              onChanged: _isBusy
                                  ? null
                                  : (val) => setState(() {
                                        _allowInsecureLanHttp = val;
                                        _errorMessage = null;
                                      }),
                              title: Text(
                                engine.dict.value("mcp_allow_lan_http_title"),
                              ),
                              subtitle: Text(
                                engine.dict.value("mcp_allow_lan_http_desc"),
                              ),
                            ),
                          ),
                        ),
                      if (_errorMessage != null)
                        Padding(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 15,
                            vertical: 8,
                          ),
                          child: Container(
                            padding: const EdgeInsets.all(12),
                            decoration: BoxDecoration(
                              color: scheme.errorContainer,
                              borderRadius: BorderRadius.circular(14),
                            ),
                            child: Row(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Icon(
                                  Icons.error_outline_rounded,
                                  size: 18,
                                  color: scheme.onErrorContainer,
                                ),
                                const SizedBox(width: 8),
                                Expanded(
                                  child: Text(
                                    _errorMessage!,
                                    style: theme.textTheme.bodySmall?.copyWith(
                                      color: scheme.onErrorContainer,
                                    ),
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ),
                      Padding(
                        padding: const EdgeInsets.fromLTRB(15, 16, 15, 32),
                        child: SizedBox(
                          width: double.infinity,
                          child: FilledButton.icon(
                            style: FilledButton.styleFrom(
                              padding: const EdgeInsets.symmetric(vertical: 14),
                            ),
                            onPressed: canSubmit ? () => _submit(engine) : null,
                            icon: _isBusy
                                ? SizedBox(
                                    width: 18,
                                    height: 18,
                                    child: CircularProgressIndicator(
                                      strokeWidth: 2,
                                      color: scheme.onPrimary,
                                    ),
                                  )
                                : const Icon(Icons.hub_rounded, size: 20),
                            label: Text(primaryActionLabel),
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
      },
    );
  }
}

class _McpServerDetailsSheet extends StatefulWidget {
  final String serverId;

  const _McpServerDetailsSheet({required this.serverId});

  @override
  State<_McpServerDetailsSheet> createState() => _McpServerDetailsSheetState();
}

class _McpServerDetailsSheetState extends State<_McpServerDetailsSheet> {
  final TextEditingController _descController = TextEditingController();
  bool _initializedDesc = false;
  bool _isRefreshing = false;
  bool _isSavingDesc = false;
  bool _isRegeneratingDesc = false;
  bool _isRemoving = false;
  String? _actionError;

  @override
  void dispose() {
    _descController.dispose();
    super.dispose();
  }

  String _t(AIEngine engine, String key, String fallback) {
    return engine.dict.tryValue(key) ?? fallback;
  }

  void _openEditServer(McpServerConfig server) {
    HapticFeedback.lightImpact();
    final navigator = Navigator.of(context);
    navigator.pop();
    navigator.push(
      MaterialPageRoute<void>(
        builder: (_) => _AddMcpServerPage(existingServer: server),
      ),
    );
  }

  Widget? _buildAuthBadge(
    BuildContext context,
    AIEngine engine,
    McpServerConfig server,
  ) {
    if (server.authType == McpAuthType.none) return null;
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;

    late final IconData icon;
    late final String label;
    Color bgColor = scheme.secondaryContainer;
    Color fgColor = scheme.onSecondaryContainer;
    switch (server.authType) {
      case McpAuthType.bearer:
        icon = Icons.vpn_key_rounded;
        label = _t(engine, "mcp_auth_bearer", "Bearer");
        break;
      case McpAuthType.apiKey:
        icon = Icons.key_rounded;
        final keyName = server.apiKeyName?.trim() ?? '';
        final baseLabel = _t(engine, "mcp_auth_api_key", "API Key");
        label = keyName.isNotEmpty ? "$baseLabel ($keyName)" : baseLabel;
        break;
      case McpAuthType.oauth:
        if (server.hasValidOAuthToken) {
          icon = Icons.verified_user_rounded;
          label = _t(engine, "mcp_auth_oauth", "OAuth 2.0");
        } else if (server.isOAuthTokenExpired && !server.hasOAuthRefreshToken) {
          icon = Icons.warning_amber_rounded;
          bgColor = scheme.errorContainer;
          fgColor = scheme.onErrorContainer;
          label = engine.dict.value("mcp_oauth_expired_reauth");
        } else {
          icon = Icons.gpp_maybe_rounded;
          bgColor = scheme.errorContainer;
          fgColor = scheme.onErrorContainer;
          label = engine.dict.value("mcp_oauth_not_connected");
        }
        break;
      case McpAuthType.none:
        return null;
    }

    return Container(
      margin: const EdgeInsets.only(top: 6),
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
      decoration: BoxDecoration(
        color: bgColor,
        borderRadius: BorderRadius.circular(8),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(
            icon,
            size: 13,
            color: fgColor,
          ),
          const SizedBox(width: 5),
          Flexible(
            child: Text(
              label,
              overflow: TextOverflow.ellipsis,
              style: theme.textTheme.labelSmall?.copyWith(
                color: fgColor,
                fontWeight: FontWeight.w600,
              ),
            ),
          ),
        ],
      ),
    );
  }

  McpServerConfig? _findServer(AIEngine engine) {
    for (final s in engine.mcpServers) {
      if (s.id == widget.serverId) return s;
    }
    return null;
  }

  String _formatSyncTime(DateTime? dt, AIEngine engine) {
    if (dt == null) return engine.dict.value("mcp_never_synced");
    final local = dt.toLocal();
    String pad2(int n) => n.toString().padLeft(2, '0');
    return "${local.year}-${pad2(local.month)}-${pad2(local.day)} "
        "${pad2(local.hour)}:${pad2(local.minute)}";
  }

  Future<void> _saveDescription(AIEngine engine, String serverId) async {
    setState(() {
      _isSavingDesc = true;
      _actionError = null;
    });
    try {
      await engine.updateMcpServerDescription(
        serverId,
        _descController.text.trim(),
      );
      if (!mounted) return;
      HapticFeedback.lightImpact();
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(engine.dict.value("saved")),
          duration: const Duration(seconds: 2),
        ),
      );
    } catch (e) {
      if (!mounted) return;
      setState(() => _actionError = e.toString());
    } finally {
      if (mounted) setState(() => _isSavingDesc = false);
    }
  }

  Future<void> _regenerateDescription(AIEngine engine, String serverId) async {
    setState(() {
      _isRegeneratingDesc = true;
      _actionError = null;
    });
    try {
      final updated = await engine.regenerateMcpServerDescription(serverId);
      if (!mounted) return;
      _descController.text = updated.description;
      HapticFeedback.lightImpact();
    } on McpException catch (e) {
      if (!mounted) return;
      setState(() => _actionError = e.message);
    } catch (e) {
      if (!mounted) return;
      setState(() => _actionError = e.toString());
    } finally {
      if (mounted) setState(() => _isRegeneratingDesc = false);
    }
  }

  Future<void> _refreshTools(AIEngine engine, String serverId) async {
    setState(() {
      _isRefreshing = true;
      _actionError = null;
    });
    try {
      final updated = await engine.refreshMcpServer(serverId);
      if (!mounted) return;
      if (_descController.text.trim().isEmpty &&
          updated.description.trim().isNotEmpty) {
        _descController.text = updated.description;
      }
      HapticFeedback.lightImpact();
    } on McpException catch (e) {
      if (!mounted) return;
      setState(() => _actionError = e.message);
    } catch (e) {
      if (!mounted) return;
      setState(() => _actionError = e.toString());
    } finally {
      if (mounted) setState(() => _isRefreshing = false);
    }
  }

  Future<void> _confirmAndRemove(AIEngine engine, McpServerConfig server) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) {
        final scheme = Theme.of(dialogContext).colorScheme;
        return AlertDialog(
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(24),
          ),
          title: Text(engine.dict.value("mcp_remove_server_confirm_title")),
          content: Text(engine.dict.value("mcp_remove_server_confirm_desc")),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(dialogContext).pop(false),
              child: Text(engine.dict.value("mcp_cancel")),
            ),
            FilledButton(
              style: FilledButton.styleFrom(
                backgroundColor: scheme.error,
                foregroundColor: scheme.onError,
              ),
              onPressed: () => Navigator.of(dialogContext).pop(true),
              child: Text(engine.dict.value("mcp_remove_server")),
            ),
          ],
        );
      },
    );

    if (confirmed != true || !mounted) return;

    setState(() => _isRemoving = true);
    try {
      await engine.removeMcpServer(server.id);
      if (!mounted) return;
      HapticFeedback.mediumImpact();
      Navigator.of(context).pop();
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _isRemoving = false;
        _actionError = e.toString();
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;

    return Consumer<AIEngine>(
      builder: (context, engine, _) {
        final server = _findServer(engine);
        if (server == null) {
          return const SizedBox.shrink();
        }

        if (!_initializedDesc) {
          _descController.text = server.description;
          _initializedDesc = true;
        }

        final hasError =
            server.lastError != null && server.lastError!.trim().isNotEmpty;

        return DraggableScrollableSheet(
          expand: false,
          initialChildSize: 0.72,
          minChildSize: 0.45,
          maxChildSize: 0.92,
          builder: (context, scrollController) {
            return Column(
              children: [
                const SizedBox(height: 12),
                Container(
                  width: 36,
                  height: 4,
                  decoration: BoxDecoration(
                    color: scheme.onSurfaceVariant.withValues(alpha: 0.4),
                    borderRadius: BorderRadius.circular(2),
                  ),
                ),
                Padding(
                  padding: const EdgeInsets.fromLTRB(24, 20, 24, 12),
                  child: Row(
                    children: [
                      Container(
                        width: 48,
                        height: 48,
                        decoration: BoxDecoration(
                          color: scheme.primaryContainer,
                          borderRadius: BorderRadius.circular(16),
                        ),
                        child: Icon(
                          Icons.hub_rounded,
                          color: scheme.onPrimaryContainer,
                          size: 26,
                        ),
                      ),
                      const SizedBox(width: 16),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              server.name,
                              style: theme.textTheme.titleMedium?.copyWith(
                                fontWeight: FontWeight.bold,
                              ),
                              overflow: TextOverflow.ellipsis,
                            ),
                            Text(
                              server.url,
                              style: theme.textTheme.bodySmall?.copyWith(
                                color: scheme.onSurfaceVariant,
                              ),
                              overflow: TextOverflow.ellipsis,
                            ),
                            const SizedBox(height: 2),
                            Text(
                              "${engine.dict.value("mcp_last_synced")}: "
                              "${_formatSyncTime(server.lastSyncedAt, engine)}",
                              style: theme.textTheme.labelSmall?.copyWith(
                                color: scheme.outline,
                              ),
                            ),
                            if (_buildAuthBadge(context, engine, server)
                                case final authBadge?)
                              authBadge,
                          ],
                        ),
                      ),
                      const SizedBox(width: 8),
                      Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 10,
                          vertical: 4,
                        ),
                        decoration: BoxDecoration(
                          color: server.enabled
                              ? scheme.primaryContainer
                              : scheme.surfaceContainerHighest,
                          borderRadius: BorderRadius.circular(12),
                        ),
                        child: Text(
                          server.enabled
                              ? engine.dict.value("extension_active")
                              : engine.dict.value("extension_disabled"),
                          style: theme.textTheme.labelSmall?.copyWith(
                            color: server.enabled
                                ? scheme.onPrimaryContainer
                                : scheme.onSurfaceVariant,
                            fontWeight: FontWeight.bold,
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
                const Divider(height: 1),
                Expanded(
                  child: ListView(
                    controller: scrollController,
                    padding: const EdgeInsets.symmetric(
                      horizontal: 20,
                      vertical: 16,
                    ),
                    children: [
                      if (hasError || _actionError != null) ...[
                        Container(
                          margin: const EdgeInsets.only(bottom: 16),
                          padding: const EdgeInsets.all(12),
                          decoration: BoxDecoration(
                            color: scheme.errorContainer,
                            borderRadius: BorderRadius.circular(14),
                          ),
                          child: Row(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Icon(
                                Icons.error_outline_rounded,
                                size: 20,
                                color: scheme.onErrorContainer,
                              ),
                              const SizedBox(width: 10),
                              Expanded(
                                child: Text(
                                  _actionError ?? server.lastError!,
                                  style: theme.textTheme.bodySmall?.copyWith(
                                    color: scheme.onErrorContainer,
                                  ),
                                ),
                              ),
                            ],
                          ),
                        ),
                      ],
                      Text(
                        engine.dict.value("mcp_summary_label"),
                        style: theme.textTheme.titleSmall?.copyWith(
                          color: scheme.primary,
                          fontWeight: FontWeight.bold,
                        ),
                      ),
                      const SizedBox(height: 8),
                      TextField(
                        controller: _descController,
                        minLines: 2,
                        maxLines: 3,
                        decoration: InputDecoration(
                          hintText: engine.dict.value("mcp_summary_hint"),
                          filled: true,
                          fillColor: scheme.surfaceContainerLow,
                          border: OutlineInputBorder(
                            borderRadius: BorderRadius.circular(14),
                          ),
                        ),
                      ),
                      const SizedBox(height: 10),
                      Wrap(
                        spacing: 8,
                        runSpacing: 8,
                        children: [
                          FilledButton.tonalIcon(
                            onPressed: _isSavingDesc || _isRegeneratingDesc
                                ? null
                                : () => _saveDescription(engine, server.id),
                            icon: _isSavingDesc
                                ? const SizedBox(
                                    width: 16,
                                    height: 16,
                                    child: CircularProgressIndicator(
                                      strokeWidth: 2,
                                    ),
                                  )
                                : const Icon(Icons.check_rounded, size: 18),
                            label: Text(engine.dict.value("save")),
                          ),
                          OutlinedButton.icon(
                            onPressed: _isSavingDesc || _isRegeneratingDesc
                                ? null
                                : () =>
                                    _regenerateDescription(engine, server.id),
                            icon: _isRegeneratingDesc
                                ? const SizedBox(
                                    width: 16,
                                    height: 16,
                                    child: CircularProgressIndicator(
                                      strokeWidth: 2,
                                    ),
                                  )
                                : const Icon(
                                    Icons.auto_awesome_rounded,
                                    size: 18,
                                  ),
                            label: Text(
                              engine.dict.value("mcp_regenerate_summary"),
                            ),
                          ),
                          FilledButton.tonalIcon(
                            onPressed: _isRefreshing
                                ? null
                                : () => _refreshTools(engine, server.id),
                            icon: _isRefreshing
                                ? const SizedBox(
                                    width: 16,
                                    height: 16,
                                    child: CircularProgressIndicator(
                                      strokeWidth: 2,
                                    ),
                                  )
                                : const Icon(Icons.refresh_rounded, size: 18),
                            label: Text(
                              _isRefreshing
                                  ? engine.dict.value("mcp_refreshing")
                                  : engine.dict.value("mcp_refresh_tools"),
                            ),
                          ),
                          OutlinedButton.icon(
                            onPressed: _isRefreshing || _isRemoving
                                ? null
                                : () => _openEditServer(server),
                            icon: const Icon(Icons.edit_rounded, size: 18),
                            label: Text(
                              _t(engine, "mcp_edit_server", "Edit MCP Server"),
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 20),
                      Padding(
                        padding: const EdgeInsets.only(bottom: 10),
                        child: Text(
                          "${engine.dict.value("tools_count")} "
                          "(${server.enabledTools.length}/${server.tools.length})",
                          style: theme.textTheme.titleSmall?.copyWith(
                            color: scheme.primary,
                            fontWeight: FontWeight.bold,
                          ),
                        ),
                      ),
                      if (server.tools.isEmpty)
                        Padding(
                          padding: const EdgeInsets.all(24.0),
                          child: Center(
                            child: Text(
                              engine.dict.value("mcp_no_tools_discovered"),
                              style: TextStyle(color: scheme.onSurfaceVariant),
                              textAlign: TextAlign.center,
                            ),
                          ),
                        )
                      else
                        ...server.tools.map((tool) {
                          final subtitleText = tool.description.trim().isNotEmpty
                              ? tool.description.trim()
                              : tool.title.trim();
                          return Container(
                            margin: const EdgeInsets.only(bottom: 10),
                            decoration: BoxDecoration(
                              color: scheme.surfaceContainerLow,
                              borderRadius: BorderRadius.circular(16),
                              border: Border.all(
                                color:
                                    scheme.outlineVariant.withValues(alpha: 0.5),
                              ),
                            ),
                            child: SwitchListTile(
                              contentPadding: const EdgeInsets.symmetric(
                                horizontal: 16,
                                vertical: 4,
                              ),
                              shape: RoundedRectangleBorder(
                                borderRadius: BorderRadius.circular(16),
                              ),
                              title: Text(
                                tool.name,
                                style: theme.textTheme.titleSmall?.copyWith(
                                  fontWeight: FontWeight.bold,
                                  fontFamily: 'monospace',
                                ),
                              ),
                              subtitle: subtitleText.isNotEmpty
                                  ? Text(
                                      subtitleText,
                                      maxLines: 3,
                                      overflow: TextOverflow.ellipsis,
                                      style: theme.textTheme.bodySmall?.copyWith(
                                        color: scheme.onSurfaceVariant,
                                      ),
                                    )
                                  : null,
                              value: tool.enabled,
                              onChanged: (val) async {
                                HapticFeedback.selectionClick();
                                await engine.toggleMcpServerTool(
                                  server.id,
                                  tool.name,
                                  val,
                                );
                              },
                            ),
                          );
                        }),
                      const SizedBox(height: 16),
                      OutlinedButton.icon(
                        style: OutlinedButton.styleFrom(
                          foregroundColor: scheme.error,
                          side: BorderSide(color: scheme.error),
                          padding: const EdgeInsets.symmetric(vertical: 14),
                        ),
                        onPressed: _isRemoving
                            ? null
                            : () => _confirmAndRemove(engine, server),
                        icon: _isRemoving
                            ? SizedBox(
                                width: 16,
                                height: 16,
                                child: CircularProgressIndicator(
                                  strokeWidth: 2,
                                  color: scheme.error,
                                ),
                              )
                            : const Icon(Icons.delete_outline_rounded),
                        label: Text(engine.dict.value("mcp_remove_server")),
                      ),
                      const SizedBox(height: 24),
                    ],
                  ),
                ),
              ],
            );
          },
        );
      },
    );
  }
}

class _SearxngInstancePickerSheet extends StatefulWidget {
  const _SearxngInstancePickerSheet();

  @override
  State<_SearxngInstancePickerSheet> createState() =>
      _SearxngInstancePickerSheetState();
}

class _SearxngInstancePickerSheetState
    extends State<_SearxngInstancePickerSheet> {
  final TextEditingController _customUrlController = TextEditingController();
  bool _initializedUrl = false;
  bool _isSavingCustom = false;
  bool _isTestingCustom = false;
  ({bool ok, int latencyMs, int resultCount, String? error})? _customTestResult;

  @override
  void dispose() {
    _customUrlController.dispose();
    super.dispose();
  }

  Future<void> _selectAuto(AIEngine engine) async {
    HapticFeedback.selectionClick();
    await engine.setSearxngInstanceUrl('');
    await engine.setExtensionEnabled(
      InternalToolsService.moduleSearch,
      false,
    );
    if (!mounted) return;
    setState(() {
      _customUrlController.clear();
      _customTestResult = null;
    });
  }

  Future<void> _testCustomUrl(AIEngine engine) async {
    final url = _customUrlController.text.trim();
    if (url.isEmpty) return;
    HapticFeedback.lightImpact();
    setState(() {
      _isTestingCustom = true;
      _customTestResult = null;
    });
    try {
      final res = await engine.internalToolsService.testSearxngInstance(url);
      if (!mounted) return;
      setState(() {
        _customTestResult = res;
        _isTestingCustom = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _customTestResult = (
          ok: false,
          latencyMs: 0,
          resultCount: 0,
          error: e.toString(),
        );
        _isTestingCustom = false;
      });
    }
  }

  Future<void> _saveCustomUrl(AIEngine engine) async {
    final url = _customUrlController.text.trim();
    if (url.isEmpty) return;
    setState(() => _isSavingCustom = true);
    try {
      await engine.setSearxngInstanceUrl(url);
      await engine.setExtensionEnabled(
        InternalToolsService.moduleSearch,
        true,
      );
      if (!mounted) return;
      HapticFeedback.lightImpact();
      setState(() => _isSavingCustom = false);
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(engine.dict.value('saved')),
          duration: const Duration(seconds: 2),
        ),
      );
    } catch (_) {
      if (!mounted) return;
      setState(() => _isSavingCustom = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final isDark = theme.brightness == Brightness.dark;
    final successBg = isDark
        ? Colors.green.shade900.withValues(alpha: 0.45)
        : Colors.green.shade50;
    final successFg = isDark ? Colors.green.shade200 : Colors.green.shade800;

    return Consumer<AIEngine>(
      builder: (context, engine, _) {
        if (!_initializedUrl) {
          _customUrlController.text = engine.searxngInstanceUrl;
          _initializedUrl = true;
        }

        final currentUrl = engine.searxngInstanceUrl.trim();
        final keyboardInset = MediaQuery.of(context).viewInsets.bottom;

        return Padding(
          padding: EdgeInsets.only(bottom: keyboardInset),
          child: SafeArea(
            top: false,
            child: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  const SizedBox(height: 12),
                  Container(
                    width: 36,
                    height: 4,
                    decoration: BoxDecoration(
                      color: scheme.onSurfaceVariant.withValues(alpha: 0.4),
                      borderRadius: BorderRadius.circular(2),
                    ),
                  ),
                  Padding(
                    padding: const EdgeInsets.fromLTRB(24, 16, 16, 12),
                    child: Row(
                      children: [
                        Container(
                          width: 48,
                          height: 48,
                          decoration: BoxDecoration(
                            color: scheme.primaryContainer,
                            borderRadius: BorderRadius.circular(16),
                          ),
                          child: Icon(
                            Icons.travel_explore_rounded,
                            color: scheme.onPrimaryContainer,
                            size: 26,
                          ),
                        ),
                        const SizedBox(width: 16),
                        Expanded(
                          child: Text(
                            engine.dict.value('searxng_picker_title'),
                            style: theme.textTheme.titleMedium?.copyWith(
                              fontWeight: FontWeight.bold,
                            ),
                            overflow: TextOverflow.ellipsis,
                          ),
                        ),
                        IconButton(
                          icon: const Icon(Icons.close_rounded),
                          onPressed: () => Navigator.of(context).pop(),
                        ),
                      ],
                    ),
                  ),
                  const Divider(height: 1),
                  Padding(
                    padding: const EdgeInsets.fromLTRB(20, 16, 20, 24),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        Text(
                          engine.dict.value('searxng_custom_url_label'),
                          style: theme.textTheme.titleSmall?.copyWith(
                            color: scheme.primary,
                            fontWeight: FontWeight.bold,
                          ),
                        ),
                        const SizedBox(height: 8),
                        TextField(
                          controller: _customUrlController,
                          keyboardType: TextInputType.url,
                          autocorrect: false,
                          onChanged: (_) => setState(() {}),
                          decoration: InputDecoration(
                            hintText:
                                engine.dict.value('searxng_custom_url_hint'),
                            filled: true,
                            fillColor: scheme.surfaceContainer,
                            border: OutlineInputBorder(
                              borderRadius: BorderRadius.circular(15),
                              borderSide: BorderSide.none,
                            ),
                            enabledBorder: OutlineInputBorder(
                              borderRadius: BorderRadius.circular(15),
                              borderSide: BorderSide(
                                color: scheme.outlineVariant
                                    .withValues(alpha: 0.5),
                              ),
                            ),
                            focusedBorder: OutlineInputBorder(
                              borderRadius: BorderRadius.circular(15),
                              borderSide: BorderSide(
                                color: scheme.primary,
                                width: 2,
                              ),
                            ),
                            suffixIcon: _customUrlController.text.isNotEmpty
                                ? IconButton(
                                    icon: const Icon(Icons.clear_rounded),
                                    onPressed: () {
                                      _customUrlController.clear();
                                      setState(() => _customTestResult = null);
                                    },
                                  )
                                : null,
                          ),
                        ),
                        const SizedBox(height: 10),
                        Wrap(
                          spacing: 8,
                          runSpacing: 8,
                          children: [
                            OutlinedButton.icon(
                              onPressed: _isTestingCustom ||
                                      _customUrlController.text.trim().isEmpty
                                  ? null
                                  : () => _testCustomUrl(engine),
                              icon: _isTestingCustom
                                  ? const SizedBox(
                                      width: 16,
                                      height: 16,
                                      child: CircularProgressIndicator(
                                        strokeWidth: 2,
                                      ),
                                    )
                                  : const Icon(
                                      Icons.network_check_rounded,
                                      size: 18,
                                    ),
                              label: Text(
                                _isTestingCustom
                                    ? engine.dict.value('searxng_testing')
                                    : engine.dict
                                        .value('searxng_test_connection'),
                              ),
                            ),
                            FilledButton.icon(
                              onPressed: _isSavingCustom ||
                                      _customUrlController.text.trim().isEmpty
                                  ? null
                                  : () => _saveCustomUrl(engine),
                              icon: _isSavingCustom
                                  ? const SizedBox(
                                      width: 16,
                                      height: 16,
                                      child: CircularProgressIndicator(
                                        strokeWidth: 2,
                                      ),
                                    )
                                  : const Icon(Icons.check_rounded, size: 18),
                              label: Text(
                                engine.dict.value('searxng_save_custom'),
                              ),
                            ),
                            if (currentUrl.isNotEmpty)
                              TextButton.icon(
                                onPressed: _isSavingCustom || _isTestingCustom
                                    ? null
                                    : () => _selectAuto(engine),
                                icon: const Icon(
                                  Icons.restart_alt_rounded,
                                  size: 18,
                                ),
                                label: Text(
                                  engine.dict.tryValue(
                                        'searxng_reset_default',
                                      ) ??
                                      'Use Wikipedia',
                                ),
                              ),
                          ],
                        ),
                        if (_customTestResult != null) ...[
                          const SizedBox(height: 10),
                          Container(
                            padding: const EdgeInsets.all(12),
                            decoration: BoxDecoration(
                              color: _customTestResult!.ok
                                  ? successBg
                                  : scheme.errorContainer,
                              borderRadius: BorderRadius.circular(12),
                            ),
                            child: Row(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Icon(
                                  _customTestResult!.ok
                                      ? Icons.check_circle_outline_rounded
                                      : Icons.error_outline_rounded,
                                  size: 18,
                                  color: _customTestResult!.ok
                                      ? successFg
                                      : scheme.onErrorContainer,
                                ),
                                const SizedBox(width: 8),
                                Expanded(
                                  child: Text(
                                    _customTestResult!.ok
                                        ? "${engine.dict.value('searxng_test_success')} · ${_customTestResult!.latencyMs}ms · ${_customTestResult!.resultCount}"
                                        : "${engine.dict.value('searxng_test_failed')}${(_customTestResult!.error?.isNotEmpty ?? false) ? ': ${_customTestResult!.error}' : ''}",
                                    style: theme.textTheme.bodySmall?.copyWith(
                                      color: _customTestResult!.ok
                                          ? successFg
                                          : scheme.onErrorContainer,
                                      fontWeight: FontWeight.w500,
                                    ),
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ],
                        const SizedBox(height: 16),
                        Row(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Icon(
                              Icons.info_outline_rounded,
                              size: 18,
                              color: scheme.onSurfaceVariant,
                            ),
                            const SizedBox(width: 8),
                            Expanded(
                              child: Text(
                                engine.dict.value('searxng_auto_desc'),
                                style: theme.textTheme.bodySmall?.copyWith(
                                  color: scheme.onSurfaceVariant,
                                  height: 1.35,
                                ),
                              ),
                            ),
                          ],
                        ),
                      ],
                    ),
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
