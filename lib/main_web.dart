import 'dart:async';

import 'package:flutter/material.dart';
import 'package:geminilocal/controllers/paios_chat_controller.dart';
import 'package:geminilocal/controllers/remote_paios_controller.dart';
import 'package:geminilocal/pages/chats.dart';
import 'package:provider/provider.dart';

void main() {
  WidgetsFlutterBinding.ensureInitialized();
  runApp(const PaiosWebApp());
}

/// Root Material 3 application for the PAIOS Local AI Web UI.
///
/// Mounts the real PAIOS [ChatsPage] 2-pane M3X UI backed by
/// [RemotePaiosController] over HTTP/SSE, syncing the host phone's Material You
/// color scheme automatically.
class PaiosWebApp extends StatefulWidget {
  const PaiosWebApp({super.key});

  @override
  State<PaiosWebApp> createState() => _PaiosWebAppState();
}

class _PaiosWebAppState extends State<PaiosWebApp> {
  late final RemotePaiosController _controller;

  @override
  void initState() {
    super.initState();
    _controller = RemotePaiosController();
    unawaited(_controller.init());
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return ChangeNotifierProvider<PaiosChatController>.value(
      value: _controller,
      child: AnimatedBuilder(
        animation: _controller,
        builder: (context, _) {
          final darkScheme = _controller.remoteDarkScheme ??
              ColorScheme.fromSeed(
                seedColor: const Color(0xFF7C83FF),
                brightness: Brightness.dark,
                surface: const Color(0xFF121212),
              );
          final lightScheme = _controller.remoteLightScheme ??
              ColorScheme.fromSeed(
                seedColor: const Color(0xFF4F46E5),
                brightness: Brightness.light,
              );

          return MaterialApp(
            title: 'PAIOS — Local AI',
            debugShowCheckedModeBanner: false,
            themeMode: _controller.remoteThemeMode,
            theme: ThemeData(
              useMaterial3: true,
              colorScheme: lightScheme,
              scaffoldBackgroundColor: lightScheme.surface,
            ),
            darkTheme: ThemeData(
              useMaterial3: true,
              colorScheme: darkScheme,
              scaffoldBackgroundColor: darkScheme.surface,
            ),
            home: _controller.requiresPairing
                ? _WebPairingGateScreen(controller: _controller)
                : const ChatsPage(),
          );
        },
      ),
    );
  }
}

class _WebPairingGateScreen extends StatefulWidget {
  final RemotePaiosController controller;

  const _WebPairingGateScreen({required this.controller});

  @override
  State<_WebPairingGateScreen> createState() => _WebPairingGateScreenState();
}

class _WebPairingGateScreenState extends State<_WebPairingGateScreen> {
  final TextEditingController _tokenController = TextEditingController();
  bool _obscureToken = true;

  @override
  void dispose() {
    _tokenController.dispose();
    super.dispose();
  }

  String _tr(String key, String fallback) {
    try {
      final value = widget.controller.dict.value(key).trim();
      if (value.isNotEmpty && value != key) {
        return value;
      }
    } catch (_) {}
    return fallback;
  }

  String _formatPairingCode(String raw) {
    final cleaned = raw.replaceAll(RegExp(r'\s+'), '');
    if (cleaned.length == 6) {
      return '${cleaned.substring(0, 3)} ${cleaned.substring(3)}';
    }
    return cleaned;
  }

  Future<void> _submitToken() async {
    await widget.controller.submitManualToken(_tokenController.text);
  }

