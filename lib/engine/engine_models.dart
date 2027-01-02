part of '../engine.dart';

final RegExp _featureNotFound606Regex = RegExp(
  r'(?:\b606\b|feature[_\s-]*not[_\s-]*found)',
  caseSensitive: false,
);

bool _matchesFeatureNotFound606(dynamic raw) {
  if (raw == null) return false;
  final text = raw.toString().trim();
  if (text.isEmpty) return false;
  return _featureNotFound606Regex.hasMatch(text);
}

/// Returns `true` when an unsupported Android device (e.g. Pixelbook ARC++ or
/// non-AICore tablet/emulator) running a debug build should automatically fall
/// back to offline Demo Mode after probing native AICore.
bool _shouldAutoEnableUnsupportedDebugDemo({
  required bool isDebugMode,
  required bool isTestHost,
  required bool isAlreadyDemoMode,
  required bool hasExplicitDemoPreference,
  required bool isAvailable,
  required bool hasAnySupportedModel,
}) {
  if (!isDebugMode) return false;
  if (isTestHost) return false;
  if (isAlreadyDemoMode) return false;
  if (hasExplicitDemoPreference) return false;
  return !isAvailable && !hasAnySupportedModel;
}

final RegExp _nanoV4Regex = RegExp(
  r'(?:^|[^a-z0-9])(v4|nano[\s\-_]?4)(?:[^a-z0-9]|$)',
  caseSensitive: false,
);
final RegExp _nanoV3Regex = RegExp(
  r'(?:^|[^a-z0-9])(v3|nano[\s\-_]?3)(?:[^a-z0-9]|$)',
  caseSensitive: false,
);
final RegExp _nanoV2Regex = RegExp(
  r'(?:^|[^a-z0-9])(v2|nano[\s\-_]?2)(?:[^a-z0-9]|$)',
  caseSensitive: false,
);
final RegExp _generalNanoVersionRegex = RegExp(
  r'v?(\d+(?:\.\d+)?)',
  caseSensitive: false,
);

/// Formats a human-friendly assistant author string such as `"Gemini Nano v4"`
/// or `"Gemini Nano v3"` from a `modelInfo` capability map.
String _formatNanoAuthor(Map? modelInfo) {
  if (modelInfo == null || modelInfo.isEmpty) return 'Gemini Nano';
  final rawIsV4 = modelInfo['isNanoV4'];
  final bool isV4 = rawIsV4 == true ||
      rawIsV4 == 1 ||
      rawIsV4?.toString().trim().toLowerCase() == 'true';
  if (isV4) return 'Gemini Nano v4';

  final statusStr = modelInfo['status']?.toString().trim().toLowerCase() ?? '';
  final candidates = <String>[
    modelInfo['baseModelName']?.toString().trim() ?? '',
    if (statusStr != 'error') modelInfo['version']?.toString().trim() ?? '',
  ];

  for (final raw in candidates) {
    if (raw.isEmpty) continue;
    final lower = raw.toLowerCase();
    if (lower == 'null' ||
        lower == 'unknown' ||
        lower == 'not installed' ||
        lower.startsWith('null response')) {
      continue;
    }
    if (_nanoV4Regex.hasMatch(raw)) return 'Gemini Nano v4';
    if (_nanoV3Regex.hasMatch(raw)) return 'Gemini Nano v3';
    if (_nanoV2Regex.hasMatch(raw)) return 'Gemini Nano v2';
    final match = _generalNanoVersionRegex.firstMatch(raw);
    if (match != null) {
      final ver = match.group(1);
      if (ver != null && ver.isNotEmpty) {
        return 'Gemini Nano v$ver';
      }
    }
  }
  return 'Gemini Nano';
}

int _compareVariants(PaiosModelVariant a, PaiosModelVariant b) {
  final stageA = a.releaseStage == 'stable' ? 0 : 1;
  final stageB = b.releaseStage == 'stable' ? 0 : 1;
  if (stageA != stageB) return stageA.compareTo(stageB);
  final prefA = a.preference == 'full' ? 0 : 1;
  final prefB = b.preference == 'full' ? 0 : 1;
  return prefA.compareTo(prefB);
}

int _variantReadinessRank(
  PaiosModelVariant variant, {
  bool isActivelyDownloading = false,
}) {
  if (variant.available ||
      variant.status == 'available' ||
      variant.statusCode == 3) {
    return 3;
  }
  if (isActivelyDownloading ||
      variant.isDownloading ||
      variant.statusCode == 2) {
    return 2;
  }
  if (variant.isDownloadable || variant.statusCode == 1) {
    return 1;
  }
  return 0;
}


