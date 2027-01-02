part of '../engine.dart';

String _resolvedPackageName = '';
String get _selfPackageId =>
    _resolvedPackageName.isNotEmpty ? _resolvedPackageName : 'page.puzzak.paios';

/// Canonicalizes an extension identifier, normalizing only PAIOS self-IDs to
/// [_selfPackageId] and preserving all external reverse-DNS package IDs as-is.
String _canonicalExtensionId(String raw) {
  final trimmed = raw.trim();
  final lower = trimmed.toLowerCase();
  final selfLower = _selfPackageId.toLowerCase();
  if (lower == 'paios' ||
      lower == 'geminilocal' ||
      lower == selfLower ||
      lower == 'page.puzzak.paios' ||
      lower == 'com.puzzak.geminilocal' ||
      lower == 'com.puzzak.paios') {
    return _selfPackageId;
  }
  return trimmed;
}

/// Resolves the canonical extension package ID for a [M3xTool],
/// preferring `tool.packageName` over `tool.app`.
String _canonicalToolExtensionId(M3xTool tool) {
  final raw = (tool.packageName != null && tool.packageName!.trim().isNotEmpty)
      ? tool.packageName!
      : (tool.app ?? '');
  return _canonicalExtensionId(raw);
}


String _normalizeSearxngInstanceUrl(String raw) {
  var normalized = raw.trim();
  while (normalized.endsWith('/')) {
    normalized = normalized.substring(0, normalized.length - 1);
  }
  return normalized;
}

/// Validates and normalizes an MCP server URL, defaulting bare hosts to `https://`.
String _normalizeMcpServerUrl(String rawUrl) {
  var trimmed = rawUrl.trim();
  if (trimmed.isEmpty) {
    throw ArgumentError('MCP server URL must not be empty.');
  }
  if (!trimmed.startsWith('http://') && !trimmed.startsWith('https://')) {
    trimmed = 'https://$trimmed';
  }
  final uri = Uri.tryParse(trimmed);
  if (uri == null || !uri.hasAuthority || uri.host.trim().isEmpty) {
    throw ArgumentError('Invalid MCP server URL: $rawUrl');
  }
  return uri.toString();
}

/// Combines the model's tool `argRequest` with the original `userPrompt` so
/// MCP sub-agents retain full user intent without duplicating overlapping text.
String _buildEffectiveMcpRequest({
  required String argRequest,
  required String userPrompt,
}) {
  final trimmedArg = argRequest.trim();
  final trimmedUser = userPrompt.trim();
  if (trimmedUser.isEmpty) {
    return trimmedArg;
  }
  if (trimmedArg.isEmpty ||
      trimmedUser.toLowerCase().contains(trimmedArg.toLowerCase())) {
    return trimmedUser;
  }
  if (trimmedArg.toLowerCase().contains(trimmedUser.toLowerCase())) {
    return trimmedArg;
  }
  return '$trimmedUser (sub-request: $trimmedArg)';
}

/// If the model accidentally picked one MCP server tool name (e.g.
/// `mcp_promptquorum`) while explicitly naming a different enabled MCP server
/// inside its `request` text (e.g. `"What is in the Overview section on DeepWiki?"`),
/// redirects cleanly to the explicitly named server.
McpServerConfig _resolveNamedMcpTarget({
  required McpServerConfig selectedServer,
  required String requestText,
  required List<McpServerConfig> availableServers,
}) {
  final text = requestText.trim();
  if (text.isEmpty) return selectedServer;

  bool mentionsServer(McpServerConfig candidate) {
    final name = candidate.name.trim();
    if (name.length < 3) return false;
    final pattern = RegExp(
      '(?<![A-Za-z0-9_])${RegExp.escape(name)}(?![A-Za-z0-9_])',
      caseSensitive: false,
    );
    return pattern.hasMatch(text);
  }

  if (mentionsServer(selectedServer)) return selectedServer;

  final matches = availableServers
      .where(
        (s) =>
            s.id != selectedServer.id &&
            s.enabled &&
            s.enabledTools.isNotEmpty &&
            mentionsServer(s),
      )
      .toList();
  if (matches.length == 1) {
    return matches.first;
  }
  return selectedServer;
}

String _normalizeMcpIdentifier(String raw) => raw
    .trim()
    .toLowerCase()
    .replaceAll(RegExp(r'[^a-z0-9]+'), '_')
    .replaceAll(RegExp(r'^_+|_+$'), '');

String _stripLeadingMcpPrefix(String toolName) {
  final trimmed = toolName.trim();
  if (trimmed.toLowerCase().startsWith('mcp_') && trimmed.length > 4) {
    return trimmed.substring(4);
  }
  return trimmed;
}

bool _appMatchesMcpServer(String app, McpServerConfig server) {
  final lowerApp = app.trim().toLowerCase();
  if (lowerApp.isEmpty) return false;
  if (lowerApp == server.id.toLowerCase() ||
      lowerApp == server.name.toLowerCase() ||
      lowerApp == server.orchestratorToolName.toLowerCase()) {
    return true;
  }
  final normApp = _normalizeMcpIdentifier(lowerApp);
  if (normApp.isEmpty) return false;
  final normId = _normalizeMcpIdentifier(server.id);
  final normName = _normalizeMcpIdentifier(server.name);
  final normOrch = _normalizeMcpIdentifier(server.orchestratorToolName);
  if (normApp == normId || normApp == normName || normApp == normOrch) {
    return true;
  }
  if (normApp.startsWith('mcp_') && normApp.length > 4) {
    final strippedApp = normApp.substring(4);
    if (strippedApp == normId || strippedApp == normName) {
      return true;
    }
  }
  return false;
}

McpToolDefinition? _findEnabledMcpSubTool(
  McpServerConfig server,
  String toolName,
) {
  final lowerTool = toolName.trim().toLowerCase();
  if (lowerTool.isEmpty) return null;
  if (lowerTool == server.orchestratorToolName.toLowerCase() ||
      lowerTool == 'paios_mcp') {
    return null;
  }
  final strippedLower = _stripLeadingMcpPrefix(lowerTool);
  for (final tool in server.enabledTools) {
    final candidate = tool.name.trim().toLowerCase();
    if (candidate == lowerTool || candidate == strippedLower) {
      return tool;
    }
  }
  return null;
}


String? _trimOrNull(String? value) {
  final trimmed = value?.trim();
  return (trimmed != null && trimmed.isNotEmpty) ? trimmed : null;
}

final Expando<Map<String, List<M3xTool>>> _untrustedMeshToolsByEngine =
    Expando<Map<String, List<M3xTool>>>('_untrustedMeshToolsByEngine');

/// Agentic Mesh trust/extension controls, internal tool registration, and
/// remote MCP server discovery/orchestration for `AIEngine`.
extension AIEngineToolsMcp on AIEngine {
  Map<String, List<M3xTool>> get _untrustedMeshToolsStore {
    var map = _untrustedMeshToolsByEngine[this];
    if (map == null) {
      map = <String, List<M3xTool>>{};
      _untrustedMeshToolsByEngine[this] = map;
    }
    return map;
  }

