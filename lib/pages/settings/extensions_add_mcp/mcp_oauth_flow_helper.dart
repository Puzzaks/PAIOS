import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/material.dart';
import 'package:geminilocal/engine.dart';
import 'package:geminilocal/services/mcp_client_service.dart';
import 'package:geminilocal/services/mcp_oauth_service.dart';

/// Shared decoration builder for MCP server form fields.
InputDecoration mcpFormFieldDecoration(
  ColorScheme scheme, {
  String? labelText,
  required String hintText,
  Widget? suffixIcon,
}) {
  return InputDecoration(
    labelText: labelText,
    hintText: hintText,
    filled: true,
    fillColor: scheme.surfaceContainer,
    border: OutlineInputBorder(
      borderRadius: BorderRadius.circular(15),
      borderSide: BorderSide.none,
    ),
    enabledBorder: OutlineInputBorder(
      borderRadius: BorderRadius.circular(15),
      borderSide: BorderSide(
        color: scheme.outlineVariant.withValues(alpha: 0.5),
      ),
    ),
    focusedBorder: OutlineInputBorder(
      borderRadius: BorderRadius.circular(15),
      borderSide: BorderSide(color: scheme.primary, width: 2),
    ),
    suffixIcon: suffixIcon,
  );
}

/// Pure helpers and OAuth 2.0 PKCE authorization utilities for the Add/Edit MCP
/// Server page.
class McpOAuthFlowHelper {
  const McpOAuthFlowHelper._();

  static String _t(AIEngine engine, String key, String fallback) {
    return engine.dict.tryValue(key) ?? fallback;
  }

  static String normalizePresetUrl(String raw) {
    final trimmed = raw.trim();
    if (trimmed.isEmpty) return '';
    final uri = Uri.tryParse(trimmed);
    if (uri != null && uri.hasScheme && uri.host.isNotEmpty) {
      final normalized = uri
          .replace(
            scheme: uri.scheme.toLowerCase(),
            host: uri.host.toLowerCase(),
          )
          .toString();
      return normalized.replaceFirst(RegExp(r'/+$'), '');
    }
    return trimmed.toLowerCase().replaceFirst(RegExp(r'/+$'), '');
  }

  static bool isValidHttpUrl(String raw) {
    final trimmed = raw.trim();
    if (trimmed.isEmpty) return false;
    final uri = Uri.tryParse(trimmed);
    if (uri == null) return false;
    final scheme = uri.scheme.toLowerCase();
    return (scheme == 'http' || scheme == 'https') && uri.host.isNotEmpty;
  }

  static bool isTokenExpired(DateTime? expiresAt) {
    return expiresAt != null && !DateTime.now().isBefore(expiresAt);
  }

  static bool hasRefreshToken(String? refreshToken) {
    return refreshToken != null && refreshToken.trim().isNotEmpty;
  }

  static bool isExpiredWithoutRefresh({
    required String? accessToken,
    required String? refreshToken,
    required DateTime? expiresAt,
  }) {
    return accessToken != null &&
        accessToken.trim().isNotEmpty &&
        isTokenExpired(expiresAt) &&
        !hasRefreshToken(refreshToken);
  }

  static bool hasValidToken({
    required String? accessToken,
    required String? refreshToken,
    required DateTime? expiresAt,
  }) {
    return accessToken != null &&
        accessToken.trim().isNotEmpty &&
        (!isTokenExpired(expiresAt) || hasRefreshToken(refreshToken));
  }

  static String? resolveEffectiveClientId({
    required String manualClientId,
    required String? ephemeralClientId,
  }) {
    final manual = manualClientId.trim();
    if (manual.isNotEmpty) return manual;
    final ephemeral = ephemeralClientId?.trim();
    return (ephemeral != null && ephemeral.isNotEmpty) ? ephemeral : null;
  }

  static String? validateAuthTransportSecurity({
    required AIEngine engine,
    required String trimmedUrl,
    required McpAuthType authType,
    required bool allowInsecureLanHttp,
  }) {
    if (!McpClientService.isInsecureAuthUrl(
      trimmedUrl,
      authType,
      allowPrivateLan: allowInsecureLanHttp,
    )) {
      return null;
    }
    final host = Uri.tryParse(trimmedUrl)?.host ?? '';
    if (McpClientService.isPrivateLanHost(host)) {
      return engine.dict.value("mcp_insecure_http_lan_error");
    }
    return engine.dict.value("mcp_insecure_http_public_error");
  }

