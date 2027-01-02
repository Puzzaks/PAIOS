part of '../extensions.dart';

/// Tile builder and navigation helpers for Remote MCP server entries in `ExtensionsSettingsPage`.
extension _ExtensionsMcpServerTile on _ExtensionsSettingsPageState {
  /// Renders a Remote MCP server row showing sync/error status, enabled tool counts, and toggle switch.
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
                  _setStateIfMounted(() {});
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
}
