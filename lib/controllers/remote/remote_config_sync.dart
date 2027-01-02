part of '../remote_paios_controller.dart';

/// Remote backend state projection, phone theme/locale mirroring, and host
/// config/model synchronization for `RemotePaiosController`.
extension _RemoteConfigSync on RemotePaiosController {
  // ---------------------------------------------------------------------------
  // Backend State Projection
  // ---------------------------------------------------------------------------

  /// Projects cached host config and reachability flags into a unified
  /// `PaiosBackendState` snapshot for shared chat UI widgets.
  PaiosBackendState _buildBackendState() {
    final id = PaiosBackendId.fromConfigString(_inferenceBackend);
    final bool hostReachable = !_isRemoteDisconnected;

    final bool isReady = hostReachable &&
        switch (id) {
          PaiosBackendId.llamaCpp => _llamaModelLoaded,
          PaiosBackendId.remoteApi => _remoteApiReady,
          PaiosBackendId.aicore => _configAiCoreAvailable ?? _isAiCoreAvailable,
        };

    final String resolvedModelName = _activeModelName.isNotEmpty
        ? _activeModelName
        : (id == PaiosBackendId.llamaCpp &&
                (_llamaModelName?.isNotEmpty ?? false)
            ? _llamaModelName!
            : (_modelInfo['version']?.toString().trim() ?? ''));

    final bool supportsVision = _configSupportsVision ??
        switch (id) {
          PaiosBackendId.aicore => true,
          PaiosBackendId.remoteApi => true,
          PaiosBackendId.llamaCpp => false,
        };

    final bool supportsThinking = _configSupportsThinking ?? _thinkingAvailable;

    final capabilities = switch (id) {
      PaiosBackendId.aicore => PaiosBackendCapabilities(
          supportsVision: supportsVision,
          supportsAudio: true,
          supportsThinking: supportsThinking,
          supportsBackgroundExecution: false,
          supportsIsolatedSubagent: false,
          requiresAndroid: true,
        ),
      PaiosBackendId.llamaCpp => PaiosBackendCapabilities(
          supportsVision: supportsVision,
          supportsAudio: false,
          supportsThinking: supportsThinking,
          supportsBackgroundExecution: true,
          supportsIsolatedSubagent: false,
          requiresAndroid: false,
        ),
      PaiosBackendId.remoteApi => PaiosBackendCapabilities(
          supportsVision: supportsVision,
          supportsAudio: false,
          supportsThinking: supportsThinking,
          supportsBackgroundExecution: true,
          supportsIsolatedSubagent: true,
          requiresAndroid: false,
        ),
    };

    return PaiosBackendState(
      id: id,
      isReady: isReady,
      activeModelName: resolvedModelName,
      statusMessage: _status,
      capabilities: capabilities,
    );
  }

  // ---------------------------------------------------------------------------
  // Theme & Locale Sync
  // ---------------------------------------------------------------------------

  /// Parses `#RRGGBB`, `#AARRGGBB`, or `0x...` hex strings into a `Color`.
  Color? _parseHexColor(dynamic value) {
    if (value == null) return null;
    var raw = value.toString().trim();
    if (raw.isEmpty) return null;
    if (raw.startsWith('#')) {
      raw = raw.substring(1);
    } else if (raw.startsWith('0x') || raw.startsWith('0X')) {
      raw = raw.substring(2);
    }
    if (raw.length == 6) {
      raw = 'FF$raw';
    }
    if (raw.length != 8) return null;
    final parsed = int.tryParse(raw, radix: 16);
    if (parsed == null) return null;
    return Color(parsed);
  }

