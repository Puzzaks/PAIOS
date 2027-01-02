import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:firebase_core/firebase_core.dart';
import 'package:flutter/foundation.dart';
import 'package:geminilocal/services/demo_ai_service.dart';
import 'package:geminilocal/services/keyboard_shortcuts_service.dart';
import 'package:hive_flutter/hive_flutter.dart';
import 'package:firebase_remote_config/firebase_remote_config.dart';
import 'package:shared_preferences/shared_preferences.dart';

export 'package:geminilocal/services/shizuku_service.dart';

/// Central persisted application configuration backed by Hive (`paios_storage`) with
/// selective mirroring to `SharedPreferences` for native Android components and Remote Config defaults.
class AppConfig {
  static const int defaultTokens = 512;
  static const String backendRemoteApi = 'remote_api';
  static const String trustedMeshPackagesHiveKey = 'trusted_mesh_packages_json';
  static const Set<String> builtInFirstPartyMeshPackages = <String>{
    'page.puzzak.ptk',
    'page.puzzak.speech',
    'page.puzzak.alerts',
    'page.puzzak.airraid',
  };

  final VoidCallback notifyEngine;
  
  int tokens = defaultTokens;
  double temperature = 0.7;
  bool addCurrentTimeToRequests = false;
  bool shareLocale = false;
  bool errorRetry = true;
  bool ignoreInstructions = false;
  bool downsampleImages = true;
  bool enableMesh = true;
  bool firstLaunch = true;
  String instructionsText = "";
  String repo = "Puzzaks/PAIOS";
  String defaultPromptId = "system_default";
  bool autoArchiveAssistantChats = true;
  String modelReleaseStage = "stable";
  String modelPreference = "full";
  bool enableThinking = true;
  bool showLiveThoughts = true;
  bool showPerformanceStats = false;
  bool _autoSyncOnlineResources = false;
  bool _allowCloudBackup = false;
  bool _verboseDebugLogging = false;
  bool _motionBlurEnabled = true;
  double _motionBlurIntensity = 1.0;
  static String get defaultInferenceBackend {
    if (kIsWeb) return backendRemoteApi;
    if (isFlutterTestHost) return 'aicore';
    try {
      if (Platform.isAndroid) return 'aicore';
      if (Platform.isWindows) return 'llama_cpp';
    } catch (_) {}
    return backendRemoteApi;
  }

  String inferenceBackend = defaultInferenceBackend;
  String llamaModelPath = '';
  bool llamaUseNpu = true;
  bool llamaUseGpu = false;
  int llamaContextSize = 4096;
  String llamaKvCacheType = 'f16';
  int llamaGpuLayerPercent = 100;
  int llamaThreads = 0;
  int llamaRamReserveMb = 1536;
  bool shizukuAutoReclaimRam = false;
  String remoteApiActiveProfileId = '';
  String remoteApiActiveModelId = '';
  List<Map<String, dynamic>> remoteApiProfiles = <Map<String, dynamic>>[];
  Set<String> trustedMeshPackages =
      Set<String>.from(builtInFirstPartyMeshPackages);
  String chatEscapeBehavior = 'stop_first';
  Map<String, Map<String, dynamic>> keyboardShortcuts =
      <String, Map<String, dynamic>>{};
  
  // Future remote config overrides could go here
  int usualModelSize = 3854827928;

  AppConfig({required this.notifyEngine});

  bool get autoSyncOnlineResources => _autoSyncOnlineResources;

  bool get allowCloudBackup => _allowCloudBackup;

  bool get verboseDebugLogging => _verboseDebugLogging;

  bool get motionBlurEnabled => _motionBlurEnabled;

  double get motionBlurIntensity => _motionBlurIntensity;

  Future<void> setAutoSyncOnlineResources(bool value) async {
    _autoSyncOnlineResources = value;
    if (Hive.isBoxOpen('paios_storage')) {
      await Hive.box('paios_storage').put("autoSyncOnlineResources", value);
    }
    await syncToPrefs();
    notifyEngine();
  }

  Future<void> setAllowCloudBackup(bool value) async {
    _allowCloudBackup = value;
    if (Hive.isBoxOpen('paios_storage')) {
      await Hive.box('paios_storage').put("allowCloudBackup", value);
    }
    await syncToPrefs();
    notifyEngine();
  }