/// AICore model capability probing, variant selection/deduplication, Demo Mode
/// lifecycle, and variant download triggers for `AIEngine`.
extension AIEngineModels on AIEngine {
  bool _modelBool(String key, {bool defaultValue = false}) {
    if (!modelInfo.containsKey(key) || modelInfo[key] == null) {
      return defaultValue;
    }
    final val = modelInfo[key];
    if (val is bool) return val;
    if (val is num) return val != 0;
    final str = val.toString().trim().toLowerCase();
    if (str.isEmpty || str == "null") return defaultValue;
    return str == "true" || str == "1";
  }

  bool get isAICoreBeta => _modelBool("isBeta");
  String get aicorePackageVersion =>
      modelInfo["aicoreVersion"]?.toString() ?? "Unknown";
  bool get isAICoreInstalled => _modelBool("aicoreInstalled");

  String get modelReleaseStage => config.modelReleaseStage;
  String get modelPreference => config.modelPreference;
  bool get enableThinking => config.enableThinking;
  bool get isNanoV4Active => _modelBool("isNanoV4");
  bool get isThinkingModeAvailable => _modelBool("isThinkingModeAvailable");
  bool get isSystemPromptAvailable => _modelBool("isSystemPromptAvailable");
  bool get isCachingAvailable => _modelBool("isCachingAvailable");
  bool get fellBackToStable => _modelBool("fellBackToStable");
  bool get isStableFastAvailable =>
      _modelBool("stableFastAvailable", defaultValue: true);
  bool get isPreviewAvailable =>
      _modelBool("previewAvailable", defaultValue: true);
  bool get isPreviewFastAvailable =>
      _modelBool("previewFastAvailable", defaultValue: true);
  bool get isPreviewFullAvailable =>
      _modelBool("previewFullAvailable", defaultValue: true);
  bool get isFastAvailable => _modelBool("fastAvailable", defaultValue: true);

  bool get isFastAvailableForSelectedChannel {
    if (modelReleaseStage == 'preview') {
      return modelInfo.containsKey('previewFastAvailable')
          ? isPreviewFastAvailable
          : isFastAvailable;
    }
    return modelInfo.containsKey('stableFastAvailable')
        ? isStableFastAvailable
        : isFastAvailable;
  }

  bool get isFullAvailableForSelectedChannel {
    if (modelReleaseStage == 'preview') {
      return isPreviewFullAvailable;
    }
    return true;
  }

  /// Reconciles persisted `modelReleaseStage` / `modelPreference` with
  /// hardware-reported capabilities when a requested combo is unsupported.
  Future<bool> _syncConfigWithModelCapabilities() async {
    bool changed = false;
    final syncedStage = AppConfig.normalizeReleaseStage(
      modelInfo["releaseStage"] ?? config.modelReleaseStage,
    );
    final syncedPref = AppConfig.normalizePreference(
      modelInfo["preference"] ?? config.modelPreference,
    );

    if (!fellBackToStable &&
        syncedStage == config.modelReleaseStage &&
        syncedPref != config.modelPreference) {
      config.modelPreference = syncedPref;
      changed = true;
    } else if (config.modelReleaseStage == 'stable' &&
        config.modelPreference == 'fast' &&
        !isFastAvailableForSelectedChannel) {
      config.modelPreference = 'full';
      changed = true;
    } else if (config.modelReleaseStage == 'preview' &&
        config.modelPreference == 'full' &&
        !isFullAvailableForSelectedChannel &&
        isFastAvailableForSelectedChannel) {
      config.modelPreference = 'fast';
      changed = true;
    }

    if (changed) {
      await config.saveModelConfig();
    }
    return changed;
  }
  String get modelFeatureStatus =>
      (modelInfo["status"]?.toString() ?? "unavailable").toLowerCase();

  bool get _isRawModelInfoUnavailable {
    if (modelInfo.isEmpty) return false;
    final statusStr = modelInfo['status']?.toString().trim().toLowerCase();
    final availableVal = modelInfo['available'];
    final isExplicitlyFalse = availableVal == false ||
        availableVal?.toString().trim().toLowerCase() == 'false';
    final statusCodeVal = modelInfo['statusCode'];
    final isZeroStatusCode = statusCodeVal == 0 ||
        statusCodeVal?.toString().trim() == '0';
    final isDownloadState = statusStr == 'downloadable' ||
        statusStr == 'downloading' ||
        statusCodeVal == 1 ||
        statusCodeVal == 2 ||
        statusCodeVal?.toString().trim() == '1' ||
        statusCodeVal?.toString().trim() == '2';
    return !isDownloadState &&
        (isExplicitlyFalse ||
            statusStr == 'unavailable' ||
            isZeroStatusCode);
  }

