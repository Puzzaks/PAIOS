part of '../local_server.dart';

/// Builds the Bearer-token requirement toggle and, when enabled, the token management card.
List<Widget> _buildServerAuthControlItems(
  BuildContext context,
  AIEngine engine,
) {
  final dict = engine.dict;
  return [
    CardContents.turn(
      title: _tr(
        dict,
        'local_server_require_auth',
        'Require API Bearer Token',
      ),
      subtitle: _tr(
        dict,
        'local_server_require_auth_desc',
        'Protect /v1/* and /paios/v1/* endpoints with Bearer token authentication',
      ),
      value: engine.localAiServer.requireAuth,
      action: () {
        HapticFeedback.lightImpact();
        engine.localAiServer.requireAuth = !engine.localAiServer.requireAuth;
      },
      switcher: (val) {
        HapticFeedback.lightImpact();
        engine.localAiServer.requireAuth = val;
      },
    ),
    if (engine.localAiServer.requireAuth) _ServerAuthTokenCard(engine: engine),
  ];
}

/// Displays the Local AI Server Bearer token with masked reveal, clipboard copy, and regeneration controls.
class _ServerAuthTokenCard extends StatefulWidget {
  final AIEngine engine;

  const _ServerAuthTokenCard({required this.engine});

  @override
  State<_ServerAuthTokenCard> createState() => _ServerAuthTokenCardState();
}

class _ServerAuthTokenCardState extends State<_ServerAuthTokenCard> {
  bool _revealApiToken = false;

  String _maskedApiToken(String token) {
    if (token.length <= 8) return '••••••••';
    return '••••••••••••${token.substring(token.length - 6)}';
  }

  Future<void> _copyApiToken(
    BuildContext context,
    Dictionary dict,
    String token,
  ) async {
    HapticFeedback.lightImpact();
    await Clipboard.setData(ClipboardData(text: token));
    if (!context.mounted) return;
    await showAppToast(
      _tr(dict, 'local_server_token_copied', 'API token copied'),
      context: context,
    );
  }

  Future<void> _confirmRegenerateToken(
    BuildContext context,
    AIEngine engine,
  ) async {
    final dict = engine.dict;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: Text(
          _tr(dict, 'local_server_token_regenerate', 'Regenerate API Token'),
        ),
        content: Text(
          _tr(
            dict,
            'local_server_token_regenerate_desc',
            'Existing API clients will need the new Bearer token to connect. Continue?',
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(false),
            child: Text(_tr(dict, 'cancel', 'Cancel')),
          ),
          FilledButton(
            onPressed: () => Navigator.of(dialogContext).pop(true),
            child: Text(
              _tr(dict, 'local_server_token_regenerate', 'Regenerate'),
            ),
          ),
        ],
      ),
    );
    if (confirmed == true) {
      HapticFeedback.mediumImpact();
      engine.localAiServer.regenerateApiToken();
      if (!context.mounted) return;
      await showAppToast(
        _tr(dict, 'local_server_token_regenerated', 'API token regenerated'),
        context: context,
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final engine = widget.engine;
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final dict = engine.dict;
    final token = engine.localAiServer.apiToken;
    final displayToken = _revealApiToken ? token : _maskedApiToken(token);

    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 14),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            _tr(dict, 'local_server_api_token', 'API Bearer Token'),
            style: theme.textTheme.titleSmall?.copyWith(
              fontWeight: FontWeight.bold,
            ),
          ),
          const SizedBox(height: 3),
          Text(
            _tr(
              dict,
              'local_server_api_token_desc',
              'Send as Authorization: Bearer <token> for external API clients',
            ),
            style: theme.textTheme.bodySmall?.copyWith(
              color: scheme.onSurfaceVariant,
            ),
          ),
          const SizedBox(height: 10),
          Container(
            width: double.infinity,
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
            decoration: BoxDecoration(
              color: scheme.surfaceContainerHigh.withValues(alpha: 0.7),
              borderRadius: BorderRadius.circular(12),
            ),
            child: Row(
              children: [
                Expanded(
                  child: SelectableText(
                    displayToken,
                    style: theme.textTheme.bodySmall?.copyWith(
                      fontFamily: 'monospace',
                      fontWeight: FontWeight.w600,
                      color: scheme.primary,
                    ),
                  ),
                ),
                IconButton(
                  tooltip: _revealApiToken
                      ? _tr(dict, 'local_server_token_hide', 'Hide token')
                      : _tr(dict, 'local_server_token_reveal', 'Reveal token'),
                  icon: Icon(
                    _revealApiToken
                        ? Icons.visibility_off_rounded
                        : Icons.visibility_rounded,
                    size: 20,
                    color: scheme.onSurfaceVariant,
                  ),
                  onPressed: () {
                    HapticFeedback.selectionClick();
                    setState(() => _revealApiToken = !_revealApiToken);
                  },
                ),
                IconButton(
                  tooltip: _tr(dict, 'local_server_token_copy', 'Copy token'),
                  icon: Icon(
                    Icons.copy_rounded,
                    size: 20,
                    color: scheme.primary,
                  ),
                  onPressed: () => _copyApiToken(context, dict, token),
                ),
                IconButton(
                  tooltip: _tr(
                    dict,
                    'local_server_token_regenerate',
                    'Regenerate token',
                  ),
                  icon: Icon(
                    Icons.refresh_rounded,
                    size: 20,
                    color: scheme.error,
                  ),
                  onPressed: () => _confirmRegenerateToken(context, engine),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}