  Future<void> setVerboseDebugLogging(bool value) async {
    _verboseDebugLogging = value;
    if (Hive.isBoxOpen('paios_storage')) {
      await Hive.box('paios_storage').put('verboseDebugLogging', value);
    }
    notifyEngine();
  }

  Future<void> setMotionBlurEnabled(bool value) async {
    _motionBlurEnabled = value;
    if (Hive.isBoxOpen('paios_storage')) {
      await Hive.box('paios_storage').put('motionBlurEnabled', value);
    }
    notifyEngine();
  }

  Future<void> setMotionBlurIntensity(double value) async {
    final clamped = value.clamp(0.25, 2.0).toDouble();
    _motionBlurIntensity = clamped;
    if (Hive.isBoxOpen('paios_storage')) {
      await Hive.box('paios_storage').put('motionBlurIntensity', clamped);
    }
    notifyEngine();
  }

  ChatEscapeBehavior get resolvedChatEscapeBehavior =>
      ChatEscapeBehavior.fromStorage(chatEscapeBehavior);

  PaiosKeyCombo shortcutFor(PaiosShortcutAction action) {
    final stored = PaiosKeyCombo.fromJson(keyboardShortcuts[action.id]);
    return stored ?? PaiosShortcutDefaults.defaults[action]!;
  }

  Future<void> setChatEscapeBehavior(ChatEscapeBehavior behavior) async {
    chatEscapeBehavior = behavior.storageValue;
    if (Hive.isBoxOpen('paios_storage')) {
      await Hive.box('paios_storage').put(
        'chat_escape_behavior',
        chatEscapeBehavior,
      );
    }
    notifyEngine();
  }

  Future<void> setKeyboardShortcut(
    PaiosShortcutAction action,
    PaiosKeyCombo combo,
  ) async {
    keyboardShortcuts[action.id] = combo.toJson();
    if (Hive.isBoxOpen('paios_storage')) {
      await Hive.box('paios_storage').put(
        'keyboard_shortcuts',
        Map<String, dynamic>.from(keyboardShortcuts),
      );
    }
    notifyEngine();
  }

  Future<void> resetKeyboardShortcut(PaiosShortcutAction action) async {
    keyboardShortcuts.remove(action.id);
    if (Hive.isBoxOpen('paios_storage')) {
      await Hive.box('paios_storage').put(
        'keyboard_shortcuts',
        Map<String, dynamic>.from(keyboardShortcuts),
      );
    }
    notifyEngine();
  }

  Future<void> resetAllKeyboardShortcuts() async {
    keyboardShortcuts.clear();
    if (Hive.isBoxOpen('paios_storage')) {
      await Hive.box('paios_storage').put(
        'keyboard_shortcuts',
        <String, dynamic>{},
      );
    }
    notifyEngine();
  }

  String get githubRepoUrl => 'https://github.com/$repo';

  String rawGithubUrl(String assetPath, {String branch = 'main'}) {
    final normalizedPath =
        assetPath.startsWith('/') ? assetPath.substring(1) : assetPath;
    return 'https://raw.githubusercontent.com/$repo/$branch/$normalizedPath';
  }

  static String normalizeReleaseStage(dynamic value) {
    return value?.toString().trim().toLowerCase() == "preview"
        ? "preview"
        : "stable";
  }

  static String normalizePreference(dynamic value) {
    return value?.toString().trim().toLowerCase() == "fast"
        ? "fast"
        : "full";
  }

  static String normalizeInferenceBackend(dynamic value) {
    final normalized = value?.toString().trim().toLowerCase();
    if (normalized == 'llama_cpp') {
      return 'llama_cpp';
    }
    if (normalized == backendRemoteApi) {
      return backendRemoteApi;
    }
    if (normalized == 'aicore') {
      return 'aicore';
    }
    return defaultInferenceBackend;
  }

  static String normalizeLlamaKvCacheType(dynamic value) {
    final normalized = value?.toString().trim().toLowerCase();
    if (normalized == 'q8_0' || normalized == 'q4_0') {
      return normalized!;
    }
    return 'f16';
  }

  Future<void> endFirstLaunch() async {
    final box = Hive.box('paios_storage');
    await box.put("firstLaunch", false);
    firstLaunch = false;
    notifyEngine();
  }