  bool get hasAnySupportedModel {
    if (modelInfo.containsKey('hasAnySupportedModel') &&
        modelInfo['hasAnySupportedModel'] != null &&
        _modelBool('hasAnySupportedModel')) {
      return true;
    }
    return modelVariants.any((v) => !v.isUnavailable);
  }

  bool get hasAnyAvailableModel {
    if (modelInfo.containsKey('hasAnyAvailableModel') &&
        modelInfo['hasAnyAvailableModel'] != null &&
        _modelBool('hasAnyAvailableModel')) {
      return true;
    }
    return modelVariants.any((v) => v.available);
  }

  bool get _hasInitializationProbed =>
      modelInfo.isNotEmpty || modelDownloadLog.isNotEmpty || isInitialized;

  bool get isAiCoreKnownUnavailable {
    if (isDemoMode) return false;
    if (isRemoteApiBackend && isRemoteApiReady) return false;
    if (isLlamaBackend &&
        (llamaService.isModelLoaded || llamaService.isLoadingModel)) {
      return false;
    }
    if (!_hasInitializationProbed) return false;
    if (hasAnySupportedModel) return false;
    if (_isRawModelInfoUnavailable) return true;
    if (modelDownloadLog.isNotEmpty) {
      final last = modelDownloadLog.last;
      if (last is Map) {
        final logStatus = last['status']?.toString().trim().toLowerCase();
        final logInfo = last['info']?.toString().trim().toLowerCase();
        final logValue = last['value']?.toString().trim().toLowerCase();
        if (logStatus == 'error' &&
            (logInfo == 'aicore' || logValue == 'unavailable')) {
          return true;
        }
      }
    }
    return false;
  }


  /// Returns `true` when AICore / ML Kit GenAI reported `ErrorCode 606`
  /// (`FEATURE_NOT_FOUND`), indicating the AICore system stub is installed
  /// without a provisioned on-device Gemini Nano model catalog.
  bool get isAiCoreFeatureNotFoundError {
    if (_matchesFeatureNotFound606(lastAiCoreError) ||
        _matchesFeatureNotFound606(unsupportedReason) ||
        _matchesFeatureNotFound606(status)) {
      return true;
    }
    for (final key in const [
      'error',
      'downloadError',
      'unsupportedReason',
      'lastAiCoreError',
      'version',
      'status',
      'statusCode',
    ]) {
      if (_matchesFeatureNotFound606(modelInfo[key])) {
        return true;
      }
    }
    for (final entry in modelDownloadLog) {
      if (entry is Map) {
        if (_matchesFeatureNotFound606(entry['status']) ||
            _matchesFeatureNotFound606(entry['info']) ||
            _matchesFeatureNotFound606(entry['value'])) {
          return true;
        }
      } else if (_matchesFeatureNotFound606(entry)) {
        return true;
      }
    }
    for (final dl in variantDownloads.values) {
      if (_matchesFeatureNotFound606(dl.error)) {
        return true;
      }
    }
    for (final entry in logs) {
      if (entry['thread'] == 'model' &&
          entry['type'] == 'error' &&
          _matchesFeatureNotFound606(entry['message'])) {
        return true;
      }
    }
    return false;
  }

  String _unavailableStatusMessage() {
    if (isAiCoreFeatureNotFoundError) {
      final hint = dict.value("aicore_error_606_hint");
      if (hint.isNotEmpty &&
          hint != "Loading..." &&
          hint != "aicore_error_606_hint" &&
          !hint.startsWith("!!!")) {
        return hint;
      }
    }
    final translated = dict.value("intro_aicore_unsupported_desc");
    if (translated.isNotEmpty &&
        translated != "Loading..." &&
        translated != "intro_aicore_unsupported_desc" &&
        !translated.startsWith("!!!")) {
      return translated;
    }
    return "Google AICore with Gemini Nano is currently unavailable on this device.";
  }

  String _unavailableToastText() {
    final val = dict.value("unavailable");
    if (val.isEmpty ||
        val == "Loading..." ||
        val == "unavailable" ||
        val.startsWith("!!!")) {
      return "Gemini Nano is unavailable";
    }
    return "Gemini Nano $val";
  }

  Future<void> _showToast(String msg) async {
    await showAppToast(msg);
  }

