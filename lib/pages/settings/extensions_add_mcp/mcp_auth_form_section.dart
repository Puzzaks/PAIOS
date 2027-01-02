import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:geminilocal/engine.dart';
import 'package:geminilocal/pages/support/elements.dart';
import 'package:geminilocal/services/mcp_client_service.dart';
import 'package:geminilocal/storage/mcp_directory_repository.dart';

import 'mcp_directory_browser.dart';
import 'mcp_oauth_flow_helper.dart';

/// Authentication selector, credential fields (Bearer / API Key / OAuth 2.0),
/// LAN HTTP opt-in toggle, error banner, and primary connect/save button.
class McpAuthFormSection extends StatelessWidget {
  final AIEngine engine;
  final String trimmedUrl;
  final McpDirectoryEntry? selectedDirectoryEntry;
  final McpAuthType authType;
  final McpApiKeyLocation apiKeyLocation;
  final bool isBusy;
  final bool isAuthorizingOAuth;
  final bool obscureToken;
  final bool obscureApiKeyValue;
  final bool allowInsecureLanHttp;
  final bool hasOAuthToken;
  final bool isOAuthExpiredWithoutRefresh;
  final bool hasUnsavedOAuthTokens;
  final bool canSubmit;
  final String primaryActionLabel;
  final String? errorMessage;

  final TextEditingController tokenController;
  final TextEditingController apiKeyNameController;
  final TextEditingController apiKeyValueController;
  final TextEditingController oauthClientIdController;
  final TextEditingController oauthAuthUrlController;
  final TextEditingController oauthTokenUrlController;
  final TextEditingController oauthScopeController;

  final ValueChanged<McpAuthType> onAuthTypeChanged;
  final ValueChanged<McpApiKeyLocation> onApiKeyLocationChanged;
  final VoidCallback onToggleObscureToken;
  final VoidCallback onToggleObscureApiKeyValue;
  final ValueChanged<bool> onAllowInsecureLanHttpChanged;
  final VoidCallback onClearError;
  final VoidCallback onStartOAuthFlow;
  final VoidCallback onSubmit;

  const McpAuthFormSection({
    super.key,
    required this.engine,
    required this.trimmedUrl,
    required this.selectedDirectoryEntry,
    required this.authType,
    required this.apiKeyLocation,
    required this.isBusy,
    required this.isAuthorizingOAuth,
    required this.obscureToken,
    required this.obscureApiKeyValue,
    required this.allowInsecureLanHttp,
    required this.hasOAuthToken,
    required this.isOAuthExpiredWithoutRefresh,
    required this.hasUnsavedOAuthTokens,
    required this.canSubmit,
    required this.primaryActionLabel,
    required this.errorMessage,
    required this.tokenController,
    required this.apiKeyNameController,
    required this.apiKeyValueController,
    required this.oauthClientIdController,
    required this.oauthAuthUrlController,
    required this.oauthTokenUrlController,
    required this.oauthScopeController,
    required this.onAuthTypeChanged,
    required this.onApiKeyLocationChanged,
    required this.onToggleObscureToken,
    required this.onToggleObscureApiKeyValue,
    required this.onAllowInsecureLanHttpChanged,
    required this.onClearError,
    required this.onStartOAuthFlow,
    required this.onSubmit,
  });

  String _t(String key, String fallback) {
    return engine.dict.tryValue(key) ?? fallback;
  }