  /// Persists all general chat, prompt, UI, and backend settings, detaching from Remote Config defaults.
  Future<void> saveSettings(
    String instructionsText, {
    String? promptContent,
    String? promptTitle,
  }) async {
    final box = Hive.box('paios_storage');
    await box.put("settings_user_updated", true); // Detach from upstream updates
    await box.put("temperature", temperature);
    await box.put("tokens", tokens);
    await box.put("instructions", instructionsText);
    await box.put("addCurrentTimeToRequests", addCurrentTimeToRequests);
    await box.put("shareLocale", shareLocale);
    await box.put("errorRetry", errorRetry);
    await box.put("ignoreInstructions", ignoreInstructions);
    await box.put("downsampleImages", downsampleImages);
    await box.put("enableMesh", enableMesh);
    await box.put("defaultPromptId", defaultPromptId);
    await box.put("autoArchiveAssistantChats", autoArchiveAssistantChats);
    await box.put("modelReleaseStage", modelReleaseStage);
    await box.put("modelPreference", modelPreference);
    await box.put("enableThinking", enableThinking);
    await box.put("showLiveThoughts", showLiveThoughts);
    await box.put("showPerformanceStats", showPerformanceStats);
    await box.put("autoSyncOnlineResources", _autoSyncOnlineResources);
    await box.put("allowCloudBackup", _allowCloudBackup);
    await box.put("verboseDebugLogging", _verboseDebugLogging);
    await box.put("motionBlurEnabled", _motionBlurEnabled);
    await box.put(
      "motionBlurIntensity",
      _motionBlurIntensity.clamp(0.25, 2.0).toDouble(),
    );
    await box.put("inferenceBackend", normalizeInferenceBackend(inferenceBackend));
    await box.put("llamaModelPath", llamaModelPath);
    await box.put("llamaUseNpu", llamaUseNpu);
    await box.put("llamaUseGpu", llamaUseGpu);
    await box.put("llamaContextSize", llamaContextSize);
    await box.put(
      "llamaKvCacheType",
      normalizeLlamaKvCacheType(llamaKvCacheType),
    );
    await box.put("llamaGpuLayerPercent", llamaGpuLayerPercent.clamp(0, 100));
    await box.put("llamaThreads", llamaThreads < 0 ? 0 : llamaThreads);
    await box.put("llama_ram_reserve_mb", llamaRamReserveMb.clamp(0, 4096));
    await box.put("shizuku_auto_reclaim_ram", shizukuAutoReclaimRam);
    await syncToPrefs(
      promptContent: promptContent,
      promptTitle: promptTitle,
    );
  }

  /// Persists llama.cpp / GGUF backend configuration to Hive and mirrors to
  /// [SharedPreferences].
  Future<void> saveLlamaConfig() async {
    inferenceBackend = normalizeInferenceBackend(inferenceBackend);
    llamaKvCacheType = normalizeLlamaKvCacheType(llamaKvCacheType);
    llamaGpuLayerPercent = llamaGpuLayerPercent.clamp(0, 100);
    if (llamaThreads < 0) {
      llamaThreads = 0;
    }
    llamaRamReserveMb = llamaRamReserveMb.clamp(0, 4096);
    if (Hive.isBoxOpen('paios_storage')) {
      final box = Hive.box('paios_storage');
      await box.put("inferenceBackend", inferenceBackend);
      await box.put("llamaModelPath", llamaModelPath);
      await box.put("llamaUseNpu", llamaUseNpu);
      await box.put("llamaUseGpu", llamaUseGpu);
      await box.put("llamaContextSize", llamaContextSize);
      await box.put("llamaKvCacheType", llamaKvCacheType);
      await box.put("llamaGpuLayerPercent", llamaGpuLayerPercent);
      await box.put("llamaThreads", llamaThreads);
      await box.put("llama_ram_reserve_mb", llamaRamReserveMb);
      await box.put("shizuku_auto_reclaim_ram", shizukuAutoReclaimRam);
    }
    await syncToPrefs();
  }

