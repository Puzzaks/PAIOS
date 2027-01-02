part of 'extensions.dart';

/// Bottom sheet displaying a Remote MCP server's auth status, editable description, tool list, and removal controls.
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

  /// Renders a status badge summarizing the server's authentication mode and OAuth token health.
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

  /// Prompts for confirmation before removing `server` and unregistering its tools.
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
