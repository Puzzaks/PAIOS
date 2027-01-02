part of '../local_server.dart';

String _formatPairingCode(String code) {
  if (code.length == 6) {
    return '${code.substring(0, 3)} ${code.substring(3)}';
  }
  return code;
}

String _formatLastSeen(DateTime dt) {
  final diff = DateTime.now().difference(dt);
  if (diff.inSeconds < 45) return 'Just now';
  if (diff.inMinutes < 60) return '${diff.inMinutes}m ago';
  if (diff.inHours < 24) return '${diff.inHours}h ago';
  return '${diff.inDays}d ago';
}

/// Displays incoming 6-digit browser/device pairing requests with Approve and Deny actions.
class _PendingPairingRequestsCard extends StatelessWidget {
  final AIEngine engine;
  final List<PendingPairingRequest> requests;

  const _PendingPairingRequestsCard({
    required this.engine,
    required this.requests,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final dict = engine.dict;

    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(
                Icons.phonelink_lock_rounded,
                size: 20,
                color: scheme.primary,
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  _tr(
                    dict,
                    'local_server_pending_pairings',
                    'Pending Pairing Requests',
                  ),
                  style: theme.textTheme.titleMedium?.copyWith(
                    fontWeight: FontWeight.bold,
                    color: scheme.primary,
                  ),
                ),
              ),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                decoration: BoxDecoration(
                  color: scheme.primaryContainer,
                  borderRadius: BorderRadius.circular(12),
                ),
                child: Text(
                  '${requests.length}',
                  style: theme.textTheme.labelSmall?.copyWith(
                    fontWeight: FontWeight.bold,
                    color: scheme.onPrimaryContainer,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 4),
          Text(
            _tr(
              dict,
              'local_server_pending_pairings_desc',
              'Verify the 6-digit code shown on the requesting browser or device before approving.',
            ),
            style: theme.textTheme.bodySmall?.copyWith(
              color: scheme.onSurfaceVariant,
            ),
          ),
          const SizedBox(height: 12),
          for (int i = 0; i < requests.length; i++) ...[
            if (i > 0) const SizedBox(height: 10),
            Container(
              width: double.infinity,
              padding: const EdgeInsets.all(14),
              decoration: BoxDecoration(
                color: scheme.primaryContainer.withValues(alpha: 0.35),
                borderRadius: BorderRadius.circular(14),
                border: Border.all(
                  color: scheme.primary.withValues(alpha: 0.35),
                ),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Icon(
                        _iconForClientLabel(requests[i].label),
                        size: 20,
                        color: scheme.primary,
                      ),
                      const SizedBox(width: 10),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              requests[i].label,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: theme.textTheme.titleSmall?.copyWith(
                                fontWeight: FontWeight.bold,
                              ),
                            ),
                            Text(
                              requests[i].remoteIp,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: theme.textTheme.labelSmall?.copyWith(
                                fontFamily: 'monospace',
                                color: scheme.onSurfaceVariant,
                              ),
                            ),
                          ],
                        ),
                      ),
                      const SizedBox(width: 8),
                      Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 12,
                          vertical: 6,
                        ),
                        decoration: BoxDecoration(
                          color: scheme.primaryContainer,
                          borderRadius: BorderRadius.circular(10),
                        ),
                        child: Text(
                          _formatPairingCode(requests[i].code),
                          style: theme.textTheme.titleMedium?.copyWith(
                            fontFamily: 'monospace',
                            fontWeight: FontWeight.bold,
                            letterSpacing: 1.5,
                            color: scheme.onPrimaryContainer,
                          ),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 12),
                  Row(
                    children: [
                      Expanded(
                        child: OutlinedButton.icon(
                          onPressed: () async {
                            final req = requests[i];
                            HapticFeedback.lightImpact();
                            engine.denyPairingRequest(req.id);
                            if (!context.mounted) return;
                            await showAppToast(
                              '${_tr(dict, 'local_server_pairing_denied', 'Denied')}: ${req.label}',
                              context: context,
                            );
                          },
                          icon: const Icon(Icons.close_rounded, size: 18),
                          label: Text(
                            _tr(dict, 'local_server_deny', 'Deny'),
                          ),
                        ),
                      ),
                      const SizedBox(width: 10),
                      Expanded(
                        child: FilledButton.icon(
                          onPressed: () async {
                            final req = requests[i];
                            HapticFeedback.mediumImpact();
                            final session =
                                engine.approvePairingRequest(req.id);
                            if (!context.mounted) return;
                            if (session != null) {
                              await showAppToast(
                                '${_tr(dict, 'local_server_pairing_approved', 'Approved')}: ${session.label}',
                                context: context,
                              );
                            }
                          },
                          icon: const Icon(Icons.check_rounded, size: 18),
                          label: Text(
                            _tr(dict, 'local_server_approve', 'Approve'),
                          ),
                        ),
                      ),
                    ],
                  ),
                ],
              ),
            ),
          ],
        ],
      ),
    );
  }
}