  /// Validates URL, transport security, and platform support before starting
  /// an OAuth 2.0 browser flow. Returns a localized error message or `null` if
  /// ready to authorize.
  static String? validateBeforeOAuth({
    required AIEngine engine,
    required String trimmedUrl,
    required bool allowInsecureLanHttp,
  }) {
    if (!isValidHttpUrl(trimmedUrl)) {
      return engine.dict.value("mcp_server_url_invalid");
    }
    final securityError = validateAuthTransportSecurity(
      engine: engine,
      trimmedUrl: trimmedUrl,
      authType: McpAuthType.oauth,
      allowInsecureLanHttp: allowInsecureLanHttp,
    );
    if (securityError != null) {
      return securityError;
    }
    if (kIsWeb) {
      return _t(
        engine,
        "mcp_oauth_web_unsupported",
        "Browser OAuth sign-in is not supported on web.",
      );
    }
    return null;
  }

  /// Executes OAuth 2.0 discovery, PKCE authorization, and token exchange.
  static Future<({McpOAuthTokenResult? result, String? errorMessage})>
      authorizeServer({
    required String mcpUrl,
    required String manualClientId,
    required String? clientSecret,
    required String authUrl,
    required String tokenUrl,
    required String scope,
  }) async {
    try {
      final trimmedClientId = manualClientId.trim();
      final trimmedAuthUrl = authUrl.trim();
      final trimmedTokenUrl = tokenUrl.trim();
      final trimmedScope = scope.trim();

      final result = await McpOAuthService.authorize(
        mcpUrl: mcpUrl,
        clientId: trimmedClientId.isEmpty ? null : trimmedClientId,
        clientSecret: clientSecret,
        authorizationEndpoint: trimmedAuthUrl.isEmpty ? null : trimmedAuthUrl,
        tokenEndpoint: trimmedTokenUrl.isEmpty ? null : trimmedTokenUrl,
        scope: trimmedScope.isEmpty ? null : trimmedScope,
      );
      return (result: result, errorMessage: null);
    } on McpOAuthException catch (e) {
      return (result: null, errorMessage: e.message);
    } catch (e) {
      return (result: null, errorMessage: e.toString());
    }
  }

  /// Prompts the user before discarding newly acquired unsaved OAuth tokens.
  static Future<bool> confirmDiscardUnsavedOAuth(
    BuildContext context,
    AIEngine engine,
  ) async {
    final discard = await showDialog<bool>(
      context: context,
      builder: (dialogContext) {
        final scheme = Theme.of(dialogContext).colorScheme;
        return AlertDialog(
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(24),
          ),
          title: Text(engine.dict.value("mcp_oauth_discard_title")),
          content: Text(engine.dict.value("mcp_oauth_discard_desc")),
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
              child: Text(engine.dict.value("mcp_oauth_discard_action")),
            ),
          ],
        );
      },
    );
    return discard == true;
  }
}

/// OAuth 2.0 status, browser sign-in trigger, and advanced endpoint override
/// card rendered when `McpAuthType.oauth` is selected.
class McpOAuthSectionCard extends StatelessWidget {
  final AIEngine engine;
  final bool isBusy;
  final bool isAuthorizingOAuth;
  final bool hasOAuthToken;
  final bool isOAuthExpiredWithoutRefresh;
  final bool hasUnsavedOAuthTokens;
  final TextEditingController clientIdController;
  final TextEditingController authUrlController;
  final TextEditingController tokenUrlController;
  final TextEditingController scopeController;
  final VoidCallback onStartOAuthFlow;

  const McpOAuthSectionCard({
    super.key,
    required this.engine,
    required this.isBusy,
    required this.isAuthorizingOAuth,
    required this.hasOAuthToken,
    required this.isOAuthExpiredWithoutRefresh,
    required this.hasUnsavedOAuthTokens,
    required this.clientIdController,
    required this.authUrlController,
    required this.tokenUrlController,
    required this.scopeController,
    required this.onStartOAuthFlow,
  });

