import 'dart:convert';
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
import 'extensions_add_mcp/mcp_auth_form_section.dart';
import 'extensions_add_mcp/mcp_directory_browser.dart';
import 'extensions_add_mcp/mcp_oauth_flow_helper.dart';

part 'extensions_add_mcp_page.dart';
part 'extensions_mcp_details_sheet.dart';
part 'extensions_searxng_sheet.dart';
part 'extensions/internal_module_tile.dart';
part 'extensions/mcp_server_tile.dart';
part 'extensions/mesh_trust_dialogs.dart';
part 'extensions/mesh_package_tile.dart';

/// Manages built-in internal tools, Agentic Mesh partner apps, trust approvals, and Remote MCP servers.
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

  void _setStateIfMounted(VoidCallback fn) {
    if (!mounted) return;
    setState(fn);
  }

  Future<void> _refreshExtensions() async {
    HapticFeedback.lightImpact();
    final engine = Provider.of<AIEngine>(context, listen: false);
    await engine.ensureMeshToolsDiscovered(forceRefresh: true);
    if (!mounted) return;
    await _loadData();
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

  /// Discovers installed Mesh apps/tools, reconciles untrusted packages, and resolves Android app labels.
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

              final Color embeddedBg =
                  Theme.of(context).colorScheme.surfaceContainerLowest;
              return Scaffold(
                backgroundColor: widget.embedded ? embeddedBg : null,
                body: CustomScrollView(
                  slivers: [
                    if (widget.embedded)
                      SliverAppBar(
                        surfaceTintColor: Colors.transparent,
                        backgroundColor: embeddedBg,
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
                                  trustedPackages
                                      .map(
                                        (pkg) => _buildTrustedMeshPackageTile(
                                          context,
                                          engine,
                                          scheme,
                                          pkg,
                                        ),
                                      )
                                      .toList(),
                                ),
                              ),

                            // Section 3: Works with PAIOS
                            if (uninstalledProposals.isNotEmpty) ...[
                              Category.settings(
                                title: engine.dict.value("works_with_paios"),
                                context: context,
                              ),
                              cards.cardGroup(
                                uninstalledProposals
                                    .map(
                                      (proposal) => _buildProposalPackageTile(
                                        context,
                                        scheme,
                                        proposal,
                                      ),
                                    )
                                    .toList(),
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
