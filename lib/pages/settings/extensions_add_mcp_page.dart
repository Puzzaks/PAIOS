part of 'extensions.dart';

class _AddMcpServerPage extends StatefulWidget {
  final McpServerConfig? existingServer;

  const _AddMcpServerPage({this.existingServer});

  @override
  State<_AddMcpServerPage> createState() => _AddMcpServerPageState();
}

class _AddMcpServerPageState extends State<_AddMcpServerPage> {
  static const List<({String label, String url})> _presets = [
    (label: 'You.com', url: 'https://api.you.com/mcp/free'),
    (label: 'PromptQuorum', url: 'https://www.promptquorum.com/api/mcp'),
    (label: 'DeepWiki', url: 'https://mcp.deepwiki.com/mcp'),
  ];

  final TextEditingController _urlController = TextEditingController();
  final TextEditingController _nameController = TextEditingController();
  final TextEditingController _mentionController = TextEditingController();
  final TextEditingController _tokenController = TextEditingController();
  final TextEditingController _apiKeyNameController = TextEditingController();
  final TextEditingController _apiKeyValueController = TextEditingController();
  final TextEditingController _oauthClientIdController =
      TextEditingController();
  final TextEditingController _oauthAuthUrlController = TextEditingController();
  final TextEditingController _oauthTokenUrlController =
      TextEditingController();
  final TextEditingController _oauthScopeController = TextEditingController();

  McpAuthType _authType = McpAuthType.none;
  McpApiKeyLocation _apiKeyLocation = McpApiKeyLocation.header;
  bool _isConnecting = false;
  bool _isAuthorizingOAuth = false;
  bool _obscureToken = true;
  bool _obscureApiKeyValue = true;
  bool _allowInsecureLanHttp = false;
  bool _hasUnsavedOAuthTokens = false;
  String _lastNormalizedUrl = '';
  String? _oauthEphemeralClientId;
  String? _oauthClientSecret;
  String? _oauthAccessToken;
  String? _oauthRefreshToken;
  DateTime? _oauthTokenExpiresAt;
  String? _errorMessage;
  String? _selectedDirectoryCategory;
  McpDirectoryEntry? _selectedDirectoryEntry;

  bool get _isEditing => widget.existingServer != null;

  bool get _isBusy => _isConnecting || _isAuthorizingOAuth;

  bool get _isOAuthTokenExpired =>
      _oauthTokenExpiresAt != null &&
      !DateTime.now().isBefore(_oauthTokenExpiresAt!);

  bool get _hasOAuthRefreshToken =>
      _oauthRefreshToken != null && _oauthRefreshToken!.trim().isNotEmpty;

  bool get _isOAuthExpiredWithoutRefresh =>
      _oauthAccessToken != null &&
      _oauthAccessToken!.trim().isNotEmpty &&
      _isOAuthTokenExpired &&
      !_hasOAuthRefreshToken;

  bool get _hasOAuthToken =>
      _oauthAccessToken != null &&
      _oauthAccessToken!.trim().isNotEmpty &&
      (!_isOAuthTokenExpired || _hasOAuthRefreshToken);

  String? get _effectiveOAuthClientId {
    final manual = _oauthClientIdController.text.trim();
    if (manual.isNotEmpty) return manual;
    final ephemeral = _oauthEphemeralClientId?.trim();
    return (ephemeral != null && ephemeral.isNotEmpty) ? ephemeral : null;
  }

  String _t(AIEngine engine, String key, String fallback) {
    return engine.dict.tryValue(key) ?? fallback;
  }

  @override
  void initState() {
    super.initState();
    McpDirectoryRepository.instance.addListener(_onDirectoryChanged);
    McpDirectoryRepository.instance.ensureInitialized();
    final existing = widget.existingServer;
    if (existing != null) {
      _nameController.text = existing.name;
      _mentionController.text = existing.id;
      _urlController.text = existing.url;
      _lastNormalizedUrl = _normalizePresetUrl(existing.url);
      _authType = existing.authType;
      _allowInsecureLanHttp = existing.allowInsecureLanHttp;
      if (existing.bearerToken != null) {
        _tokenController.text = existing.bearerToken!;
      }
      if (existing.apiKeyName != null) {
        _apiKeyNameController.text = existing.apiKeyName!;
      }
      if (existing.apiKeyValue != null) {
        _apiKeyValueController.text = existing.apiKeyValue!;
      }
      _apiKeyLocation = existing.apiKeyLocation;
      if (existing.oauthClientId != null &&
          existing.oauthClientId!.trim().isNotEmpty) {
        if (McpOAuthService.isEphemeralLoopbackClientId(
          existing.oauthClientId,
        )) {
          _oauthEphemeralClientId = existing.oauthClientId!.trim();
        } else {
          _oauthClientIdController.text = existing.oauthClientId!.trim();
        }
      }
      _oauthClientSecret = existing.oauthClientSecret;
      if (existing.oauthAuthorizationEndpoint != null) {
        _oauthAuthUrlController.text = existing.oauthAuthorizationEndpoint!;
      }
      if (existing.oauthTokenEndpoint != null) {
        _oauthTokenUrlController.text = existing.oauthTokenEndpoint!;
      }
      if (existing.oauthScope != null) {
        _oauthScopeController.text = existing.oauthScope!;
      }
      _oauthAccessToken = existing.oauthAccessToken;
      _oauthRefreshToken = existing.oauthRefreshToken;
      _oauthTokenExpiresAt = existing.oauthTokenExpiresAt;
    }
  }

  void _clearOAuthStateForUrlChange() {
    _oauthAccessToken = null;
    _oauthRefreshToken = null;
    _oauthTokenExpiresAt = null;
    _oauthClientSecret = null;
    _oauthEphemeralClientId = null;
    _hasUnsavedOAuthTokens = false;
    _allowInsecureLanHttp = false;
    _oauthClientIdController.clear();
    _oauthAuthUrlController.clear();
    _oauthTokenUrlController.clear();
    _oauthScopeController.clear();
  }

  String? _validateAuthTransportSecurity(
    AIEngine engine,
    String trimmedUrl,
    McpAuthType authType,
  ) {
    if (!McpClientService.isInsecureAuthUrl(
      trimmedUrl,
      authType,
      allowPrivateLan: _allowInsecureLanHttp,
    )) {
      return null;
    }
    final host = Uri.tryParse(trimmedUrl)?.host ?? '';
    if (McpClientService.isPrivateLanHost(host)) {
      return engine.dict.value("mcp_insecure_http_lan_error");
    }
    return engine.dict.value("mcp_insecure_http_public_error");
  }