  /// Discovered sibling mesh tools grouped by canonical package ID that are
  /// currently untrusted and held pending explicit user approval.
  Map<String, List<M3xTool>> get untrustedDiscoveredMeshTools =>
      Map<String, List<M3xTool>>.unmodifiable(
        _untrustedMeshToolsStore.map(
          (k, v) => MapEntry(k, List<M3xTool>.unmodifiable(v)),
        ),
      );

  /// Returns `true` when [pkg] is an internal PAIOS module/MCP bridge or an
  /// external mesh package explicitly present in [AppConfig.trustedMeshPackages].
  bool isMeshPackageTrusted(String pkg) {
    final trimmed = pkg.trim();
    if (trimmed.isEmpty) return false;
    if (InternalToolsService.moduleById(trimmed) != null) return true;
    final canon = AIEngine.canonicalExtensionId(trimmed);
    if (canon.isEmpty) return false;
    if (canon == _selfPackageId || canon == 'paios_mcp') return true;
    return config.trustedMeshPackages.any(
      (trusted) => AIEngine.canonicalExtensionId(trusted) == canon,
    );
  }

  /// Explicitly trusts [pkg], persists trust to Hive, registers any pending
  /// discovered tools from [pkg] into [toolRegistry], and enables it.
  Future<void> trustMeshPackage(String pkg) async {
    final canon = AIEngine.canonicalExtensionId(pkg);
    if (canon.isEmpty ||
        canon == _selfPackageId ||
        canon == 'paios_mcp' ||
        InternalToolsService.moduleById(pkg) != null) {
      return;
    }
    config.trustedMeshPackages.add(canon);
    await config.saveTrustedMeshPackages();

    final pendingTools = _untrustedMeshToolsStore.remove(canon);
    if (pendingTools != null && pendingTools.isNotEmpty) {
      toolRegistry.registerAll(pendingTools);
    }

    if (Hive.isBoxOpen('paios_storage')) {
      await Hive.box('paios_storage')
          .put('mesh_extension_${canon}_enabled', true);
    }
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setBool('mesh_extension_${canon}_enabled', true);
      if (canon != pkg) {
        await prefs.setBool('mesh_extension_${pkg}_enabled', true);
      }
    } catch (_) {}