  /// Persists Remote OpenAI-compatible API (BYOK) profiles and active selection
  /// to Hive. API keys are never mirrored to SharedPreferences or logs.
  Future<void> saveRemoteApiConfig() async {
    inferenceBackend = normalizeInferenceBackend(inferenceBackend);
    if (Hive.isBoxOpen('paios_storage')) {
      final box = Hive.box('paios_storage');
      await box.put("inferenceBackend", inferenceBackend);
      await box.put("remote_api_active_profile_id", remoteApiActiveProfileId);
      await box.put("remote_api_active_model_id", remoteApiActiveModelId);
      await box.put(
        "remote_api_profiles_json",
        jsonEncode(remoteApiProfiles),
      );
    }
    await syncToPrefs();
  }

  /// Persists explicitly trusted external mesh package IDs to Hive.
  Future<void> saveTrustedMeshPackages() async {
    final normalized = trustedMeshPackages
        .map((pkg) => pkg.trim())
        .where((pkg) => pkg.isNotEmpty)
        .toSet();
    trustedMeshPackages = normalized;
    if (Hive.isBoxOpen('paios_storage')) {
      final box = Hive.box('paios_storage');
      final sorted = normalized.toList()..sort();
      await box.put(trustedMeshPackagesHiveKey, jsonEncode(sorted));
    }
    notifyEngine();
  }

  /// Persists model channel, preference, and thinking mode flags to Hive
  /// and mirrors them into [SharedPreferences].
  Future<void> saveModelConfig() async {
    modelReleaseStage = normalizeReleaseStage(modelReleaseStage);
    modelPreference = normalizePreference(modelPreference);
    if (Hive.isBoxOpen('paios_storage')) {
      final box = Hive.box('paios_storage');
      await box.put("modelReleaseStage", modelReleaseStage);
      await box.put("modelPreference", modelPreference);
      await box.put("enableThinking", enableThinking);
      await box.put("showLiveThoughts", showLiveThoughts);
      await box.put("showPerformanceStats", showPerformanceStats);
    }
    await syncToPrefs();
  }

  /// Mirrors persisted configuration flags into [SharedPreferences] so
  /// native Android components (such as `MeshOverlayActivity`) stay in sync.
  Future<void> syncToPrefs({
    String? promptContent,
    String? promptTitle,
  }) async {
    try {
      final prefs = await SharedPreferences.getInstance()
          .timeout(const Duration(seconds: 2));
      await prefs.setString("defaultPromptId", defaultPromptId);
      await prefs.setBool("autoArchiveAssistantChats", autoArchiveAssistantChats);
      await prefs.setBool("downsampleImages", downsampleImages);
      await prefs.setBool("shareLocale", shareLocale);
      await prefs.setBool("enableMesh", enableMesh);
      await prefs.setString("modelReleaseStage", modelReleaseStage);
      await prefs.setString("modelPreference", modelPreference);
      await prefs.setBool("enableThinking", enableThinking);
      await prefs.setBool("showLiveThoughts", showLiveThoughts);
      await prefs.setBool("showPerformanceStats", showPerformanceStats);
      await prefs.setBool("autoSyncOnlineResources", _autoSyncOnlineResources);
      await prefs.setBool("allow_cloud_backup", _allowCloudBackup);
      await prefs.setString(
        "inferenceBackend",
        normalizeInferenceBackend(inferenceBackend),
      );
      await prefs.setString("llamaModelPath", llamaModelPath);
      await prefs.setBool("llamaUseNpu", llamaUseNpu);
      await prefs.setBool("llamaUseGpu", llamaUseGpu);
      await prefs.setInt("llamaContextSize", llamaContextSize);
      await prefs.setString(
        "llamaKvCacheType",
        normalizeLlamaKvCacheType(llamaKvCacheType),
      );
      await prefs.setInt(
        "llamaGpuLayerPercent",
        llamaGpuLayerPercent.clamp(0, 100),
      );
      await prefs.setInt("llamaThreads", llamaThreads < 0 ? 0 : llamaThreads);
      await prefs.setInt(
        "llama_ram_reserve_mb",
        llamaRamReserveMb.clamp(0, 4096),
      );
      await prefs.setBool("shizuku_auto_reclaim_ram", shizukuAutoReclaimRam);
      if (promptContent != null && promptContent.isNotEmpty) {
        await prefs.setString("defaultPromptContent", promptContent);
      }
      if (promptTitle != null && promptTitle.isNotEmpty) {
        await prefs.setString("defaultPromptTitle", promptTitle);
      }
    } catch (_) {}
  }