/// Lists approved Web UI paired sessions with per-session and bulk revocation controls.
class _PairedSessionsCard extends StatelessWidget {
  final AIEngine engine;
  final List<PairedWebSession> sessions;

  const _PairedSessionsCard({
    required this.engine,
    required this.sessions,
  });

  Future<void> _confirmRevokeAllSessions(
    BuildContext context,
    AIEngine engine,
  ) async {
    final dict = engine.dict;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: Text(
          _tr(dict, 'local_server_revoke_all', 'Revoke All Sessions'),
        ),
        content: Text(
          _tr(
            dict,
            'local_server_revoke_all_desc',
            'All paired browsers and devices will immediately lose access until paired again. Continue?',
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(false),
            child: Text(_tr(dict, 'cancel', 'Cancel')),
          ),
          FilledButton(
            style: FilledButton.styleFrom(
              backgroundColor: Theme.of(dialogContext).colorScheme.error,
              foregroundColor: Theme.of(dialogContext).colorScheme.onError,
            ),
            onPressed: () => Navigator.of(dialogContext).pop(true),
            child: Text(_tr(dict, 'local_server_revoke_all', 'Revoke All')),
          ),
        ],
      ),
    );
    if (confirmed == true) {
      HapticFeedback.mediumImpact();
      final count = engine.revokeAllPairedSessions();
      if (!context.mounted) return;
      await showAppToast(
        '${_tr(dict, 'local_server_sessions_revoked', 'Revoked sessions')}: $count',
        context: context,
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final dict = engine.dict;

    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 14),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Expanded(
                child: Text(
                  _tr(dict, 'local_server_paired_sessions', 'Paired Sessions'),
                  style: theme.textTheme.titleSmall?.copyWith(
                    fontWeight: FontWeight.bold,
                  ),
                ),
              ),
              if (sessions.isNotEmpty)
                TextButton.icon(
                  onPressed: () => _confirmRevokeAllSessions(context, engine),
                  style: TextButton.styleFrom(
                    foregroundColor: scheme.error,
                    visualDensity: VisualDensity.compact,
                  ),
                  icon: const Icon(Icons.link_off_rounded, size: 16),
                  label: Text(
                    _tr(dict, 'local_server_revoke_all', 'Revoke All'),
                  ),
                ),
            ],
          ),
          const SizedBox(height: 6),
          if (sessions.isEmpty)
            Text(
              _tr(
                dict,
                'local_server_no_paired_sessions',
                'No paired sessions yet. Approved browsers and devices will appear here.',
              ),
              style: theme.textTheme.bodySmall?.copyWith(
                color: scheme.onSurfaceVariant,
                fontStyle: FontStyle.italic,
              ),
            )
          else
            Column(
              children: [
                for (int i = 0; i < sessions.length; i++) ...[
                  if (i > 0) const SizedBox(height: 8),
                  Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 12,
                      vertical: 10,
                    ),
                    decoration: BoxDecoration(
                      color: scheme.surfaceContainerHigh.withValues(alpha: 0.65),
                      borderRadius: BorderRadius.circular(12),
                    ),
                    child: Row(
                      children: [
                        Icon(
                          _iconForClientLabel(sessions[i].label),
                          size: 18,
                          color: scheme.primary,
                        ),
                        const SizedBox(width: 10),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                sessions[i].label,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: theme.textTheme.bodyMedium?.copyWith(
                                  fontWeight: FontWeight.w600,
                                ),
                              ),
                              Text(
                                '${sessions[i].remoteIp} • ${_formatLastSeen(sessions[i].lastSeenAt)}',
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: theme.textTheme.labelSmall?.copyWith(
                                  fontFamily: 'monospace',
                                  color: scheme.onSurfaceVariant,
                                ),
                              ),
                            ],
                          ),
                        ),
                        const SizedBox(width: 8),
                        TextButton(
                          onPressed: () async {
                            final target = sessions[i];
                            HapticFeedback.lightImpact();
                            engine.revokePairedSession(target.id);
                            if (!context.mounted) return;
                            await showAppToast(
                              '${_tr(dict, 'local_server_session_revoked', 'Revoked')}: ${target.label}',
                              context: context,
                            );
                          },
                          style: TextButton.styleFrom(
                            foregroundColor: scheme.error,
                            visualDensity: VisualDensity.compact,
                          ),
                          child: Text(
                            _tr(dict, 'local_server_revoke', 'Revoke'),
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
              ],
            ),
        ],
      ),
    );
  }
}