    await log(
      'mesh',
      'info',
      'Explicitly trusted and enabled mesh package "$canon"'
          '${pendingTools != null && pendingTools.isNotEmpty ? " (${pendingTools.length} tool(s) registered)" : ""}.',
    );
    await _syncLocalToolRegistrations();
    _notify();
  }

  /// Revokes explicit trust for [pkg], unregisters its tools from
  /// [toolRegistry], moves them back into [untrustedDiscoveredMeshTools], and
  /// disables the extension.
  Future<void> untrustMeshPackage(String pkg) async {
    final canon = AIEngine.canonicalExtensionId(pkg);
    if (canon.isEmpty ||
        canon == _selfPackageId ||
        canon == 'paios_mcp' ||
        InternalToolsService.moduleById(pkg) != null) {
      return;
    }
    config.trustedMeshPackages.removeWhere(
      (trusted) => AIEngine.canonicalExtensionId(trusted) == canon,
    );
    await config.saveTrustedMeshPackages();

    final revokedTools = toolRegistry.tools
        .where((t) => _canonicalToolExtensionId(t) == canon)
        .toList(growable: false);
    for (final tool in revokedTools) {
      toolRegistry.unregister(tool.name);
    }
    if (revokedTools.isNotEmpty) {
      final existing = _untrustedMeshToolsStore[canon] ?? <M3xTool>[];
      final merged = <M3xTool>[...existing];
      for (final tool in revokedTools) {
        if (!merged.any((t) => t.name == tool.name)) {
          merged.add(tool);
        }
      }
      _untrustedMeshToolsStore[canon] = merged;
    }

    if (Hive.isBoxOpen('paios_storage')) {
      await Hive.box('paios_storage')
          .put('mesh_extension_${canon}_enabled', false);
    }
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setBool('mesh_extension_${canon}_enabled', false);
      if (canon != pkg) {
        await prefs.setBool('mesh_extension_${pkg}_enabled', false);
      }
    } catch (_) {}

    await log(
      'mesh',
      'info',
      'Revoked trust for mesh package "$canon"'
          '${revokedTools.isNotEmpty ? " (${revokedTools.length} tool(s) unregistered)" : ""}.',
    );
    await _syncLocalToolRegistrations();
    _notify();
  }

  /// Filters discovered sibling mesh tools through explicit trust verification.
  /// Tools from trusted packages are registered into [toolRegistry]; tools from
  /// untrusted packages are never registered and are instead held in
  /// [untrustedDiscoveredMeshTools] pending explicit user approval.
  Future<void> ingestDiscoveredMeshTools(
    List<M3xTool> discoveredTools, {
    bool replaceUntrusted = false,
  }) async {
    final trustedTools = <M3xTool>[];
    final untrustedByPkg = <String, List<M3xTool>>{};
    final previouslyUntrusted = _untrustedMeshToolsStore.keys.toSet();

    for (final tool in discoveredTools) {
      final pkg = _canonicalToolExtensionId(tool);
      if (isMeshPackageTrusted(pkg)) {
        trustedTools.add(tool);
      } else {
        final list = untrustedByPkg.putIfAbsent(pkg, () => <M3xTool>[]);
        if (!list.any((t) => t.name == tool.name)) {
          list.add(tool);
        }
      }
    }

    if (replaceUntrusted) {
      _untrustedMeshToolsStore
        ..clear()
        ..addAll(untrustedByPkg);
    } else {
      for (final entry in untrustedByPkg.entries) {
        final list = _untrustedMeshToolsStore.putIfAbsent(
          entry.key,
          () => <M3xTool>[],
        );
        for (final tool in entry.value) {
          if (!list.any((t) => t.name == tool.name)) {
            list.add(tool);
          }
        }
      }
      _untrustedMeshToolsStore.removeWhere(
        (pkg, _) => isMeshPackageTrusted(pkg),
      );
    }

    final staleUntrusted = toolRegistry.tools.where((t) {
      final pkg = _canonicalToolExtensionId(t);
      return pkg.isNotEmpty &&
          pkg != _selfPackageId &&
          pkg != 'paios_mcp' &&
          InternalToolsService.moduleById(pkg) == null &&
          !isMeshPackageTrusted(pkg);
    }).toList(growable: false);
    for (final tool in staleUntrusted) {
      toolRegistry.unregister(tool.name);
    }

    if (trustedTools.isNotEmpty) {
      toolRegistry.registerAll(trustedTools);
    }

    for (final entry in untrustedByPkg.entries) {
      if (replaceUntrusted || !previouslyUntrusted.contains(entry.key)) {
        await log(
          'mesh',
          'warning',
          'Untrusted mesh package "${entry.key}" discovered with ${entry.value.length} tool(s) (${entry.value.map((t) => t.name).join(', ')}); held pending explicit user approval.',
        );
      }
    }
  }

  /// Checks whether an internal or external mesh extension / package is permitted to run.
  /// Internal modules use `InternalToolsService.defaultEnabledForModule`
  /// (offline docs/device default `true`, online modules default `false`).
  /// External mesh packages MUST be explicitly trusted via [isMeshPackageTrusted].
  /// Known first-party apps in [AppConfig.builtInFirstPartyMeshPackages] default
  /// to enabled while trusted; third-party trusted apps follow their toggle or
  /// `mesh_allow_all_new`.
  bool isExtensionEnabled(String appPackage) {
    final internalMod = InternalToolsService.moduleById(appPackage);
    if (internalMod != null) {
      if (Hive.isBoxOpen('paios_storage')) {
        final box = Hive.box('paios_storage');
        final key = InternalToolsService.prefKeyForModule(internalMod.id);
        if (box.containsKey(key)) {
          return box.get(key) == true;
        }
      }
      return internalMod.defaultEnabled;
    }
    final canon = AIEngine.canonicalExtensionId(appPackage);
    if (canon == _selfPackageId || canon == 'paios_mcp') return true;
    if (!isMeshPackageTrusted(canon)) return false;
    if (!Hive.isBoxOpen('paios_storage')) return false;
    final box = Hive.box('paios_storage');
    final key = 'mesh_extension_${canon}_enabled';
    if (box.containsKey(key)) {
      return box.get(key) == true;
    }
    // Check legacy raw key for backwards compatibility
    final legacyKey = 'mesh_extension_${appPackage}_enabled';
    if (box.containsKey(legacyKey)) {
      return box.get(legacyKey) == true;
    }
    if (AppConfig.builtInFirstPartyMeshPackages.contains(canon)) {
      return true;
    }
    final allowAllNew = box.get('mesh_allow_all_new', defaultValue: false) == true;
    return allowAllNew;
  }

  bool isInternalModuleEnabled(String moduleId) {
    final mod = InternalToolsService.moduleById(moduleId);
    if (mod == null) return false;
    return isExtensionEnabled(mod.id);
  }

  bool isToolModuleEnabled(String toolName) {
    final mod = InternalToolsService.moduleForTool(toolName);
    if (mod == null) return true;
    return isExtensionEnabled(mod.id);
  }

  /// Persists the enabled state for an internal module or trusted mesh package
  /// and resyncs registered tools; blocks enabling untrusted external packages.
  Future<void> setExtensionEnabled(String appPackage, bool enabled) async {
    final internalMod = InternalToolsService.moduleById(appPackage);
    final canon = internalMod != null
        ? internalMod.id
        : AIEngine.canonicalExtensionId(appPackage);
    if (internalMod == null &&
        enabled &&
        canon != _selfPackageId &&
        canon != 'paios_mcp' &&
        !isMeshPackageTrusted(canon)) {
      await log(
        'mesh',
        'warning',
        'Blocked enabling untrusted mesh package "$canon". Explicit trust verification is required.',
      );
      return;
    }
    if (Hive.isBoxOpen('paios_storage')) {
      final box = Hive.box('paios_storage');
      await box.put('mesh_extension_${canon}_enabled', enabled);
    }
    _syncInternalToolRegistrations();
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setBool('mesh_extension_${canon}_enabled', enabled);
      if (canon != appPackage && internalMod == null) {
        await prefs.setBool('mesh_extension_${appPackage}_enabled', enabled);
      }
    } catch (_) {}
    await _syncLocalToolRegistrations();
    _notify();
  }


  /// Custom SearXNG base URL (normalized without trailing slash), or `''` when
  /// Auto mode is active.
  String get searxngInstanceUrl {
    if (_searxngInstanceUrl != null) return _searxngInstanceUrl!;
    if (Hive.isBoxOpen('paios_storage')) {
      final box = Hive.box('paios_storage');
      if (box.containsKey(_searxngInstanceUrlKey)) {
        final raw = box.get(_searxngInstanceUrlKey);
        _searxngInstanceUrl =
            raw is String ? _normalizeSearxngInstanceUrl(raw) : '';
        return _searxngInstanceUrl!;
      }
    }
    return '';
  }

  /// Persists the custom SearXNG instance URL (or `''` for Auto mode) to both
  /// Hive `'paios_storage'` and `SharedPreferences`.
  Future<void> setSearxngInstanceUrl(String url) async {
    final normalized = _normalizeSearxngInstanceUrl(url);
    _searxngInstanceUrl = normalized;
    if (Hive.isBoxOpen('paios_storage')) {
      final box = Hive.box('paios_storage');
      await box.put(_searxngInstanceUrlKey, normalized);
    }
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(_searxngInstanceUrlKey, normalized);
    } catch (_) {}
    _notify();
  }

  /// Bi-directionally reconciles internal module toggles and SearXNG URL
  /// between Hive `'paios_storage'` and `SharedPreferences`.
  Future<void> _syncInternalModulePreferences() async {
    try {
      if (!Hive.isBoxOpen('paios_storage')) return;
      final box = Hive.box('paios_storage');
      final prefs = await SharedPreferences.getInstance()
          .timeout(const Duration(seconds: 2));
      for (final mod in InternalToolsService.modules) {
        final key = mod.prefKey;
        if (box.containsKey(key)) {
          final val = box.get(key) == true;
          if (prefs.getBool(key) != val) {
            await prefs.setBool(key, val);
          }
        } else if (prefs.containsKey(key)) {
          final val = prefs.getBool(key) ?? mod.defaultEnabled;
          await box.put(key, val);
        }
      }
      if (box.containsKey(_searxngInstanceUrlKey)) {
        final raw = box.get(_searxngInstanceUrlKey);
        final val = raw is String ? _normalizeSearxngInstanceUrl(raw) : '';
        _searxngInstanceUrl = val;
        if (prefs.getString(_searxngInstanceUrlKey) != val) {
          await prefs.setString(_searxngInstanceUrlKey, val);
        }
      } else if (prefs.containsKey(_searxngInstanceUrlKey)) {
        final val = _normalizeSearxngInstanceUrl(
          prefs.getString(_searxngInstanceUrlKey) ?? '',
        );
        _searxngInstanceUrl = val;
        await box.put(_searxngInstanceUrlKey, val);
      }
    } catch (_) {}
  }

  bool get allowAllNewExtensions {
    final box = Hive.box('paios_storage');
    return box.get('mesh_allow_all_new', defaultValue: false) == true;
  }

  /// Persists whether newly trusted third-party mesh extensions default to enabled.
  Future<void> setAllowAllNewExtensions(bool value) async {
    final box = Hive.box('paios_storage');
    await box.put('mesh_allow_all_new', value);
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setBool('mesh_allow_all_new', value);
    } catch (_) {}
    _notify();
  }

  /// Checks whether `pkg` is installed on Android via mesh package queries,
  /// sibling app lists, or discovered tool metadata.
  Future<bool> isPackageInstalled(String pkg) async {
    if (!_isAndroidPlatform || isDemoMode) return false;
    final canon = AIEngine.canonicalExtensionId(pkg);
    try {
      final isInst = await meshClient.isPackageInstalled(canon);
      if (isInst) return true;
      if (canon != pkg) {
        final isRawInst = await meshClient.isPackageInstalled(pkg);
        if (isRawInst) return true;
      }
      final apps = await meshClient.listMeshApps();
      if (apps.any((a) => AIEngine.canonicalExtensionId(a) == canon)) return true;
      final tools = await meshClient.discoverInstalledTools();
      return tools.any((t) => AIEngine.canonicalToolExtensionId(t) == canon);
    } catch (_) {
      return false;
    }
  }

  /// Registers PAIOS's own mesh-exposed tools (`query_local_ai`,
  /// `get_ai_status`) and starts the local mesh listener.
  Future<void> _registerLocalTools() async {
    meshClient.registerLocalTool(
      M3xTool(
        name: 'query_local_ai',
        app: 'paios',
        description: 'Executes on-device Gemini inference via AICore/MLC LLM (supports text and multimodal image_base64).',
        parameters: {
          'type': 'object',
          'properties': {
            'prompt': {'type': 'string', 'description': 'Input prompt text'},
            'image_base64': {
              'type': 'string',
              'description': 'Optional base64-encoded image for multimodal vision',
            },
            'downsample': {
              'type': 'boolean',
              'description': 'Whether to downsample image to 768px for fast NPU prefill',
            },
          },
          'required': ['prompt'],
        },
        handler: (args) async {
          final promptText = args['prompt']?.toString() ?? '';
          final imageBase64 = args['image_base64']?.toString();
          final downsample = args['downsample'] is bool
              ? args['downsample'] as bool
              : config.downsampleImages;
          try {
            final res = (isRemoteApiBackend && isRemoteApiReady)
                ? await _generateInternalInferenceRemoteApi(
                    prompt: promptText,
                    instructions: '',
                    maxTokens: tokens > 0 ? tokens : 512,
                    temperature: temperature,
                  )
                : (isLlamaBackend && llamaService.isModelLoaded)
                    ? await llamaService.generateInternalInference(
                        instructions: '',
                        prompt: promptText,
                        maxTokens: tokens > 0 ? tokens : 512,
                        temperature: temperature,
                      )
                    : await gemini.generateText(
                        prompt: promptText,
                        imageBase64:
                            (imageBase64 != null && imageBase64.isNotEmpty)
                                ? imageBase64
                                : null,
                        downsample: downsample,
                      );
            return {
              'prompt': promptText,
              'response': res,
              'status': 'success',
            };
          } catch (e) {
            return {
              'prompt': promptText,
              'error': e.toString(),
              'status': 'error',
            };
          }
        },
      ),
    );

    meshClient.registerLocalTool(
      M3xTool(
        name: 'get_ai_status',
        app: 'paios',
        description: 'Returns PAIOS engine state, model readiness, and availability.',
        parameters: const {'type': 'object', 'properties': {}},
        handler: (args) async => {
          'engine_running': true,
          'model_available': isAvailable,
          'model_initialized': isInitialized,
          'status': status,
        },
      ),
    );

    await _syncLocalToolRegistrations(startListener: true);
  }

  /// Registers enabled internal tool modules (docs, battery, online search/wiki)
  /// and unregisters disabled ones, then syncs MCP orchestrator tools.
  void _syncInternalToolRegistrations() {
    for (final mod in InternalToolsService.modules) {
      if (!isExtensionEnabled(mod.id)) {
        for (final spec in mod.tools) {
          toolRegistry.unregister(spec.name);
        }
        continue;
      }
      for (final spec in mod.tools) {
        if (!isToolModuleEnabled(spec.name)) {
          toolRegistry.unregister(spec.name);
          continue;
        }
        if (spec.name == 'query_aicore_documentation') {
          docService.registerMeshTool(toolRegistry);
          continue;
        }
        if (spec.name == 'get_battery_status') {
          toolRegistry.register(
            M3xTool(
              name: spec.name,
              app: spec.app,
              description: spec.description,
              parameters: spec.parameters,
              handler: (args) async {
                if (!_isAndroidPlatform || isDemoMode) {
                  return {
                    'level': 84,
                    'battery_level': '84%',
                    'charging': true,
                    'is_charging': true,
                    'status': isDemoMode ? 'Charging (Demo)' : 'Unavailable',
                  };
                }
                try {
                  final res = await _meshHostChannel.invokeMapMethod<String, dynamic>(
                    'getBatteryStatus',
                  );
                  final level = res?['level'] ?? -1;
                  final charging = res?['charging'] == true;
                  final batteryStatus = res?['status']?.toString() ??
                      (charging ? 'Charging' : 'Discharging');
                  return {
                    'level': level,
                    'battery_level':
                        (level is int && level >= 0) ? '$level%' : 'unknown',
                    'charging': charging,
                    'is_charging': charging,
                    'status': batteryStatus,
                  };
                } catch (e) {
                  return {
                    'error': e.toString(),
                    'message': 'Unable to read device battery status: $e',
                  };
                }
              },
            ),
          );
          continue;
        }
        toolRegistry.register(
          M3xTool(
            name: spec.name,
            app: spec.app,
            description: spec.description,
            parameters: spec.parameters,
            handler: (args) => internalToolsService.executeOnlineTool(
              spec.name,
              args,
              fallbackQuestion: lastPrompt,
              readerAgent: spec.name == 'wikipedia_details'
                  ? (text, question) => _generateInternalInferenceActive(
                        prompt: 'Question: $question\n\nWikipedia excerpt:\n$text',
                        instructions:
                            'Extract only the concise facts that answer the user\'s question from this Wikipedia excerpt.',
                        maxTokens: 160,
                        temperature: 0.2,
                      )
                  : null,
            ),
          ),
        );
      }
    }
    _syncMcpToolRegistrations();
  }


  /// Derives a unique, lowercase snake-case identifier (`<= 32` chars) for a
  /// new MCP server from its display `name` or URL host.
  String _deriveUniqueMcpServerId({String? name, required String url}) {
    String base = (name ?? '').trim().toLowerCase();
    if (base.isEmpty) {
      final host = Uri.tryParse(url)?.host.toLowerCase() ?? 'server';
      final hostParts = host.split('.').where((p) => p.isNotEmpty).toList();
      if (hostParts.length >= 2) {
        final filtered = hostParts
            .where((p) => p != 'www' && p != 'mcp' && p != 'api')
            .toList();
        base = filtered.isNotEmpty ? filtered.first : hostParts.first;
      } else {
        base = host;
      }
    }
    base = base
        .replaceAll(RegExp(r'[^a-z0-9]+'), '_')
        .replaceAll(RegExp(r'^_+|_+$'), '');
    if (base.isEmpty) base = 'server';
    if (base.length > 32) base = base.substring(0, 32);

    final existingIds = _mcpServers.map((s) => s.id).toSet();
    if (!existingIds.contains(base)) return base;
    var suffix = 2;
    while (existingIds.contains('${base}_$suffix')) {
      suffix++;
    }
    return '${base}_$suffix';
  }

  bool get _canRunIsolatedSubagentModel =>
      isDemoMode ||
      (backendState.capabilities.supportsIsolatedSubagent &&
          isBackendReady &&
          (!backendState.capabilities.requiresAndroid || _isAndroidPlatform));

  /// Loads persisted MCP server configs from Hive and registers their tools.
  Future<void> _loadMcpServersFromHive() async {
    try {
      if (!Hive.isBoxOpen('paios_storage')) return;
      final raw = Hive.box('paios_storage').get('mcp_servers');
      if (raw == null) return;
      final dynamic decoded = raw is String ? jsonDecode(raw) : raw;
      if (decoded is! List) return;
      final loaded = <McpServerConfig>[];
      for (final item in decoded) {
        if (item is Map) {
          final cfg = McpServerConfig.fromJson(Map<String, dynamic>.from(item));
          if (cfg.id.isNotEmpty && cfg.url.isNotEmpty) {
            loaded.add(cfg);
          }
        }
      }
      _mcpServers = loaded;
      _syncMcpToolRegistrations();
    } catch (_) {
      // Keep empty list if stored MCP config is unreadable.
    }
  }

  Future<void> _saveMcpServersToHive() async {
    try {
      if (!Hive.isBoxOpen('paios_storage')) return;
      final encoded = jsonEncode(_mcpServers.map((s) => s.toJson()).toList());
      await Hive.box('paios_storage').put('mcp_servers', encoded);
    } catch (_) {}
  }

  Future<void> _handleMcpServerUpdated(McpServerConfig updated) async {
    final idx = _mcpServers.indexWhere((s) => s.id == updated.id);
    if (idx == -1) return;
    final existing = _mcpServers[idx];
    final next = List<McpServerConfig>.from(_mcpServers);
    next[idx] = existing.copyWith(
      oauthAccessToken: updated.oauthAccessToken,
      oauthRefreshToken: updated.oauthRefreshToken,
      oauthTokenExpiresAt: updated.oauthTokenExpiresAt,
      clearOAuthTokenExpiresAt: updated.oauthTokenExpiresAt == null,
      oauthScope: updated.oauthScope,
    );
    _mcpServers = next;
    await _saveMcpServersToHive();
    if (!_disposed) {
      _notify();
    }
  }

  /// Rebuilds all `paios_mcp` orchestrator tool registrations in `toolRegistry`
  /// for currently enabled MCP servers with at least one enabled tool.
  void _syncMcpToolRegistrations() {
    final existingMcpToolNames = toolRegistry.tools
        .where((t) => t.app == 'paios_mcp')
        .map((t) => t.name)
        .toList();
    for (final name in existingMcpToolNames) {
      toolRegistry.unregister(name);
    }

    for (final server in _mcpServers) {
      if (!server.enabled || server.enabledTools.isEmpty) continue;
      final serverId = server.id;
      final desc = server.buildOrchestratorDescription();
      toolRegistry.register(
        M3xTool(
          name: server.orchestratorToolName,
          app: 'paios_mcp',
          description: desc,
          parameters: const {
            'type': 'object',
            'properties': {
              'request': {
                'type': 'string',
                'description': 'What to look up or do using this server',
              },
            },
            'required': ['request'],
          },
          handler: (args) async {
            final current = _mcpServers.cast<McpServerConfig?>().firstWhere(
                  (s) => s?.id == serverId,
                  orElse: () => null,
                );
            if (current == null ||
                !current.enabled ||
                current.enabledTools.isEmpty) {
              return <String, dynamic>{
                'error': "MCP server '${server.name}' is disabled.",
              };
            }
            return _executeMcpOrchestratorTool(
              current,
              args,
              fallbackRequest: lastPrompt,
              requestedTool: current.orchestratorToolName,
            );
          },
        ),
      );
    }
  }

  /// Resolves an MCP server config matching `(app, toolName)` by orchestrator
  /// name, enabled server `app` alias/slug, `paios_mcp` inner tool/hint, or a
  /// unique enabled MCP sub-tool name (with optional leading `mcp_` stripped).
  ///
  /// Never hijacks internal PAIOS tools (`wikipedia_*`, `web_search`,
  /// `weather`, `escalate_to_cloud`, etc.) or trusted M3x Mesh tools.
  McpServerConfig? _findMcpServerForToolCall(
    String app,
    String toolName, {
    String requestHint = '',
  }) {
    final trimmedApp = app.trim();
    final lowerApp = trimmedApp.toLowerCase();
    final trimmedTool = toolName.trim();
    final lowerTool = trimmedTool.toLowerCase();

    // Never hijack internal PAIOS tools or built-in self tools.
    if (lowerTool.isNotEmpty &&
        (InternalToolsService.moduleForTool(trimmedTool) != null ||
            lowerTool == 'escalate_to_cloud' ||
            lowerTool == 'query_local_ai' ||
            lowerTool == 'get_ai_status')) {
      return null;
    }
    if (trimmedApp.isNotEmpty && lowerApp != 'paios_mcp') {
      if (InternalToolsService.moduleById(trimmedApp) != null) {
        return null;
      }
      final canonApp = AIEngine.canonicalExtensionId(trimmedApp);
      if (canonApp != _selfPackageId && isMeshPackageTrusted(trimmedApp)) {
        return null;
      }
    }

    // 1. Exact orchestrator tool name match (preserves disabled-server errors).
    for (final server in _mcpServers) {
      if (server.orchestratorToolName.toLowerCase() == lowerTool) {
        return server;
      }
    }

    final enabledServers = _mcpServers
        .where((s) => s.enabled && s.enabledTools.isNotEmpty)
        .toList();

    // 2. Match by `app` name against enabled MCP servers (display name / id / slug).
    if (trimmedApp.isNotEmpty && lowerApp != 'paios_mcp') {
      final appMatches = _mcpServers
          .where((s) => s.enabled && _appMatchesMcpServer(trimmedApp, s))
          .toList();
      if (appMatches.length == 1) {
        return appMatches.first;
      }
      if (appMatches.length > 1) {
        final bySubTool = appMatches
            .where((s) => _findEnabledMcpSubTool(s, trimmedTool) != null)
            .toList();
        if (bySubTool.length == 1) {
          return bySubTool.first;
        }
      }
    }

    // 3. Explicit `paios_mcp` app/tool routing (supports `mcp_`-stripped sub-tools).
    if (lowerApp == 'paios_mcp' || lowerTool == 'paios_mcp') {
      for (final server in _mcpServers) {
        if (server.id.toLowerCase() == lowerTool ||
            server.name.toLowerCase() == lowerTool ||
            _appMatchesMcpServer(trimmedTool, server)) {
          return server;
        }
      }
      for (final server in enabledServers) {
        if (_findEnabledMcpSubTool(server, trimmedTool) != null) {
          return server;
        }
      }
      final lowerHint = requestHint.toLowerCase();
      if (lowerHint.isNotEmpty) {
        for (final server in enabledServers) {
          if (lowerHint.contains(server.id.toLowerCase()) ||
              lowerHint.contains(server.name.toLowerCase())) {
            return server;
          }
        }
      }
      if (enabledServers.length == 1) {
        return enabledServers.first;
      }
    }

    // 4. Match by sub-tool name alone (unique across enabled MCP servers),
    //    never overriding a registered non-MCP tool.
    final registeredTool =
        trimmedTool.isNotEmpty ? toolRegistry.get(trimmedTool) : null;
    final isRegisteredNonMcpTool =
        registeredTool != null && registeredTool.app != 'paios_mcp';
    if (!isRegisteredNonMcpTool && lowerTool.isNotEmpty) {
      final subToolMatches = enabledServers
          .where((s) => _findEnabledMcpSubTool(s, trimmedTool) != null)
          .toList();
      if (subToolMatches.length == 1) {
        return subToolMatches.first;
      }
    }

    return null;
  }

  /// Scans the last 6 chat entries for the most recently invoked enabled MCP
  /// server to support follow-up tool calls without an explicit server name.
  McpServerConfig? _lastUsedMcpServerInRecentChat() {
    if (chatData.context.isEmpty || _mcpServers.isEmpty) return null;
    final int minIdx =
        chatData.context.length > 6 ? chatData.context.length - 6 : 0;
    for (int i = chatData.context.length - 1; i >= minIdx; i--) {
      final entry = chatData.context[i];
      if (entry is! Map) continue;
      if (entry['user'] != 'Gemini') continue;
      final msg = entry['message']?.toString().trim() ?? '';
      if (msg.isEmpty) continue;
      final parsed = M3xToolCallParser.extract(msg);
      if (parsed == null) continue;
      final app = (parsed['app'] ?? '').toString().trim();
      final tool = (parsed['tool'] ?? '').toString().trim();
      final server = _findMcpServerForToolCall(app, tool);
      if (server != null && server.enabled && server.enabledTools.isNotEmpty) {
        return server;
      }
    }
    return null;
  }

  /// Runs the two-stage MCP sub-agent pipeline for `server` and returns a
  /// structured result map (or `{'error': ...}`) for final synthesis.
  ///
  /// When [requestedTool] (or the active `_lastToolCall?.tool`) matches an
  /// enabled sub-tool on [server] (with optional leading `mcp_` stripped),
  /// scopes execution directly to that sub-tool instead of re-routing across
  /// the whole server catalog.
  Future<Map<String, dynamic>> _executeMcpOrchestratorTool(
    McpServerConfig server,
    Map<String, dynamic> arguments, {
    String fallbackRequest = '',
    int? myGenId,
    String? requestedTool,
  }) async {
    final argRequest = (arguments['request'] ?? arguments['query'] ?? '')
        .toString()
        .trim();
    final userPrompt = fallbackRequest.trim().isNotEmpty
        ? fallbackRequest.trim()
        : lastPrompt.trim();

    final effectiveRequestedTool =
        (requestedTool ?? _lastToolCall?.tool ?? '').trim();
    final matchedSubTool = _findEnabledMcpSubTool(
      server,
      effectiveRequestedTool,
    );

    final McpServerConfig targetServer;
    final McpServerConfig pipelineServer;
    final String request;
    if (matchedSubTool != null) {
      targetServer = server;
      pipelineServer = server.copyWith(
        tools: <McpToolDefinition>[matchedSubTool],
      );
      if (arguments.isNotEmpty) {
        request = '${matchedSubTool.name} ${jsonEncode(arguments)}';
      } else if (userPrompt.isNotEmpty) {
        request = '${matchedSubTool.name}: $userPrompt';
      } else {
        request = matchedSubTool.name;
      }
    } else {
      request = AIEngine.buildEffectiveMcpRequest(
        argRequest: argRequest,
        userPrompt: userPrompt,
      );
      targetServer = AIEngine.resolveNamedMcpTarget(
        selectedServer: server,
        requestText: request,
        availableServers: _mcpServers,
      );
      pipelineServer = targetServer;
    }

    final res = await _mcpPipeline.execute(
      server: pipelineServer,
      userRequest: request,
      runModel: runIsolatedSubagentPrompt,
      preferredLocale: dict.locale,
      onStatus: (s) {
        if (_disposed || (myGenId != null && myGenId != _streamGenerationId)) {
          return;
        }
        status = s;
        _activeTurnTraceCollector?.onStatus(s);
        _notify();
      },
    );
    if (res.error != null && res.error!.isNotEmpty) {
      return <String, dynamic>{'error': res.error};
    }
    return <String, dynamic>{
      'server': targetServer.name,
      'tool': res.toolName,
      'arguments': res.arguments,
      'result': res.distilledResponse,
      'distilled': res.wasDistilled,
    };
  }

  /// Executes an isolated, empty-context on-device sub-agent prompt without
  /// mutating chat history or active session instructions.
  Future<String> runIsolatedSubagentPrompt({
    required String systemInstruction,
    required String prompt,
  }) async {
    if (isDemoMode) {
      final sysLower = systemInstruction.toLowerCase();
      if (sysLower.contains('tool router')) {
        final match =
            RegExp(r'^\s*-\s*([a-zA-Z0-9_.-]+)\s*\(', multiLine: true)
                .firstMatch(prompt);
        final toolName = match?.group(1) ?? '';
        return jsonEncode(<String, dynamic>{
          'tool': toolName,
          'arguments': const <String, dynamic>{},
        });
      }
      if (sysLower.contains('extract')) {
        final collapsed = prompt.replaceAll(RegExp(r'\s+'), ' ').trim();
        return collapsed.length <= 240
            ? collapsed
            : '${collapsed.substring(0, 239).trimRight()}…';
      }
      final serverMatch =
          RegExp(r'^Server:\s*(.+)$', multiLine: true).firstMatch(prompt);
      final serverName = serverMatch?.group(1)?.trim() ?? 'MCP server';
      return 'Provides remote tools and lookups via $serverName.';
    }

    if (!isLlamaBackend && !isRemoteApiBackend && !_isAndroidPlatform) {
      return '';
    }
    try {
      final output = await _generateInternalInferenceActive(
        prompt: prompt,
        instructions: systemInstruction,
        maxTokens: 256,
        temperature: 0.2,
      );
      return output.trim();
    } catch (_) {
      return '';
    }
  }


  /// Adds a remote MCP server, discovers its tools, summarizes its capabilities,
  /// persists it to Hive, and registers its single orchestrator tool.
  Future<McpServerConfig> addMcpServer({
    required String url,
    String? name,
    String? bearerToken,
    McpAuthType? authType,
    String? apiKeyName,
    String? apiKeyValue,
    McpApiKeyLocation apiKeyLocation = McpApiKeyLocation.header,
    String? oauthClientId,
    String? oauthClientSecret,
    String? oauthAuthorizationEndpoint,
    String? oauthTokenEndpoint,
    String? oauthScope,
    String? oauthAccessToken,
    String? oauthRefreshToken,
    DateTime? oauthTokenExpiresAt,
  }) async {
    final normalizedUrl = _normalizeMcpServerUrl(url);
    final trimmedName = _trimOrNull(name);
    final trimmedToken = _trimOrNull(bearerToken);
    final effectiveAuthType = authType ??
        (trimmedToken != null ? McpAuthType.bearer : McpAuthType.none);
    final id = _deriveUniqueMcpServerId(name: trimmedName, url: normalizedUrl);
    final initialName = trimmedName ?? (Uri.tryParse(normalizedUrl)?.host ?? id);

    final draft = McpServerConfig(
      id: id,
      name: initialName,
      url: normalizedUrl,
      authType: effectiveAuthType,
      bearerToken: trimmedToken,
      apiKeyName: _trimOrNull(apiKeyName),
      apiKeyValue: _trimOrNull(apiKeyValue),
      apiKeyLocation: apiKeyLocation,
      oauthClientId: _trimOrNull(oauthClientId),
      oauthClientSecret: _trimOrNull(oauthClientSecret),
      oauthAuthorizationEndpoint: _trimOrNull(oauthAuthorizationEndpoint),
      oauthTokenEndpoint: _trimOrNull(oauthTokenEndpoint),
      oauthScope: _trimOrNull(oauthScope),
      oauthAccessToken: _trimOrNull(oauthAccessToken),
      oauthRefreshToken: _trimOrNull(oauthRefreshToken),
      oauthTokenExpiresAt: oauthTokenExpiresAt,
      enabled: true,
    );

    final discovered = await _mcpClient.discoverServer(draft);
    final resolvedName = trimmedName ??
        (discovered.init.serverName.trim().isNotEmpty
            ? discovered.init.serverName.trim()
            : initialName);

    final populated = draft.copyWith(
      name: resolvedName,
      tools: discovered.tools,
      lastSyncedAt: DateTime.now(),
      clearLastError: true,
    );

    final summary = await _mcpPipeline.summarizeServerCapabilities(
      populated,
      serverInstructions: discovered.init.instructions,
      runModel: _canRunIsolatedSubagentModel ? runIsolatedSubagentPrompt : null,
    );

    final saved = populated.copyWith(description: summary);
    _mcpServers = <McpServerConfig>[..._mcpServers, saved];
    await _saveMcpServersToHive();
    _syncMcpToolRegistrations();
    _notify();
    return saved;
  }

  /// Updates an existing MCP server by `id`, persists it to Hive, optionally
  /// re-discovers tools and regenerates its capability summary, and syncs tool
  /// registrations.
  Future<McpServerConfig> updateMcpServer(
    McpServerConfig updated, {
    bool rediscover = true,
  }) async {
    final idx = _mcpServers.indexWhere((s) => s.id == updated.id);
    if (idx == -1) {
      throw StateError('MCP server "${updated.id}" not found.');
    }

    final normalizedUrl = _normalizeMcpServerUrl(updated.url);
    final candidate = updated.copyWith(url: normalizedUrl);

    if (!rediscover) {
      final next = List<McpServerConfig>.from(_mcpServers);
      final targetIdx = next.indexWhere((s) => s.id == candidate.id);
      if (targetIdx == -1) {
        return candidate;
      }
      next[targetIdx] = candidate;
      _mcpServers = next;
      await _saveMcpServersToHive();
      _syncMcpToolRegistrations();
      _notify();
      return candidate;
    }

    final staged = List<McpServerConfig>.from(_mcpServers);
    staged[idx] = candidate;
    _mcpServers = staged;

    try {
      final discovered = await _mcpClient.discoverServer(candidate);
      final latestIdx = _mcpServers.indexWhere((s) => s.id == candidate.id);
      if (latestIdx == -1) {
        return candidate;
      }
      final latest = _mcpServers[latestIdx];
      final resolvedName = latest.name.trim().isNotEmpty
          ? latest.name.trim()
          : (discovered.init.serverName.trim().isNotEmpty
              ? discovered.init.serverName.trim()
              : latest.id);

      final syncedAt = DateTime.now();
      var populated = latest.copyWith(
        name: resolvedName,
        tools: discovered.tools,
        lastSyncedAt: syncedAt,
        clearLastError: true,
      );

      final summary = await _mcpPipeline.summarizeServerCapabilities(
        populated,
        serverInstructions: discovered.init.instructions,
        runModel:
            _canRunIsolatedSubagentModel ? runIsolatedSubagentPrompt : null,
      );

      final next = List<McpServerConfig>.from(_mcpServers);
      final targetIdx = next.indexWhere((s) => s.id == candidate.id);
      if (targetIdx == -1) {
        return populated.copyWith(description: summary);
      }
      final current = next[targetIdx];
      final merged = current.copyWith(
        name: current.name.trim().isNotEmpty ? current.name : resolvedName,
        tools: discovered.tools,
        description: summary,
        lastSyncedAt: syncedAt,
        clearLastError: true,
      );
      next[targetIdx] = merged;
      _mcpServers = next;
      await _saveMcpServersToHive();
      _syncMcpToolRegistrations();
      _notify();
      return merged;
    } catch (e) {
      final next = List<McpServerConfig>.from(_mcpServers);
      final targetIdx = next.indexWhere((s) => s.id == candidate.id);
      if (targetIdx != -1) {
        next[targetIdx] = next[targetIdx].copyWith(lastError: e.toString());
        _mcpServers = next;
        await _saveMcpServersToHive();
        _syncMcpToolRegistrations();
        _notify();
      }
      rethrow;
    }
  }

  /// Re-discovers tools on an existing MCP server while preserving per-tool
  /// `enabled` flags, updating `lastSyncedAt` / `lastError` and empty description.
  Future<McpServerConfig> refreshMcpServer(String serverId) async {
    final idx = _mcpServers.indexWhere((s) => s.id == serverId);
    if (idx == -1) {
      throw StateError('MCP server "$serverId" not found.');
    }
    final existing = _mcpServers[idx];
    try {
      final discovered = await _mcpClient.discoverServer(existing);
      final latestIdx = _mcpServers.indexWhere((s) => s.id == serverId);
      if (latestIdx == -1) {
        return existing;
      }
      final latest = _mcpServers[latestIdx];
      final resolvedName = latest.name.trim().isNotEmpty
          ? latest.name
          : (discovered.init.serverName.trim().isNotEmpty
              ? discovered.init.serverName.trim()
              : latest.id);
      final syncedAt = DateTime.now();
      var updated = latest.copyWith(
        name: resolvedName,
        tools: discovered.tools,
        lastSyncedAt: syncedAt,
        clearLastError: true,
      );
      String? generatedSummary;
      if (updated.description.trim().isEmpty) {
        generatedSummary = await _mcpPipeline.summarizeServerCapabilities(
          updated,
          serverInstructions: discovered.init.instructions,
          runModel:
              _canRunIsolatedSubagentModel ? runIsolatedSubagentPrompt : null,
        );
        updated = updated.copyWith(description: generatedSummary);
      }
      final next = List<McpServerConfig>.from(_mcpServers);
      final targetIdx = next.indexWhere((s) => s.id == serverId);
      if (targetIdx == -1) {
        return updated;
      }
      final current = next[targetIdx];
      final merged = current.copyWith(
        name: current.name.trim().isNotEmpty ? current.name : resolvedName,
        tools: discovered.tools,
        description: generatedSummary ?? current.description,
        lastSyncedAt: syncedAt,
        clearLastError: true,
      );
      next[targetIdx] = merged;
      _mcpServers = next;
      await _saveMcpServersToHive();
      _syncMcpToolRegistrations();
      _notify();
      return merged;
    } catch (e) {
      final latestIdx = _mcpServers.indexWhere((s) => s.id == serverId);
      if (latestIdx == -1) {
        return existing.copyWith(lastError: e.toString());
      }
      final latest = _mcpServers[latestIdx];
      final failed = latest.copyWith(lastError: e.toString());
      final next = List<McpServerConfig>.from(_mcpServers);
      next[latestIdx] = failed;
      _mcpServers = next;
      await _saveMcpServersToHive();
      _syncMcpToolRegistrations();
      _notify();
      return failed;
    }
  }

  /// Enables or disables the MCP server identified by `serverId` and resyncs tools.
  Future<void> toggleMcpServer(String serverId, bool enabled) async {
    final idx = _mcpServers.indexWhere((s) => s.id == serverId);
    if (idx == -1) return;
    final next = List<McpServerConfig>.from(_mcpServers);
    next[idx] = next[idx].copyWith(enabled: enabled);
    _mcpServers = next;
    await _saveMcpServersToHive();
    _syncMcpToolRegistrations();
    _notify();
  }

  /// Enables or disables an individual tool on `serverId` and resyncs tools.
  Future<void> toggleMcpServerTool(
    String serverId,
    String toolName,
    bool enabled,
  ) async {
    final idx = _mcpServers.indexWhere((s) => s.id == serverId);
    if (idx == -1) return;
    final server = _mcpServers[idx];
    final updatedTools = server.tools
        .map((t) => t.name == toolName ? t.copyWith(enabled: enabled) : t)
        .toList();
    final next = List<McpServerConfig>.from(_mcpServers);
    next[idx] = server.copyWith(tools: updatedTools);
    _mcpServers = next;
    await _saveMcpServersToHive();
    _syncMcpToolRegistrations();
    _notify();
  }

  /// Updates the custom orchestrator description for `serverId` and resyncs tools.
  Future<void> updateMcpServerDescription(
    String serverId,
    String description,
  ) async {
    final idx = _mcpServers.indexWhere((s) => s.id == serverId);
    if (idx == -1) return;
    final next = List<McpServerConfig>.from(_mcpServers);
    next[idx] = next[idx].copyWith(description: description.trim());
    _mcpServers = next;
    await _saveMcpServersToHive();
    _syncMcpToolRegistrations();
    _notify();
  }

  /// Regenerates `serverId`'s capability summary via `McpSubagentPipeline`.
  Future<McpServerConfig> regenerateMcpServerDescription(
    String serverId,
  ) async {
    final idx = _mcpServers.indexWhere((s) => s.id == serverId);
    if (idx == -1) {
      throw StateError('MCP server "$serverId" not found.');
    }
    final existing = _mcpServers[idx];
    final summary = await _mcpPipeline.summarizeServerCapabilities(
      existing,
      runModel: _canRunIsolatedSubagentModel ? runIsolatedSubagentPrompt : null,
    );
    final next = List<McpServerConfig>.from(_mcpServers);
    final targetIdx = next.indexWhere((s) => s.id == serverId);
    if (targetIdx == -1) {
      return existing.copyWith(description: summary);
    }
    final updated = next[targetIdx].copyWith(description: summary);
    next[targetIdx] = updated;
    _mcpServers = next;
    await _saveMcpServersToHive();
    _syncMcpToolRegistrations();
    _notify();
    return updated;
  }

  /// Removes `serverId`, unregisters its orchestrator tool, and persists state.
  Future<void> removeMcpServer(String serverId) async {
    final idx = _mcpServers.indexWhere((s) => s.id == serverId);
    if (idx == -1) return;
    final removed = _mcpServers[idx];
    toolRegistry.unregister(removed.orchestratorToolName);
    final next = List<McpServerConfig>.from(_mcpServers)..removeAt(idx);
    _mcpServers = next;
    await _saveMcpServersToHive();
    _syncMcpToolRegistrations();
    _notify();
  }

  Future<void> _syncLocalToolRegistrations({bool startListener = false}) async {
    _syncInternalToolRegistrations();
    if (!_isAndroidPlatform || isDemoMode) {
      return;
    }
    if (startListener) {
      try {
        await meshClient.startListening().timeout(const Duration(seconds: 2));
      } catch (_) {}
    }
    try {
      await meshClient.syncDeclaredTools().timeout(const Duration(seconds: 2));
    } catch (_) {}
  }

  /// Discovers installed sibling mesh tools once per session (or when
  /// `forceRefresh` is `true`) and ingests them through trust verification.
  Future<void> ensureMeshToolsDiscovered({bool forceRefresh = false}) {
    if (!_isAndroidPlatform || isDemoMode) {
      _meshDiscoveryCompleted = true;
      return Future.value();
    }
    if (!config.enableMesh) return Future.value();
    if (_meshDiscoveryCompleted && !forceRefresh) return Future.value();
    if (_meshDiscoveryFuture != null && !forceRefresh) {
      return _meshDiscoveryFuture!;
    }
    final future = () async {
      await log("init", "info", "Discovering sibling mesh tools");
      try {
        final discoveredTools = await meshClient
            .discoverInstalledTools()
            .timeout(const Duration(seconds: 4), onTimeout: () => <M3xTool>[]);
        await ingestDiscoveredMeshTools(
          discoveredTools,
          replaceUntrusted: true,
        );
        _meshDiscoveryCompleted = true;
        final trustedTools = discoveredTools
            .where((t) => isMeshPackageTrusted(_canonicalToolExtensionId(t)))
            .toList(growable: false);
        final untrustedCount = discoveredTools.length - trustedTools.length;
        await log(
          "init",
          "info",
          "Dynamically discovered ${discoveredTools.length} mesh tools (${trustedTools.length} trusted, $untrustedCount pending approval): ${trustedTools.map((t) => t.name).join(', ')}",
        );
        _notify();
      } catch (e) {
        await log("init", "warning", "Failed to discover sibling tools: $e");
      } finally {
        _meshDiscoveryFuture = null;
      }
    }();
    _meshDiscoveryFuture = future;
    return future;
  }

}