  Future<void> _seedDemoChatsIfNeeded({bool force = false}) async {
    if (!force && chatData.chats.isNotEmpty) return;
    if (Hive.isBoxOpen('paios_storage')) {
      final box = Hive.box('paios_storage');
      final alreadySeeded = box.get('demo_chats_seeded', defaultValue: false) == true;
      if (!force && alreadySeeded) return;
    }
    final seeded = PaiosDemoService.buildDemoSeedChats();
    chatData.chats = Map<String, dynamic>.from(seeded);
    if (Hive.isBoxOpen('paios_storage')) {
      final box = Hive.box('paios_storage');
      await box.put('chats', jsonEncode(chatData.chats));
      await box.put('demo_chats_seeded', true);
    }
    await log(
      "demo",
      "info",
      "Seeded ${seeded.length} demo showcase conversations",
      sendRemote: false,
    );
  }


  bool get _hasExplicitDemoPreference =>
      Hive.isBoxOpen('paios_storage') &&
      Hive.box('paios_storage').containsKey('demo_mode_enabled');

  /// Auto-enables offline Demo Mode in debug builds when native AICore probes
  /// confirm the device has no supported on-device model. Does NOT persist
  /// `demo_mode_enabled` to Hive so only explicit user taps in [setDemoMode]
  /// lock the preference.
  Future<bool> _maybeAutoEnableUnsupportedDebugDemo() async {
    if (isLlamaBackend || isRemoteApiBackend) return false;
    if (_disposed) return false;
    final shouldActivate = AIEngine.shouldAutoEnableUnsupportedDebugDemo(
      isDebugMode: kDebugMode,
      isTestHost: isFlutterTestHost,
      isAlreadyDemoMode: isDemoMode,
      hasExplicitDemoPreference: _hasExplicitDemoPreference,
      isAvailable: isAvailable,
      hasAnySupportedModel: hasAnySupportedModel,
    );
    if (!shouldActivate) return false;

    _demoModeEnabled = true;
    await _statusSubscription?.cancel();
    _statusSubscription = null;
    modelDownloadLog.clear();
    modelInfo = PaiosDemoService.buildMockModelInfo(
      releaseStage: config.modelReleaseStage,
      preference: config.modelPreference,
    );
    isAvailable = true;
    isInitialized = true;
    isInitializing = false;
    isError = false;
    status = "";
    if (chatData.chats.isEmpty) {
      await _seedDemoChatsIfNeeded(force: true);
    }
    if (config.firstLaunch && !kDemoShowIntro) {
      config.firstLaunch = false;
    }
    await log(
      "demo",
      "info",
      "Auto-enabled Demo Mode in debug build on unsupported AICore device",
      sendRemote: false,
    );
    _notify();
    return true;
  }

  /// Toggles offline Dummy / Lorem Ipsum Demo Mode and persists the preference
  /// under `demo_mode_enabled` in Hive.
  Future<void> _setDemoModeImpl(bool enabled, {bool seedIfEmpty = true}) async {
    if (isLoading || isGenerating || isContinuing || _isSynthesizing) {
      await cancelGeneration();
    }
    _demoModeEnabled = enabled;
    if (Hive.isBoxOpen('paios_storage')) {
      final box = Hive.box('paios_storage');
      await box.put('demo_mode_enabled', enabled);
    }
    if (enabled) {
      _isInitialAiCoreProbing = false;
      await _statusSubscription?.cancel();
      _statusSubscription = null;
      _autoUnloadLlamaInBackground('Enabling PAIOS Demo Mode');
      modelDownloadLog.clear();
      modelInfo = PaiosDemoService.buildMockModelInfo(
        releaseStage: config.modelReleaseStage,
        preference: config.modelPreference,
      );
      isAvailable = true;
      isInitialized = true;
      isInitializing = false;
      isError = false;
      status = "";
      if (seedIfEmpty && chatData.chats.isEmpty) {
        await _seedDemoChatsIfNeeded(force: true);
      }
      await log("demo", "info", "PAIOS Demo Mode enabled", sendRemote: false);
      notifyRemoteConfigChanged('model');
      _notify();
    } else {
      if (isRemoteApiBackend) {
        if (modelInfo['isDemoMode'] == true) {
          modelInfo = {};
        }
        isAvailable = isRemoteApiReady;
        isInitialized = isRemoteApiReady;
        isError = false;
        status = '';
        await log("demo", "info", "PAIOS Demo Mode disabled", sendRemote: false);
        notifyRemoteConfigChanged('model');
        _notify();
        return;
      }
      if (isLlamaBackend) {
        if (modelInfo['isDemoMode'] == true) {
          modelInfo = {};
        }
        isAvailable = llamaService.isModelLoaded;
        isInitialized = true;
        isError = false;
        await log("demo", "info", "PAIOS Demo Mode disabled", sendRemote: false);
        notifyRemoteConfigChanged('model');
        _notify();
        return;
      }
      isInitialized = false;
      await log("demo", "info", "PAIOS Demo Mode disabled", sendRemote: false);
      notifyRemoteConfigChanged('model');
      _notify();
      await checkEngine();
    }
  }