  /// Applies fetched Firebase Remote Config values, preserving user-overridden fields when `userUpdated` is true.
  void _applyRemoteConfigValues(
    FirebaseRemoteConfig remoteConfig, {
    required bool userUpdated,
  }) {
    final rcModelSize = remoteConfig.getInt("usualModelSize");
    if (rcModelSize > 0) {
      usualModelSize = rcModelSize;
    }
    final rcRepo = remoteConfig.getString("repo");
    if (rcRepo.isNotEmpty) {
      repo = rcRepo;
    }
    if (!userUpdated) {
      addCurrentTimeToRequests = remoteConfig.getBool("addCurrentTimeToRequests");
      shareLocale = remoteConfig.getBool("shareLocale");
      errorRetry = remoteConfig.getBool("errorRetry");
      ignoreInstructions = remoteConfig.getBool("ignoreInstructions");
      instructionsText = remoteConfig.getString("instructionsText");
      temperature = remoteConfig.getDouble("temperature");
      final rcTokens = remoteConfig.getInt("tokens");
      if (rcTokens > 0) {
        tokens = rcTokens;
      }
      final rcPromptId = remoteConfig.getString("defaultPromptId");
      if (rcPromptId.isNotEmpty) {
        defaultPromptId = rcPromptId;
      }
    }
  }

