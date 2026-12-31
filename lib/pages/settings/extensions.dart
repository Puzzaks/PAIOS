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
import '../../storage/app_config.dart';
import '../../storage/mcp_directory_repository.dart';
import 'package:geminilocal/services/mcp_client_service.dart';
import 'package:geminilocal/services/mcp_oauth_service.dart';
import '../support/elements.dart';

part 'extensions_add_mcp_page.dart';
part 'extensions_mcp_details_sheet.dart';
part 'extensions_searxng_sheet.dart';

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

    if (tools.isNotEmpty) {
      await engine.ingestDiscoveredMeshTools(tools, replaceUntrusted: true);
    }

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

    // Include untrusted discovered mesh tools held pending explicit approval
    for (final entry in engine.untrustedDiscoveredMeshTools.entries) {
      final appPkg = AIEngine.canonicalExtensionId(entry.key);
      if (appPkg == selfPkg || appPkg == mcpPkg) continue;
      final list = grouped.putIfAbsent(appPkg, () => []);
      for (final t in entry.value) {
        if (!list.any((existing) => existing.name == t.name)) {
          list.add(t);
        }
      }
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

  Future<void> _confirmTrustMeshPackage(
    BuildContext context,
    AIEngine engine,
    String pkg,
    List<M3xTool> tools,
  ) async {
    final scheme = Theme.of(context).colorScheme;
    final title = _formatPackageTitle(pkg);
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) {
        return AlertDialog(
          icon: Icon(
            Icons.verified_user_outlined,
            color: Colors.amber.shade700,
            size: 28,
          ),
          title: Text(
            '${_t(engine, "mesh_trust_confirm_title", "Trust & Enable")} $title?',
          ),
          content: ConstrainedBox(
            constraints: const BoxConstraints(maxHeight: 360),
            child: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    _t(
                      engine,
                      'mesh_trust_confirm_body',
                      'Only trust apps you recognize. Trusting this app allows PAIOS to invoke the tools below over the Inter-App Agentic Mesh.',
                    ),
                    style: TextStyle(
                      color: scheme.onSurfaceVariant,
                      fontSize: 13,
                      height: 1.35,
                    ),
                  ),
                  const SizedBox(height: 12),
                  Container(
                    width: double.infinity,
                    padding: const EdgeInsets.symmetric(
                      horizontal: 10,
                      vertical: 8,
                    ),
                    decoration: BoxDecoration(
                      color: scheme.surfaceContainerHigh,
                      borderRadius: BorderRadius.circular(10),
                    ),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          _t(engine, 'mesh_package_id_label', 'Package ID'),
                          style: TextStyle(
                            fontSize: 11,
                            fontWeight: FontWeight.bold,
                            color: scheme.onSurfaceVariant,
                          ),
                        ),
                        const SizedBox(height: 2),
                        SelectableText(
                          pkg,
                          style: const TextStyle(
                            fontFamily: 'monospace',
                            fontSize: 12,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(height: 12),
                  Text(
                    '${_t(engine, "mesh_exposed_tools_label", "Exposed tools")} (${tools.length})',
                    style: TextStyle(
                      fontSize: 12,
                      fontWeight: FontWeight.bold,
                      color: scheme.primary,
                    ),
                  ),
                  const SizedBox(height: 6),
                  if (tools.isEmpty)
                    Text(
                      engine.dict.value('no_tool_schemas'),
                      style: TextStyle(
                        color: scheme.onSurfaceVariant,
                        fontSize: 12,
                        fontStyle: FontStyle.italic,
                      ),
                    )
                  else
                    ...tools.map(
                      (tool) => Padding(
                        padding: const EdgeInsets.only(bottom: 6),
                        child: Row(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Icon(
                              Icons.build_circle_outlined,
                              size: 16,
                              color: scheme.primary,
                            ),
                            const SizedBox(width: 6),
                            Expanded(
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Text(
                                    tool.name,
                                    style: const TextStyle(
                                      fontFamily: 'monospace',
                                      fontSize: 12,
                                      fontWeight: FontWeight.bold,
                                    ),
                                  ),
                                  if (tool.description.trim().isNotEmpty)
                                    Text(
                                      tool.description.trim(),
                                      style: TextStyle(
                                        color: scheme.onSurfaceVariant,
                                        fontSize: 12,
                                      ),
                                    ),
                                ],
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                ],
              ),
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(dialogContext).pop(false),
              child: Text(_t(engine, 'cancel', 'Cancel')),
            ),
            FilledButton.icon(
              key: const ValueKey<String>('confirm_trust_mesh_btn'),
              onPressed: () => Navigator.of(dialogContext).pop(true),
              icon: const Icon(Icons.verified_user_rounded, size: 18),
              label: Text(_t(engine, 'mesh_trust_and_enable', 'Trust & Enable')),
            ),
          ],
        );
      },
    );
    if (confirmed == true) {
      HapticFeedback.mediumImpact();
      final canon = AIEngine.canonicalExtensionId(pkg);
      await engine.trustMeshPackage(canon);
      if (mounted) {
        setState(() {
          if (!_connectedPackages.contains(canon)) {
            _connectedPackages = <String>[..._connectedPackages, canon];
          }
          if (!_groupedTools.containsKey(canon) && tools.isNotEmpty) {
            _groupedTools = <String, List<M3xTool>>{
              ..._groupedTools,
              canon: List<M3xTool>.from(tools),
            };
          }
        });
      }
    }
  }

  Future<void> _confirmRevokeMeshTrust(
    BuildContext context,
    AIEngine engine,
    String pkg,
  ) async {
    final scheme = Theme.of(context).colorScheme;
    final title = _formatPackageTitle(pkg);
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) {
        return AlertDialog(
          icon: Icon(
            Icons.gpp_bad_outlined,
            color: scheme.error,
            size: 28,
          ),
          title: Text(
            '${_t(engine, "mesh_revoke_trust", "Revoke Trust")} — $title?',
          ),
          content: Text(
            '${_t(engine, "mesh_revoke_trust_body", "PAIOS will immediately unregister and block all mesh tools exposed by")} $pkg ${_t(engine, "mesh_revoke_trust_body_suffix", "until you explicitly trust it again.")}',
            style: TextStyle(
              color: scheme.onSurfaceVariant,
              fontSize: 13,
              height: 1.35,
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(dialogContext).pop(false),
              child: Text(_t(engine, 'cancel', 'Cancel')),
            ),
            FilledButton(
              key: const ValueKey<String>('confirm_revoke_mesh_trust_btn'),
              style: FilledButton.styleFrom(
                backgroundColor: scheme.error,
                foregroundColor: scheme.onError,
              ),
              onPressed: () => Navigator.of(dialogContext).pop(true),
              child: Text(_t(engine, 'mesh_revoke_trust', 'Revoke Trust')),
            ),
          ],
        );
      },
    );
    if (confirmed == true) {
      HapticFeedback.mediumImpact();
      await engine.untrustMeshPackage(pkg);
      if (mounted) {
        setState(() {});
      }
    }
  }

  Widget _buildUntrustedMeshPackageTile(
    BuildContext context,
    AIEngine engine,
    ColorScheme scheme,
    String pkg,
    List<M3xTool> tools,
  ) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final amberBg = isDark
        ? Colors.amber.shade900.withValues(alpha: 0.35)
        : Colors.amber.shade100;
    final amberFg = isDark ? Colors.amber.shade200 : Colors.amber.shade900;
    final title = _formatPackageTitle(pkg);
    final toolUnit = tools.length == 1
        ? engine.dict.value('tool_singular')
        : engine.dict.value('tool_plural');
    final toolPreview = tools.isEmpty
        ? _t(engine, 'no_tool_schemas', 'No tool schemas')
        : '${tools.length} $toolUnit · ${tools.map((t) => t.name).join(', ')}';

    return MergeSemantics(
      child: InkWell(
        onTap: () => _showExtensionDetails(context, pkg, tools, false),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 12),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Container(
                    width: 40,
                    height: 40,
                    decoration: BoxDecoration(
                      color: amberBg,
                      borderRadius: BorderRadius.circular(12),
                    ),
                    child: Icon(
                      Icons.warning_amber_rounded,
                      color: amberFg,
                      size: 22,
                    ),
                  ),
                  const SizedBox(width: 14),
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
                              title,
                              style: const TextStyle(
                                fontWeight: FontWeight.bold,
                                fontSize: 16,
                              ),
                            ),
                            Container(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 8,
                                vertical: 2,
                              ),
                              decoration: BoxDecoration(
                                color: amberBg,
                                borderRadius: BorderRadius.circular(8),
                                border: Border.all(
                                  color: amberFg.withValues(alpha: 0.35),
                                ),
                              ),
                              child: Text(
                                _t(
                                  engine,
                                  'mesh_unverified_app_badge',
                                  'Unverified App',
                                ),
                                style: TextStyle(
                                  color: amberFg,
                                  fontSize: 11,
                                  fontWeight: FontWeight.bold,
                                ),
                              ),
                            ),
                          ],
                        ),
                        const SizedBox(height: 2),
                        Text(
                          pkg,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            color: scheme.onSurfaceVariant,
                            fontSize: 12,
                            fontFamily: 'monospace',
                          ),
                        ),
                        const SizedBox(height: 4),
                        Text(
                          toolPreview,
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            color: scheme.outline,
                            fontSize: 12,
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 10),
              Align(
                alignment: Alignment.centerRight,
                child: FilledButton.tonalIcon(
                  key: ValueKey<String>('trust_mesh_pkg_$pkg'),
                  onPressed: () =>
                      _confirmTrustMeshPackage(context, engine, pkg, tools),
                  icon: const Icon(Icons.verified_user_outlined, size: 18),
                  label: Text(
                    _t(engine, 'mesh_trust_and_enable', 'Trust & Enable'),
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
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
                      if (InternalToolsService.moduleById(pkg) == null &&
                          AIEngine.canonicalExtensionId(pkg) !=
                              AIEngine.canonicalExtensionId('paios') &&
                          AIEngine.canonicalExtensionId(pkg) !=
                              AIEngine.canonicalExtensionId('paios_mcp')) ...[
                        Padding(
                          padding: const EdgeInsets.only(bottom: 16),
                          child: engine.isMeshPackageTrusted(pkg)
                              ? OutlinedButton.icon(
                                  key: ValueKey<String>('sheet_revoke_trust_$pkg'),
                                  style: OutlinedButton.styleFrom(
                                    foregroundColor: scheme.error,
                                    side: BorderSide(
                                      color: scheme.error.withValues(alpha: 0.5),
                                    ),
                                  ),
                                  onPressed: () async {
                                    Navigator.of(bottomSheetContext).pop();
                                    await _confirmRevokeMeshTrust(
                                      context,
                                      engine,
                                      pkg,
                                    );
                                  },
                                  icon: const Icon(Icons.gpp_bad_outlined),
                                  label: Text(
                                    _t(engine, 'mesh_revoke_trust', 'Revoke Trust'),
                                  ),
                                )
                              : FilledButton.icon(
                                  key: ValueKey<String>('sheet_trust_pkg_$pkg'),
                                  onPressed: () async {
                                    Navigator.of(bottomSheetContext).pop();
                                    await _confirmTrustMeshPackage(
                                      context,
                                      engine,
                                      pkg,
                                      tools,
                                    );
                                  },
                                  icon: const Icon(Icons.verified_user_outlined),
                                  label: Text(
                                    _t(
                                      engine,
                                      'mesh_trust_and_enable',
                                      'Trust & Enable',
                                    ),
                                  ),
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

              final Set<String> untrustedPkgSet = <String>{
                ..._connectedPackages
                    .where((pkg) => !engine.isMeshPackageTrusted(pkg)),
                ...engine.untrustedDiscoveredMeshTools.keys
                    .map(AIEngine.canonicalExtensionId)
                    .where((pkg) => !engine.isMeshPackageTrusted(pkg)),
              };
              final List<String> untrustedPackages = untrustedPkgSet.toList()
                ..sort();
              final List<String> trustedPackages = _connectedPackages
                  .where((pkg) => engine.isMeshPackageTrusted(pkg))
                  .toList();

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
                            if (untrustedPackages.isNotEmpty) ...[
                              Padding(
                                padding: const EdgeInsets.fromLTRB(20, 12, 20, 6),
                                child: Text(
                                  _t(
                                    engine,
                                    'mesh_pending_trust_header',
                                    'Pending Trust Verification',
                                  ),
                                  style: TextStyle(
                                    color: Theme.of(context).brightness ==
                                            Brightness.dark
                                        ? Colors.amber.shade200
                                        : Colors.amber.shade900,
                                    fontSize: 13,
                                    fontWeight: FontWeight.bold,
                                  ),
                                ),
                              ),
                              Opacity(
                                opacity: engine.enableMesh ? 1.0 : 0.48,
                                child: cards.cardGroup(
                                  untrustedPackages.map((pkg) {
                                    final tools = _groupedTools[pkg] ??
                                        engine.untrustedDiscoveredMeshTools[pkg] ??
                                        const <M3xTool>[];
                                    return _buildUntrustedMeshPackageTile(
                                      context,
                                      engine,
                                      scheme,
                                      pkg,
                                      tools,
                                    );
                                  }).toList(),
                                ),
                              ),
                            ],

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
                            else if (trustedPackages.isEmpty)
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
                                  trustedPackages.map((pkg) {
                                    final tools = _groupedTools[pkg] ?? [];
                                    final isEnabled = engine.isExtensionEnabled(pkg);
                                    final title = _formatPackageTitle(pkg);
                                    final iconData = _resolveIcon(
                                      _findProposal(pkg)?['icon']?.toString(),
                                    );
                                    final isFirstParty = AppConfig
                                        .builtInFirstPartyMeshPackages
                                        .contains(
                                          AIEngine.canonicalExtensionId(pkg),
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
                                            if (!isFirstParty)
                                              IconButton(
                                                key: ValueKey<String>('revoke_trust_mesh_pkg_$pkg'),
                                                icon: Icon(
                                                  Icons.gpp_bad_outlined,
                                                  color: scheme.error,
                                                ),
                                                tooltip: _t(
                                                  engine,
                                                  'mesh_revoke_trust',
                                                  'Revoke Trust',
                                                ),
                                                onPressed: () =>
                                                    _confirmRevokeMeshTrust(
                                                      context,
                                                      engine,
                                                      pkg,
                                                    ),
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