  /// Restores the four pre-populated Demo Mode showcase conversations.
  Future<void> resetDemoChats() async {
    if (isLoading || isGenerating || isContinuing || _isSynthesizing) {
      await cancelGeneration();
    }
    await stopSpeaking();
    final seeded = PaiosDemoService.buildDemoSeedChats();
    chatData.chats = Map<String, dynamic>.from(seeded);
    chatData.context = [];
    chatData.contextSize = 0;
    chatData.currentChat = "0";
    chatData.lastPrompt = "";
    responseText = "";
    _clearThoughtChunk();
    streamingMessageTime = null;
    streamingUserMessageTime = null;
    if (Hive.isBoxOpen('paios_storage')) {
      final box = Hive.box('paios_storage');
      await box.put('chats', jsonEncode(chatData.chats));
      await box.put('context', jsonEncode(chatData.context));
      await box.put('contextSize', 0);
      await box.put('demo_chats_seeded', true);
    }
    await log("demo", "info", "Reset demo conversations to defaults", sendRemote: false);
    _notify();
  }
  bool get isLlamaThinkingAvailable =>
      isLlamaBackend &&
      llamaService.isModelLoaded &&
      llamaService.supportsThinking;

  bool get isActiveBackendThinkingAvailable {
    if (isRemoteApiBackend) return true;
    return isLlamaBackend
        ? isLlamaThinkingAvailable
        : (isNanoV4Active || isThinkingModeAvailable);
  }

  bool get effectiveEnableThinking =>
      isActiveBackendThinkingAvailable ? config.enableThinking : false;

  String get activeReleaseStage {
    final raw = modelInfo["releaseStage"]?.toString().trim();
    if (raw != null && raw.isNotEmpty && raw != "null") return raw;
    return config.modelReleaseStage;
  }

  String get activePreference {
    final raw = modelInfo["preference"]?.toString().trim();
    if (raw != null && raw.isNotEmpty && raw != "null") return raw;
    return config.modelPreference;
  }

  /// All 4 standard Gemini Nano variants (`stable/full`, `stable/fast`,
  /// `preview/full`, `preview/fast`) sorted by readiness and preference.
  List<PaiosModelVariant> get modelVariants {
    final rawVariants = modelInfo['modelVariants'];
    if (rawVariants is List && rawVariants.isNotEmpty) {
      final byKey = <String, PaiosModelVariant>{};
      for (final item in rawVariants.whereType<Map>()) {
        final variant = PaiosModelVariant.fromMap(item);
        final key = '${variant.releaseStage}:${variant.preference}';
        final existing = byKey[key];
        if (existing == null) {
          byKey[key] = variant;
        } else {
          final existingRank = _variantReadinessRank(existing);
          final nextRank = _variantReadinessRank(variant);
          final mergedActive = existing.isActive || variant.isActive;
          if (nextRank > existingRank ||
              (nextRank == existingRank &&
                  variant.isActive &&
                  !existing.isActive)) {
            byKey[key] = variant.copyWith(isActive: mergedActive);
          } else if (mergedActive != existing.isActive) {
            byKey[key] = existing.copyWith(isActive: mergedActive);
          }
        }
      }
      final parsed = byKey.values.toList();
      if (parsed.isNotEmpty) {
        parsed.sort(_compareVariants);
        return List.unmodifiable(parsed);
      }
    }

    if (modelInfo.isEmpty) return const [];

    final currentStage = AppConfig.normalizeReleaseStage(
      modelInfo['releaseStage'] ?? config.modelReleaseStage,
    );
    final currentPref = AppConfig.normalizePreference(
      modelInfo['preference'] ?? config.modelPreference,
    );
    final rawStatus = modelInfo['status']?.toString().trim().toLowerCase();
    final activeAvailable = _modelBool('available') || rawStatus == 'available';
    final activeStatus = (rawStatus != null &&
            (rawStatus == 'available' ||
                rawStatus == 'downloadable' ||
                rawStatus == 'downloading' ||
                rawStatus == 'unavailable'))
        ? rawStatus
        : (activeAvailable ? 'available' : 'unavailable');
    final activeCode = modelInfo['statusCode'] is num
        ? (modelInfo['statusCode'] as num).toInt()
        : switch (activeStatus) {
            'available' => 3,
            'downloading' => 2,
            'downloadable' => 1,
            _ => 0,
          };
    final activeNameRaw = (modelInfo['baseModelName'] ??
            (rawStatus != 'error' ? modelInfo['version'] : null))
        ?.toString()
        .trim();
    final activeName = (activeNameRaw != null &&
            activeNameRaw.isNotEmpty &&
            activeNameRaw.toLowerCase() != 'null' &&
            activeNameRaw.toLowerCase() != 'unknown')
        ? activeNameRaw
        : null;

    PaiosModelVariant buildLegacy(String stage, String pref) {
      final isCurrent = stage == currentStage && pref == currentPref;
      if (isCurrent) {
        return PaiosModelVariant(
          releaseStage: stage,
          preference: pref,
          statusCode: activeCode,
          status: activeStatus,
          available: activeCode == 3 || activeStatus == 'available',
          baseModelName: activeName,
          isActive: true,
        );
      }
      final bool comboAvailable;
      if (stage == 'stable' && pref == 'full') {
        comboAvailable = !_isRawModelInfoUnavailable;
      } else if (stage == 'stable' && pref == 'fast') {
        comboAvailable = modelInfo['stableFastAvailable'] == true ||
            (currentStage == 'stable' && modelInfo['fastAvailable'] == true);
      } else if (stage == 'preview' && pref == 'full') {
        comboAvailable = modelInfo['previewFullAvailable'] == true;
      } else {
        comboAvailable = modelInfo['previewFastAvailable'] == true ||
            (currentStage == 'preview' && modelInfo['fastAvailable'] == true);
      }
      return PaiosModelVariant(
        releaseStage: stage,
        preference: pref,
        statusCode: comboAvailable ? 3 : 0,
        status: comboAvailable ? 'available' : 'unavailable',
        available: comboAvailable,
        baseModelName: null,
        isActive: false,
      );
    }

    final synthesized = <PaiosModelVariant>[
      buildLegacy('stable', 'full'),
      buildLegacy('stable', 'fast'),
      buildLegacy('preview', 'full'),
      buildLegacy('preview', 'fast'),
    ]..sort(_compareVariants);
    return List.unmodifiable(synthesized);
  }

