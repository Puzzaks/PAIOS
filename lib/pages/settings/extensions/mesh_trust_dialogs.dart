part of '../extensions.dart';

/// Confirmation dialogs and detail sheets for trusting, revoking, and inspecting Agentic Mesh apps.
extension _ExtensionsMeshTrustDialogs on _ExtensionsSettingsPageState {
  /// Prompts the user to review exposed tool schemas before trusting and enabling a third-party Mesh package.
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
      _setStateIfMounted(() {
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

  /// Prompts for confirmation before revoking trust from a previously approved external Mesh package.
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
      _setStateIfMounted(() {});
    }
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
                              _resolveIcon(
                                _findProposal(pkg)?['icon']?.toString(),
                              ),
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
                        padding: const EdgeInsets.symmetric(
                          horizontal: 10,
                          vertical: 4,
                        ),
                        decoration: BoxDecoration(
                          color: isEnabled
                              ? scheme.primaryContainer
                              : scheme.surfaceContainerHighest,
                          borderRadius: BorderRadius.circular(12),
                        ),
                        child: Text(
                          isEnabled
                              ? engine.dict.value("extension_active")
                              : engine.dict.value("extension_disabled"),
                          style: theme.textTheme.labelSmall?.copyWith(
                            color: isEnabled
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
                      if (_isSpeechPackage(pkg) &&
                          (engine.isSpeechAvailable ||
                              _connectedPackages.contains(
                                AIEngine.canonicalExtensionId(pkg),
                              ))) ...[
                        Padding(
                          padding: const EdgeInsets.only(bottom: 16),
                          child: FilledButton.tonalIcon(
                            key: const ValueKey<String>(
                              'open_speech_services_sheet_btn',
                            ),
                            onPressed: () {
                              HapticFeedback.lightImpact();
                              engine.openSpeechServicesApp();
                            },
                            icon: const Icon(Icons.open_in_new_rounded),
                            label: Text(
                              engine.dict.value('voice_open_speech_services'),
                            ),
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
                                  key: ValueKey<String>(
                                    'sheet_revoke_trust_$pkg',
                                  ),
                                  style: OutlinedButton.styleFrom(
                                    foregroundColor: scheme.error,
                                    side: BorderSide(
                                      color: scheme.error.withValues(
                                        alpha: 0.5,
                                      ),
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
                                    _t(
                                      engine,
                                      'mesh_revoke_trust',
                                      'Revoke Trust',
                                    ),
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
                                  icon: const Icon(
                                    Icons.verified_user_outlined,
                                  ),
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
                              border: Border.all(
                                color: scheme.outlineVariant.withValues(
                                  alpha: 0.5,
                                ),
                              ),
                            ),
                            padding: const EdgeInsets.all(16),
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Row(
                                  children: [
                                    Icon(
                                      Icons.build_circle_rounded,
                                      size: 20,
                                      color: scheme.primary,
                                    ),
                                    const SizedBox(width: 8),
                                    Expanded(
                                      child: Text(
                                        tool.name,
                                        style: theme.textTheme.titleSmall
                                            ?.copyWith(
                                          fontWeight: FontWeight.bold,
                                          fontFamily: 'monospace',
                                        ),
                                      ),
                                    ),
                                    Container(
                                      padding: const EdgeInsets.symmetric(
                                        horizontal: 8,
                                        vertical: 2,
                                      ),
                                      decoration: BoxDecoration(
                                        color: scheme.secondaryContainer,
                                        borderRadius: BorderRadius.circular(8),
                                      ),
                                      child: Text(
                                        engine.dict.value("tool_live"),
                                        style: theme.textTheme.labelSmall
                                            ?.copyWith(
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
                                      crossAxisAlignment:
                                          CrossAxisAlignment.start,
                                      children: props.entries.map((entry) {
                                        final propName = entry.key.toString();
                                        final propDetails = entry.value is Map
                                            ? entry.value as Map
                                            : {};
                                        final propType =
                                            propDetails['type']?.toString() ??
                                                'any';
                                        final propDesc =
                                            propDetails['description']
                                                    ?.toString() ??
                                                '';
                                        final isReq =
                                            reqList.contains(propName);

                                        return Padding(
                                          padding: const EdgeInsets.symmetric(
                                            vertical: 4,
                                          ),
                                          child: Row(
                                            crossAxisAlignment:
                                                CrossAxisAlignment.start,
                                            children: [
                                              Text(
                                                propName,
                                                style: theme
                                                    .textTheme
                                                    .bodySmall
                                                    ?.copyWith(
                                                  fontWeight: FontWeight.bold,
                                                  fontFamily: 'monospace',
                                                  color: scheme.primary,
                                                ),
                                              ),
                                              const SizedBox(width: 6),
                                              Text(
                                                "($propType)",
                                                style: theme
                                                    .textTheme
                                                    .bodySmall
                                                    ?.copyWith(
                                                  color:
                                                      scheme.onSurfaceVariant,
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
                                                    style: theme
                                                        .textTheme
                                                        .bodySmall
                                                        ?.copyWith(
                                                      color: scheme
                                                          .onSurfaceVariant,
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
}