  @override
  Widget build(BuildContext context) {
    final controller = widget.controller;
    final theme = Theme.of(context);
    final cs = theme.colorScheme;
    final isDark = theme.brightness == Brightness.dark;

    final appTitle = _tr('title', 'PAIOS');
    final serverTitle = _tr('local_server_title', 'Local AI Server');
    final tokenLabel = _tr('local_server_api_token', 'API Access Token');
    final connectLabel = _tr('gh_auth_save', 'Authenticate');

    final code = controller.pairingCode;
    final isPending = controller.isPairingPending;
    final expiresIn = controller.pairingExpiresInSec;
    final error = controller.pairingError;
    final hostUrl = controller.remoteBaseUrl;

    return Scaffold(
      body: SafeArea(
        child: Stack(
          children: [
            Positioned(
              top: 12,
              right: 12,
              child: IconButton(
                tooltip: isDark ? 'Switch to light theme' : 'Switch to dark theme',
                onPressed: controller.toggleThemeMode,
                icon: Icon(
                  isDark ? Icons.light_mode_rounded : Icons.dark_mode_rounded,
                ),
              ),
            ),
            Center(
              child: SingleChildScrollView(
                padding: const EdgeInsets.all(24),
                child: ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 440),
                  child: Card(
                    elevation: 0,
                    color: cs.surfaceContainerLow,
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(28),
                      side: BorderSide(
                        color: cs.outlineVariant.withValues(alpha: 0.6),
                      ),
                    ),
                    child: Padding(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 28,
                        vertical: 32,
                      ),
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          Center(
                            child: Container(
                              width: 64,
                              height: 64,
                              decoration: BoxDecoration(
                                color: cs.primaryContainer,
                                borderRadius: BorderRadius.circular(20),
                              ),
                              child: Icon(
                                Icons.phonelink_lock_rounded,
                                size: 32,
                                color: cs.onPrimaryContainer,
                              ),
                            ),
                          ),
                          const SizedBox(height: 20),
                          Text(
                            'Pair with $appTitle',
                            textAlign: TextAlign.center,
                            style: theme.textTheme.headlineSmall?.copyWith(
                              fontWeight: FontWeight.w700,
                            ),
                          ),
                          const SizedBox(height: 6),
                          Text(
                            serverTitle,
                            textAlign: TextAlign.center,
                            style: theme.textTheme.labelLarge?.copyWith(
                              color: cs.primary,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                          if (hostUrl != null && hostUrl.isNotEmpty) ...[
                            const SizedBox(height: 10),
                            Center(
                              child: Container(
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 12,
                                  vertical: 4,
                                ),
                                decoration: BoxDecoration(
                                  color: cs.surfaceContainerHigh,
                                  borderRadius: BorderRadius.circular(999),
                                ),
                                child: Text(
                                  hostUrl,
                                  style: theme.textTheme.labelSmall?.copyWith(
                                    fontFamily: 'monospace',
                                    color: cs.onSurfaceVariant,
                                  ),
                                ),
                              ),
                            ),
                          ],
                          const SizedBox(height: 16),
                          Text(
                            'Approve this browser session on your PAIOS host device to access chats and on-device AI.',
                            textAlign: TextAlign.center,
                            style: theme.textTheme.bodyMedium?.copyWith(
                              color: cs.onSurfaceVariant,
                            ),
                          ),
                          const SizedBox(height: 24),
                          if (isPending) ...[
                            Container(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 20,
                                vertical: 20,
                              ),
                              decoration: BoxDecoration(
                                color: cs.surfaceContainerHigh,
                                borderRadius: BorderRadius.circular(20),
                                border: Border.all(
                                  color: cs.primary.withValues(alpha: 0.35),
                                ),
                              ),
                              child: code != null && code.isNotEmpty
                                  ? Column(
                                      children: [
                                        SelectableText(
                                          _formatPairingCode(code),
                                          textAlign: TextAlign.center,
                                          style: theme.textTheme.displaySmall
                                              ?.copyWith(
                                            fontFamily: 'monospace',
                                            fontWeight: FontWeight.w700,
                                            letterSpacing: 6,
                                            color: cs.primary,
                                          ),
                                        ),
                                        const SizedBox(height: 12),
                                        Text(
                                          'Open PAIOS on your phone and approve this code in Settings → Local AI Server.',
                                          textAlign: TextAlign.center,
                                          style: theme.textTheme.bodySmall
                                              ?.copyWith(
                                            color: cs.onSurfaceVariant,
                                          ),
                                        ),
                                        const SizedBox(height: 14),
                                        Row(
                                          mainAxisAlignment:
                                              MainAxisAlignment.center,
                                          children: [
                                            SizedBox(
                                              width: 14,
                                              height: 14,
                                              child: CircularProgressIndicator(
                                                strokeWidth: 2,
                                                color: cs.primary,
                                              ),
                                            ),
                                            const SizedBox(width: 8),
                                            Text(
                                              expiresIn != null
                                                  ? 'Waiting for approval (${expiresIn}s)'
                                                  : 'Waiting for approval…',
                                              style: theme.textTheme.labelMedium
                                                  ?.copyWith(
                                                color: cs.onSurfaceVariant,
                                              ),
                                            ),
                                          ],
                                        ),
                                      ],
                                    )
                                  : Row(
                                      mainAxisAlignment:
                                          MainAxisAlignment.center,
                                      children: [
                                        SizedBox(
                                          width: 18,
                                          height: 18,
                                          child: CircularProgressIndicator(
                                            strokeWidth: 2.2,
                                            color: cs.primary,
                                          ),
                                        ),
                                        const SizedBox(width: 12),
                                        Text(
                                          'Requesting pairing code…',
                                          style: theme.textTheme.bodyMedium,
                                        ),
                                      ],
                                    ),
                            ),
                            const SizedBox(height: 16),
                            OutlinedButton.icon(
                              onPressed: () => controller.requestPairing(),
                              icon: const Icon(Icons.refresh_rounded, size: 18),
                              label: const Text('Request New Code'),
                            ),
                          ] else ...[
                            if (error != null && error.isNotEmpty) ...[
                              Container(
                                padding: const EdgeInsets.all(12),
                                margin: const EdgeInsets.only(bottom: 16),
                                decoration: BoxDecoration(
                                  color: cs.errorContainer,
                                  borderRadius: BorderRadius.circular(14),
                                ),
                                child: Row(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    Icon(
                                      Icons.error_outline_rounded,
                                      size: 20,
                                      color: cs.onErrorContainer,
                                    ),
                                    const SizedBox(width: 10),
                                    Expanded(
                                      child: Text(
                                        error,
                                        style: theme.textTheme.bodySmall
                                            ?.copyWith(
                                          color: cs.onErrorContainer,
                                        ),
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                            ],
                            FilledButton.icon(
                              onPressed: () => controller.requestPairing(),
                              style: FilledButton.styleFrom(
                                padding: const EdgeInsets.symmetric(
                                  vertical: 14,
                                  horizontal: 20,
                                ),
                              ),
                              icon: const Icon(Icons.link_rounded),
                              label: Text(
                                error != null ? 'Retry' : 'Request Pairing Code',
                              ),
                            ),
                          ],
                          const SizedBox(height: 16),
                          Divider(
                            color: cs.outlineVariant.withValues(alpha: 0.5),
                          ),
                          Theme(
                            data: theme.copyWith(
                              dividerColor: Colors.transparent,
                            ),
                            child: ExpansionTile(
                              tilePadding: EdgeInsets.zero,
                              childrenPadding: const EdgeInsets.only(top: 8),
                              title: Text(
                                'Or enter Bearer token',
                                style: theme.textTheme.labelLarge?.copyWith(
                                  color: cs.onSurfaceVariant,
                                ),
                              ),
                              children: [
                                TextField(
                                  controller: _tokenController,
                                  obscureText: _obscureToken,
                                  autocorrect: false,
                                  enableSuggestions: false,
                                  onSubmitted: (_) => _submitToken(),
                                  decoration: InputDecoration(
                                    labelText: tokenLabel,
                                    hintText: 'Paste Bearer token',
                                    border: OutlineInputBorder(
                                      borderRadius: BorderRadius.circular(14),
                                    ),
                                    suffixIcon: IconButton(
                                      tooltip: _obscureToken
                                          ? _tr(
                                              'local_server_token_reveal',
                                              'Reveal token',
                                            )
                                          : _tr(
                                              'local_server_token_hide',
                                              'Hide token',
                                            ),
                                      onPressed: () {
                                        setState(() {
                                          _obscureToken = !_obscureToken;
                                        });
                                      },
                                      icon: Icon(
                                        _obscureToken
                                            ? Icons.visibility_rounded
                                            : Icons.visibility_off_rounded,
                                      ),
                                    ),
                                  ),
                                ),
                                const SizedBox(height: 12),
                                SizedBox(
                                  width: double.infinity,
                                  child: FilledButton.tonal(
                                    onPressed: controller.isSubmittingManualToken
                                        ? null
                                        : _submitToken,
                                    child: controller.isSubmittingManualToken
                                        ? const SizedBox(
                                            width: 18,
                                            height: 18,
                                            child: CircularProgressIndicator(
                                              strokeWidth: 2,
                                            ),
                                          )
                                        : Text(connectLabel),
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