  /// Switchable/downloadable model variants in fixed hardware order,
  /// deduplicating entries that resolve to the same `internalModelName`
  /// (e.g. `stable/full` + `stable/fast` both reporting `gemini-nano-v3`, or
  /// `stable` + `preview` both resolving to `gemini-nano-v4-full` /
  /// `gemini-nano-v4-fast` on devices where Nano v4 has graduated to Stable).
  List<PaiosModelVariant> get selectorModelVariants {
    final switchable = modelVariants.where((v) => v.isSwitchable).toList();
    if (switchable.length <= 1) return List.unmodifiable(switchable);

    final result = <PaiosModelVariant>[];
    final indexByName = <String, int>{};
    for (final variant in switchable) {
      final normalizedName = variant.internalModelName.trim().toLowerCase();
      final existingIdx = indexByName[normalizedName];
      if (existingIdx == null) {
        indexByName[normalizedName] = result.length;
        result.add(variant);
        continue;
      }

      final existing = result[existingIdx];
      final existingDownloading =
          downloadStateFor(existing.releaseStage, existing.preference)
                  ?.isDownloading ??
              false;
      final variantDownloading =
          downloadStateFor(variant.releaseStage, variant.preference)
                  ?.isDownloading ??
              false;
      final existingRank = _variantReadinessRank(
        existing,
        isActivelyDownloading: existingDownloading,
      );
      final variantRank = _variantReadinessRank(
        variant,
        isActivelyDownloading: variantDownloading,
      );
      final mergedActive = existing.isActive || variant.isActive;
      if (variantRank > existingRank ||
          (variantRank == existingRank &&
              variant.isActive &&
              !existing.isActive)) {
        result[existingIdx] = variant.copyWith(isActive: mergedActive);
      } else if (mergedActive != existing.isActive) {
        result[existingIdx] = existing.copyWith(isActive: mergedActive);
      }
    }
    return List.unmodifiable(result);
  }

  /// Clean sorted list of switchable/downloadable model variants for the
  /// simplified selector UI.
  List<Map<String, dynamic>> get availableModelVariants => List.unmodifiable(
        modelVariants
            .where((v) => v.isSwitchable)
            .map((v) => v.toMap())
            .toList(),
      );

  /// Persists the thinking-mode toggle to `AppConfig`.
  Future<void> setEnableThinking(bool value) async {
    config.enableThinking = value;
    await config.saveModelConfig();
    _notify();
  }

  bool get showLiveThoughts => config.showLiveThoughts;
  /// Persists whether live thought-process bubbles are shown during streaming.
  Future<void> setShowLiveThoughts(bool value) async {
    config.showLiveThoughts = value;
    await config.saveModelConfig();
    _notify();
  }