  Future<void> _confirmDiscardUnsavedOAuth(AIEngine engine) async {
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
    if (discard == true && mounted) {
      setState(() => _hasUnsavedOAuthTokens = false);
      Navigator.of(context).pop();
    }
  }

  @override
  void dispose() {
    McpDirectoryRepository.instance.removeListener(_onDirectoryChanged);
    _urlController.dispose();
    _nameController.dispose();
    _mentionController.dispose();
    _tokenController.dispose();
    _apiKeyNameController.dispose();
    _apiKeyValueController.dispose();
    _oauthClientIdController.dispose();
    _oauthAuthUrlController.dispose();
    _oauthTokenUrlController.dispose();
    _oauthScopeController.dispose();
    super.dispose();
  }

  static String _normalizePresetUrl(String raw) {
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

  bool _isValidHttpUrl(String raw) {
    final trimmed = raw.trim();
    if (trimmed.isEmpty) return false;
    final uri = Uri.tryParse(trimmed);
    if (uri == null) return false;
    final scheme = uri.scheme.toLowerCase();
    return (scheme == 'http' || scheme == 'https') && uri.host.isNotEmpty;
  }

  InputDecoration _fieldDecoration(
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

  Future<bool> _startOAuthFlow(AIEngine engine) async {
    final trimmedUrl = _urlController.text.trim();
    if (!_isValidHttpUrl(trimmedUrl)) {
      setState(() {
        _errorMessage = engine.dict.value("mcp_server_url_invalid");
      });
      return false;
    }

    final securityError = _validateAuthTransportSecurity(
      engine,
      trimmedUrl,
      McpAuthType.oauth,
    );
    if (securityError != null) {
      setState(() {
        _errorMessage = securityError;
      });
      return false;
    }

    if (kIsWeb) {
      setState(() {
        _errorMessage = _t(
          engine,
          "mcp_oauth_web_unsupported",
          "Browser OAuth sign-in is not supported on web.",
        );
      });
      return false;
    }

    setState(() {
      _isAuthorizingOAuth = true;
      _errorMessage = null;
    });

    try {
      final trimmedClientId = _oauthClientIdController.text.trim();
      final trimmedAuthUrl = _oauthAuthUrlController.text.trim();
      final trimmedTokenUrl = _oauthTokenUrlController.text.trim();
      final trimmedScope = _oauthScopeController.text.trim();

      final result = await McpOAuthService.authorize(
        mcpUrl: trimmedUrl,
        clientId: trimmedClientId.isEmpty ? null : trimmedClientId,
        clientSecret: _oauthClientSecret,
        authorizationEndpoint: trimmedAuthUrl.isEmpty ? null : trimmedAuthUrl,
        tokenEndpoint: trimmedTokenUrl.isEmpty ? null : trimmedTokenUrl,
        scope: trimmedScope.isEmpty ? null : trimmedScope,
      );

      if (!mounted) return false;
      HapticFeedback.mediumImpact();

      final returnedClientId = result.clientId?.trim();
      final isEphemeral = result.isEphemeralClient ||
          McpOAuthService.isEphemeralLoopbackClientId(returnedClientId);

      setState(() {
        _isAuthorizingOAuth = false;
        _authType = McpAuthType.oauth;
        _oauthAccessToken = result.accessToken;
        _oauthRefreshToken = result.refreshToken;
        _oauthTokenExpiresAt = result.expiresAt;
        if (returnedClientId != null && returnedClientId.isNotEmpty) {
          if (isEphemeral) {
            _oauthEphemeralClientId = returnedClientId;
          } else {
            _oauthEphemeralClientId = null;
            _oauthClientIdController.text = returnedClientId;
          }
        }
        _oauthClientSecret = result.clientSecret ?? _oauthClientSecret;
        if (result.authorizationEndpoint.trim().isNotEmpty) {
          _oauthAuthUrlController.text = result.authorizationEndpoint.trim();
        }
        if (result.tokenEndpoint.trim().isNotEmpty) {
          _oauthTokenUrlController.text = result.tokenEndpoint.trim();
        }
        if (result.scope != null && result.scope!.trim().isNotEmpty) {
          _oauthScopeController.text = result.scope!.trim();
        }
      });

      if (_isEditing) {
        final existing = widget.existingServer!;
        final trimmedName = _nameController.text.trim();
        final effectiveClientId = _effectiveOAuthClientId;
        final updatedAuthUrl = _oauthAuthUrlController.text.trim();
        final updatedTokenUrl = _oauthTokenUrlController.text.trim();
        final updatedScope = _oauthScopeController.text.trim();
        final updated = McpServerConfig(
          id: existing.id,
          name: trimmedName.isEmpty ? existing.name : trimmedName,
          url: trimmedUrl,
          authType: McpAuthType.oauth,
          bearerToken: null,
          apiKeyName: null,
          apiKeyValue: null,
          apiKeyLocation: _apiKeyLocation,
          oauthClientId: effectiveClientId,
          oauthClientSecret: _oauthClientSecret,
          oauthAuthorizationEndpoint:
              updatedAuthUrl.isNotEmpty ? updatedAuthUrl : null,
          oauthTokenEndpoint:
              updatedTokenUrl.isNotEmpty ? updatedTokenUrl : null,
          oauthScope: updatedScope.isNotEmpty ? updatedScope : null,
          oauthAccessToken: _oauthAccessToken,
          oauthRefreshToken: _oauthRefreshToken,
          oauthTokenExpiresAt: _oauthTokenExpiresAt,
          allowInsecureLanHttp: _allowInsecureLanHttp,
          enabled: existing.enabled,
          description: existing.description,
          tools: existing.tools,
          lastSyncedAt: existing.lastSyncedAt,
          lastError: null,
        );
        await engine.updateMcpServer(updated, rediscover: false);
        if (mounted) {
          setState(() => _hasUnsavedOAuthTokens = false);
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(
              content: Text(engine.dict.value("mcp_oauth_saved")),
              duration: const Duration(seconds: 2),
            ),
          );
        }
      } else {
        setState(() => _hasUnsavedOAuthTokens = true);
      }

      return true;
    } on McpOAuthException catch (e) {
      if (!mounted) return false;
      setState(() {
        _isAuthorizingOAuth = false;
        _errorMessage = e.message;
      });
      return false;
    } catch (e) {
      if (!mounted) return false;
      setState(() {
        _isAuthorizingOAuth = false;
        _errorMessage = e.toString();
      });
      return false;
    }
  }

  Future<void> _submit(AIEngine engine) async {
    final trimmedUrl = _urlController.text.trim();
    if (!_isValidHttpUrl(trimmedUrl)) {
      setState(() {
        _errorMessage = engine.dict.value("mcp_server_url_invalid");
      });
      return;
    }

    final securityError = _validateAuthTransportSecurity(
      engine,
      trimmedUrl,
      _authType,
    );
    if (securityError != null) {
      setState(() {
        _errorMessage = securityError;
      });
      return;
    }

    final trimmedApiKeyName = _apiKeyNameController.text.trim();
    final trimmedApiKeyValue = _apiKeyValueController.text.trim();
    if (_authType == McpAuthType.apiKey &&
        (trimmedApiKeyName.isEmpty || trimmedApiKeyValue.isEmpty)) {
      setState(() {
        _errorMessage = _t(
          engine,
          "mcp_api_key_required",
          "Please enter both API key name and value.",
        );
      });
      return;
    }

    if (_authType == McpAuthType.oauth && !_hasOAuthToken) {
      final authorized = await _startOAuthFlow(engine);
      if (!authorized || !mounted) return;
    }

    final trimmedName = _nameController.text.trim();
    final trimmedToken = _tokenController.text.trim();
    final effectiveClientId = _effectiveOAuthClientId;
    final trimmedAuthUrl = _oauthAuthUrlController.text.trim();
    final trimmedTokenUrl = _oauthTokenUrlController.text.trim();
    final trimmedScope = _oauthScopeController.text.trim();

    setState(() {
      _isConnecting = true;
      _errorMessage = null;
    });

    try {
      final bearerToken =
          _authType == McpAuthType.bearer && trimmedToken.isNotEmpty
              ? trimmedToken
              : null;
      final apiKeyName =
          _authType == McpAuthType.apiKey && trimmedApiKeyName.isNotEmpty
              ? trimmedApiKeyName
              : null;
      final apiKeyValue =
          _authType == McpAuthType.apiKey && trimmedApiKeyValue.isNotEmpty
              ? trimmedApiKeyValue
              : null;
      final oauthClientId =
          _authType == McpAuthType.oauth ? effectiveClientId : null;
      final oauthClientSecret =
          _authType == McpAuthType.oauth ? _oauthClientSecret : null;
      final oauthAuthEndpoint =
          _authType == McpAuthType.oauth && trimmedAuthUrl.isNotEmpty
              ? trimmedAuthUrl
              : null;
      final oauthTokenEndpoint =
          _authType == McpAuthType.oauth && trimmedTokenUrl.isNotEmpty
              ? trimmedTokenUrl
              : null;
      final oauthScope =
          _authType == McpAuthType.oauth && trimmedScope.isNotEmpty
              ? trimmedScope
              : null;
      final oauthAccessToken =
          _authType == McpAuthType.oauth ? _oauthAccessToken : null;
      final oauthRefreshToken =
          _authType == McpAuthType.oauth ? _oauthRefreshToken : null;
      final oauthTokenExpiresAt =
          _authType == McpAuthType.oauth ? _oauthTokenExpiresAt : null;

      if (_isEditing) {
        final existing = widget.existingServer!;
        final updated = McpServerConfig(
          id: existing.id,
          name: trimmedName.isEmpty ? existing.name : trimmedName,
          url: trimmedUrl,
          authType: _authType,
          bearerToken: bearerToken,
          apiKeyName: apiKeyName,
          apiKeyValue: apiKeyValue,
          apiKeyLocation: _apiKeyLocation,
          oauthClientId: oauthClientId,
          oauthClientSecret: oauthClientSecret,
          oauthAuthorizationEndpoint: oauthAuthEndpoint,
          oauthTokenEndpoint: oauthTokenEndpoint,
          oauthScope: oauthScope,
          oauthAccessToken: oauthAccessToken,
          oauthRefreshToken: oauthRefreshToken,
          oauthTokenExpiresAt: oauthTokenExpiresAt,
          allowInsecureLanHttp: _allowInsecureLanHttp,
          enabled: existing.enabled,
          description: existing.description,
          tools: existing.tools,
          lastSyncedAt: existing.lastSyncedAt,
          lastError: null,
        );
        await engine.updateMcpServer(updated, rediscover: true);
      } else {
        await engine.addMcpServer(
          url: trimmedUrl,
          name: trimmedName.isEmpty ? null : trimmedName,
          authType: _authType,
          bearerToken: bearerToken,
          apiKeyName: apiKeyName,
          apiKeyValue: apiKeyValue,
          apiKeyLocation: _apiKeyLocation,
          oauthClientId: oauthClientId,
          oauthClientSecret: oauthClientSecret,
          oauthAuthorizationEndpoint: oauthAuthEndpoint,
          oauthTokenEndpoint: oauthTokenEndpoint,
          oauthScope: oauthScope,
          oauthAccessToken: oauthAccessToken,
          oauthRefreshToken: oauthRefreshToken,
          oauthTokenExpiresAt: oauthTokenExpiresAt,
        );
      }

      if (!mounted) return;
      _hasUnsavedOAuthTokens = false;
      HapticFeedback.mediumImpact();
      Navigator.of(context).pop();
    } on McpException catch (e) {
      if (!mounted) return;
      setState(() {
        _isConnecting = false;
        _errorMessage = e.message;
      });
    } on McpOAuthException catch (e) {
      if (!mounted) return;
      setState(() {
        _isConnecting = false;
        _errorMessage = e.message;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _isConnecting = false;
        _errorMessage = e.toString();
      });
    }
  }

  void _onDirectoryChanged() {
    if (mounted) {
      setState(() {});
    }
  }

  static McpAuthType _mapDirectoryAuthType(String raw) {
    switch (raw.trim().toLowerCase()) {
      case 'bearer':
        return McpAuthType.bearer;
      case 'api_key':
      case 'apikey':
      case 'api-key':
        return McpAuthType.apiKey;
      case 'oauth':
      case 'oauth2':
        return McpAuthType.oauth;
      default:
        return McpAuthType.none;
    }
  }

  static String _formatDirectoryCategory(String raw) {
    final trimmed = raw.trim();
    if (trimmed.isEmpty) return 'Other';
    return trimmed
        .split(RegExp(r'[\s_-]+'))
        .where((part) => part.isNotEmpty)
        .map((part) => '${part[0].toUpperCase()}${part.substring(1)}')
        .join(' ');
  }

  ({String label, IconData icon}) _directoryAuthBadge(
    AIEngine engine,
    String rawAuthType,
  ) {
    switch (_mapDirectoryAuthType(rawAuthType)) {
      case McpAuthType.bearer:
        return (
          label: _t(engine, "mcp_auth_bearer", "Bearer"),
          icon: Icons.vpn_key_rounded,
        );
      case McpAuthType.apiKey:
        return (
          label: _t(engine, "mcp_auth_api_key", "API Key"),
          icon: Icons.key_rounded,
        );
      case McpAuthType.oauth:
        return (
          label: _t(engine, "mcp_auth_oauth", "OAuth 2.0"),
          icon: Icons.verified_user_rounded,
        );
      case McpAuthType.none:
        return (
          label: _t(engine, "mcp_auth_none", "No Auth"),
          icon: Icons.lock_open_rounded,
        );
    }
  }

  void _applyDirectoryEntry(McpDirectoryEntry entry) {
    HapticFeedback.selectionClick();
    setState(() {
      _nameController.text = entry.name;
      _mentionController.text = entry.mention;
      _urlController.text = entry.url;
      _lastNormalizedUrl = _normalizePresetUrl(entry.url);
      _clearOAuthStateForUrlChange();
      _authType = _mapDirectoryAuthType(entry.authType);
      _selectedDirectoryEntry = entry;
      _errorMessage = null;
    });
  }

  Future<void> _openDirectoryHomepage(String rawUrl) async {
    final uri = Uri.tryParse(rawUrl.trim());
    if (uri == null) return;
    try {
      await launchUrl(uri, mode: LaunchMode.externalApplication);
    } catch (_) {}
  }

  Widget _buildCuratedDirectorySection(
    BuildContext context,
    AIEngine engine,
    ThemeData theme,
    ColorScheme scheme,
    Set<String> existingUrls,
  ) {
    final repo = McpDirectoryRepository.instance;
    final allEntries = repo.entries;
    if (allEntries.isEmpty) {
      return const SizedBox.shrink();
    }

    final categories = repo.categories;
    final selectedCat = _selectedDirectoryCategory;
    final filteredEntries = selectedCat == null
        ? allEntries
        : allEntries
            .where(
              (e) => e.category.toLowerCase() == selectedCat.toLowerCase(),
            )
            .toList(growable: false);
    final currentNormalizedUrl = _normalizePresetUrl(_urlController.text);

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            Expanded(
              child: Category.settings(
                title: _t(
                  engine,
                  "mcp_directory_title",
                  "Curated MCP Directory",
                ),
                context: context,
              ),
            ),
            Padding(
              padding: const EdgeInsetsDirectional.only(end: 12),
              child: IconButton(
                tooltip: _t(
                  engine,
                  "mcp_directory_refresh",
                  "Refresh directory",
                ),
                onPressed: (_isBusy || repo.isRefreshing)
                    ? null
                    : () {
                        HapticFeedback.selectionClick();
                        repo.refresh(force: true);
                      },
                icon: repo.isRefreshing
                    ? const SizedBox(
                        width: 18,
                        height: 18,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      )
                    : const Icon(Icons.refresh_rounded, size: 20),
              ),
            ),
          ],
        ),
        SingleChildScrollView(
          scrollDirection: Axis.horizontal,
          padding: const EdgeInsets.symmetric(horizontal: 15, vertical: 4),
          child: Row(
            children: [
              ChoiceChip(
                label: Text(_t(engine, "mcp_directory_cat_all", "All")),
                selected: selectedCat == null,
                onSelected: _isBusy
                    ? null
                    : (selected) {
                        if (!selected) return;
                        HapticFeedback.selectionClick();
                        setState(() => _selectedDirectoryCategory = null);
                      },
              ),
              for (final cat in categories) ...[
                const SizedBox(width: 8),
                ChoiceChip(
                  label: Text(_formatDirectoryCategory(cat)),
                  selected: selectedCat != null &&
                      selectedCat.toLowerCase() == cat.toLowerCase(),
                  onSelected: _isBusy
                      ? null
                      : (selected) {
                          if (!selected) return;
                          HapticFeedback.selectionClick();
                          setState(() => _selectedDirectoryCategory = cat);
                        },
                ),
              ],
            ],
          ),
        ),
        const SizedBox(height: 6),
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 15),
          child: Column(
            children: [
              for (final entry in filteredEntries)
                _buildDirectoryEntryCard(
                  context: context,
                  engine: engine,
                  theme: theme,
                  scheme: scheme,
                  entry: entry,
                  isSelected: _selectedDirectoryEntry?.id == entry.id &&
                      currentNormalizedUrl == _normalizePresetUrl(entry.url),
                  isAlreadyAdded:
                      existingUrls.contains(_normalizePresetUrl(entry.url)),
                ),
            ],
          ),
        ),
      ],
    );
  }

  Widget _buildDirectoryEntryCard({
    required BuildContext context,
    required AIEngine engine,
    required ThemeData theme,
    required ColorScheme scheme,
    required McpDirectoryEntry entry,
    required bool isSelected,
    required bool isAlreadyAdded,
  }) {
    final description = entry.localizedDescription(engine.dict.locale);
    final authBadge = _directoryAuthBadge(engine, entry.authType);

    return Padding(
      padding: const EdgeInsets.only(bottom: 10),
      child: Material(
        color: isSelected
            ? scheme.primaryContainer.withValues(alpha: 0.45)
            : scheme.surfaceContainerLow,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(16),
          side: BorderSide(
            color: isSelected
                ? scheme.primary
                : scheme.outlineVariant.withValues(alpha: 0.5),
            width: isSelected ? 1.5 : 1,
          ),
        ),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: _isBusy ? null : () => _applyDirectoryEntry(entry),
          child: Padding(
            padding: const EdgeInsets.all(14),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  crossAxisAlignment: CrossAxisAlignment.center,
                  children: [
                    Expanded(
                      child: Wrap(
                        spacing: 8,
                        runSpacing: 4,
                        crossAxisAlignment: WrapCrossAlignment.center,
                        children: [
                          Text(
                            entry.name,
                            style: theme.textTheme.titleSmall?.copyWith(
                              fontWeight: FontWeight.w700,
                              color: scheme.onSurface,
                            ),
                          ),
                          if (entry.mention.isNotEmpty)
                            Container(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 7,
                                vertical: 2,
                              ),
                              decoration: BoxDecoration(
                                color: scheme.secondaryContainer,
                                borderRadius: BorderRadius.circular(8),
                              ),
                              child: Text(
                                '@${entry.mention}',
                                style: theme.textTheme.labelSmall?.copyWith(
                                  color: scheme.onSecondaryContainer,
                                  fontWeight: FontWeight.w600,
                                ),
                              ),
                            ),
                          if (isAlreadyAdded)
                            Container(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 7,
                                vertical: 2,
                              ),
                              decoration: BoxDecoration(
                                color: scheme.tertiaryContainer,
                                borderRadius: BorderRadius.circular(8),
                              ),
                              child: Row(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  Icon(
                                    Icons.check_circle_rounded,
                                    size: 12,
                                    color: scheme.onTertiaryContainer,
                                  ),
                                  const SizedBox(width: 4),
                                  Text(
                                    _t(engine, "mcp_directory_added", "Added"),
                                    style: theme.textTheme.labelSmall?.copyWith(
                                      color: scheme.onTertiaryContainer,
                                      fontWeight: FontWeight.w600,
                                    ),
                                  ),
                                ],
                              ),
                            ),
                        ],
                      ),
                    ),
                    if (entry.homepageUrl != null)
                      IconButton(
                        visualDensity: VisualDensity.compact,
                        constraints: const BoxConstraints(
                          minWidth: 32,
                          minHeight: 32,
                        ),
                        padding: EdgeInsets.zero,
                        tooltip: _t(
                          engine,
                          "mcp_directory_homepage",
                          "Open homepage",
                        ),
                        onPressed: () =>
                            _openDirectoryHomepage(entry.homepageUrl!),
                        icon: Icon(
                          Icons.open_in_new_rounded,
                          size: 17,
                          color: scheme.onSurfaceVariant,
                        ),
                      ),
                  ],
                ),
                if (description.isNotEmpty) ...[
                  const SizedBox(height: 6),
                  Text(
                    description,
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: scheme.onSurfaceVariant,
                      height: 1.35,
                    ),
                  ),
                ],
                const SizedBox(height: 10),
                Wrap(
                  spacing: 6,
                  runSpacing: 6,
                  children: [
                    Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 8,
                        vertical: 3,
                      ),
                      decoration: BoxDecoration(
                        color: entry.requiresSetup
                            ? scheme.tertiaryContainer.withValues(alpha: 0.7)
                            : scheme.surfaceContainerHighest,
                        borderRadius: BorderRadius.circular(8),
                      ),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Icon(
                            authBadge.icon,
                            size: 13,
                            color: entry.requiresSetup
                                ? scheme.onTertiaryContainer
                                : scheme.onSurfaceVariant,
                          ),
                          const SizedBox(width: 4),
                          Text(
                            authBadge.label,
                            style: theme.textTheme.labelSmall?.copyWith(
                              color: entry.requiresSetup
                                  ? scheme.onTertiaryContainer
                                  : scheme.onSurfaceVariant,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                        ],
                      ),
                    ),
                    if (entry.requiresSetup)
                      Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 8,
                          vertical: 3,
                        ),
                        decoration: BoxDecoration(
                          color: scheme.errorContainer.withValues(alpha: 0.65),
                          borderRadius: BorderRadius.circular(8),
                        ),
                        child: Text(
                          _t(
                            engine,
                            "mcp_directory_setup_required",
                            "Setup required",
                          ),
                          style: theme.textTheme.labelSmall?.copyWith(
                            color: scheme.onErrorContainer,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ),
                    for (final tag in entry.tags)
                      Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 8,
                          vertical: 3,
                        ),
                        decoration: BoxDecoration(
                          color: scheme.surfaceContainerHighest
                              .withValues(alpha: 0.75),
                          borderRadius: BorderRadius.circular(8),
                        ),
                        child: Text(
                          '#$tag',
                          style: theme.textTheme.labelSmall?.copyWith(
                            color: scheme.onSurfaceVariant,
                          ),
                        ),
                      ),
                  ],
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildAuthTypeChip(
    McpAuthType type,
    String label,
    IconData icon,
  ) {
    final selected = _authType == type;
    return ChoiceChip(
      avatar: Icon(icon, size: 18),
      label: Text(label),
      selected: selected,
      onSelected: _isBusy
          ? null
          : (isSelected) {
              if (!isSelected) return;
              HapticFeedback.selectionClick();
              setState(() {
                _authType = type;
                _errorMessage = null;
              });
            },
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final isDark = theme.brightness == Brightness.dark;
    final successColor =
        isDark ? Colors.green.shade300 : Colors.green.shade700;

    return Consumer<AIEngine>(
      builder: (context, engine, _) {
        final existingUrls = engine.mcpServers
            .map((s) => _normalizePresetUrl(s.url))
            .toSet();
        final availablePresets = _isEditing
            ? const <({String label, String url})>[]
            : _presets
                .where(
                  (p) => !existingUrls.contains(_normalizePresetUrl(p.url)),
                )
                .toList(growable: false);
        final canSubmit =
            !_isBusy && _isValidHttpUrl(_urlController.text.trim());
        final pageTitle = _isEditing
            ? _t(engine, "mcp_edit_server", "Edit MCP Server")
            : engine.dict.value("mcp_add_server");
        final primaryActionLabel = _isConnecting
            ? engine.dict.value("mcp_connecting")
            : _isAuthorizingOAuth
                ? _t(engine, "mcp_oauth_signing_in", "Signing in...")
                : _isEditing
                    ? _t(engine, "mcp_save_changes", "Save & Reconnect")
                    : engine.dict.value("mcp_connect_discover");

        return PopScope(
          canPop: !_hasUnsavedOAuthTokens,
          onPopInvokedWithResult: (didPop, _) async {
            if (didPop) return;
            await _confirmDiscardUnsavedOAuth(engine);
          },
          child: Scaffold(
            body: CustomScrollView(
              slivers: [
                SliverAppBar.large(
                  surfaceTintColor: Colors.transparent,
                  pinned: true,
                  leading: Padding(
                    padding: const EdgeInsetsDirectional.only(start: 5),
                    child: IconButton(
                      tooltip:
                          MaterialLocalizations.of(context).backButtonTooltip,
                      icon: const Icon(Icons.arrow_back_rounded),
                      onPressed: _isBusy
                          ? null
                          : () {
                              if (_hasUnsavedOAuthTokens) {
                                _confirmDiscardUnsavedOAuth(engine);
                              } else {
                                Navigator.pop(context);
                              }
                            },
                    ),
                  ),
                title: Text(pageTitle),
                actions: [
                  IconButton(
                    tooltip: primaryActionLabel,
                    icon: _isBusy
                        ? const SizedBox(
                            width: 20,
                            height: 20,
                            child: CircularProgressIndicator(strokeWidth: 2),
                          )
                        : const Icon(Icons.check_rounded),
                    onPressed: canSubmit ? () => _submit(engine) : null,
                  ),
                ],
              ),
              SliverToBoxAdapter(
                child: M3xAdaptiveContentFrame(
                  maxWidth: 880,
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      if (!_isEditing)
                        _buildCuratedDirectorySection(
                          context,
                          engine,
                          theme,
                          scheme,
                          existingUrls,
                        ),
                      Category.settings(
                        title: engine.dict.tryValue("mcp_server_info") ??
                            "Server info",
                        context: context,
                      ),
                      Padding(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 15,
                          vertical: 4,
                        ),
                        child: TextField(
                          controller: _nameController,
                          enabled: !_isBusy,
                          decoration: _fieldDecoration(
                            scheme,
                            hintText: engine.dict.value("mcp_server_name_label"),
                          ),
                        ),
                      ),
                      const SizedBox(height: 4),
                      Padding(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 15,
                          vertical: 4,
                        ),
                        child: TextField(
                          controller: _mentionController,
                          enabled: !_isBusy,
                          autocorrect: false,
                          decoration: _fieldDecoration(
                            scheme,
                            hintText: _t(
                              engine,
                              "mcp_server_mention_hint",
                              "Mention alias (e.g. deepwiki)",
                            ),
                          ).copyWith(prefixText: '@'),
                        ),
                      ),
                      const SizedBox(height: 4),
                      Padding(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 15,
                          vertical: 4,
                        ),
                        child: TextField(
                          controller: _urlController,
                          enabled: !_isBusy,
                          keyboardType: TextInputType.url,
                          autocorrect: false,
                          onChanged: (value) => setState(() {
                            final normalized = _normalizePresetUrl(value);
                            if (normalized != _lastNormalizedUrl) {
                              _lastNormalizedUrl = normalized;
                              _clearOAuthStateForUrlChange();
                              if (_selectedDirectoryEntry != null &&
                                  _normalizePresetUrl(
                                        _selectedDirectoryEntry!.url,
                                      ) !=
                                      normalized) {
                                _selectedDirectoryEntry = null;
                              }
                            }
                            if (_errorMessage != null) {
                              _errorMessage = null;
                            }
                          }),
                          decoration: _fieldDecoration(
                            scheme,
                            hintText: engine.dict.value("mcp_server_url_hint"),
                            suffixIcon: _isBusy
                                ? const Padding(
                                    padding: EdgeInsets.all(14),
                                    child: SizedBox(
                                      width: 18,
                                      height: 18,
                                      child: CircularProgressIndicator(
                                        strokeWidth: 2,
                                      ),
                                    ),
                                  )
                                : (_urlController.text.isNotEmpty
                                    ? IconButton(
                                        icon: const Icon(Icons.clear_rounded),
                                        onPressed: () {
                                          setState(() {
                                            _urlController.clear();
                                            _lastNormalizedUrl = '';
                                            _selectedDirectoryEntry = null;
                                            _clearOAuthStateForUrlChange();
                                            _errorMessage = null;
                                          });
                                        },
                                      )
                                    : null),
                          ),
                        ),
                      ),
                      if (McpDirectoryRepository.instance.entries.isEmpty &&
                          availablePresets.isNotEmpty)
                        SingleChildScrollView(
                          scrollDirection: Axis.horizontal,
                          child: Padding(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 15,
                              vertical: 8,
                            ),
                            child: Wrap(
                              spacing: 8,
                              clipBehavior: Clip.none,
                              direction: Axis.horizontal,
                              children: availablePresets.map((preset) {
                                return ActionChip(
                                  avatar: const Icon(
                                    Icons.auto_awesome_rounded,
                                    size: 16,
                                  ),
                                  label: Text(preset.label),
                                  onPressed: _isBusy
                                      ? null
                                      : () {
                                          HapticFeedback.selectionClick();
                                          setState(() {
                                            _nameController.text = preset.label;
                                            _mentionController.text = preset
                                                .label
                                                .toLowerCase()
                                                .replaceAll(
                                                  RegExp(r'[^a-z0-9]+'),
                                                  '',
                                                );
                                            _urlController.text = preset.url;
                                            _lastNormalizedUrl =
                                                _normalizePresetUrl(preset.url);
                                            _selectedDirectoryEntry = null;
                                            _clearOAuthStateForUrlChange();
                                            _authType = McpAuthType.none;
                                            _errorMessage = null;
                                          });
                                        },
                                );
                              }).toList(),
                            ),
                          ),
                        ),
                      const SizedBox(height: 8),
                      text.infoShort(
                        title: engine.dict.value("mcp_online_note"),
                        subtitle: "",
                        action: () {},
                        context: context,
                      ),
                      Category.settings(
                        title: engine.dict.tryValue("mcp_auth_section") ??
                            "Authentication",
                        context: context,
                      ),
                      if (_selectedDirectoryEntry != null &&
                          _selectedDirectoryEntry!.requiresSetup)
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
                                    crossAxisAlignment:
                                        CrossAxisAlignment.start,
                                    children: [
                                      Text(
                                        _selectedDirectoryEntry!.setupHint ??
                                            _t(
                                              engine,
                                              "mcp_directory_setup_required_hint",
                                              "This server requires authentication credentials before connecting.",
                                            ),
                                        style:
                                            theme.textTheme.bodySmall?.copyWith(
                                          color: scheme.onTertiaryContainer,
                                          height: 1.35,
                                        ),
                                      ),
                                      if (_selectedDirectoryEntry!
                                              .homepageUrl !=
                                          null) ...[
                                        const SizedBox(height: 6),
                                        InkWell(
                                          onTap: () => _openDirectoryHomepage(
                                            _selectedDirectoryEntry!
                                                .homepageUrl!,
                                          ),
                                          child: Text(
                                            _t(
                                              engine,
                                              "mcp_directory_setup_docs",
                                              "Open setup documentation",
                                            ),
                                            style: theme.textTheme.labelMedium
                                                ?.copyWith(
                                              color: scheme.onTertiaryContainer,
                                              fontWeight: FontWeight.w700,
                                              decoration:
                                                  TextDecoration.underline,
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
                          _t(engine, "mcp_auth_type_label", "Auth type"),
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
                              _t(engine, "mcp_auth_none", "None"),
                              Icons.lock_open_rounded,
                            ),
                            _buildAuthTypeChip(
                              McpAuthType.bearer,
                              _t(engine, "mcp_auth_bearer", "Bearer"),
                              Icons.vpn_key_rounded,
                            ),
                            _buildAuthTypeChip(
                              McpAuthType.apiKey,
                              _t(engine, "mcp_auth_api_key", "API Key"),
                              Icons.key_rounded,
                            ),
                            _buildAuthTypeChip(
                              McpAuthType.oauth,
                              _t(engine, "mcp_auth_oauth", "OAuth 2.0"),
                              Icons.verified_user_rounded,
                            ),
                          ],
                        ),
                      ),
                      if (_authType == McpAuthType.bearer)
                        Padding(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 15,
                            vertical: 4,
                          ),
                          child: TextField(
                            controller: _tokenController,
                            enabled: !_isBusy,
                            obscureText: _obscureToken,
                            autocorrect: false,
                            onChanged: (_) {
                              if (_errorMessage != null) {
                                setState(() => _errorMessage = null);
                              }
                            },
                            decoration: _fieldDecoration(
                              scheme,
                              labelText:
                                  engine.dict.value("mcp_server_token_label"),
                              hintText: engine.dict
                                      .tryValue("mcp_server_token_hint") ??
                                  engine.dict.value("mcp_server_token_label"),
                              suffixIcon: IconButton(
                                onPressed: _isBusy
                                    ? null
                                    : () => setState(
                                          () => _obscureToken = !_obscureToken,
                                        ),
                                icon: Icon(
                                  _obscureToken
                                      ? Icons.visibility_rounded
                                      : Icons.visibility_off_rounded,
                                ),
                              ),
                            ),
                          ),
                        ),
                      if (_authType == McpAuthType.apiKey) ...[
                        Padding(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 15,
                            vertical: 4,
                          ),
                          child: TextField(
                            controller: _apiKeyNameController,
                            enabled: !_isBusy,
                            autocorrect: false,
                            onChanged: (_) {
                              if (_errorMessage != null) {
                                setState(() => _errorMessage = null);
                              }
                            },
                            decoration: _fieldDecoration(
                              scheme,
                              labelText: _t(
                                engine,
                                "mcp_api_key_name_label",
                                "Key name",
                              ),
                              hintText: _t(
                                engine,
                                "mcp_api_key_name_hint",
                                "e.g. X-API-Key or api-key",
                              ),
                            ),
                          ),
                        ),
                        const SizedBox(height: 4),
                        Padding(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 15,
                            vertical: 4,
                          ),
                          child: TextField(
                            controller: _apiKeyValueController,
                            enabled: !_isBusy,
                            obscureText: _obscureApiKeyValue,
                            autocorrect: false,
                            onChanged: (_) {
                              if (_errorMessage != null) {
                                setState(() => _errorMessage = null);
                              }
                            },
                            decoration: _fieldDecoration(
                              scheme,
                              labelText: _t(
                                engine,
                                "mcp_api_key_value_label",
                                "Key value",
                              ),
                              hintText: _t(
                                engine,
                                "mcp_api_key_value_hint",
                                "Enter API key",
                              ),
                              suffixIcon: IconButton(
                                onPressed: _isBusy
                                    ? null
                                    : () => setState(
                                          () => _obscureApiKeyValue =
                                              !_obscureApiKeyValue,
                                        ),
                                icon: Icon(
                                  _obscureApiKeyValue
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
                            _t(engine, "mcp_api_key_add_to_label", "Add to"),
                            style: theme.textTheme.labelMedium?.copyWith(
                              color: scheme.onSurfaceVariant,
                            ),
                          ),
                        ),
                        Padding(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 15,
                            vertical: 2,
                          ),
                          child: SizedBox(
                            width: double.infinity,
                            child: SegmentedButton<McpApiKeyLocation>(
                              segments: [
                                ButtonSegment<McpApiKeyLocation>(
                                  value: McpApiKeyLocation.header,
                                  icon: const Icon(Icons.http_rounded, size: 18),
                                  label: Text(
                                    _t(
                                      engine,
                                      "mcp_api_key_add_to_header",
                                      "Header",
                                    ),
                                  ),
                                ),
                                ButtonSegment<McpApiKeyLocation>(
                                  value: McpApiKeyLocation.query,
                                  icon: const Icon(Icons.link_rounded, size: 18),
                                  label: Text(
                                    _t(
                                      engine,
                                      "mcp_api_key_add_to_query",
                                      "Query Params",
                                    ),
                                  ),
                                ),
                              ],
                              selected: <McpApiKeyLocation>{_apiKeyLocation},
                              onSelectionChanged: _isBusy
                                  ? null
                                  : (selection) {
                                      HapticFeedback.selectionClick();
                                      setState(() {
                                        _apiKeyLocation = selection.first;
                                        _errorMessage = null;
                                      });
                                    },
                            ),
                          ),
                        ),
                      ],
                      if (_authType == McpAuthType.oauth)
                        Padding(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 15,
                            vertical: 4,
                          ),
                          child: Container(
                            decoration: BoxDecoration(
                              color: scheme.surfaceContainerLow,
                              borderRadius: BorderRadius.circular(16),
                              border: Border.all(
                                color: scheme.outlineVariant
                                    .withValues(alpha: 0.5),
                              ),
                            ),
                            padding: const EdgeInsets.all(14),
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(
                                  _t(
                                    engine,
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
                                      _hasOAuthToken
                                          ? Icons.check_circle_rounded
                                          : _isOAuthExpiredWithoutRefresh
                                              ? Icons.warning_amber_rounded
                                              : Icons.info_outline_rounded,
                                      size: 18,
                                      color: _hasOAuthToken
                                          ? successColor
                                          : _isOAuthExpiredWithoutRefresh
                                              ? scheme.error
                                              : scheme.onSurfaceVariant,
                                    ),
                                    const SizedBox(width: 8),
                                    Expanded(
                                      child: Text(
                                        _hasOAuthToken
                                            ? _t(
                                                engine,
                                                "mcp_oauth_connected",
                                                "Signed in",
                                              )
                                            : _isOAuthExpiredWithoutRefresh
                                                ? engine.dict.value(
                                                    "mcp_oauth_expired_reauth",
                                                  )
                                                : _t(
                                                    engine,
                                                    "mcp_oauth_not_connected",
                                                    "Not signed in",
                                                  ),
                                        style: theme.textTheme.bodyMedium
                                            ?.copyWith(
                                          color: _hasOAuthToken
                                              ? successColor
                                              : _isOAuthExpiredWithoutRefresh
                                                  ? scheme.error
                                                  : scheme.onSurfaceVariant,
                                          fontWeight: (_hasOAuthToken ||
                                                  _isOAuthExpiredWithoutRefresh)
                                              ? FontWeight.w600
                                              : FontWeight.normal,
                                        ),
                                      ),
                                    ),
                                  ],
                                ),
                                if (_hasUnsavedOAuthTokens) ...[
                                  const SizedBox(height: 10),
                                  Container(
                                    padding: const EdgeInsets.all(10),
                                    decoration: BoxDecoration(
                                      color: scheme.tertiaryContainer,
                                      borderRadius: BorderRadius.circular(12),
                                    ),
                                    child: Row(
                                      crossAxisAlignment:
                                          CrossAxisAlignment.start,
                                      children: [
                                        Icon(
                                          Icons.save_outlined,
                                          size: 18,
                                          color: scheme.onTertiaryContainer,
                                        ),
                                        const SizedBox(width: 8),
                                        Expanded(
                                          child: Text(
                                            engine.dict.value(
                                              "mcp_oauth_unsaved_banner",
                                            ),
                                            style: theme.textTheme.bodySmall
                                                ?.copyWith(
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
                                    onPressed: _isBusy
                                        ? null
                                        : () => _startOAuthFlow(engine),
                                    icon: _isAuthorizingOAuth
                                        ? const SizedBox(
                                            width: 16,
                                            height: 16,
                                            child: CircularProgressIndicator(
                                              strokeWidth: 2,
                                            ),
                                          )
                                        : const Icon(
                                            Icons.login_rounded,
                                            size: 18,
                                          ),
                                    label: Text(
                                      _isAuthorizingOAuth
                                          ? _t(
                                              engine,
                                              "mcp_oauth_signing_in",
                                              "Signing in...",
                                            )
                                          : (_hasOAuthToken ||
                                                  _isOAuthExpiredWithoutRefresh)
                                              ? _t(
                                                  engine,
                                                  "mcp_oauth_reauthenticate",
                                                  "Re-authenticate",
                                                )
                                              : _t(
                                                  engine,
                                                  "mcp_oauth_sign_in",
                                                  "Sign in with Browser",
                                                ),
                                    ),
                                  ),
                                ),
                                const SizedBox(height: 4),
                                Theme(
                                  data: theme.copyWith(
                                    dividerColor: Colors.transparent,
                                  ),
                                  child: ExpansionTile(
                                    tilePadding: EdgeInsets.zero,
                                    childrenPadding:
                                        const EdgeInsets.only(top: 8),
                                    title: Text(
                                      _t(
                                        engine,
                                        "mcp_oauth_advanced",
                                        "Advanced OAuth settings",
                                      ),
                                      style:
                                          theme.textTheme.labelLarge?.copyWith(
                                        color: scheme.onSurfaceVariant,
                                      ),
                                    ),
                                    children: [
                                      TextField(
                                        controller: _oauthClientIdController,
                                        enabled: !_isBusy,
                                        autocorrect: false,
                                        decoration: _fieldDecoration(
                                          scheme,
                                          labelText: _t(
                                            engine,
                                            "mcp_oauth_client_id_label",
                                            "Client ID (optional)",
                                          ),
                                          hintText: _t(
                                            engine,
                                            "mcp_oauth_client_id_label",
                                            "Client ID (optional)",
                                          ),
                                        ),
                                      ),
                                      const SizedBox(height: 8),
                                      TextField(
                                        controller: _oauthAuthUrlController,
                                        enabled: !_isBusy,
                                        keyboardType: TextInputType.url,
                                        autocorrect: false,
                                        decoration: _fieldDecoration(
                                          scheme,
                                          labelText: _t(
                                            engine,
                                            "mcp_oauth_auth_url_label",
                                            "Authorization URL (optional)",
                                          ),
                                          hintText: _t(
                                            engine,
                                            "mcp_oauth_auth_url_label",
                                            "Authorization URL (optional)",
                                          ),
                                        ),
                                      ),
                                      const SizedBox(height: 8),
                                      TextField(
                                        controller: _oauthTokenUrlController,
                                        enabled: !_isBusy,
                                        keyboardType: TextInputType.url,
                                        autocorrect: false,
                                        decoration: _fieldDecoration(
                                          scheme,
                                          labelText: _t(
                                            engine,
                                            "mcp_oauth_token_url_label",
                                            "Token URL (optional)",
                                          ),
                                          hintText: _t(
                                            engine,
                                            "mcp_oauth_token_url_label",
                                            "Token URL (optional)",
                                          ),
                                        ),
                                      ),
                                      const SizedBox(height: 8),
                                      TextField(
                                        controller: _oauthScopeController,
                                        enabled: !_isBusy,
                                        autocorrect: false,
                                        decoration: _fieldDecoration(
                                          scheme,
                                          labelText: _t(
                                            engine,
                                            "mcp_oauth_scope_label",
                                            "Scope (optional)",
                                          ),
                                          hintText: _t(
                                            engine,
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
                        ),
                      if (_authType != McpAuthType.none &&
                          McpClientService.isInsecureAuthUrl(
                            _urlController.text.trim(),
                            _authType,
                            allowPrivateLan: false,
                          ) &&
                          McpClientService.isPrivateLanHost(
                            Uri.tryParse(_urlController.text.trim())?.host ??
                                '',
                          ))
                        Padding(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 15,
                            vertical: 4,
                          ),
                          child: Container(
                            decoration: BoxDecoration(
                              color: scheme.surfaceContainerLow,
                              borderRadius: BorderRadius.circular(16),
                              border: Border.all(
                                color: scheme.outlineVariant
                                    .withValues(alpha: 0.5),
                              ),
                            ),
                            child: SwitchListTile(
                              value: _allowInsecureLanHttp,
                              onChanged: _isBusy
                                  ? null
                                  : (val) => setState(() {
                                        _allowInsecureLanHttp = val;
                                        _errorMessage = null;
                                      }),
                              title: Text(
                                engine.dict.value("mcp_allow_lan_http_title"),
                              ),
                              subtitle: Text(
                                engine.dict.value("mcp_allow_lan_http_desc"),
                              ),
                            ),
                          ),
                        ),
                      if (_errorMessage != null)
                        Padding(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 15,
                            vertical: 8,
                          ),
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
                                    _errorMessage!,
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
                            onPressed: canSubmit ? () => _submit(engine) : null,
                            icon: _isBusy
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
                  ),
                ),
              ),
            ],
          ),
          ),
        );
      },
    );
  }
}
