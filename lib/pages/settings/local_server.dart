import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:m3x_ui/m3x_ui.dart' show SliverPageScaffold;
import 'package:provider/provider.dart';

import '../../engine.dart';
import '../../parts/translator.dart';
import '../../services/local_ai_server.dart';
import '../../services/toast_service.dart';
import '../support/elements.dart';

class LocalServerSettingsPage extends StatefulWidget {
  final bool embedded;
  final VoidCallback? onBack;

  const LocalServerSettingsPage({
    super.key,
    this.embedded = false,
    this.onBack,
  });

  @override
  State<LocalServerSettingsPage> createState() =>
      _LocalServerSettingsPageState();
}

class _LocalServerSettingsPageState extends State<LocalServerSettingsPage> {
  bool _isRefreshingIps = false;
  bool _revealApiToken = false;

  Future<void> _requestNotificationPermissionIfNeeded() async {
    if (kIsWeb) return;
    try {
      await const MethodChannel('page.puzzak.paios/server')
          .invokeMethod<bool>('requestNotificationPermission');
    } catch (_) {}
  }

  String _tr(Dictionary dict, String key, String fallback) {
    final direct = dict.tryValue(key);
    if (direct != null &&
        direct.isNotEmpty &&
        direct != 'Loading...' &&
        direct != key &&
        !direct.startsWith('!!!')) {
      return direct;
    }
    return fallback;
  }

  Future<void> _copyToClipboard(
    BuildContext context,
    Dictionary dict,
    String value,
  ) async {
    HapticFeedback.lightImpact();
    await Clipboard.setData(ClipboardData(text: value));
    if (!context.mounted) return;
    await showAppToast(
      '${_tr(dict, 'local_server_copied', 'Copied')}: $value',
      context: context,
    );
  }

  Future<void> _showPortDialog(BuildContext context, AIEngine engine) async {
    final dict = engine.dict;
    final controller =
        TextEditingController(text: engine.localServerPort.toString());
    String? errorText;

    final int? selectedPort = await showDialog<int>(
      context: context,
      builder: (dialogContext) {
        return StatefulBuilder(
          builder: (context, setDialogState) {
            return AlertDialog(
              title: Text(_tr(dict, 'local_server_port', 'Port')),
              content: TextField(
                controller: controller,
                autofocus: true,
                keyboardType: TextInputType.number,
                inputFormatters: <TextInputFormatter>[
                  FilteringTextInputFormatter.digitsOnly,
                  LengthLimitingTextInputFormatter(5),
                ],
                decoration: InputDecoration(
                  hintText: PaiosLocalAiServer.defaultPort.toString(),
                  helperText: '1024 – 65535',
                  errorText: errorText,
                  border: const OutlineInputBorder(),
                ),
                onSubmitted: (_) {
                  final parsed = int.tryParse(controller.text.trim());
                  if (parsed == null || parsed < 1024 || parsed > 65535) {
                    setDialogState(() {
                      errorText = 'Enter a port between 1024 and 65535';
                    });
                    return;
                  }
                  Navigator.of(dialogContext).pop(parsed);
                },
              ),
              actions: [
                TextButton(
                  onPressed: () => Navigator.of(dialogContext).pop(),
                  child: Text(_tr(dict, 'cancel', 'Cancel')),
                ),
                FilledButton(
                  onPressed: () {
                    final parsed = int.tryParse(controller.text.trim());
                    if (parsed == null || parsed < 1024 || parsed > 65535) {
                      setDialogState(() {
                        errorText = 'Enter a port between 1024 and 65535';
                      });
                      return;
                    }
                    Navigator.of(dialogContext).pop(parsed);
                  },
                  child: Text(_tr(dict, 'save', 'Save')),
                ),
              ],
            );
          },
        );
      },
    );

    controller.dispose();
    if (selectedPort != null && selectedPort != engine.localServerPort) {
      HapticFeedback.lightImpact();
      await engine.setLocalServerPort(selectedPort);
    }
  }

  IconData _iconForClientLabel(String label) {
    switch (label) {
      case 'Android Studio':
      case 'JetBrains':
      case 'VS Code / Continue':
        return Icons.code_rounded;
      case 'curl':
        return Icons.terminal_rounded;
      case 'Python':
        return Icons.data_object_rounded;
      case 'Open WebUI':
      case 'Browser':
        return Icons.public_rounded;
      default:
        return Icons.devices_rounded;
    }
  }