  /// Builds a Material 3 `ColorScheme` seeded from the host's primary color and
  /// overlaid with any explicit host theme hex tokens.
  ColorScheme _buildSchemeFromPhoneTheme(
    Map<String, dynamic> themeMap,
    Brightness brightness,
  ) {
    final primary = _parseHexColor(themeMap['primary']);
    final fallbackSeed = brightness == Brightness.dark
        ? const Color(0xFF7C83FF)
        : const Color(0xFF4F46E5);

    final base = ColorScheme.fromSeed(
      seedColor: primary ?? fallbackSeed,
      brightness: brightness,
    );

    return base.copyWith(
      primary: primary,
      onPrimary: _parseHexColor(themeMap['onPrimary']),
      primaryContainer: _parseHexColor(themeMap['primaryContainer']),
      onPrimaryContainer: _parseHexColor(themeMap['onPrimaryContainer']),
      secondary: _parseHexColor(themeMap['secondary']),
      onSecondary: _parseHexColor(themeMap['onSecondary']),
      secondaryContainer: _parseHexColor(themeMap['secondaryContainer']),
      onSecondaryContainer: _parseHexColor(themeMap['onSecondaryContainer']),
      tertiary: _parseHexColor(themeMap['tertiary']),
      onTertiary: _parseHexColor(themeMap['onTertiary']),
      tertiaryContainer: _parseHexColor(themeMap['tertiaryContainer']),
      onTertiaryContainer: _parseHexColor(themeMap['onTertiaryContainer']),
      surface: _parseHexColor(themeMap['surface']),
      surfaceContainerLowest: _parseHexColor(themeMap['surfaceContainerLowest']),
      surfaceContainerLow: _parseHexColor(themeMap['surfaceContainerLow']),
      surfaceContainer: _parseHexColor(themeMap['surfaceContainer']),
      surfaceContainerHigh: _parseHexColor(themeMap['surfaceContainerHigh']),
      surfaceContainerHighest:
          _parseHexColor(themeMap['surfaceContainerHighest']),
      onSurface: _parseHexColor(themeMap['onSurface']),
      onSurfaceVariant: _parseHexColor(themeMap['onSurfaceVariant']),
      outline: _parseHexColor(themeMap['outline']),
      outlineVariant: _parseHexColor(themeMap['outlineVariant']),
      error: _parseHexColor(themeMap['error']),
      onError: _parseHexColor(themeMap['onError']),
      errorContainer: _parseHexColor(themeMap['errorContainer']),
      onErrorContainer: _parseHexColor(themeMap['onErrorContainer']),
    );
  }

  /// Applies the host's theme snapshot, updating light/dark schemes and
  /// syncing brightness until the user manually toggles theme mode.
  void _applyPhoneTheme(Map<String, dynamic> themeMap) {
    final signature = jsonEncode(themeMap);
    if (signature == _lastThemeSignature && _hasSyncedInitialBrightness) {
      return;
    }

    final brightnessStr =
        (themeMap['brightness'] ?? '').toString().trim().toLowerCase();
    final phoneBrightness =
        brightnessStr == 'light' ? Brightness.light : Brightness.dark;
    final phoneScheme = _buildSchemeFromPhoneTheme(themeMap, phoneBrightness);
    final seed = phoneScheme.primary;

    _lastThemeSignature = signature;
    if (phoneBrightness == Brightness.light) {
      remoteLightScheme = phoneScheme;
      remoteDarkScheme ??= ColorScheme.fromSeed(
        seedColor: seed,
        brightness: Brightness.dark,
      );
    } else {
      remoteDarkScheme = phoneScheme;
      remoteLightScheme ??= ColorScheme.fromSeed(
        seedColor: seed,
        brightness: Brightness.light,
      );
    }

    _hasSyncedInitialBrightness = true;
    if (!_hasUserToggledTheme) {
      remoteThemeMode = phoneBrightness == Brightness.light
          ? ThemeMode.light
          : ThemeMode.dark;
    }
    _safeNotify();
  }

  /// Resolves and persists the host's reported locale into `_dict`.
  Future<void> _applyPhoneLocale(String rawLocale) async {
    final trimmed = rawLocale.trim();
    if (trimmed.isEmpty) return;

    final supportedIds = _dict.languages
        .whereType<Map>()
        .map((m) => m['id']?.toString() ?? '')
        .where((id) => id.isNotEmpty)
        .toList();

    final resolved = supportedIds.contains(trimmed)
        ? trimmed
        : Dictionary.resolveSystemLocale(
            trimmed,
            supportedIds: supportedIds.isNotEmpty ? supportedIds : null,
          );

    if (resolved == _dict.locale && _dict.dictionary.containsKey(resolved)) {
      return;
    }

    await _dict.saveLanguage(resolved);
    _safeNotify();
  }

  // ---------------------------------------------------------------------------
  // Remote Config & Model Control
  // ---------------------------------------------------------------------------