  /// Persists whether per-turn performance metrics (TTFT, tok/s) are displayed.
  Future<void> setShowPerformanceStats(bool value) async {
    config.showPerformanceStats = value;
    await config.saveModelConfig();
    notifyRemoteConfigChanged('model');
    _notify();
  }

  /// Switches AICore `releaseStage` and/or `preference`, re-probing native
  /// capabilities and broadcasting the updated model state.
  Future<void> setModelConfiguration({
    String? releaseStage,
    String? preference,
  }) async {
    if (isLoading) return;
    if (releaseStage != null) {
      config.modelReleaseStage = AppConfig.normalizeReleaseStage(releaseStage);
    }
    if (preference != null) {
      config.modelPreference = AppConfig.normalizePreference(preference);
    } else if (releaseStage != null) {
      if (config.modelReleaseStage == 'stable' &&
          config.modelPreference == 'fast' &&
          modelInfo.containsKey('stableFastAvailable') &&
          !isStableFastAvailable) {
        config.modelPreference = 'full';
      } else if (config.modelReleaseStage == 'preview' &&
          config.modelPreference == 'full' &&
          modelInfo.containsKey('previewFullAvailable') &&
          !isPreviewFullAvailable &&
          (!modelInfo.containsKey('previewFastAvailable') || isPreviewFastAvailable)) {
        config.modelPreference = 'fast';
      }
    }
    await config.saveModelConfig();

    if (isDemoMode) {
      modelInfo = PaiosDemoService.buildMockModelInfo(
        releaseStage: config.modelReleaseStage,
        preference: config.modelPreference,
      );
      isAvailable = true;
      isInitialized = true;
      isError = false;
      isSwitchingModelConfig = false;
      notifyRemoteConfigChanged('model');
      _notify();
      return;
    }

    if (!isLlamaBackend && !hybridBackgroundGgufFallback) {
      _autoUnloadLlamaInBackground(
        'Switching AICore model variant (${config.modelReleaseStage}/${config.modelPreference})',
      );
    }

    isSwitchingModelConfig = true;
    _notify();
    try {
      final updated = await gemini.switchModelConfig(
        releaseStage: config.modelReleaseStage,
        preference: config.modelPreference,
      );
      if (updated.isNotEmpty &&
          updated['status']?.toString().toLowerCase() != 'error') {
        modelInfo = updated;
        isAvailable = _modelBool("available") || modelFeatureStatus == "available";
        isInitialized = false;
        await _syncConfigWithModelCapabilities();
      } else if (updated['status']?.toString().toLowerCase() == 'error') {
        await log(
          "model",
          "error",
          "Model config switch returned error: ${updated['version']}",
          sendRemote: false,
        );
      }
      await log(
        "model",
        "info",
        "Switched model config to ${config.modelReleaseStage}/${config.modelPreference} "
            "(active: $activeReleaseStage/$activePreference, nanoV4=$isNanoV4Active, "
            "thinkingAvailable=$isThinkingModeAvailable, fallback=$fellBackToStable)",
        sendRemote: false,
      );
    } catch (e) {
      await log("model", "error", "Failed to switch model config: $e", sendRemote: false);
    } finally {
      isSwitchingModelConfig = false;
      notifyRemoteConfigChanged('model');
      _notify();
    }
  }

  /// Returns the tracked download state for `(stage, pref)`, if any.
  PaiosVariantDownloadState? downloadStateFor(String stage, String pref) {
    final key =
        '${AppConfig.normalizeReleaseStage(stage)}:${AppConfig.normalizePreference(pref)}';
    return variantDownloads[key];
  }

  /// Queries native AICore for current model info and variant capabilities
  /// (with a 12s timeout) and updates availability flags.
  Future<void> refreshModelInfo() async {
    if (_disposed) return;
    if (isDemoMode) {
      _isInitialAiCoreProbing = false;
      modelInfo = PaiosDemoService.buildMockModelInfo(
        releaseStage: config.modelReleaseStage,
        preference: config.modelPreference,
      );
      isAvailable = true;
      isInitialized = true;
      _notify();
      return;
    }
    if (!_isAndroidPlatform) {
      _isInitialAiCoreProbing = false;
      return;
    }
    try {
      final info = await gemini
          .getModelInfo(
            releaseStage: config.modelReleaseStage,
            preference: config.modelPreference,
          )
          .timeout(
            const Duration(seconds: 12),
            onTimeout: () => <String, dynamic>{},
          );
      if (_disposed) return;
      if (info.isNotEmpty) {
        modelInfo = info;
        isAvailable = _modelBool("available") || modelFeatureStatus == "available";
        await _syncConfigWithModelCapabilities();
        _notify();
      }
    } catch (_) {
    } finally {
      if (_isInitialAiCoreProbing) {
        _isInitialAiCoreProbing = false;
        if (!_disposed) {
          _notify();
        }
      }
    }
  }