  /// Hydrates all configuration fields from Hive, optionally starts Remote Config sync, and mirrors to prefs.
  Future<void> initFromHive() async {
    final Box<dynamic>? box =
        Hive.isBoxOpen('paios_storage') ? Hive.box('paios_storage') : null;
    firstLaunch = box?.get("firstLaunch", defaultValue: true) == true;

    downsampleImages = box?.get("downsampleImages", defaultValue: true) == true;
    enableMesh = box?.get("enableMesh", defaultValue: true) == true;
    autoArchiveAssistantChats =
        box?.get("autoArchiveAssistantChats", defaultValue: true) == true;
    modelReleaseStage = normalizeReleaseStage(
      box?.get("modelReleaseStage", defaultValue: "stable") ?? "stable",
    );
    modelPreference = normalizePreference(
      box?.get("modelPreference", defaultValue: "full") ?? "full",
    );
    enableThinking =
        (box?.get("enableThinking", defaultValue: true) ?? true) == true;
    showLiveThoughts =
        (box?.get("showLiveThoughts", defaultValue: true) ?? true) == true;
    showPerformanceStats =
        (box?.get("showPerformanceStats", defaultValue: false) ?? false) == true;
    _autoSyncOnlineResources =
        (box?.get("autoSyncOnlineResources", defaultValue: false) ?? false) ==
            true;
    _allowCloudBackup =
        (box?.get("allowCloudBackup", defaultValue: false) ?? false) == true;
    _verboseDebugLogging =
        (box?.get('verboseDebugLogging', defaultValue: false) ?? false) == true;
    _motionBlurEnabled =
        (box?.get('motionBlurEnabled', defaultValue: true) ?? true) == true;
    final rawMotionBlurIntensity =
        box?.get('motionBlurIntensity', defaultValue: 1.0);
    final parsedMotionBlurIntensity = rawMotionBlurIntensity is num
        ? rawMotionBlurIntensity.toDouble()
        : double.tryParse(rawMotionBlurIntensity?.toString() ?? '') ?? 1.0;
    _motionBlurIntensity =
        parsedMotionBlurIntensity.clamp(0.25, 2.0).toDouble();
    inferenceBackend = normalizeInferenceBackend(
      box?.get("inferenceBackend", defaultValue: defaultInferenceBackend) ??
          defaultInferenceBackend,
    );
    llamaModelPath =
        (box?.get("llamaModelPath", defaultValue: "") ?? "").toString();
    llamaUseNpu = (box?.get("llamaUseNpu", defaultValue: true) ?? true) == true;
    llamaUseGpu =
        (box?.get("llamaUseGpu", defaultValue: false) ?? false) == true;
    if (llamaUseNpu && llamaUseGpu) {
      llamaUseGpu = false;
    }
    final rawLlamaCtx = box?.get("llamaContextSize", defaultValue: 4096);
    llamaContextSize = rawLlamaCtx is int
        ? rawLlamaCtx
        : int.tryParse(rawLlamaCtx?.toString() ?? '') ?? 4096;
    if (llamaContextSize < 512) {
      llamaContextSize = 4096;
    }
    llamaKvCacheType = normalizeLlamaKvCacheType(
      box?.get("llamaKvCacheType", defaultValue: "f16") ?? "f16",
    );
    final rawGpuLayers = box?.get("llamaGpuLayerPercent", defaultValue: 100);
    llamaGpuLayerPercent = (rawGpuLayers is int
            ? rawGpuLayers
            : int.tryParse(rawGpuLayers?.toString() ?? '') ?? 100)
        .clamp(0, 100);
    final rawThreads = box?.get("llamaThreads", defaultValue: 0);
    final parsedThreads = rawThreads is int
        ? rawThreads
        : int.tryParse(rawThreads?.toString() ?? '') ?? 0;
    llamaThreads = parsedThreads < 0 ? 0 : parsedThreads;
    final rawRamReserve = box?.get("llama_ram_reserve_mb", defaultValue: 1536);
    llamaRamReserveMb = (rawRamReserve is int
            ? rawRamReserve
            : int.tryParse(rawRamReserve?.toString() ?? '') ?? 1536)
        .clamp(0, 4096);
    shizukuAutoReclaimRam =
        (box?.get("shizuku_auto_reclaim_ram", defaultValue: false) ?? false) ==
            true;
    remoteApiActiveProfileId =
        (box?.get("remote_api_active_profile_id", defaultValue: "") ?? "")
            .toString()
            .trim();
    remoteApiActiveModelId =
        (box?.get("remote_api_active_model_id", defaultValue: "") ?? "")
            .toString()
            .trim();
    final rawRemoteProfiles = box?.get("remote_api_profiles_json");
    if (rawRemoteProfiles is String && rawRemoteProfiles.trim().isNotEmpty) {
      try {
        final decoded = jsonDecode(rawRemoteProfiles);
        if (decoded is List) {
          remoteApiProfiles = decoded
              .whereType<Map>()
              .map((m) => Map<String, dynamic>.from(m))
              .toList(growable: true);
        }
      } catch (_) {
        remoteApiProfiles = <Map<String, dynamic>>[];
      }
    } else {
      remoteApiProfiles = <Map<String, dynamic>>[];
    }

    if (box != null && box.containsKey(trustedMeshPackagesHiveKey)) {
      final rawTrustedMesh = box.get(trustedMeshPackagesHiveKey);
      if (rawTrustedMesh is String && rawTrustedMesh.trim().isNotEmpty) {
        try {
          final decoded = jsonDecode(rawTrustedMesh);
          if (decoded is List) {
            trustedMeshPackages = decoded
                .whereType<String>()
                .map((s) => s.trim())
                .where((s) => s.isNotEmpty)
                .toSet();
          } else {
            trustedMeshPackages =
                Set<String>.from(builtInFirstPartyMeshPackages);
          }
        } catch (_) {
          trustedMeshPackages =
              Set<String>.from(builtInFirstPartyMeshPackages);
        }
      } else {
        trustedMeshPackages = <String>{};
      }
    } else {
      trustedMeshPackages = Set<String>.from(builtInFirstPartyMeshPackages);
    }

    chatEscapeBehavior = ChatEscapeBehavior.fromStorage(
      box?.get('chat_escape_behavior', defaultValue: 'stop_first')?.toString(),
    ).storageValue;

    final rawShortcuts = box?.get('keyboard_shortcuts');
    final parsedShortcuts = <String, Map<String, dynamic>>{};
    if (rawShortcuts is Map) {
      for (final entry in rawShortcuts.entries) {
        final key = entry.key?.toString().trim() ?? '';
        if (key.isEmpty) continue;
        final value = entry.value;
        if (value is Map) {
          final combo = PaiosKeyCombo.fromJson(value);
          if (combo != null) {
            parsedShortcuts[key] = combo.toJson();
          }
        }
      }
    }
    keyboardShortcuts = parsedShortcuts;

    final bool userUpdated =
        box?.get("settings_user_updated", defaultValue: false) == true;

    if (userUpdated && box != null) {
      if (kDebugMode) print("[REMOTE CONFIG] User settings detatched from upstream. Loading local Hive overrides.");
      addCurrentTimeToRequests = box.get("addCurrentTimeToRequests", defaultValue: false);
      shareLocale = box.get("shareLocale", defaultValue: false);
      errorRetry = box.get("errorRetry", defaultValue: true);
      ignoreInstructions = box.get("ignoreInstructions", defaultValue: false);
      instructionsText = box.get("instructions", defaultValue: "");
      temperature = box.get("temperature", defaultValue: 0.7);
      tokens = box.get("tokens", defaultValue: defaultTokens);
      defaultPromptId = box.get("defaultPromptId", defaultValue: "system_default");
    }

    final bool analyticsOptedIn =
        box?.get("analytics", defaultValue: false) == true;
    final bool allowRemoteConfig =
        _autoSyncOnlineResources || analyticsOptedIn;

    if (allowRemoteConfig) {
      await _initAndFetchRemoteConfig(
        userUpdated: userUpdated,
        backgroundFetch: true,
      );
    }

    await syncToPrefs();
  }