  /// Fetches `GET /paios/v1/config` and reconciles theme, locale, backend
  /// capabilities, model metadata, and enabled MCP `@mention` targets.
  Future<void> _fetchConfig() async {
    try {
      final resp = await http
          .get(
            Uri.parse('$_remoteBaseUrl/paios/v1/config'),
            headers: _requestHeaders,
          )
          .timeout(const Duration(seconds: 5));
      if (resp.statusCode == 401) {
        _handleUnauthorized();
        return;
      }
      if (resp.statusCode >= 200 && resp.statusCode < 300) {
        final decoded = jsonDecode(resp.body);
        if (decoded is Map) {
          final map = Map<String, dynamic>.from(decoded);
          final rawTheme = map['theme'];
          if (rawTheme is Map && rawTheme.isNotEmpty) {
            _applyPhoneTheme(Map<String, dynamic>.from(rawTheme));
          }
          final rawLocale = map['locale']?.toString().trim() ?? '';
          if (rawLocale.isNotEmpty) {
            await _applyPhoneLocale(rawLocale);
          }
          if (map.containsKey('isBackgrounded')) {
            final backend =
                map['inferenceBackend']?.toString().trim() ?? _inferenceBackend;
            final nextBg = map['isBackgrounded'] == true &&
                backend != 'llama_cpp' &&
                backend != 'remote_api';
            if (_isPhoneBackgrounded != nextBg) {
              _isPhoneBackgrounded = nextBg;
              _safeNotify();
            }
          }
          if (map['downsampleImages'] is bool) {
            final nextDownsample = map['downsampleImages'] as bool;
            if (_downsampleImages != nextDownsample) {
              _downsampleImages = nextDownsample;
              _safeNotify();
            }
          }
          bool configUpdated = false;
          if (map['enableThinking'] is bool &&
              _enableThinking != map['enableThinking']) {
            _enableThinking = map['enableThinking'] as bool;
            configUpdated = true;
          }
          if (map['thinkingAvailable'] is bool &&
              _thinkingAvailable != map['thinkingAvailable']) {
            _thinkingAvailable = map['thinkingAvailable'] as bool;
            configUpdated = true;
          }
          if (map['showLiveThoughts'] is bool &&
              _showLiveThoughts != map['showLiveThoughts']) {
            _showLiveThoughts = map['showLiveThoughts'] as bool;
            configUpdated = true;
          }
          if (map['showPerformanceStats'] is bool &&
              _showPerformanceStats != map['showPerformanceStats']) {
            _showPerformanceStats = map['showPerformanceStats'] as bool;
            configUpdated = true;
          }
          if (map['inferenceBackend'] is String) {
            final nextBackend = (map['inferenceBackend'] as String).trim();
            if (nextBackend.isNotEmpty && _inferenceBackend != nextBackend) {
              _inferenceBackend = nextBackend;
              configUpdated = true;
            }
          }
          if (map['llamaModelLoaded'] is bool &&
              _llamaModelLoaded != map['llamaModelLoaded']) {
            _llamaModelLoaded = map['llamaModelLoaded'] as bool;
            configUpdated = true;
          }
          if (map['remoteApiReady'] is bool &&
              _remoteApiReady != map['remoteApiReady']) {
            _remoteApiReady = map['remoteApiReady'] as bool;
            configUpdated = true;
          }
          if (map['supportsVision'] is bool &&
              _configSupportsVision != map['supportsVision']) {
            _configSupportsVision = map['supportsVision'] as bool;
            configUpdated = true;
          }
          if (map['supportsThinking'] is bool &&
              _configSupportsThinking != map['supportsThinking']) {
            _configSupportsThinking = map['supportsThinking'] as bool;
            configUpdated = true;
          }
          if (map['isAiCoreAvailable'] is bool &&
              _configAiCoreAvailable != map['isAiCoreAvailable']) {
            _configAiCoreAvailable = map['isAiCoreAvailable'] as bool;
            configUpdated = true;
          }
          if (map.containsKey('llamaModelName')) {
            final rawLlama = map['llamaModelName']?.toString().trim();
            final nextLlama =
                (rawLlama != null && rawLlama.isNotEmpty) ? rawLlama : null;
            if (_llamaModelName != nextLlama) {
              _llamaModelName = nextLlama;
              configUpdated = true;
            }
          }
          final activeModelName = map['activeModelName']?.toString().trim();
          if (activeModelName != null && activeModelName.isNotEmpty) {
            if (_activeModelName != activeModelName) {
              _activeModelName = activeModelName;
              configUpdated = true;
            }
            if (_assistantAuthorLabel != activeModelName) {
              _assistantAuthorLabel = activeModelName;
              configUpdated = true;
            }
            if (_modelInfo['version'] != activeModelName) {
              _modelInfo = <String, dynamic>{
                ..._modelInfo,
                'version': activeModelName,
              };
              configUpdated = true;
            }
          }
          if (configUpdated) {
            _safeNotify();
          }
          if (map.containsKey('mcp_servers')) {
            final rawServers = map['mcp_servers'];
            final parsed = <({String id, String name, String description})>[];
            if (rawServers is List) {
              for (final entry in rawServers) {
                if (entry is! Map) continue;
                final id = (entry['id'] ?? '').toString().trim();
                final name = (entry['name'] ?? '').toString().trim();
                final description =
                    (entry['description'] ?? '').toString().trim();
                if (id.isEmpty && name.isEmpty) continue;
                parsed.add((
                  id: id.isNotEmpty ? id : name,
                  name: name.isNotEmpty ? name : id,
                  description: description,
                ));
              }
            }
            final nextServers =
                List<({String id, String name, String description})>.unmodifiable(
              parsed,
            );
            final changed =
                _enabledMcpMentionTargets.length != nextServers.length ||
                    !Iterable<int>.generate(nextServers.length).every(
                      (i) => _enabledMcpMentionTargets[i] == nextServers[i],
                    );
            if (changed) {
              _enabledMcpMentionTargets = nextServers;
              _safeNotify();
            }
          }
        }
      }
    } catch (_) {}
  }

