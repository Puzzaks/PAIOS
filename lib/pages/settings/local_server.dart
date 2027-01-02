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

part 'local_server/server_dashboard_card.dart';
part 'local_server/server_auth_token_card.dart';
part 'local_server/server_pairing_cards.dart';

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

/// Settings page for controlling the built-in OpenAI-compatible Local AI Server, LAN/USB mode, auth token, and Web UI pairing.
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

  Future<void> _requestNotificationPermissionIfNeeded() async {
    if (kIsWeb) return;
    try {
      await const MethodChannel('page.puzzak.paios/server')
          .invokeMethod<bool>('requestNotificationPermission');
    } catch (_) {}
  }

  /// Prompts the user to enter a valid TCP port (1024–65535) and restarts the server if changed.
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

  @override
  Widget build(BuildContext context) {
    final cards = Cards(context: context);

    return Consumer<AIEngine>(
      builder: (context, engine, child) {
        final dict = engine.dict;
        final scheme = Theme.of(context).colorScheme;
        final int port = engine.localServerPort;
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
                _PendingPairingRequestsCard(
                  engine: engine,
                  requests: pendingPairings,
                ),
              ]),
            ],

            // 1. Live Server Dashboard
            Category.settings(
              title: _tr(dict, 'local_server_status', 'Server Status'),
              context: context,
            ),
            cards.cardGroup([
              _ServerDashboardCard(engine: engine),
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
                _PairedSessionsCard(
                  engine: engine,
                  sessions: pairedSessions,
                ),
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
                ..._buildServerAuthControlItems(context, engine),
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
                  _ServerLanWarningBanner(dict: dict),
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
              cards.cardGroup(_buildServerConnectionCards(context, engine)),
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
