part of '../extensions.dart';

/// Tile builders for trusted and unverified external Agentic Mesh Android packages.
extension _ExtensionsMeshPackageTile on _ExtensionsSettingsPageState {
  /// Renders a warning-badged card for a discovered third-party Mesh app awaiting explicit trust approval.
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

  /// Renders an approved Agentic Mesh package row with tool count and enable/disable switch.
  Widget _buildTrustedMeshPackageTile(
    BuildContext context,
    AIEngine engine,
    ColorScheme scheme,
    String pkg,
  ) {
    final tools = _groupedTools[pkg] ?? [];
    final isEnabled = engine.isExtensionEnabled(pkg);
    final title = _formatPackageTitle(pkg);
    final iconData = _resolveIcon(
      _findProposal(pkg)?['icon']?.toString(),
    );
    final isFirstParty = AppConfig.builtInFirstPartyMeshPackages.contains(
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
                    Text(
                      title,
                      style: const TextStyle(
                        fontWeight: FontWeight.bold,
                        fontSize: 16,
                      ),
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
                      _connectedPackages.contains(
                        AIEngine.canonicalExtensionId(pkg),
                      )))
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
                  onPressed: () => _confirmRevokeMeshTrust(
                    context,
                    engine,
                    pkg,
                  ),
                ),
              Switch(
                value: isEnabled,
                onChanged: (val) async {
                  await engine.setExtensionEnabled(pkg, val);
                  _setStateIfMounted(() {});
                },
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildProposalPackageTile(
    BuildContext context,
    ColorScheme scheme,
    Map<String, dynamic> proposal,
  ) {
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
                color: isAvailable
                    ? scheme.secondaryContainer
                    : scheme.surfaceContainerHighest,
                borderRadius: BorderRadius.circular(12),
              ),
              child: Icon(
                iconData,
                color: isAvailable
                    ? scheme.onSecondaryContainer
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
                      Expanded(
                        child: Text(
                          name,
                          style: const TextStyle(
                            fontWeight: FontWeight.bold,
                            fontSize: 16,
                          ),
                        ),
                      ),
                      Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 8,
                          vertical: 2,
                        ),
                        decoration: BoxDecoration(
                          color: isAvailable
                              ? scheme.primaryContainer
                              : scheme.surfaceContainerHigh,
                          borderRadius: BorderRadius.circular(8),
                        ),
                        child: Text(
                          status,
                          style: TextStyle(
                            color: isAvailable
                                ? scheme.onPrimaryContainer
                                : scheme.onSurfaceVariant,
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
  }
}