  Widget _buildAuthTypeChip(McpAuthType type, String label, IconData icon) {
    return ChoiceChip(
      avatar: Icon(icon, size: 18),
      label: Text(label),
      selected: authType == type,
      onSelected: isBusy
          ? null
          : (isSelected) {
              if (!isSelected) return;
              HapticFeedback.selectionClick();
              onAuthTypeChanged(type);
            },
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final showLanHttpToggle = authType != McpAuthType.none &&
        McpClientService.isInsecureAuthUrl(
          trimmedUrl,
          authType,
          allowPrivateLan: false,
        ) &&
        McpClientService.isPrivateLanHost(
          Uri.tryParse(trimmedUrl)?.host ?? '',
        );

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Category.settings(
          title: engine.dict.tryValue("mcp_auth_section") ?? "Authentication",
          context: context,
        ),
        if (selectedDirectoryEntry != null &&
            selectedDirectoryEntry!.requiresSetup)
          Padding(
            padding: const EdgeInsets.fromLTRB(15, 0, 15, 10),
            child: Container(
              padding: const EdgeInsets.all(12),
              decoration: BoxDecoration(
                color: scheme.tertiaryContainer,
                borderRadius: BorderRadius.circular(14),
              ),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Icon(
                    Icons.tips_and_updates_rounded,
                    size: 18,
                    color: scheme.onTertiaryContainer,
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          selectedDirectoryEntry!.setupHint ??
                              _t(
                                "mcp_directory_setup_required_hint",
                                "This server requires authentication credentials before connecting.",
                              ),
                          style: theme.textTheme.bodySmall?.copyWith(
                            color: scheme.onTertiaryContainer,
                            height: 1.35,
                          ),
                        ),
                        if (selectedDirectoryEntry!.homepageUrl != null) ...[
                          const SizedBox(height: 6),
                          InkWell(
                            onTap: () =>
                                McpDirectoryBrowserSection.openDirectoryHomepage(
                              selectedDirectoryEntry!.homepageUrl!,
                            ),
                            child: Text(
                              _t(
                                "mcp_directory_setup_docs",
                                "Open setup documentation",
                              ),
                              style: theme.textTheme.labelMedium?.copyWith(
                                color: scheme.onTertiaryContainer,
                                fontWeight: FontWeight.w700,
                                decoration: TextDecoration.underline,
                              ),
                            ),
                          ),
                        ],
                      ],
                    ),
                  ),
                ],
              ),
            ),
          ),
        Padding(
          padding: const EdgeInsets.fromLTRB(18, 0, 18, 6),
          child: Text(
            _t("mcp_auth_type_label", "Auth type"),
            style: theme.textTheme.labelMedium?.copyWith(
              color: scheme.onSurfaceVariant,
            ),
          ),
        ),
        Padding(
          padding: const EdgeInsets.fromLTRB(15, 0, 15, 8),
          child: Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              _buildAuthTypeChip(
                McpAuthType.none,
                _t("mcp_auth_none", "None"),
                Icons.lock_open_rounded,
              ),
              _buildAuthTypeChip(
                McpAuthType.bearer,
                _t("mcp_auth_bearer", "Bearer"),
                Icons.vpn_key_rounded,
              ),
              _buildAuthTypeChip(
                McpAuthType.apiKey,
                _t("mcp_auth_api_key", "API Key"),
                Icons.key_rounded,
              ),
              _buildAuthTypeChip(
                McpAuthType.oauth,
                _t("mcp_auth_oauth", "OAuth 2.0"),
                Icons.verified_user_rounded,
              ),
            ],
          ),
        ),
        if (authType == McpAuthType.bearer)
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 15, vertical: 4),
            child: TextField(
              controller: tokenController,
              enabled: !isBusy,
              obscureText: obscureToken,
              autocorrect: false,
              onChanged: (_) => onClearError(),
              decoration: mcpFormFieldDecoration(
                scheme,
                labelText: engine.dict.value("mcp_server_token_label"),
                hintText: engine.dict.tryValue("mcp_server_token_hint") ??
                    engine.dict.value("mcp_server_token_label"),
                suffixIcon: IconButton(
                  onPressed: isBusy ? null : onToggleObscureToken,
                  icon: Icon(
                    obscureToken
                        ? Icons.visibility_rounded
                        : Icons.visibility_off_rounded,
                  ),
                ),
              ),
            ),
          ),
        if (authType == McpAuthType.apiKey) ...[
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 15, vertical: 4),
            child: TextField(
              controller: apiKeyNameController,
              enabled: !isBusy,
              autocorrect: false,
              onChanged: (_) => onClearError(),
              decoration: mcpFormFieldDecoration(
                scheme,
                labelText: _t("mcp_api_key_name_label", "Key name"),
                hintText: _t(
                  "mcp_api_key_name_hint",
                  "e.g. X-API-Key or api-key",
                ),
              ),
            ),
          ),
          const SizedBox(height: 4),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 15, vertical: 4),
            child: TextField(
              controller: apiKeyValueController,
              enabled: !isBusy,
              obscureText: obscureApiKeyValue,
              autocorrect: false,
              onChanged: (_) => onClearError(),
              decoration: mcpFormFieldDecoration(
                scheme,
                labelText: _t("mcp_api_key_value_label", "Key value"),
                hintText: _t("mcp_api_key_value_hint", "Enter API key"),
                suffixIcon: IconButton(
                  onPressed: isBusy ? null : onToggleObscureApiKeyValue,
                  icon: Icon(
                    obscureApiKeyValue
                        ? Icons.visibility_rounded
                        : Icons.visibility_off_rounded,
                  ),
                ),
              ),
            ),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(18, 10, 18, 6),
            child: Text(
              _t("mcp_api_key_add_to_label", "Add to"),
              style: theme.textTheme.labelMedium?.copyWith(
                color: scheme.onSurfaceVariant,
              ),
            ),
          ),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 15, vertical: 2),
            child: SizedBox(
              width: double.infinity,
              child: SegmentedButton<McpApiKeyLocation>(
                segments: [
                  ButtonSegment<McpApiKeyLocation>(
                    value: McpApiKeyLocation.header,
                    icon: const Icon(Icons.http_rounded, size: 18),
                    label: Text(_t("mcp_api_key_add_to_header", "Header")),
                  ),
                  ButtonSegment<McpApiKeyLocation>(
                    value: McpApiKeyLocation.query,
                    icon: const Icon(Icons.link_rounded, size: 18),
                    label: Text(_t("mcp_api_key_add_to_query", "Query Params")),
                  ),
                ],
                selected: <McpApiKeyLocation>{apiKeyLocation},
                onSelectionChanged: isBusy
                    ? null
                    : (selection) {
                        HapticFeedback.selectionClick();
                        onApiKeyLocationChanged(selection.first);
                      },
              ),
            ),
          ),
        ],
        if (authType == McpAuthType.oauth)
          McpOAuthSectionCard(
            engine: engine,
            isBusy: isBusy,
            isAuthorizingOAuth: isAuthorizingOAuth,
            hasOAuthToken: hasOAuthToken,
            isOAuthExpiredWithoutRefresh: isOAuthExpiredWithoutRefresh,
            hasUnsavedOAuthTokens: hasUnsavedOAuthTokens,
            clientIdController: oauthClientIdController,
            authUrlController: oauthAuthUrlController,
            tokenUrlController: oauthTokenUrlController,
            scopeController: oauthScopeController,
            onStartOAuthFlow: onStartOAuthFlow,
          ),
        if (showLanHttpToggle)
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 15, vertical: 4),
            child: Container(
              decoration: BoxDecoration(
                color: scheme.surfaceContainerLow,
                borderRadius: BorderRadius.circular(16),
                border: Border.all(
                  color: scheme.outlineVariant.withValues(alpha: 0.5),
                ),
              ),
              child: SwitchListTile(
                value: allowInsecureLanHttp,
                onChanged: isBusy ? null : onAllowInsecureLanHttpChanged,
                title: Text(engine.dict.value("mcp_allow_lan_http_title")),
                subtitle: Text(engine.dict.value("mcp_allow_lan_http_desc")),
              ),
            ),
          ),
        if (errorMessage != null)
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 15, vertical: 8),
            child: Container(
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
                    size: 18,
                    color: scheme.onErrorContainer,
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      errorMessage!,
                      style: theme.textTheme.bodySmall?.copyWith(
                        color: scheme.onErrorContainer,
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        Padding(
          padding: const EdgeInsets.fromLTRB(15, 16, 15, 32),
          child: SizedBox(
            width: double.infinity,
            child: FilledButton.icon(
              style: FilledButton.styleFrom(
                padding: const EdgeInsets.symmetric(vertical: 14),
              ),
              onPressed: canSubmit ? onSubmit : null,
              icon: isBusy
                  ? SizedBox(
                      width: 18,
                      height: 18,
                      child: CircularProgressIndicator(
                        strokeWidth: 2,
                        color: scheme.onPrimary,
                      ),
                    )
                  : const Icon(Icons.hub_rounded, size: 20),
              label: Text(primaryActionLabel),
            ),
          ),
        ),
      ],
    );
  }
}