  /// Explicitly initializes and fetches Firebase Remote Config on demand
  /// (e.g. when the user enables online sync or triggers manual "Sync Now").
  Future<bool> fetchRemoteConfigNow() async {
    final Box<dynamic>? box =
        Hive.isBoxOpen('paios_storage') ? Hive.box('paios_storage') : null;
    final bool userUpdated =
        box?.get("settings_user_updated", defaultValue: false) == true;
    return _initAndFetchRemoteConfig(
      userUpdated: userUpdated,
      backgroundFetch: false,
    );
  }

  /// Configures Firebase Remote Config defaults and fetches updates either in the background or synchronously.
  Future<bool> _initAndFetchRemoteConfig({
    required bool userUpdated,
    required bool backgroundFetch,
  }) async {
    FirebaseRemoteConfig? remoteConfig;
    try {
      if (Firebase.apps.isNotEmpty) {
        remoteConfig = FirebaseRemoteConfig.instance;
        await remoteConfig
            .setConfigSettings(RemoteConfigSettings(
              fetchTimeout: const Duration(seconds: 4),
              minimumFetchInterval: const Duration(hours: 1),
            ))
            .timeout(const Duration(seconds: 2));
        await remoteConfig
            .setDefaults(const {
              "temperature": 0.7,
              "tokens": defaultTokens,
              "usualModelSize": 3854827928,
              "addCurrentTimeToRequests": false,
              "shareLocale": false,
              "errorRetry": true,
              "ignoreInstructions": false,
              "instructionsText": "",
              "repo": "Puzzaks/PAIOS",
              "defaultPromptId": "system_default",
            })
            .timeout(const Duration(seconds: 2));
      }
    } catch (e) {
      remoteConfig = null;
      if (kDebugMode) print("[REMOTE CONFIG] Init failed. Using local/defaults. Error: $e");
    }

    if (remoteConfig == null) return false;

    try {
      _applyRemoteConfigValues(remoteConfig, userUpdated: userUpdated);
    } catch (_) {}

    final rc = remoteConfig;
    if (backgroundFetch) {
      unawaited(
        rc
            .fetchAndActivate()
            .timeout(const Duration(seconds: 4))
            .then((updated) {
          if (kDebugMode) {
            print("[REMOTE CONFIG] Background fetch complete (updated=$updated).");
          }
          if (updated) {
            try {
              _applyRemoteConfigValues(rc, userUpdated: userUpdated);
              unawaited(syncToPrefs());
              notifyEngine();
            } catch (_) {}
          }
        }).catchError((e) {
          if (kDebugMode) {
            print("[REMOTE CONFIG] Failed to fetch in background. Using cached or defaults. Error: $e");
          }
        }),
      );
      return true;
    }

    try {
      final updated = await rc
          .fetchAndActivate()
          .timeout(const Duration(seconds: 4));
      if (updated) {
        _applyRemoteConfigValues(rc, userUpdated: userUpdated);
        await syncToPrefs();
        notifyEngine();
      }
      return true;
    } catch (e) {
      if (kDebugMode) {
        print("[REMOTE CONFIG] Manual fetch failed. Error: $e");
      }
      return false;
    }
  }
}

