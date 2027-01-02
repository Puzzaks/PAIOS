// ignore_for_file: annotate_overrides
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:connectivity_plus/connectivity_plus.dart';
import 'package:hive_flutter/hive_flutter.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart' as md;
import 'package:flutter/services.dart';
import 'package:m3x/m3x.dart' hide Dictionary, AnalyticsService, Cards;
import 'package:geminilocal/controllers/paios_chat_controller.dart';
import 'package:geminilocal/pages/support/elements.dart';
import 'package:geminilocal/parts/prompt.dart';
import 'package:geminilocal/parts/translator.dart';
import 'parts/gemini.dart';

import 'package:geminilocal/storage/analytics_service.dart';
import 'package:geminilocal/storage/app_config.dart';
import 'package:geminilocal/storage/chat_repository.dart';
import 'package:geminilocal/storage/intro_slide_repository.dart';
import 'package:geminilocal/storage/migration.dart';
import 'package:geminilocal/storage/prompt_repository.dart';
import 'package:geminilocal/storage/resource_repository.dart';
import 'package:geminilocal/services/demo_ai_service.dart';
import 'package:geminilocal/services/doc_service.dart';
import 'package:geminilocal/services/frame_jank_monitor.dart';
import 'package:geminilocal/services/internal_tools_service.dart';
import 'package:geminilocal/services/llama_ffi_bridge_stub.dart'
    if (dart.library.ffi) 'package:geminilocal/services/llama_ffi_bridge.dart';
import 'package:geminilocal/services/llama_local_service.dart';
import 'package:geminilocal/services/local_ai_server.dart';
import 'package:geminilocal/services/mcp_client_service.dart';
import 'package:geminilocal/services/mcp_subagent_pipeline.dart';
import 'package:geminilocal/services/remote_openai_service.dart';
import 'package:geminilocal/services/speech_bridge_service.dart';
import 'package:geminilocal/services/toast_service.dart';
import 'package:geminilocal/services/backends/aicore_backend_adapter.dart';
import 'package:geminilocal/services/backends/inference_backend_adapter.dart';
import 'package:geminilocal/services/backends/llama_backend_adapter.dart';
import 'package:geminilocal/services/backends/remote_api_backend_adapter.dart';
import 'package:geminilocal/engine/parsing/continuation_stitcher.dart';
import 'package:geminilocal/engine/parsing/cutoff_heuristics.dart';
import 'package:geminilocal/engine/parsing/tool_call_extractor.dart';

part 'engine/model_variants.dart';
part 'engine/engine_local_server.dart';
part 'engine/engine_llama.dart';
part 'engine/engine_remote_api.dart';
part 'engine/engine_models.dart';
part 'engine/engine_voice.dart';
part 'engine/engine_tools_mcp.dart';
part 'engine/engine_downloads.dart';
part 'engine/engine_chats.dart';
part 'engine/engine_tool_parsing.dart';
part 'engine/streaming/stream_lifecycle.dart';
part 'engine/streaming/stream_diagnostics.dart';
part 'engine/streaming/stream_demo_runner.dart';
part 'engine/streaming/stream_turn_runner.dart';
part 'engine/streaming/stream_continuation.dart';
part 'engine/streaming/stream_tool_synthesis.dart';

const MethodChannel _localAiChannel = MethodChannel('flutter_local_ai');
const String _searxngInstanceUrlKey = 'searxng_instance_url';
const MethodChannel _meshHostChannel =
    MethodChannel('page.puzzak.paios/mesh');
bool get _isAndroidPlatform {
  if (kIsWeb) return false;
  if (isFlutterTestHost) return true;
  try {
    return Platform.isAndroid;
  } catch (_) {
    return false;
  }
}
const Duration _streamUiTickInterval = Duration(milliseconds: 40);

