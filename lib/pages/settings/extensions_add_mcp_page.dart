part of 'extensions.dart';

/// Full-screen form for adding or editing a Remote MCP server, including curated directory browsing and OAuth 2.0 PKCE.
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

  bool get _isOAuthExpiredWithoutRefresh =>
      McpOAuthFlowHelper.isExpiredWithoutRefresh(
        accessToken: _oauthAccessToken,
        refreshToken: _oauthRefreshToken,
        expiresAt: _oauthTokenExpiresAt,
      );

  bool get _hasOAuthToken => McpOAuthFlowHelper.hasValidToken(
        accessToken: _oauthAccessToken,
        refreshToken: _oauthRefreshToken,
        expiresAt: _oauthTokenExpiresAt,
      );

  String? get _effectiveOAuthClientId =>
      McpOAuthFlowHelper.resolveEffectiveClientId(
        manualClientId: _oauthClientIdController.text,
        ephemeralClientId: _oauthEphemeralClientId,
      );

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
      _lastNormalizedUrl = McpOAuthFlowHelper.normalizePresetUrl(existing.url);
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

  Future<void> _confirmDiscardUnsavedOAuth(AIEngine engine) async {
    final discard = await McpOAuthFlowHelper.confirmDiscardUnsavedOAuth(
      context,
      engine,
    );
    if (discard && mounted) {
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

  /// Launches OAuth 2.0 authorization for the configured MCP endpoint and persists refreshed tokens when editing.
  Future<bool> _startOAuthFlow(AIEngine engine) async {
    final trimmedUrl = _urlController.text.trim();
    final validationError = McpOAuthFlowHelper.validateBeforeOAuth(
      engine: engine,
      trimmedUrl: trimmedUrl,
      allowInsecureLanHttp: _allowInsecureLanHttp,
    );
    if (validationError != null) {
      setState(() => _errorMessage = validationError);
      return false;
    }

    setState(() {
      _isAuthorizingOAuth = true;
      _errorMessage = null;
    });

    final outcome = await McpOAuthFlowHelper.authorizeServer(
      mcpUrl: trimmedUrl,
      manualClientId: _oauthClientIdController.text,
      clientSecret: _oauthClientSecret,
      authUrl: _oauthAuthUrlController.text,
      tokenUrl: _oauthTokenUrlController.text,
      scope: _oauthScopeController.text,
    );

    if (!mounted) return false;
    final result = outcome.result;
    if (result == null) {
      setState(() {
        _isAuthorizingOAuth = false;
        _errorMessage = outcome.errorMessage;
      });
      return false;
    }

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
  }

  Future<void> _submit(AIEngine engine) async {
    final trimmedUrl = _urlController.text.trim();
    if (!McpOAuthFlowHelper.isValidHttpUrl(trimmedUrl)) {
      setState(() {
        _errorMessage = engine.dict.value("mcp_server_url_invalid");
      });
      return;
    }

    final securityError = McpOAuthFlowHelper.validateAuthTransportSecurity(
      engine: engine,
      trimmedUrl: trimmedUrl,
      authType: _authType,
      allowInsecureLanHttp: _allowInsecureLanHttp,
    );
    if (securityError != null) {
      setState(() => _errorMessage = securityError);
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

  void _applyDirectoryEntry(McpDirectoryEntry entry) {
    HapticFeedback.selectionClick();
    setState(() {
      _nameController.text = entry.name;
      _mentionController.text = entry.mention;
      _urlController.text = entry.url;
      _lastNormalizedUrl = McpOAuthFlowHelper.normalizePresetUrl(entry.url);
      _clearOAuthStateForUrlChange();
      _authType = McpDirectoryBrowserSection.mapDirectoryAuthType(
        entry.authType,
      );
      _selectedDirectoryEntry = entry;
      _errorMessage = null;
    });
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;

    return Consumer<AIEngine>(
      builder: (context, engine, _) {
        final existingUrls = engine.mcpServers
            .map((s) => McpOAuthFlowHelper.normalizePresetUrl(s.url))
            .toSet();
        final availablePresets = _isEditing
            ? const <({String label, String url})>[]
            : _presets
                .where(
                  (p) => !existingUrls.contains(
                    McpOAuthFlowHelper.normalizePresetUrl(p.url),
                  ),
                )
                .toList(growable: false);
        final trimmedUrl = _urlController.text.trim();
        final canSubmit =
            !_isBusy && McpOAuthFlowHelper.isValidHttpUrl(trimmedUrl);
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
                          McpDirectoryBrowserSection(
                            engine: engine,
                            existingUrls: existingUrls,
                            currentNormalizedUrl:
                                McpOAuthFlowHelper.normalizePresetUrl(
                              _urlController.text,
                            ),
                            selectedCategory: _selectedDirectoryCategory,
                            selectedEntry: _selectedDirectoryEntry,
                            isBusy: _isBusy,
                            onCategorySelected: (cat) => setState(
                              () => _selectedDirectoryCategory = cat,
                            ),
                            onEntrySelected: _applyDirectoryEntry,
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
                            decoration: mcpFormFieldDecoration(
                              scheme,
                              hintText:
                                  engine.dict.value("mcp_server_name_label"),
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
                            decoration: mcpFormFieldDecoration(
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
                              final normalized =
                                  McpOAuthFlowHelper.normalizePresetUrl(value);
                              if (normalized != _lastNormalizedUrl) {
                                _lastNormalizedUrl = normalized;
                                _clearOAuthStateForUrlChange();
                                if (_selectedDirectoryEntry != null &&
                                    McpOAuthFlowHelper.normalizePresetUrl(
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
                            decoration: mcpFormFieldDecoration(
                              scheme,
                              hintText:
                                  engine.dict.value("mcp_server_url_hint"),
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
                                              _nameController.text =
                                                  preset.label;
                                              _mentionController.text = preset
                                                  .label
                                                  .toLowerCase()
                                                  .replaceAll(
                                                    RegExp(r'[^a-z0-9]+'),
                                                    '',
                                                  );
                                              _urlController.text = preset.url;
                                              _lastNormalizedUrl =
                                                  McpOAuthFlowHelper
                                                      .normalizePresetUrl(
                                                preset.url,
                                              );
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
                        McpAuthFormSection(
                          engine: engine,
                          trimmedUrl: trimmedUrl,
                          selectedDirectoryEntry: _selectedDirectoryEntry,
                          authType: _authType,
                          apiKeyLocation: _apiKeyLocation,
                          isBusy: _isBusy,
                          isAuthorizingOAuth: _isAuthorizingOAuth,
                          obscureToken: _obscureToken,
                          obscureApiKeyValue: _obscureApiKeyValue,
                          allowInsecureLanHttp: _allowInsecureLanHttp,
                          hasOAuthToken: _hasOAuthToken,
                          isOAuthExpiredWithoutRefresh:
                              _isOAuthExpiredWithoutRefresh,
                          hasUnsavedOAuthTokens: _hasUnsavedOAuthTokens,
                          canSubmit: canSubmit,
                          primaryActionLabel: primaryActionLabel,
                          errorMessage: _errorMessage,
                          tokenController: _tokenController,
                          apiKeyNameController: _apiKeyNameController,
                          apiKeyValueController: _apiKeyValueController,
                          oauthClientIdController: _oauthClientIdController,
                          oauthAuthUrlController: _oauthAuthUrlController,
                          oauthTokenUrlController: _oauthTokenUrlController,
                          oauthScopeController: _oauthScopeController,
                          onAuthTypeChanged: (type) => setState(() {
                            _authType = type;
                            _errorMessage = null;
                          }),
                          onApiKeyLocationChanged: (loc) => setState(() {
                            _apiKeyLocation = loc;
                            _errorMessage = null;
                          }),
                          onToggleObscureToken: () =>
                              setState(() => _obscureToken = !_obscureToken),
                          onToggleObscureApiKeyValue: () => setState(
                            () => _obscureApiKeyValue = !_obscureApiKeyValue,
                          ),
                          onAllowInsecureLanHttpChanged: (val) => setState(() {
                            _allowInsecureLanHttp = val;
                            _errorMessage = null;
                          }),
                          onClearError: () {
                            if (_errorMessage != null) {
                              setState(() => _errorMessage = null);
                            }
                          },
                          onStartOAuthFlow: () => _startOAuthFlow(engine),
                          onSubmit: () => _submit(engine),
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