  /// Triggers a background AICore download for a specific `(releaseStage,
  /// preference)` variant without changing the currently active model config.
  Future<void> downloadVariant(String releaseStage, String preference) async {
    if (isDemoMode || !_isAndroidPlatform) return;
    final stage = AppConfig.normalizeReleaseStage(releaseStage);
    final pref = AppConfig.normalizePreference(preference);
    final key = '$stage:$pref';
    final previous = variantDownloads[key];
    final initialTotal =
        (previous != null && previous.totalBytes > 0) ? previous.totalBytes : usualModelSize;

    _downloadSpeedSamples[key] = [
      (timeMs: DateTime.now().millisecondsSinceEpoch, bytes: 0),
    ];
    variantDownloads[key] = PaiosVariantDownloadState(
      releaseStage: stage,
      preference: pref,
      variantKey: key,
      status: 'started',
      bytesDownloaded: 0,
      totalBytes: initialTotal,
      bytesPerSec: 0.0,
    );
    isDownloadingModel = true;
    _notify();

    try {
      if (_statusSubscription == null) {
        _attachDownloadStatusSubscription(
          arguments: const {'triggerInit': false},
        );
      }
      final dynamic res = await _localAiChannel.invokeMethod('downloadVariant', {
        'releaseStage': stage,
        'preference': pref,
      });
      if (_disposed) return;
      if (res is Map) {
        final downloadErr = res['downloadError']?.toString().trim();
        if (downloadErr != null && downloadErr.isNotEmpty) {
          _downloadSpeedSamples.remove(key);
          variantDownloads[key] = (variantDownloads[key] ??
                  PaiosVariantDownloadState(
                    releaseStage: stage,
                    preference: pref,
                    variantKey: key,
                  ))
              .copyWith(
            status: 'failed',
            bytesPerSec: 0.0,
            error: downloadErr,
          );
        } else {
          final rawVariants = res['modelVariants'];
          if (rawVariants is List) {
            for (final item in rawVariants.whereType<Map>()) {
              final v = PaiosModelVariant.fromMap(item);
              if (v.releaseStage == stage &&
                  v.preference == pref &&
                  v.available) {
                final cur = variantDownloads[key];
                final total = (cur != null && cur.totalBytes > 0)
                    ? cur.totalBytes
                    : usualModelSize;
                _downloadSpeedSamples.remove(key);
                variantDownloads[key] = PaiosVariantDownloadState(
                  releaseStage: stage,
                  preference: pref,
                  variantKey: key,
                  status: 'completed',
                  bytesDownloaded: total,
                  totalBytes: total,
                  bytesPerSec: 0.0,
                );
                await refreshModelInfo();
                break;
              }
            }
          }
        }
      }
      await log(
        "model",
        "info",
        "Triggered background downloadVariant for $stage/$pref (active remains ${config.modelReleaseStage}/${config.modelPreference})",
        sendRemote: false,
      );
    } catch (e) {
      _downloadSpeedSamples.remove(key);
      variantDownloads[key] = (variantDownloads[key] ??
              PaiosVariantDownloadState(
                releaseStage: stage,
                preference: pref,
                variantKey: key,
              ))
          .copyWith(
        status: 'failed',
        bytesPerSec: 0.0,
        error: e.toString(),
      );
      await log(
        "model",
        "error",
        "Failed to download variant $stage/$pref: $e",
        sendRemote: false,
      );
    } finally {
      isDownloadingModel = variantDownloads.values.any((s) => s.isDownloading);
      _notify();
    }
  }

  /// Triggers an AICore download for the currently configured model variant.
  Future<void> downloadSelectedModel() async {
    if (isDemoMode || !_isAndroidPlatform) return;
    if (isDownloadingModel) return;
    isDownloadingModel = true;
    _notify();
    try {
      final updated = await gemini.downloadModel(
        releaseStage: config.modelReleaseStage,
        preference: config.modelPreference,
      );
      if (updated.isNotEmpty) {
        modelInfo = updated;
        isAvailable = _modelBool("available") || modelFeatureStatus == "available";
      }
      await log(
        "model",
        "info",
        "Triggered downloadModel for ${config.modelReleaseStage}/${config.modelPreference}, status=$modelFeatureStatus",
        sendRemote: false,
      );
    } catch (e) {
      await log("model", "error", "Failed to download model: $e", sendRemote: false);
    } finally {
      isDownloadingModel = false;
      _notify();
    }
  }

}