/// Central native state & inference coordinator for PAIOS.
///
/// Orchestrates AICore, local GGUF (`llama.cpp`), and Remote OpenAI-compatible
/// backends alongside chat persistence, tool/MCP execution, voice I/O, and
/// streaming continuation across `part` files in `lib/engine/`.
class AIEngine extends md.ChangeNotifier
    implements PaiosChatController, PaiosStreamTickProvider {
  @override
  final ValueNotifier<int> streamTick = ValueNotifier<int>(0);
  final gemini = GeminiNano();
  final LlamaLocalService llamaService = LlamaLocalService();
  final RemoteOpenAiService remoteApiService = RemoteOpenAiService();
  late final FrameJankMonitor _frameJankMonitor = FrameJankMonitor(
    onLog: (type, msg) => logger.log('ui_jank', type, msg),
    isBackgrounded: () => isAppInBackground,
    describeContext: () =>
        '${isRemoteApiBackend ? "remote-api" : (isLlamaBackend ? (llamaUseGpu ? "llama-gpu" : (llamaUseNpu && (llamaService.deviceInfo?.isTensorG6 ?? false) ? "llama-npu" : "llama-cpu")) : "aicore")}|gen=${isLoading ? 1 : 0}',
  );
  FrameJankMonitor get frameJankMonitor => _frameJankMonitor;
  @override
  bool get showPerformanceStats => config.showPerformanceStats;
  bool get verboseDebugLogging => config.verboseDebugLogging;
  /// Persists verbose debug logging and toggles both logcat verbosity and
  /// the UI frame-jank monitor.
  Future<void> setVerboseDebugLogging(bool enabled) async {
    await config.setVerboseDebugLogging(enabled);
    logger.verboseToLogcat = enabled;
    _frameJankMonitor.setEnabled(enabled);
    unawaited(
      log(
        'settings',
        'info',
        'Verbose debug & frame jank monitor ${enabled ? "enabled" : "disabled"}',
        sendRemote: false,
      ),
    );
    notifyListeners();
  }

  bool get motionBlurEnabled => config.motionBlurEnabled;
  double get motionBlurIntensity => config.motionBlurIntensity;
  Future<void> setMotionBlurEnabled(bool value) =>
      config.setMotionBlurEnabled(value);
  Future<void> setMotionBlurIntensity(double value) =>
      config.setMotionBlurIntensity(value);

  String _lastLlamaSystemInstructions = '';
  final toolRegistry = M3xToolRegistry();
  final docService = DocService.instance;
  String? _searxngInstanceUrl;
  late final InternalToolsService internalToolsService = InternalToolsService(
    isModuleEnabled: isExtensionEnabled,
    searxngInstanceUrlProvider: () => searxngInstanceUrl,
  );
  late final McpClientService _mcpClient = McpClientService(
    onServerUpdated: _handleMcpServerUpdated,
  );
  late final McpSubagentPipeline _mcpPipeline =
      McpSubagentPipeline(_mcpClient);
  List<McpServerConfig> _mcpServers = <McpServerConfig>[];
  List<McpServerConfig> get mcpServers =>
      List<McpServerConfig>.unmodifiable(_mcpServers);
  late final meshClient = M3xMeshClient(
    localRegistry: toolRegistry,
    localAppId: 'paios',
    enableSimulation: false,
    bypassAuthInDebug: true,
  );
  final prompt = md.TextEditingController();
  final instructions = md.TextEditingController();
  final chatName = md.TextEditingController();

  Dictionary dict = Dictionary(
    path: "assets/translations",
    url: "https://raw.githubusercontent.com/Puzzaks/PAIOS/main",
  );
  Prompt promptEngine = Prompt(ghUrl: "https://github.com/Puzzaks/PAIOS");
  AiResponse response = AiResponse(
    text: "Loading...",
    tokenCount: 1,
    chunk: "Loading...",
    generationTimeMs: 1,
    finishReason: "",
  );
  String responseText = "";
  String currentThoughtChunk = "";
  String _rawThoughtChunk = "";
  DateTime? streamingMessageTime;
  DateTime? streamingUserMessageTime;
  bool isLoading = false;
  bool isAvailable = false;
  bool isInitialized = false;
  bool isInitializing = false;
  bool isSwitchingModelConfig = false;
  bool isDownloadingModel = false;
  bool isNetworkMetered = false;
  bool isNetworkRoaming = false;
  static const int maxDownloadErrorRetries = 2;
  static const int maxStallRetries = 2;
  bool _unavailableToastShown = false;
  int _downloadErrorRetryCount = 0;
  int _stallRetryCount = 0;
  @visibleForTesting
  int get downloadErrorRetryCount => _downloadErrorRetryCount;
  @visibleForTesting
  int get stallRetryCount => _stallRetryCount;
  bool _lateNetCheckRunning = false;
  bool _lateProgressCheckRunning = false;
  bool _disposed = false;
  int _initToken = 0;
  String? _activeTurnChatId;
  bool _chatDataInitialized = false;
  final List<Map<String, dynamic>> _pendingIncomingAssistantChats =
      <Map<String, dynamic>>[];
  StreamSubscription<AiEvent>? _passthroughSubscription;
  bool _demoModeEnabled = shouldAutoEnableDemoMode;
  bool _isInitialAiCoreProbing = false;
  int _demoTurnCounter = 0;
  StreamSubscription<DemoStreamEvent>? _demoSubscription;
  StreamSubscription<dynamic>? _statusSubscription;

  bool get _isTurnBusy =>
      isLoading ||
      isGenerating ||
      isContinuing ||
      _isSynthesizing ||
      _activeToolHandling;

  bool get isBusy => _isTurnBusy;


  /// Whether PAIOS is running in offline Dummy / Lorem Ipsum Demo Mode.
  bool get isDemoMode => _demoModeEnabled;
  bool get isInitialAiCoreProbing => _isInitialAiCoreProbing;
  final SpeechBridgeService _speechBridge = SpeechBridgeService();
  StreamSubscription<SpeechBridgeEvent>? _speechSubscription;
  bool _isSpeechAvailable = false;
  bool _isVoiceListening = false;
  bool _isVoiceSpeaking = false;
  double _voiceRmsDb = 0.0;
  int? _speakingMessageIndex;
  bool _lastTurnSubmittedByVoice = false;
  bool _currentTurnSubmittedViaVoice = false;
  bool _voiceTtsMutedForTurn = false;
  final StreamingTtsChunker _streamingTtsChunker = StreamingTtsChunker();
  int _spokenSentenceCount = 0;
  int _pendingTtsUtterances = 0;
  int _ttsGenerationId = 0;
  Future<void> _ttsSpeakChain = Future<void>.value();

  bool get isSpeechAvailable => _isSpeechAvailable;
  bool get isVoiceListening => _isVoiceListening;
  bool get isVoiceSpeaking => _isVoiceSpeaking;
  double get voiceRmsDb => _voiceRmsDb;
  int? get speakingMessageIndex => _speakingMessageIndex;
  bool get lastTurnSubmittedByVoice => _lastTurnSubmittedByVoice;
  String status = "";
  bool isError = false;

  bool appStarted = false;
  String testPrompt = "";
  Map modelInfo = {};
  List modelDownloadLog = [];
  final Map<String, PaiosVariantDownloadState> variantDownloads = {};
  final Map<String, List<({int timeMs, int bytes})>> _downloadSpeedSamples = {};
  bool ignoreContext = false;
  bool isContinuing = false;
  bool isGenerating = false;
  bool _isSynthesizing = false; // true when synthesizing tool call response
  bool get isSynthesizing => _isSynthesizing;
  String _currentSynthesisPrompt = "";
  Uint8List? pendingImageBytes;
  String? pendingImageName;
  static const int maxContinuations = 10;
  static const int maxProseContinuations = 5;
  static const int maxToolJsonContinuations = 1;
  static const int maxProseSoftStopChars = 1600;
  static const int maxProseHardStopChars = 2400;
  static const int maxContinuationChars = 12000;
  static const int maxNullReasonContinuations = 3;
  static const int maxStopCutoffContinuations = 2;
  static const int maxEmptyStreamRetries = 1;
  static const int maxStreamErrorRetries = 3;

  String _lastFinishReason = ""; // captured from streaming events, read at done
  String _combinedResponse = ""; // accumulates across continuation calls
  String get combinedResponse => _combinedResponse; // read-only access for UI
  int _continuationCount = 0;    // how many continuations fired (for logging)
  int _nullReasonContinuationCount = 0;
  int _stopCutoffContinuationCount = 0;
  bool _continuationZeroAddedRetried = false;
  int _emptyStreamRetryCount = 0;
  int _streamGenerationId = 0;   // invalidates stale onDone/onError callbacks across streams
  bool _activeToolHandling = false;
  bool _forcedFinalSynthesis = false;
  bool _toolFreeFallbackUsed = false;
  bool _lastToolFailed = false;
  bool _lastToolErrorIsInfra = false;
  String _lastToolErrorText = "";
  Future<void>? _meshDiscoveryFuture;
  bool _meshDiscoveryCompleted = false;
  String _lastToolResultPayload = "";
  String _currentUserPromptForSynthesis = "";
  M3xToolCall? _lastToolCall;
  int _recoverableErrorRetries = 0;
  int _streamErrorRetryCount = 0;
  bool _checkingPendingAssistantChats = false;
  // Cumulative generation stats across all continuation rounds (exposed to UI)
  int cumulativeGenerationMs = 0;
  int cumulativeTokenCount = 0;
  int? _firstTokenMs;

  final Stopwatch _generationStopwatch = Stopwatch();
  bool _isCurrentSessionMultimodal = false;
  Uint8List? _turnImageBytesForMemory;
  String? _turnImagePathForMemory;
  String? _turnChatIdForMemory;
  bool _isCapturingVisualMemory = false;

  md.ScrollController scroller = md.ScrollController();

  late final AppConfig config;
  late final ChatRepository chatData;
  late final AnalyticsService logger;
  late final PromptRepository promptData;
  late final ResourceRepository resourceData;
  late final IntroSlideRepository introSlideData;
  late final PaiosLocalAiServer _localAiServer =
      PaiosLocalAiServer(engine: this);
  bool _localServerEnabled = kDebugMode && !isFlutterTestHost;
  bool _localServerAutoDashboard = true;
  bool _isAppInBackground = false;
  final List<Completer<bool>> _foregroundWaiters = <Completer<bool>>[];
  String _lastBroadcastLocale = '';
  Map<String, dynamic>? _themeSnapshot;
  VoidCallback? onExternalClientConnected;
  void Function(String clientLabel)? onBackgroundInferenceBlocked;
  DateTime? _lastPhoneInteractionAt;
  String _lastRawUntrimmedText = "";
  PaiosTurnTraceCollector? _activeTurnTraceCollector;

  /// Compatibility alias for [prompt] text controller.
  md.TextEditingController get inputController => prompt;

  @override
  String? get lastImagePath => chatData.lastImagePath;

  @override
  int? get responseGenerationTimeMs => response.generationTimeMs;

  @override
  int? get responseTokenCount => response.tokenCount;

  @override
  bool get isRemoteDisconnected => false;

  @override
  String? get remoteBaseUrl => null;

  @override
  Future<void> reconnectRemote() async {}

  PaiosLocalAiServer get localAiServer => _localAiServer;
  @override
  PaiosBackendState get backendState {
    if (isDemoMode) {
      final demoId = PaiosBackendId.fromConfigString(config.inferenceBackend);
      return PaiosBackendState(
        id: demoId,
        isReady: true,
        activeModelName: activeModelName,
        statusMessage: '',
        capabilities: PaiosBackendCapabilities(
          supportsVision: true,
          supportsAudio: false,
          supportsThinking: true,
          supportsBackgroundExecution: demoId != PaiosBackendId.aicore,
          supportsIsolatedSubagent: true,
          requiresAndroid: false,
        ),
      );
    }
    if (isRemoteApiBackend) {
      return PaiosBackendState(
        id: PaiosBackendId.fromConfigString(config.inferenceBackend),
        isReady: isRemoteApiReady,
        activeModelName: activeRemoteApiModelName,
        statusMessage: isRemoteApiReady ? '' : status,
        capabilities: PaiosBackendCapabilities(
          supportsVision: true,
          supportsAudio: false,
          supportsThinking: true,
          supportsBackgroundExecution: true,
          supportsIsolatedSubagent: isRemoteApiReady,
          requiresAndroid: false,
        ),
      );
    }
    if (isLlamaBackend) {
      return PaiosBackendState(
        id: PaiosBackendId.fromConfigString(config.inferenceBackend),
        isReady: llamaService.isModelLoaded,
        activeModelName: activeModelName,
        statusMessage: llamaService.isModelLoaded
            ? ''
            : (llamaService.lastError ?? status),
        capabilities: PaiosBackendCapabilities(
          supportsVision: llamaService.supportsVision,
          supportsAudio: false,
          supportsThinking: llamaService.supportsThinking,
          supportsBackgroundExecution: true,
          supportsIsolatedSubagent: llamaService.isModelLoaded,
          requiresAndroid: false,
        ),
      );
    }
    return PaiosBackendState(
      id: PaiosBackendId.fromConfigString(config.inferenceBackend),
      isReady: !isAiCoreKnownUnavailable && isAvailable,
      activeModelName: activeModelName,
      statusMessage: status,
      capabilities: PaiosBackendCapabilities(
        supportsVision: true,
        supportsAudio: false,
        supportsThinking: isThinkingModeAvailable,
        supportsBackgroundExecution: false,
        supportsIsolatedSubagent: isAvailable,
        requiresAndroid: true,
      ),
    );
  }

  @override
  bool get isBackendReady => backendState.isReady;

  @override
  bool get supportsImageAttachment => backendState.capabilities.supportsVision;

  @override
  String get activeModelName {
    if (isRemoteApiBackend) return activeRemoteApiModelName;
    if (isLlamaBackend) {
      if (llamaService.isLoadingModel) {
        return dict.value('gguf_loading');
      }
      return llamaService.loadedModelName ?? dict.value('gguf_no_model_loaded');
    }
    final raw = modelInfo["baseModelName"]?.toString().trim();
    if (raw != null && raw.isNotEmpty && raw != "null") return raw;
    return "Gemini Nano";
  }

  bool get isAiCoreAvailable =>
      (isRemoteApiBackend && isRemoteApiReady) || !isAiCoreKnownUnavailable;
  bool get isModelReady =>
      isDemoMode ||
      (isRemoteApiBackend && isRemoteApiReady) ||
      (isLlamaBackend && llamaService.isModelLoaded) ||
      (!isLlamaBackend && !isRemoteApiBackend && isAvailable);

  String lastAiCoreError = "";
  String unsupportedReason = "";


  String get assistantAuthorLabel {
    if (isRemoteApiBackend) {
      return activeRemoteApiModelName;
    }
    if (isLlamaBackend) {
      return llamaService.loadedModelName ?? 'GGUF';
    }
    return formatNanoAuthor(modelInfo);
  }

  Map get chats => chatData.chats;
  String get currentChat => chatData.currentChat;
  set currentChat(String value) {
    if (value != chatData.currentChat) {
      unawaited(stopSpeaking());
      if (_isVoiceListening) {
        unawaited(cancelVoiceInput());
      }
      _lastTurnSubmittedByVoice = false;
    }
    chatData.currentChat = value;
  }


  String? _turnPrioritizedToolName;


  int _toolTurnCount = 0;
  final Set<String> _executedToolCallSignatures = <String>{};

  AIEngine() {
    config = AppConfig(notifyEngine: genericRefresh);
    logger = AnalyticsService(notifyEngine: genericRefresh);
    promptData = PromptRepository(
      notifyEngine: genericRefresh,
      logEvent: logger.log,
      config: config,
    );
    resourceData = ResourceRepository(notifyEngine: genericRefresh, logEvent: logger.log);
    introSlideData = IntroSlideRepository(notifyEngine: genericRefresh, logEvent: logger.log);
    chatData = ChatRepository(
      notifyEngine: genericRefresh,
      requestTitle: generateChatTitle,
      logEvent: logger.log,
      getDefaultPromptId: () => config.defaultPromptId,
    );
    llamaService.onLog = (level, msg) {
      unawaited(log('model', level, msg, sendRemote: false));
    };
    llamaService.addListener(_onLlamaServiceUpdated);
    remoteApiService.onLog = (level, msg) {
      unawaited(log('model', level, msg, sendRemote: false));
    };
    remoteApiService.addListener(_onRemoteApiServiceUpdated);
  }

  bool _lastLlamaModelLoaded = false;
  bool _lastLlamaLoadingModel = false;
  bool _lastLlamaDownloading = false;
  double _lastLlamaDownloadProgress = 0.0;
  String? _lastLlamaError;
  int _lastLlamaPrefillProcessed = 0;
  int _lastLlamaPrefillTotal = 0;

  /// Handles `LlamaLocalService` updates, routing pure prefill-progress ticks
  /// to `streamTick` during active generation to avoid full widget rebuilds.
  void _onLlamaServiceUpdated() {
    if (_disposed) return;
    final bool loaded = llamaService.isModelLoaded;
    final bool loadingModel = llamaService.isLoadingModel;
    final bool downloading = llamaService.isDownloading;
    final double dlProgress = llamaService.downloadProgress;
    final String? err = llamaService.lastError;
    final int prefillProcessed = llamaService.prefillProcessed;
    final int prefillTotal = llamaService.prefillTotal;

    final bool structuralChanged = loaded != _lastLlamaModelLoaded ||
        loadingModel != _lastLlamaLoadingModel ||
        downloading != _lastLlamaDownloading ||
        dlProgress != _lastLlamaDownloadProgress ||
        err != _lastLlamaError;
    final bool prefillChanged = prefillProcessed != _lastLlamaPrefillProcessed ||
        prefillTotal != _lastLlamaPrefillTotal;

    _lastLlamaModelLoaded = loaded;
    _lastLlamaLoadingModel = loadingModel;
    _lastLlamaDownloading = downloading;
    _lastLlamaDownloadProgress = dlProgress;
    _lastLlamaError = err;
    _lastLlamaPrefillProcessed = prefillProcessed;
    _lastLlamaPrefillTotal = prefillTotal;

    if (!structuralChanged && prefillChanged && isLoading) {
      _notifyStreamTick();
      return;
    }
    notifyListeners();
  }

  void _onRemoteApiServiceUpdated() {
    if (!_disposed) {
      notifyListeners();
    }
  }

  // Online sync & cloud backup settings (Sprint 1 privacy wiring)
  bool get autoSyncOnlineResources => config.autoSyncOnlineResources;
  Future<void> setAutoSyncOnlineResources(bool v) async {
    await config.setAutoSyncOnlineResources(v);
    notifyListeners();
  }

  bool get allowCloudBackup => config.allowCloudBackup;
  Future<void> setAllowCloudBackup(bool v) async {
    await config.setAllowCloudBackup(v);
    notifyListeners();
  }

  /// Fetches remote config, prompts, resources, and translations from the
  /// configured GitHub base URL; returns `true` if any source updated.
  Future<bool> syncOnlineResourcesNow() async {
    final bool configSynced = await config.fetchRemoteConfigNow();
    final String rawBase = config.rawGithubUrl('');
    final String cleanRawBase = rawBase.endsWith('/')
        ? rawBase.substring(0, rawBase.length - 1)
        : rawBase;
    dict.url = cleanRawBase;
    promptEngine.ghUrl = config.githubRepoUrl;
    final results = await Future.wait<bool>([
      promptData.syncNow(url: cleanRawBase),
      resourceData.syncNow(url: cleanRawBase),
      dict.syncNow(log: logger.log, onUpdated: _onDictUpdated),
    ]);
    notifyListeners();
    return configSynced || results.any((synced) => synced);
  }

  // Getters/Setters to maintain UI compatibility
  bool get firstLaunch => config.firstLaunch;
  int get tokens => config.tokens;
  set tokens(int value) => config.tokens = value;
  double get temperature => config.temperature;
  set temperature(double value) => config.temperature = value;
  int get usualModelSize => config.usualModelSize;
  bool get addCurrentTimeToRequests => config.addCurrentTimeToRequests;
  set addCurrentTimeToRequests(bool value) => config.addCurrentTimeToRequests = value;
  bool get shareLocale => config.shareLocale;
  set shareLocale(bool value) => config.shareLocale = value;
  bool get errorRetry => true;
  set errorRetry(bool value) => config.errorRetry = true;
  void setErrorRetry(bool value) {
    config.errorRetry = true;
  }
  bool get ignoreInstructions => config.ignoreInstructions;
  set ignoreInstructions(bool value) => config.ignoreInstructions = value;
  bool get downsampleImages => config.downsampleImages;
  set downsampleImages(bool value) {
    if (config.downsampleImages == value) return;
    config.downsampleImages = value;
    notifyRemoteConfigChanged('downsample_images');
  }
  bool get enableMesh => config.enableMesh;
  set enableMesh(bool value) {
    config.enableMesh = value;
    meshClient.enabled = value;
    if (value && !_meshDiscoveryCompleted) {
      unawaited(ensureMeshToolsDiscovered());
    }
  }
  bool get autoArchiveAssistantChats => config.autoArchiveAssistantChats;
  set autoArchiveAssistantChats(bool value) {
    config.autoArchiveAssistantChats = value;
    notifyListeners();
  }

  List get context => chatData.context;
  set context(List value) => chatData.context = value;
  int get contextSize => chatData.contextSize;
  set contextSize(int value) => chatData.contextSize = value;
  String get lastPrompt => chatData.lastPrompt;
  set lastPrompt(String value) => chatData.lastPrompt = value;

  bool get analytics => logger.analyticsEnabled;
  set analytics(bool value) => logger.analyticsEnabled = value;
  bool get analyticsDone => logger.analyticsDone;
  List<Map> get logs => logger.logs;
  bool get isLoadingTitle => chatData.isLoadingTitle;

  void clearLogs() {
    logger.logs.clear();
    notifyListeners();
  }
  
  List<Map<String, dynamic>> get logsList => logs.cast<Map<String, dynamic>>();

  /// Callback invoked when an assistant overlay session is opened in the full app.
  VoidCallback? onOpenAssistantChat;
  bool _pendingOpenAssistantChat = false;
  bool get hasPendingOpenAssistantChat => _pendingOpenAssistantChat;

  bool _isBubbleMode = false;
  bool get isBubbleMode => _isBubbleMode;
  String? _pendingBubbleChatId;

  /// Updates Android Bubble mode state and switches to `chatId` once idle
  /// (deferring the switch if a generation turn is currently active).
  Future<void> handleBubbleModeChanged({
    required bool isBubble,
    String? chatId,
  }) async {
    _isBubbleMode = isBubble;
    final String? trimmedChatId = chatId?.trim();
    if (isBubble && trimmedChatId != null && trimmedChatId.isNotEmpty) {
      if (_isTurnBusy) {
        _pendingBubbleChatId = trimmedChatId;
        notifyListeners();
        return;
      }
      if (appStarted) {
        _pendingBubbleChatId = null;
        if (chats.containsKey(trimmedChatId) &&
            (currentChat != trimmedChatId || context.isEmpty)) {
          await selectChat(trimmedChatId);
          return;
        }
      } else {
        _pendingBubbleChatId = trimmedChatId;
      }
    } else if (!isBubble) {
      _pendingBubbleChatId = null;
    }
    notifyListeners();
  }

  /// Registers the Android `MethodChannel` handler for incoming assistant
  /// overlay chats and Bubble mode transitions.
  void _registerLocalAiMethodCallHandler() {
    if (!_isAndroidPlatform) return;
    _localAiChannel.setMethodCallHandler((call) async {
      if (call.method == 'onAssistantChatReceived' && call.arguments is Map) {
        await _handleIncomingAssistantChat(
          Map<String, dynamic>.from(call.arguments as Map),
        );
      } else if (call.method == 'onBubbleModeChanged') {
        final args = call.arguments is Map
            ? Map<String, dynamic>.from(call.arguments as Map)
            : const <String, dynamic>{};
        final bool isBubble = args['isBubble'] == true;
        final String? chatId = args['chatId']?.toString();
        await handleBubbleModeChanged(isBubble: isBubble, chatId: chatId);
      }
    });
  }

  /// Triggers deferred navigation to an imported assistant overlay chat once
  /// the engine has booted and a navigation callback is attached.
  void flushPendingAssistantChatNavigation() {
    if (_pendingOpenAssistantChat && appStarted && onOpenAssistantChat != null) {
      _pendingOpenAssistantChat = false;
      onOpenAssistantChat!.call();
    }
  }

  /// Subscription to manage the active AI stream
  StreamSubscription<AiEvent>? _aiSubscription;

  late Cards cards;

  /// This junk is to update all pages in case we have a modal that is focused in which case setState will not update content underneath it
  void genericRefresh() {
    notifyListeners();
  }

  void notify() {
    genericRefresh();
  }

  @override
  void notifyListeners() {
    if (_disposed) return;
    super.notifyListeners();
  }

  Future<void> endFirstLaunch() => config.endFirstLaunch();
  /// Persists system instructions and active persona metadata to `AppConfig`.
  Future<void> saveSettings() {
    final activeId = config.defaultPromptId;
    final content = promptData.getPromptContent(activeId);
    final title = promptData.getPromptName(activeId);
    return config.saveSettings(
      instructions.text,
      promptContent: content,
      promptTitle: title,
    );
  }

  /// Mirrors the active persona and archive preference into `SharedPreferences`
  /// so the native Android assistant overlay reads the same defaults.
  Future<void> syncActivePersonaToNative() async {
    try {
      final activeId = config.defaultPromptId;
      final content = promptData.getPromptContent(activeId);
      final title = promptData.getPromptName(activeId);
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString("defaultPromptId", activeId);
      if (content.isNotEmpty) {
        await prefs.setString("defaultPromptContent", content);
      }
      if (title.isNotEmpty) {
        await prefs.setString("defaultPromptTitle", title);
      }
      await prefs.setBool("autoArchiveAssistantChats", config.autoArchiveAssistantChats);
    } catch (_) {}
  }

  @visibleForTesting
  Future<void> handleIncomingAssistantChatForTest(Map<String, dynamic> payload) {
    if (Hive.isBoxOpen('paios_storage')) {
      _chatDataInitialized = true;
    }
    return _handleIncomingAssistantChat(payload);
  }

  /// Imports an assistant overlay conversation payload into `ChatRepository`,
  /// queueing it until Hive initialization completes if received during boot.
  Future<void> _handleIncomingAssistantChat(Map<String, dynamic> payload) async {
    if (!_chatDataInitialized && !appStarted) {
      _pendingIncomingAssistantChats.add(Map<String, dynamic>.from(payload));
      return;
    }
    if (_disposed || !Hive.isBoxOpen('paios_storage')) return;
    try {
      final rawMessages = payload['messages'];
      final unarchived = payload['unarchived'] == true;
      List conversation = [];
      if (rawMessages is String) {
        conversation = jsonDecode(rawMessages);
      } else if (rawMessages is List) {
        conversation = rawMessages;
      }
      if (conversation.isNotEmpty) {
        final isArchived = unarchived ? false : config.autoArchiveAssistantChats;
        final newChatId = await chatData.importAssistantChat(
          conversation,
          isArchived: isArchived,
          defaultAssistantAuthor: assistantAuthorLabel,
        );
        if (unarchived && newChatId.isNotEmpty) {
          if (_isTurnBusy) {
            _pendingOpenAssistantChat = true;
            notifyListeners();
            return;
          }
          currentChat = newChatId;
          final rawHistory = chats[newChatId]?["history"];
          if (rawHistory is String && rawHistory.isNotEmpty) {
            try {
              final decoded = jsonDecode(rawHistory);
              context = decoded is List ? decoded : List.from(conversation);
            } catch (_) {
              context = List.from(conversation);
            }
          } else {
            context = List.from(conversation);
          }
          contextSize = int.tryParse(chats[newChatId]?["tokens"] ?? "0") ?? 0;
          if (onOpenAssistantChat != null && appStarted) {
            notifyListeners();
            onOpenAssistantChat!.call();
            return;
          }
          _pendingOpenAssistantChat = true;
        }
        notifyListeners();
      }
    } catch (e) {
      await log("assistant", "error", "Failed to import assistant chat: $e");
    }
  }

  /// Drains assistant overlay chats buffered in `SharedPreferences` while
  /// the Flutter engine was inactive and clears the pending key.
  Future<bool> _checkPendingAssistantChatsFromPrefs() async {
    if (_disposed || !Hive.isBoxOpen('paios_storage')) return false;
    bool importedAny = false;
    try {
      final prefs = await SharedPreferences.getInstance();
      final pendingStr = prefs.getString("pending_assistant_chats");
      if (pendingStr != null && pendingStr.isNotEmpty) {
        final decoded = jsonDecode(pendingStr);
        if (decoded is List) {
          for (var item in decoded) {
            if (item is Map) {
              final msgs = item["messages"];
              final unarchived = item["unarchived"] == true;
              if (msgs is List && msgs.isNotEmpty) {
                final importedId = await chatData.importAssistantChat(
                  msgs,
                  isArchived: unarchived ? false : config.autoArchiveAssistantChats,
                  defaultAssistantAuthor: assistantAuthorLabel,
                );
                if (importedId.isNotEmpty) {
                  importedAny = true;
                }
              }
            }
          }
        }
        await prefs.remove("pending_assistant_chats");
      }
    } catch (_) {}
    return importedAny;
  }

  bool _isRefreshingAiCoreOnResume = false;

  /// Drains pending assistant chats queued while the app was backgrounded and
  /// notifies listeners if any new chats were imported.
  void onAppResumed() {
    if (_disposed || !appStarted) return;
    unawaited(refreshSpeechAvailability());
    if (_isAndroidPlatform &&
        !isDemoMode &&
        !isLoading &&
        !isGenerating &&
        !isDownloadingModel &&
        !isLlamaBackend &&
        !isRemoteApiBackend) {
      unawaited(_refreshAiCoreOnResume());
    }
    if (_checkingPendingAssistantChats) return;
    _checkingPendingAssistantChats = true;
    unawaited(() async {
      try {
        final imported = await _checkPendingAssistantChatsFromPrefs()
            .timeout(const Duration(seconds: 2), onTimeout: () => false);
        if (imported && !_disposed) {
          notifyListeners();
        }
      } finally {
        _checkingPendingAssistantChats = false;
      }
    }());
  }

  /// Re-probes AICore model status on app resume and triggers `checkEngine`
  /// if a previously unavailable model is now ready or downloadable.
  Future<void> _refreshAiCoreOnResume() async {
    if (_disposed || _isRefreshingAiCoreOnResume) return;
    _isRefreshingAiCoreOnResume = true;
    try {
      final wasUnavailable = isAiCoreKnownUnavailable || !isAvailable || isError;
      await refreshModelInfo();
      if (_disposed) return;
      final bool isDownloadableOrDownloading =
          modelFeatureStatus == 'downloadable' ||
              modelFeatureStatus == 'downloading';
      if (wasUnavailable &&
          (hasAnySupportedModel || isAvailable || isDownloadableOrDownloading)) {
        lastAiCoreError = "";
        isError = false;
        _unavailableToastShown = false;
        if (modelDownloadLog.isNotEmpty &&
            modelDownloadLog.last["status"] == "Error") {
          modelDownloadLog.clear();
        }
        notifyListeners();
        if (firstLaunch || !isAvailable) {
          await checkEngine();
        }
      }
    } catch (_) {
    } finally {
      _isRefreshingAiCoreOnResume = false;
    }
  }

  /// Opens the platform image picker and stages the selected bytes for the
  /// next multimodal turn when the active backend supports vision.
  Future<void> pickImageAttachment() async {
    if (!isActiveBackendVisionAvailable) return;
    try {
      final Map<String, dynamic>? res =
          (!kIsWeb && defaultTargetPlatform == TargetPlatform.windows) ||
                  LlamaFfiBridge.instance.isSupportedPlatform
              ? await LlamaFfiBridge.instance.pickImageFile()
              : await gemini.pickImage();
      if (res != null && res['bytes'] is Uint8List) {
        pendingImageBytes = res['bytes'] as Uint8List;
        pendingImageName = res['name']?.toString() ?? 'image.jpg';
        notifyListeners();
      }
    } catch (e) {
      await log("vision", "error", "Failed to pick image: $e");
    }
  }

  /// Reads an image from the desktop clipboard and stages it for the next
  /// multimodal turn; returns `true` if an image was attached.
  Future<bool> pasteClipboardImageAttachment() async {
    if (!isActiveBackendVisionAvailable) return false;
    try {
      final res = await LlamaFfiBridge.instance.readClipboardImage();
      if (res != null && res['bytes'] is Uint8List) {
        pendingImageBytes = res['bytes'] as Uint8List;
        pendingImageName = res['name']?.toString() ?? 'clipboard_image.bmp';
        notifyListeners();
        return true;
      }
    } catch (e) {
      await log("vision", "error", "Failed to paste clipboard image: $e");
    }
    return false;
  }

  /// Clears any staged image attachment awaiting submission.
  void clearImageAttachment() {
    pendingImageBytes = null;
    pendingImageName = null;
    notifyListeners();
  }

  /// Smoothly scrolls the chat list to the latest message if attached.
  scrollChatlog(Duration speed) {
    if (!scroller.hasClients) return;
    scroller.animateTo(
      scroller.position.maxScrollExtent,
      duration: speed,
      curve: md.Curves.fastOutSlowIn,
    );
  }

  Future<void> startAnalytics() => logger.startAnalytics();
  Future<void> stopAnalytics() => logger.stopAnalytics();
  Future<void> log(String name, String type, String message, {bool sendRemote = false}) =>
      logger.log(name, type, message, sendRemote: sendRemote);

  @override
  List<({String id, String name, String description})>
      get enabledMcpMentionTargets => _mcpServers
          .where((s) => s.enabled && s.enabledTools.isNotEmpty)
          .map(
            (s) => (id: s.id, name: s.name, description: s.description),
          )
          .toList(growable: false);


  // --- Public static forwarding API (implementations in part files) ---
  static String buildInitialChatTitle(String message, {int maxChars = 48}) =>
      _buildInitialChatTitle(message, maxChars: maxChars);
  static String canonicalExtensionId(String raw) => _canonicalExtensionId(raw);
  static String canonicalToolExtensionId(M3xTool tool) =>
      _canonicalToolExtensionId(tool);
  static bool shouldAutoEnableUnsupportedDebugDemo({
    required bool isDebugMode,
    required bool isTestHost,
    required bool isAlreadyDemoMode,
    required bool hasExplicitDemoPreference,
    required bool isAvailable,
    required bool hasAnySupportedModel,
  }) =>
      _shouldAutoEnableUnsupportedDebugDemo(
        isDebugMode: isDebugMode,
        isTestHost: isTestHost,
        isAlreadyDemoMode: isAlreadyDemoMode,
        hasExplicitDemoPreference: hasExplicitDemoPreference,
        isAvailable: isAvailable,
        hasAnySupportedModel: hasAnySupportedModel,
      );
  static String formatNanoAuthor(Map? modelInfo) => _formatNanoAuthor(modelInfo);
  @visibleForTesting
  static String buildEffectiveMcpRequest({
    required String argRequest,
    required String userPrompt,
  }) =>
      _buildEffectiveMcpRequest(
        argRequest: argRequest,
        userPrompt: userPrompt,
      );
  @visibleForTesting
  static McpServerConfig resolveNamedMcpTarget({
    required McpServerConfig selectedServer,
    required String requestText,
    required List<McpServerConfig> availableServers,
  }) =>
      _resolveNamedMcpTarget(
        selectedServer: selectedServer,
        requestText: requestText,
        availableServers: availableServers,
      );
  static String stripLeadingEllipsis(String chunk) =>
      _stripLeadingEllipsis(chunk);
  static String stripLeadingSpeakerPrefix(String text) =>
      _stripLeadingSpeakerPrefix(text);
  @visibleForTesting
  static String scrubTrailingPartialMarkdown(String text) =>
      _scrubTrailingPartialMarkdown(text);
  static String stitchContinuation(String existing, String incoming) =>
      _stitchContinuation(existing, incoming);
  static ({String text, bool detected}) detectAndTrimStutterLoop(String text) =>
      _detectAndTrimStutterLoop(text);
  static bool hasToolCallMarker(String text) => _hasToolCallMarker(text);
  static bool isLikelyMidClauseCutoff(String text) =>
      _isLikelyMidClauseCutoff(text);
  static String trimTrailingIncompleteSentence(String text) =>
      _trimTrailingIncompleteSentence(text);

  // --- PaiosChatController forwarding API (implementations in part files) ---
  void _notify() => notifyListeners();
  void _notifyStreamTick() {
    if (_disposed) return;
    streamTick.value++;
  }
  @override
  Future<void> setDemoMode(bool enabled, {bool seedIfEmpty = true}) =>
      _setDemoModeImpl(enabled, seedIfEmpty: seedIfEmpty);
  @override
  Future<void> selectChat(String chatId) => _selectChatImpl(chatId);
  @override
  Future<void> toggleVoiceInput() => _toggleVoiceInputImpl();
  @override
  Future<void> stopVoiceInput() => _stopVoiceInputImpl();
  @override
  Future<void> cancelVoiceInput() => _cancelVoiceInputImpl();
  @override
  Future<void> speakMessage(String rawText, {int? messageIndex}) =>
      _speakMessageImpl(rawText, messageIndex: messageIndex);
  @override
  Future<void> stopSpeaking() => _stopSpeakingImpl();
  @override
  Future<void> checkEngine({bool isAutoRetry = false}) =>
      _checkEngineImpl(isAutoRetry: isAutoRetry);
  @override
  void startNewChat() => _startNewChatImpl();
  @override
  Future<void> cancelGeneration() {
    remoteApiService.cancelGeneration();
    return _cancelGenerationImpl();
  }
  @override
  Future<void> generateStream({
    bool isEmptyStreamRetry = false,
    bool isErrorRetry = false,
    int? retryHistoryBudget,
    int? retrySystemPromptBudget,
    bool submittedViaVoice = false,
    bool? enableThinkingOverride,
    String? promptOverride,
  }) =>
      _generateStreamImpl(
        isEmptyStreamRetry: isEmptyStreamRetry,
        isErrorRetry: isErrorRetry,
        retryHistoryBudget: retryHistoryBudget,
        retrySystemPromptBudget: retrySystemPromptBudget,
        submittedViaVoice: submittedViaVoice,
        enableThinkingOverride: enableThinkingOverride,
        promptOverride: promptOverride,
      );
  Future<void> _runBootStep(Future<void> Function() task, Duration timeout) async {
    try {
      await task().timeout(timeout);
    } catch (_) {}
  }

  /// Boots storage, repositories, active backend probing, tool registries,
  /// and background sync tasks with per-step timeouts so startup never hangs.
  Future<void> start() async {
    _registerLocalAiMethodCallHandler();
    PackageInfo? cachedPackageInfo;
    await Future.wait([
      _runBootStep(() => M3x.init(), const Duration(seconds: 3)),
      _runBootStep(() async {
        final info = await PackageInfo.fromPlatform();
        if (info.packageName.isNotEmpty) {
          _resolvedPackageName = info.packageName;
        }
        cachedPackageInfo = info;
      }, const Duration(seconds: 3)),
    ]);

    await _runBootStep(
      () => MigrationService.initiateMigration(),
      const Duration(seconds: 5),
    );

    unawaited(log("init", "info", "Starting the app engine"));
    unawaited(log("init", "info", "Starting the translations engine"));
    final String initialRawBaseUrl = config.rawGithubUrl('');
    final String cleanRawBase = initialRawBaseUrl.endsWith('/')
        ? initialRawBaseUrl.substring(0, initialRawBaseUrl.length - 1)
        : initialRawBaseUrl;

    dict = Dictionary(
      path: "assets/translations",
      url: cleanRawBase,
    );
    promptEngine = Prompt(ghUrl: config.githubRepoUrl);

    await Future.wait([
      _runBootStep(() => logger.initFromHive(), const Duration(seconds: 3)),
      _runBootStep(() => config.initFromHive(), const Duration(seconds: 3)),
      _runBootStep(
        () => _syncInternalModulePreferences(),
        const Duration(seconds: 3),
      ),
      _runBootStep(
        () => _loadMcpServersFromHive(),
        const Duration(seconds: 3),
      ),
      _runBootStep(() => docService.initialize(), const Duration(seconds: 3)),
      _runBootStep(
        () => dict.setup(
          log: logger.log,
          onUpdated: _onDictUpdated,
          deferInactiveLanguages: true,
        ),
        const Duration(seconds: 3),
      ),
      _runBootStep(
        () => promptData.initFromHive(cleanRawBase),
        const Duration(seconds: 3),
      ),
      _runBootStep(
        () => promptEngine.initialize(packageInfo: cachedPackageInfo),
        const Duration(seconds: 3),
      ),
      _runBootStep(
        () => resourceData.initFromHive(cleanRawBase),
        const Duration(seconds: 3),
      ),
      _runBootStep(
        () => introSlideData.initFromHive(cleanRawBase),
        const Duration(seconds: 3),
      ),
      _runBootStep(() => chatData.initFromHive(), const Duration(seconds: 3)),
    ]);
    logger.verboseToLogcat = config.verboseDebugLogging;
    _frameJankMonitor.setEnabled(config.verboseDebugLogging);
    _chatDataInitialized = true;
    if (_pendingIncomingAssistantChats.isNotEmpty) {
      final queued = List<Map<String, dynamic>>.from(
        _pendingIncomingAssistantChats,
      );
      _pendingIncomingAssistantChats.clear();
      for (final payload in queued) {
        await _handleIncomingAssistantChat(payload);
      }
    }

    final String resolvedRawBase = config.rawGithubUrl('');
    final String cleanResolvedRawBase = resolvedRawBase.endsWith('/')
        ? resolvedRawBase.substring(0, resolvedRawBase.length - 1)
        : resolvedRawBase;
    dict.url = cleanResolvedRawBase;
    promptEngine.ghUrl = config.githubRepoUrl;

    if (Hive.isBoxOpen('paios_storage')) {
      final box = Hive.box('paios_storage');
      if (box.containsKey('demo_mode_enabled')) {
        _demoModeEnabled = box.get('demo_mode_enabled') == true;
      } else {
        _demoModeEnabled = shouldAutoEnableDemoMode;
      }
      final rawRamReserve = box.get('llama_ram_reserve_mb', defaultValue: 1536);
      config.llamaRamReserveMb = (rawRamReserve is int
              ? rawRamReserve
              : int.tryParse(rawRamReserve?.toString() ?? '') ?? 1536)
          .clamp(0, 4096);
    } else {
      _demoModeEnabled = shouldAutoEnableDemoMode;
    }

    if (isDemoMode) {
      await _runBootStep(() => _seedDemoChatsIfNeeded(), const Duration(seconds: 3));
      if (isDesktopPlatform && !kDemoShowIntro && config.firstLaunch) {
        config.firstLaunch = false;
        if (Hive.isBoxOpen('paios_storage')) {
          await Hive.box('paios_storage').put('firstLaunch', false);
        }
      } else if (isDesktopPlatform && kDemoShowIntro) {
        config.firstLaunch = true;
      }
    }

    if (_isAndroidPlatform &&
        !isLlamaBackend &&
        !isRemoteApiBackend &&
        !_demoModeEnabled) {
      _isInitialAiCoreProbing = true;
    }

    if (isRemoteApiBackend && isRemoteApiReady) {
      _demoModeEnabled = false;
      _isInitialAiCoreProbing = false;
      isAvailable = true;
      isInitialized = true;
      isError = false;
    } else {
      unawaited(log("init", "info", "Checking Gemini Nano status"));
      await _runBootStep(() => checkEngine(), const Duration(seconds: 3));
    }

    unawaited(
      log(
        "init",
        "info",
        "Firebase analytics: ${analytics ? "Enabled" : "Disabled"}",
      ),
    );
    unawaited(
      log(
        "init",
        "info",
        "Add DateTime to prompt: ${addCurrentTimeToRequests ? "Enabled" : "Disabled"}",
      ),
    );
    unawaited(
      log(
        "init",
        "info",
        "Add app locale to prompt: ${shareLocale ? "Enabled" : "Disabled"}",
      ),
    );
    unawaited(
      log(
        "init",
        "info",
        "Retry on error: ${errorRetry ? "Enabled" : "Disabled"}",
      ),
    );
    unawaited(
      log(
        "init",
        "info",
        "Ignore instructions: ${ignoreInstructions ? "Enabled" : "Disabled"}",
      ),
    );

    meshClient.enabled = config.enableMesh;
    await _runBootStep(() => _registerLocalTools(), const Duration(seconds: 3));
    await _runBootStep(
      () => _initLocalServerFromHive(),
      const Duration(seconds: 3),
    );

    appStarted = true;
    final String? pendingBubbleChatId = _pendingBubbleChatId;
    _pendingBubbleChatId = null;
    if (_isBubbleMode &&
        pendingBubbleChatId != null &&
        chats.containsKey(pendingBubbleChatId)) {
      await selectChat(pendingBubbleChatId);
    } else {
      notifyListeners();
    }
    unawaited(log("init", "info", "App initiation complete"));

    unawaited(syncActivePersonaToNative());
    unawaited(refreshSpeechAvailability());
    unawaited(chatData.cleanupOrphanedChatImages());
    unawaited(() async {
      await llamaService.refreshStatus();
      if (!_disposed &&
          isLlamaBackend &&
          llamaModelPath.isNotEmpty &&
          !llamaService.isModelLoaded) {
        final loaded = await llamaService.loadModel(
          llamaModelPath,
          nCtx: llamaContextSize,
          useNpu: llamaUseNpu,
          useGpu: llamaUseGpu && !llamaUseNpu,
          kvCacheType: llamaKvCacheType,
          gpuLayerPercent: llamaGpuLayerPercent,
          nThreads: llamaThreads,
        );
        if (loaded && !_disposed) {
          await _exitDemoModeForLocalGguf();
          if (modelInfo['status']?.toString().toLowerCase() == 'unavailable') {
            modelInfo = {};
          }
          _isInitialAiCoreProbing = false;
          isAvailable = true;
          isInitialized = true;
          isError = false;
          notifyListeners();
        }
      }
    }());

    if (_isAndroidPlatform) {
      _registerLocalAiMethodCallHandler();
      try {
        final initialAssistant = await gemini
            .getInitialAssistantChat()
            .timeout(const Duration(seconds: 2));
        if (initialAssistant != null) {
          await _handleIncomingAssistantChat(initialAssistant);
        }
      } catch (_) {}
    }
    try {
      await _checkPendingAssistantChatsFromPrefs()
          .timeout(const Duration(seconds: 2));
    } catch (_) {}
    flushPendingAssistantChatNavigation();

    if (config.enableMesh) {
      unawaited(ensureMeshToolsDiscovered());
    } else {
      unawaited(log("init", "info", "Agentic Mesh disabled by user configuration"));
    }

    // Post-launch background documentation synchronization (Tier 3 SWR on each launch)
    unawaited(docService.syncRemoteDocs());
  }

  /// Clean up resources
  @override
  void dispose() {
    _disposed = true;
    _streamGenerationId++;
    _initToken++;
    if (_foregroundWaiters.isNotEmpty) {
      final waiters = List<Completer<bool>>.from(_foregroundWaiters);
      _foregroundWaiters.clear();
      for (final waiter in waiters) {
        if (!waiter.isCompleted) {
          waiter.complete(false);
        }
      }
    }
    prompt.dispose();
    instructions.dispose();
    streamTick.dispose();
    _statusSubscription?.cancel();
    _speechSubscription?.cancel();
    _demoSubscription?.cancel();
    _passthroughSubscription?.cancel();
    _aiSubscription?.cancel(); // Cancel stream
    unawaited(_localAiServer.stop());
    unawaited(llamaService.setServerKeepAlive(false));
    _mcpClient.dispose();
    _frameJankMonitor.dispose();
    llamaService.removeListener(_onLlamaServiceUpdated);
    llamaService.dispose();
    remoteApiService.removeListener(_onRemoteApiServiceUpdated);
    remoteApiService.dispose();
    unawaited(gemini.dispose()); // Tell native code to clean up
    super.dispose();
  }
}