  String _primaryHealthHost(AIEngine engine) {
    final urls = engine.localServerUrls;
    if (engine.localServerAllowLan && urls.length > 1) {
      final lanUri = Uri.tryParse(urls[1]);
      if (lanUri != null && lanUri.host.isNotEmpty) {
        return lanUri.host;
      }
    }
    return '127.0.0.1';
  }

  String _webUiUrlFromApiUrl(String apiUrl) {
    final uri = Uri.tryParse(apiUrl);
    if (uri != null && uri.host.isNotEmpty) {
      final portPart = uri.hasPort ? ':${uri.port}' : '';
      return '${uri.scheme}://${uri.host}$portPart/';
    }
    if (apiUrl.endsWith('/v1')) {
      return '${apiUrl.substring(0, apiUrl.length - 3)}/';
    }
    return apiUrl.endsWith('/') ? apiUrl : '$apiUrl/';
  }

  Widget _buildMetricPill(
    BuildContext context, {
    required IconData icon,
    required String label,
    bool highlight = false,
  }) {
    final scheme = Theme.of(context).colorScheme;
    final bg = highlight
        ? scheme.tertiaryContainer
        : scheme.surfaceContainerHighest;
    final fg = highlight
        ? scheme.onTertiaryContainer
        : scheme.onSurfaceVariant;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
      decoration: BoxDecoration(
        color: bg,
        borderRadius: BorderRadius.circular(12),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, size: 14, color: fg),
          const SizedBox(width: 5),
          Text(
            label,
            style: Theme.of(context).textTheme.labelSmall?.copyWith(
                  fontWeight: FontWeight.w600,
                  color: fg,
                ),
          ),
        ],
      ),
    );
  }

  Widget _buildDashboardCard(BuildContext context, AIEngine engine) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final dict = engine.dict;
    final server = engine.localAiServer;
    final bool isRunning = engine.localServerRunning;
    final bool isHandling = server.isHandlingRequest;
    final String activeModelId = server.activeVariantModelId;
    final List<LocalServerClientInfo> clients = server.recentClients;
    final String? lastError = engine.localServerLastError;

    final String requestStatusText;
    if (isHandling) {
      final endpoint = server.activeRequestEndpoint ?? '/v1/chat/completions';
      final client = server.activeRequestClient;
      final generatingWord =
          _tr(dict, 'local_server_generating', 'Generating');
      requestStatusText = client != null && client.isNotEmpty
          ? '$generatingWord on $endpoint ($client)'
          : '$generatingWord on $endpoint';
    } else {
      requestStatusText = _tr(dict, 'local_server_idle', 'Idle');
    }

    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          // Top row: Title + Active Model ID + Running/Stopped status pill
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      _tr(dict, 'local_server_title', 'Local AI Server'),
                      style: theme.textTheme.titleMedium?.copyWith(
                        fontWeight: FontWeight.bold,
                      ),
                    ),
                    const SizedBox(height: 3),
                    Text(
                      activeModelId,
                      style: theme.textTheme.bodySmall?.copyWith(
                        fontFamily: 'monospace',
                        color: scheme.onSurfaceVariant,
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 10),
              Container(
                padding:
                    const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
                decoration: BoxDecoration(
                  color: isRunning
                      ? scheme.primaryContainer
                      : scheme.surfaceContainerHighest,
                  borderRadius: BorderRadius.circular(20),
                ),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Container(
                      width: 8,
                      height: 8,
                      decoration: BoxDecoration(
                        shape: BoxShape.circle,
                        color: isRunning
                            ? scheme.primary
                            : scheme.onSurfaceVariant.withValues(alpha: 0.6),
                      ),
                    ),
                    const SizedBox(width: 6),
                    Text(
                      isRunning
                          ? _tr(dict, 'local_server_running', 'Running')
                          : _tr(dict, 'local_server_stopped', 'Stopped'),
                      style: theme.textTheme.labelSmall?.copyWith(
                        fontWeight: FontWeight.bold,
                        color: isRunning
                            ? scheme.onPrimaryContainer
                            : scheme.onSurfaceVariant,
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),

          const SizedBox(height: 12),

          // Live Request Status Strip
          Container(
            width: double.infinity,
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
            decoration: BoxDecoration(
              color: isHandling
                  ? scheme.secondaryContainer.withValues(alpha: 0.7)
                  : scheme.surfaceContainerHighest.withValues(alpha: 0.55),
              borderRadius: BorderRadius.circular(12),
            ),
            child: Row(
              children: [
                if (isHandling)
                  SizedBox(
                    width: 14,
                    height: 14,
                    child: CircularProgressIndicator(
                      strokeWidth: 2,
                      color: scheme.onSecondaryContainer,
                    ),
                  )
                else
                  Icon(
                    isRunning
                        ? Icons.check_circle_outline_rounded
                        : Icons.pause_circle_outline_rounded,
                    size: 16,
                    color: scheme.onSurfaceVariant,
                  ),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    requestStatusText,
                    style: theme.textTheme.bodySmall?.copyWith(
                      fontWeight: FontWeight.w600,
                      color: isHandling
                          ? scheme.onSecondaryContainer
                          : scheme.onSurfaceVariant,
                    ),
                  ),
                ),
              ],
            ),
          ),

          const SizedBox(height: 10),

          // Metrics Pills
          Wrap(
            spacing: 8,
            runSpacing: 6,
            children: [
              _buildMetricPill(
                context,
                icon: Icons.swap_vert_rounded,
                label:
                    '${engine.localServerRequestsServed} ${_tr(dict, 'local_server_requests', 'requests')}',
              ),
              if (server.lastTokensPerSec != null)
                _buildMetricPill(
                  context,
                  icon: Icons.speed_rounded,
                  label: '${server.lastTokensPerSec!.toStringAsFixed(1)} tok/s',
                  highlight: true,
                ),
              if (isRunning)
                _buildMetricPill(
                  context,
                  icon: Icons.lan_rounded,
                  label: ':${engine.localServerPort}',
                ),
            ],
          ),

          // Last Error Banner (if any)
          if (lastError != null && lastError.trim().isNotEmpty) ...[
            const SizedBox(height: 10),
            Container(
              width: double.infinity,
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
              decoration: BoxDecoration(
                color: scheme.errorContainer.withValues(alpha: 0.8),
                borderRadius: BorderRadius.circular(12),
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
                      lastError.trim(),
                      style: theme.textTheme.bodySmall?.copyWith(
                        color: scheme.onErrorContainer,
                        fontWeight: FontWeight.w500,
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ],

          const SizedBox(height: 14),
          Divider(
            height: 1,
            color: scheme.outlineVariant.withValues(alpha: 0.5),
          ),
          const SizedBox(height: 12),

          // Connected Clients Section
          Text(
            _tr(dict, 'local_server_connected_clients', 'Connected Clients'),
            style: theme.textTheme.labelMedium?.copyWith(
              color: scheme.primary,
              fontWeight: FontWeight.bold,
            ),
          ),
          const SizedBox(height: 8),
          if (clients.isEmpty)
            Text(
              _tr(dict, 'local_server_no_clients', 'No clients connected yet'),
              style: theme.textTheme.bodySmall?.copyWith(
                color: scheme.onSurfaceVariant,
                fontStyle: FontStyle.italic,
              ),
            )
          else
            Column(
              children: [
                for (int i = 0; i < clients.length; i++) ...[
                  if (i > 0) const SizedBox(height: 6),
                  _buildClientRow(context, clients[i]),
                ],
              ],
            ),
        ],
      ),
    );
  }

  Widget _buildClientRow(BuildContext context, LocalServerClientInfo client) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
      decoration: BoxDecoration(
        color: scheme.surfaceContainerHigh.withValues(alpha: 0.65),
        borderRadius: BorderRadius.circular(12),
      ),
      child: Row(
        children: [
          Icon(
            _iconForClientLabel(client.label),
            size: 18,
            color: scheme.primary,
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  client.label,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: theme.textTheme.bodyMedium?.copyWith(
                    fontWeight: FontWeight.w600,
                  ),
                ),
                Text(
                  client.ip,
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
            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
            decoration: BoxDecoration(
              color: scheme.secondaryContainer,
              borderRadius: BorderRadius.circular(10),
            ),
            child: Text(
              '${client.requestCount}',
              style: theme.textTheme.labelSmall?.copyWith(
                fontWeight: FontWeight.bold,
                color: scheme.onSecondaryContainer,
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildLanWarningBanner(BuildContext context, Dictionary dict) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
      child: Container(
        width: double.infinity,
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
        decoration: BoxDecoration(
          color: scheme.errorContainer.withValues(alpha: 0.85),
          borderRadius: BorderRadius.circular(14),
        ),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Icon(
              Icons.warning_amber_rounded,
              size: 20,
              color: scheme.onErrorContainer,
            ),
            const SizedBox(width: 10),
            Expanded(
              child: Text(
                _tr(
                  dict,
                  'local_server_lan_warning',
                  'LAN access is unauthenticated. Do not enable it on public or untrusted Wi-Fi networks.',
                ),
                style: theme.textTheme.bodySmall?.copyWith(
                  color: scheme.onErrorContainer,
                  fontWeight: FontWeight.w500,
                  height: 1.35,
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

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

  Widget _buildApiTokenCard(BuildContext context, AIEngine engine) {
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

  Widget _buildModelIdsSummaryCard(BuildContext context, AIEngine engine) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final dict = engine.dict;
    final String passthroughId = engine.localAiServer.activeVariantModelId;

    Widget modelIdChip(String id, String subtitle) {
      return InkWell(
        borderRadius: BorderRadius.circular(12),
        onTap: () => _copyToClipboard(context, dict, id),
        child: Container(
          width: double.infinity,
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
          decoration: BoxDecoration(
            color: scheme.surfaceContainerHigh.withValues(alpha: 0.7),
            borderRadius: BorderRadius.circular(12),
          ),
          child: Row(
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      id,
                      style: theme.textTheme.bodyMedium?.copyWith(
                        fontFamily: 'monospace',
                        fontWeight: FontWeight.bold,
                        color: scheme.primary,
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      subtitle,
                      style: theme.textTheme.bodySmall?.copyWith(
                        color: scheme.onSurfaceVariant,
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 8),
              Icon(
                Icons.copy_rounded,
                size: 18,
                color: scheme.primary,
              ),
            ],
          ),
        ),
      );
    }

    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 14),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            'OpenAI Model IDs',
            style: theme.textTheme.titleSmall?.copyWith(
              fontWeight: FontWeight.bold,
            ),
          ),
          const SizedBox(height: 8),
          modelIdChip(
            passthroughId,
            'Direct OpenAI pass-through (raw on-device model & client tools)',
          ),
          const SizedBox(height: 8),
          modelIdChip(
            'paios-local',
            'PAIOS Mesh Agent (with built-in & connected extensions)',
          ),
        ],
      ),
    );
  }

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

  Widget _buildPendingPairingRequestsCard(
    BuildContext context,
    AIEngine engine,
    List<PendingPairingRequest> requests,
  ) {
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

  Widget _buildPairedSessionsCard(
    BuildContext context,
    AIEngine engine,
    List<PairedWebSession> sessions,
  ) {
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

  @override
  Widget build(BuildContext context) {
    final cards = Cards(context: context);

    return Consumer<AIEngine>(
      builder: (context, engine, child) {
        final dict = engine.dict;
        final scheme = Theme.of(context).colorScheme;
        final int port = engine.localServerPort;
        final String adbForwardCmd = 'adb forward tcp:$port tcp:$port';
        final String curlHealthCmd =
            'curl http://${_primaryHealthHost(engine)}:$port/health';
        final List<PendingPairingRequest> pendingPairings =
            engine.localServerPendingPairings;
        final List<PairedWebSession> pairedSessions =
            engine.localServerPairedSessions;

        return SliverPageScaffold(
          title: _tr(dict, 'local_server_title', 'Local AI Server'),
          embedded: widget.embedded,
          showBackButton:
              widget.embedded ? false : (widget.onBack != null ? true : null),
          onBack: widget.onBack,
          bottomSpacing: 40,
          children: [
            // 0. Pending Pairing Requests (prominent top card when active)
            if (pendingPairings.isNotEmpty) ...[
              Category.settings(
                title: _tr(
                  dict,
                  'local_server_pending_pairings',
                  'Pending Pairing Requests',
                ),
                context: context,
              ),
              cards.cardGroup([
                _buildPendingPairingRequestsCard(
                  context,
                  engine,
                  pendingPairings,
                ),
              ]),
            ],

            // 1. Live Server Dashboard
            Category.settings(
              title: _tr(dict, 'local_server_status', 'Server Status'),
              context: context,
            ),
            cards.cardGroup([
              _buildDashboardCard(context, engine),
            ]),

            // 1b. Paired Sessions Manager
            if (engine.localServerEnabled || pairedSessions.isNotEmpty) ...[
              Category.settings(
                title: _tr(
                  dict,
                  'local_server_paired_sessions',
                  'Paired Sessions',
                ),
                context: context,
              ),
              cards.cardGroup([
                _buildPairedSessionsCard(context, engine, pairedSessions),
              ]),
            ],

            // 2. Server Controls
            Category.settings(
              title: _tr(dict, 'settings_app', 'Controls'),
              context: context,
            ),
            cards.cardGroup([
              CardContents.turn(
                title: _tr(dict, 'local_server_enable', 'Enable Local AI Server'),
                subtitle: _tr(
                  dict,
                  'local_server_enable_desc',
                  'Expose an OpenAI-compatible API over localhost or LAN',
                ),
                value: engine.localServerEnabled,
                action: () async {
                  HapticFeedback.lightImpact();
                  final next = !engine.localServerEnabled;
                  await engine.setLocalServerEnabled(next);
                  if (next) {
                    await _requestNotificationPermissionIfNeeded();
                  }
                },
                switcher: (val) async {
                  HapticFeedback.lightImpact();
                  await engine.setLocalServerEnabled(val);
                  if (val) {
                    await _requestNotificationPermissionIfNeeded();
                  }
                },
              ),
              if (engine.localServerEnabled) ...[
                CardContents.turn(
                  title: _tr(
                    dict,
                    'local_server_auto_dashboard',
                    'Auto-open Ambient Dashboard',
                  ),
                  subtitle: _tr(
                    dict,
                    'local_server_auto_dashboard_desc',
                    'Automatically enter fullscreen OLED lockscreen mode when PAIOS Web or an IDE connects',
                  ),
                  value: engine.localServerAutoDashboard,
                  action: () async {
                    HapticFeedback.lightImpact();
                    await engine.setLocalServerAutoDashboard(
                      !engine.localServerAutoDashboard,
                    );
                  },
                  switcher: (val) async {
                    HapticFeedback.lightImpact();
                    await engine.setLocalServerAutoDashboard(val);
                  },
                ),
                CardContents.turn(
                  title: _tr(
                    dict,
                    'local_server_serve_web_ui',
                    'Serve Web UI',
                  ),
                  subtitle: _tr(
                    dict,
                    'local_server_serve_web_ui_desc',
                    'Serve the built-in PAIOS Web UI at / alongside the OpenAI API',
                  ),
                  value: engine.localAiServer.webUiEnabled,
                  action: () {
                    HapticFeedback.lightImpact();
                    engine.localAiServer.setWebUiEnabled(
                      !engine.localAiServer.webUiEnabled,
                    );
                  },
                  switcher: (val) {
                    HapticFeedback.lightImpact();
                    engine.localAiServer.setWebUiEnabled(val);
                  },
                ),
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
                    engine.localAiServer.requireAuth =
                        !engine.localAiServer.requireAuth;
                  },
                  switcher: (val) {
                    HapticFeedback.lightImpact();
                    engine.localAiServer.requireAuth = val;
                  },
                ),
                if (engine.localAiServer.requireAuth)
                  _buildApiTokenCard(context, engine),
                CardContents.turn(
                  title: _tr(
                    dict,
                    'local_server_allow_lan',
                    'Allow Local Network (LAN) Access',
                  ),
                  subtitle: _tr(
                    dict,
                    'local_server_allow_lan_desc',
                    'Bind to 0.0.0.0 so other devices on your Wi-Fi can connect',
                  ),
                  value: engine.localServerAllowLan,
                  action: () async {
                    HapticFeedback.lightImpact();
                    await engine
                        .setLocalServerAllowLan(!engine.localServerAllowLan);
                  },
                  switcher: (val) async {
                    HapticFeedback.lightImpact();
                    await engine.setLocalServerAllowLan(val);
                  },
                ),
                if (engine.localServerAllowLan)
                  _buildLanWarningBanner(context, dict),
                CardContents.tap(
                  title: _tr(dict, 'local_server_port', 'Port'),
                  subtitle: port.toString(),
                  trailing: Icon(
                    Icons.edit_rounded,
                    size: 20,
                    color: scheme.primary,
                  ),
                  action: () => _showPortDialog(context, engine),
                ),
                CardContents.tap(
                  title: _tr(
                    dict,
                    'local_server_refresh_ips',
                    'Refresh Network IPs',
                  ),
                  subtitle: engine.localServerUrls.join(' • '),
                  trailing: _isRefreshingIps
                      ? const SizedBox(
                          width: 18,
                          height: 18,
                          child: CircularProgressIndicator(strokeWidth: 2),
                        )
                      : Icon(
                          Icons.refresh_rounded,
                          size: 20,
                          color: scheme.primary,
                        ),
                  action: _isRefreshingIps
                      ? () {}
                      : () async {
                          HapticFeedback.lightImpact();
                          setState(() => _isRefreshingIps = true);
                          try {
                            await engine.refreshLocalServerUrls();
                          } finally {
                            if (mounted) {
                              setState(() => _isRefreshingIps = false);
                            }
                          }
                        },
                ),
              ],
            ]),

            // 3. Connection & Generic OpenAI Setup
            if (engine.localServerEnabled) ...[
              Category.settings(
                title: _tr(
                  dict,
                  'local_server_web_ui_and_api',
                  'Web UI & OpenAI Base URL',
                ),
                context: context,
              ),
              cards.cardGroup([
                if (engine.localAiServer.webUiEnabled)
                  ...engine.localServerUrls.map((url) {
                    final webUiUrl = _webUiUrlFromApiUrl(url);
                    return CardContents.tap(
                      title: _tr(
                        dict,
                        'local_server_web_ui',
                        'Web UI (Open in Browser)',
                      ),
                      subtitle: webUiUrl,
                      trailing: Icon(
                        Icons.public_rounded,
                        size: 20,
                        color: scheme.primary,
                      ),
                      action: () => _copyToClipboard(context, dict, webUiUrl),
                    );
                  }),
                ...engine.localServerUrls.map(
                  (url) => CardContents.tap(
                    title: _tr(dict, 'local_server_endpoint', 'OpenAI Base URL'),
                    subtitle: url,
                    trailing: Icon(
                      Icons.copy_rounded,
                      size: 20,
                      color: scheme.primary,
                    ),
                    action: () => _copyToClipboard(context, dict, url),
                  ),
                ),
                _buildModelIdsSummaryCard(context, engine),
                CardContents.tap(
                  title: _tr(
                    dict,
                    'local_server_adb_forward',
                    'ADB Forward Command',
                  ),
                  subtitle:
                      '$adbForwardCmd\n${_tr(dict, 'local_server_adb_forward_desc', 'Forward port over USB for local desktop clients')}',
                  trailing: Icon(
                    Icons.terminal_rounded,
                    size: 20,
                    color: scheme.primary,
                  ),
                  action: () => _copyToClipboard(context, dict, adbForwardCmd),
                ),
                CardContents.tap(
                  title: _tr(
                    dict,
                    'local_server_copy_curl',
                    'Copy Health Check (curl)',
                  ),
                  subtitle: curlHealthCmd,
                  trailing: Icon(
                    Icons.copy_rounded,
                    size: 20,
                    color: scheme.primary,
                  ),
                  action: () => _copyToClipboard(context, dict, curlHealthCmd),
                ),
              ]),
            ],

            // 4. Foreground Requirement Footer
            text.info(
              title: _tr(
                dict,
                'local_server_foreground_note',
                'Android AICore requires PAIOS to stay in the foreground while serving local API requests.',
              ),
              subtitle: '',
              action: () {},
              context: context,
            ),
          ],
        );
      },
    );
  }
}