  String _t(String key, String fallback) {
    return engine.dict.tryValue(key) ?? fallback;
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final isDark = theme.brightness == Brightness.dark;
    final successColor =
        isDark ? Colors.green.shade300 : Colors.green.shade700;

    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 15, vertical: 4),
      child: Container(
        decoration: BoxDecoration(
          color: scheme.surfaceContainerLow,
          borderRadius: BorderRadius.circular(16),
          border: Border.all(
            color: scheme.outlineVariant.withValues(alpha: 0.5),
          ),
        ),
        padding: const EdgeInsets.all(14),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              _t(
                "mcp_oauth_desc",
                "Sign in through your browser using OAuth 2.0.",
              ),
              style: theme.textTheme.bodySmall?.copyWith(
                color: scheme.onSurfaceVariant,
                height: 1.35,
              ),
            ),
            const SizedBox(height: 10),
            Row(
              children: [
                Icon(
                  hasOAuthToken
                      ? Icons.check_circle_rounded
                      : isOAuthExpiredWithoutRefresh
                          ? Icons.warning_amber_rounded
                          : Icons.info_outline_rounded,
                  size: 18,
                  color: hasOAuthToken
                      ? successColor
                      : isOAuthExpiredWithoutRefresh
                          ? scheme.error
                          : scheme.onSurfaceVariant,
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    hasOAuthToken
                        ? _t("mcp_oauth_connected", "Signed in")
                        : isOAuthExpiredWithoutRefresh
                            ? engine.dict.value("mcp_oauth_expired_reauth")
                            : _t("mcp_oauth_not_connected", "Not signed in"),
                    style: theme.textTheme.bodyMedium?.copyWith(
                      color: hasOAuthToken
                          ? successColor
                          : isOAuthExpiredWithoutRefresh
                              ? scheme.error
                              : scheme.onSurfaceVariant,
                      fontWeight:
                          (hasOAuthToken || isOAuthExpiredWithoutRefresh)
                              ? FontWeight.w600
                              : FontWeight.normal,
                    ),
                  ),
                ),
              ],
            ),
            if (hasUnsavedOAuthTokens) ...[
              const SizedBox(height: 10),
              Container(
                padding: const EdgeInsets.all(10),
                decoration: BoxDecoration(
                  color: scheme.tertiaryContainer,
                  borderRadius: BorderRadius.circular(12),
                ),
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Icon(
                      Icons.save_outlined,
                      size: 18,
                      color: scheme.onTertiaryContainer,
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        engine.dict.value("mcp_oauth_unsaved_banner"),
                        style: theme.textTheme.bodySmall?.copyWith(
                          color: scheme.onTertiaryContainer,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ],
            const SizedBox(height: 12),
            SizedBox(
              width: double.infinity,
              child: FilledButton.tonalIcon(
                onPressed: isBusy ? null : onStartOAuthFlow,
                icon: isAuthorizingOAuth
                    ? const SizedBox(
                        width: 16,
                        height: 16,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      )
                    : const Icon(Icons.login_rounded, size: 18),
                label: Text(
                  isAuthorizingOAuth
                      ? _t("mcp_oauth_signing_in", "Signing in...")
                      : (hasOAuthToken || isOAuthExpiredWithoutRefresh)
                          ? _t("mcp_oauth_reauthenticate", "Re-authenticate")
                          : _t("mcp_oauth_sign_in", "Sign in with Browser"),
                ),
              ),
            ),
            const SizedBox(height: 4),
            Theme(
              data: theme.copyWith(dividerColor: Colors.transparent),
              child: ExpansionTile(
                tilePadding: EdgeInsets.zero,
                childrenPadding: const EdgeInsets.only(top: 8),
                title: Text(
                  _t("mcp_oauth_advanced", "Advanced OAuth settings"),
                  style: theme.textTheme.labelLarge?.copyWith(
                    color: scheme.onSurfaceVariant,
                  ),
                ),
                children: [
                  TextField(
                    controller: clientIdController,
                    enabled: !isBusy,
                    autocorrect: false,
                    decoration: mcpFormFieldDecoration(
                      scheme,
                      labelText: _t(
                        "mcp_oauth_client_id_label",
                        "Client ID (optional)",
                      ),
                      hintText: _t(
                        "mcp_oauth_client_id_label",
                        "Client ID (optional)",
                      ),
                    ),
                  ),
                  const SizedBox(height: 8),
                  TextField(
                    controller: authUrlController,
                    enabled: !isBusy,
                    keyboardType: TextInputType.url,
                    autocorrect: false,
                    decoration: mcpFormFieldDecoration(
                      scheme,
                      labelText: _t(
                        "mcp_oauth_auth_url_label",
                        "Authorization URL (optional)",
                      ),
                      hintText: _t(
                        "mcp_oauth_auth_url_label",
                        "Authorization URL (optional)",
                      ),
                    ),
                  ),
                  const SizedBox(height: 8),
                  TextField(
                    controller: tokenUrlController,
                    enabled: !isBusy,
                    keyboardType: TextInputType.url,
                    autocorrect: false,
                    decoration: mcpFormFieldDecoration(
                      scheme,
                      labelText: _t(
                        "mcp_oauth_token_url_label",
                        "Token URL (optional)",
                      ),
                      hintText: _t(
                        "mcp_oauth_token_url_label",
                        "Token URL (optional)",
                      ),
                    ),
                  ),
                  const SizedBox(height: 8),
                  TextField(
                    controller: scopeController,
                    enabled: !isBusy,
                    autocorrect: false,
                    decoration: mcpFormFieldDecoration(
                      scheme,
                      labelText: _t(
                        "mcp_oauth_scope_label",
                        "Scope (optional)",
                      ),
                      hintText: _t(
                        "mcp_oauth_scope_label",
                        "Scope (optional)",
                      ),
                    ),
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