  /// Fetches the list of available models (`GET /v1/models`) from the host.
  Future<void> _fetchModelsImpl() async {
    if (_isFetchingModels) return;
    _isFetchingModels = true;
    _safeNotify();
    try {
      final resp = await http
          .get(
            Uri.parse('$_remoteBaseUrl/v1/models'),
            headers: _requestHeaders,
          )
          .timeout(const Duration(seconds: 8));
      if (resp.statusCode == 401) {
        _handleUnauthorized();
        return;
      }
      if (resp.statusCode >= 200 && resp.statusCode < 300) {
        final decoded = jsonDecode(resp.body);
        if (decoded is Map && decoded['data'] is List) {
          final parsed = <Map<String, dynamic>>[];
          for (final item in decoded['data'] as List) {
            if (item is Map) {
              parsed.add(Map<String, dynamic>.from(item));
            }
          }
          _availableModels = List<Map<String, dynamic>>.unmodifiable(parsed);
        }
      }
    } catch (_) {
    } finally {
      _isFetchingModels = false;
      _safeNotify();
    }
  }

  /// Toggles thinking mode on the remote PAIOS host (`POST /paios/v1/control`).
  Future<void> _setRemoteEnableThinkingImpl(bool enabled) async {
    final previous = _enableThinking;
    _enableThinking = enabled;
    _safeNotify();
    try {
      final resp = await http
          .post(
            Uri.parse('$_remoteBaseUrl/paios/v1/control'),
            headers: <String, String>{
              ..._requestHeaders,
              'Content-Type': 'application/json',
            },
            body: jsonEncode(<String, dynamic>{
              'action': 'set_model_config',
              'enable_thinking': enabled,
            }),
          )
          .timeout(const Duration(seconds: 10));
      if (resp.statusCode == 401) {
        _enableThinking = previous;
        _handleUnauthorized();
        return;
      }
      if (resp.statusCode >= 200 && resp.statusCode < 300) {
        final decoded = jsonDecode(resp.body);
        if (decoded is Map) {
          if (decoded['enableThinking'] is bool) {
            _enableThinking = decoded['enableThinking'] as bool;
          }
          if (decoded['thinkingAvailable'] is bool) {
            _thinkingAvailable = decoded['thinkingAvailable'] as bool;
          }
        }
        _safeNotify();
        unawaited(_fetchConfig());
      } else {
        _enableThinking = previous;
        _safeNotify();
      }
    } catch (_) {
      _enableThinking = previous;
      _safeNotify();
    }
  }

  /// Switches the active model/backend on the remote PAIOS host
  /// (`POST /paios/v1/control` with `select_model`).
  Future<void> _selectRemoteModelImpl(String modelId, {String? ownedBy}) async {
    if (_isSwitchingModelConfig || _isGenerating) return;
    _isSwitchingModelConfig = true;
    _safeNotify();
    try {
      final resp = await http
          .post(
            Uri.parse('$_remoteBaseUrl/paios/v1/control'),
            headers: <String, String>{
              ..._requestHeaders,
              'Content-Type': 'application/json',
            },
            body: jsonEncode(<String, dynamic>{
              'action': 'select_model',
              'model_id': modelId,
              if (ownedBy != null && ownedBy.trim().isNotEmpty)
                'owned_by': ownedBy.trim(),
            }),
          )
          .timeout(const Duration(seconds: 60));
      if (resp.statusCode == 401) {
        _handleUnauthorized();
        return;
      }
      if (resp.statusCode >= 200 && resp.statusCode < 300) {
        await Future.wait<void>(<Future<void>>[
          _fetchConfig(),
          _fetchHealth(),
          fetchModels(),
        ]);
      }
    } catch (_) {
    } finally {
      _isSwitchingModelConfig = false;
      _safeNotify();
    }
  }
}
