import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:http/http.dart' as http;
import 'package:geminilocal/controllers/paios_chat_controller.dart';
import 'package:geminilocal/parts/translator.dart';
import 'package:geminilocal/services/web_token_storage.dart';
import 'package:geminilocal/utils/think_tag_parser.dart';
import 'web_image_picker_stub.dart'
    if (dart.library.js_interop) 'web_image_picker_web.dart';
import 'web_stream_client_stub.dart'
    if (dart.library.js_interop) 'web_stream_client_web.dart';

part 'remote/remote_pairing_client.dart';
part 'remote/remote_config_sync.dart';
part 'remote/remote_chats_client.dart';
part 'remote/remote_sse_client.dart';
part 'remote/remote_stream_runner.dart';

/// Web-safe remote implementation of [PaiosChatController] that connects to a
/// PAIOS host's embedded HTTP/SSE server (`PaiosLocalAiServer`).
///
/// Strictly free of `dart:io`, `engine.dart`, and `hive` imports so it compiles
/// cleanly to Flutter Web.
class RemotePaiosController extends ChangeNotifier
    implements PaiosChatController {
  static const Map<String, String> _clientHeaders = <String, String>{
    'X-PAIOS-Client': 'PAIOS Web UI',
  };

  late final String _remoteBaseUrl;
  String? _apiToken;
  final Dictionary _dict = Dictionary(
    path: 'assets/translations',
    url: '',
  );

  final TextEditingController _prompt = TextEditingController();
  final ScrollController _scroller = ScrollController();

  final Map<String, Map<String, dynamic>> _chats =
      <String, Map<String, dynamic>>{};
  List<dynamic> _context = <dynamic>[];
  int _contextSize = 0;
  String _currentChat = '0';

  Map<String, dynamic> _modelInfo = <String, dynamic>{};
  String _assistantAuthorLabel = 'PAIOS';
  String _status = 'loading';
  bool _isAiCoreAvailable = true;
  bool _isDemoMode = false;
  bool _isError = false;
  bool _isGenerating = false;
  bool _isLoading = false;
  bool _isRemoteDisconnected = false;

  String _lastPrompt = '';
  String _responseText = '';
  String _currentThoughtChunk = '';
  String _rawStreamContentBuffer = '';
  String _explicitReasoningBuffer = '';
  int? _responseGenerationTimeMs;
  int? _responseTokenCount;
  int _cumulativeGenerationMs = 0;
  int _cumulativeTokenCount = 0;
  DateTime? _streamingMessageTime;
  DateTime? _streamingUserMessageTime;

  Uint8List? _pendingImageBytes;
  String? _pendingImageName;

  // Theme & config sync state
  ColorScheme? remoteLightScheme;
  ColorScheme? remoteDarkScheme;
  ThemeMode remoteThemeMode = ThemeMode.dark;
  bool _hasUserToggledTheme = false;
  bool _hasSyncedInitialBrightness = false;
  String _lastThemeSignature = '';
  bool _isPhoneBackgrounded = false;
  bool _downsampleImages = true;
  bool _enableThinking = false;
  bool _thinkingAvailable = false;
  bool _showLiveThoughts = true;
  bool _showPerformanceStats = false;
  String _inferenceBackend = 'aicore';
  String _activeModelName = '';
  String? _llamaModelName;
  bool _llamaModelLoaded = false;
  bool _remoteApiReady = false;
  bool? _configSupportsVision;
  bool? _configSupportsThinking;
  bool? _configAiCoreAvailable;
  List<Map<String, dynamic>> _availableModels = const <Map<String, dynamic>>[];
  bool _isFetchingModels = false;
  bool _isSwitchingModelConfig = false;
  List<({String id, String name, String description})>
      _enabledMcpMentionTargets = const [];

  bool get isPhoneBackgrounded => _isPhoneBackgrounded;
  bool get enableThinking => _enableThinking;
  bool get thinkingAvailable => _thinkingAvailable;
  bool get showLiveThoughts => _showLiveThoughts;
  String get inferenceBackend => _inferenceBackend;
  String? get llamaModelName => _llamaModelName;
  List<Map<String, dynamic>> get availableModels => _availableModels;
  bool get isFetchingModels => _isFetchingModels;

  // Pairing & authentication state
  bool _requiresPairing = false;
  bool _isPairingPending = false;
  String? _pairingCode;
  String? _pairingRequestId;
  int? _pairingExpiresInSec;
  String? _pairingError;
  bool _isSubmittingManualToken = false;
  Timer? _pairingPollTimer;
  bool _isPairingPollInFlight = false;

  bool get requiresPairing => _requiresPairing;
  bool get isPairingPending => _isPairingPending;
  String? get pairingCode => _pairingCode;
  String? get pairingRequestId => _pairingRequestId;
  int? get pairingExpiresInSec => _pairingExpiresInSec;
  String? get pairingError => _pairingError;
  bool get isSubmittingManualToken => _isSubmittingManualToken;

  // Networking & sync lifecycle
  bool _isDisposed = false;
  bool _isHealthPollInFlight = false;
  bool _isChatsPollInFlight = false;
  bool _isSyncingActiveChat = false;
  String? _pendingSilentRefreshChatId;
  int _consecutiveHealthFailures = 0;
  bool _sseConnected = false;
  int _sseConnectionGen = 0;

  Timer? _heartbeatTimer;
  Timer? _sseReconnectTimer;
  StreamHttpResponse? _activeStreamResponse;
  int _activeStreamGen = 0;
  StreamHttpResponse? _sseResponse;
  StreamSubscription<String>? _sseSubscription;

  RemotePaiosController({
    String? baseUrlOverride,
    String? apiTokenOverride,
  }) {
    _remoteBaseUrl = baseUrlOverride != null && baseUrlOverride.trim().isNotEmpty
        ? _normalizeBaseUrl(baseUrlOverride)
        : _detectBaseUrl();
    final explicitToken = apiTokenOverride?.trim();
    _apiToken = (explicitToken != null && explicitToken.isNotEmpty)
        ? explicitToken
        : _detectApiToken();
  }

  String? get apiToken => _apiToken;

  /// Updates the in-memory Bearer token used for host API requests.
  void setApiToken(String? token) {
    final trimmed = token?.trim();
    _apiToken = (trimmed != null && trimmed.isNotEmpty) ? trimmed : null;
  }

  Map<String, String> get _requestHeaders => <String, String>{
        ..._clientHeaders,
        if (_apiToken != null && _apiToken!.isNotEmpty)
          'Authorization': 'Bearer $_apiToken',
      };

  static String? _detectApiToken() {
    try {
      final token = Uri.base.queryParameters['token']?.trim();
      if (token != null && token.isNotEmpty) {
        return token;
      }
    } catch (_) {}
    return readStoredWebToken();
  }

  static String _detectBaseUrl() {
    try {
      final base = Uri.base;
      if (base.scheme == 'file') {
        return 'http://127.0.0.1:11435';
      }
      if (base.hasScheme && base.host.isNotEmpty) {
        return _normalizeBaseUrl(base.origin);
      }
    } catch (_) {}
    return 'http://127.0.0.1:11435';
  }

  static String _normalizeBaseUrl(String raw) {
    var cleaned = raw.trim();
    if (cleaned.isEmpty) return 'http://127.0.0.1:11435';
    if (!cleaned.startsWith('http://') && !cleaned.startsWith('https://')) {
      cleaned = 'http://$cleaned';
    }
    return cleaned.replaceAll(RegExp(r'/+$'), '');
  }

  /// Initializes bundled translations, performs initial health/theme/chats sync,
  /// opens the persistent SSE listener, and starts the 5s health heartbeat.
  Future<void> init() async {
    await _dict.setup(
      deferInactiveLanguages: true,
      onUpdated: _safeNotify,
    );
    _safeNotify();

    await _fetchHealth();

    if (!_requiresPairing) {
      await Future.wait<void>(<Future<void>>[
        _fetchConfig(),
        fetchChats(),
      ]);
    }

    if (!_requiresPairing) {
      unawaited(_connectSseEvents());
    }

    _heartbeatTimer?.cancel();
    _heartbeatTimer = Timer.periodic(
      const Duration(seconds: 5),
      (_) => _onHeartbeatTick(),
    );
  }

  void _safeNotify() {
    if (!_isDisposed) {
      notifyListeners();
    }
  }

  void _onHeartbeatTick() {
    if (_isDisposed) return;
    unawaited(_fetchHealth(isHeartbeat: true));
    if (!_requiresPairing && !_sseConnected && !_isGenerating) {
      unawaited(fetchChats());
    }
  }

  /// Toggles light/dark theme mode locally and disables host-brightness overrides.
  void toggleThemeMode() {
    _hasUserToggledTheme = true;
    remoteThemeMode =
        remoteThemeMode == ThemeMode.dark ? ThemeMode.light : ThemeMode.dark;
    _safeNotify();
  }

  // ---------------------------------------------------------------------------
  // Delegated Domain Operations
  // ---------------------------------------------------------------------------

  /// Initiates a 6-digit pairing request with the host and polls until approved.
  Future<void> requestPairing({String? deviceName}) =>
      _requestPairingImpl(deviceName: deviceName);

  /// Validates and persists a manually entered host API token.
  Future<void> submitManualToken(String token) =>
      _submitManualTokenImpl(token);

  /// Fetches the list of selectable models exposed by the host `/v1/models` endpoint.
  Future<void> fetchModels() => _fetchModelsImpl();

  /// Updates the host's thinking-mode preference via `/v1/config`.
  Future<void> setRemoteEnableThinking(bool enabled) =>
      _setRemoteEnableThinkingImpl(enabled);

  /// Requests the host to switch its active backend/model to `modelId`.
  Future<void> selectRemoteModel(String modelId, {String? ownedBy}) =>
      _selectRemoteModelImpl(modelId, ownedBy: ownedBy);

  /// Fetches the host's chat summaries and syncs the active chat's history.
  Future<void> fetchChats() => _fetchChatsImpl();

  @override
  Future<void> checkEngine({bool isAutoRetry = false}) async {
    await _fetchHealth();
  }

  @override
  Future<void> reconnectRemote() => _reconnectRemoteImpl();

  @override
  Future<void> selectChat(String chatId) => _selectChatImpl(chatId);

  @override
  void startNewChat() => _startNewChatImpl();

  @override
  Future<void> generateStream() => _generateStreamImpl();

  @override
  Future<void> cancelGeneration() => _cancelGenerationImpl();

  // ---------------------------------------------------------------------------
  // PaiosChatController getters & setters
  // ---------------------------------------------------------------------------

  @override
  PaiosBackendState get backendState => _buildBackendState();

  @override
  bool get isBackendReady => backendState.isReady;

  @override
  bool get supportsImageAttachment => backendState.supportsVision;

  @override
  String get activeModelName => backendState.activeModelName;

  @override
  String get assistantAuthorLabel => _assistantAuthorLabel;

  @override
  String? get lastImagePath => null;

  @override
  Map get chats => _chats;

  @override
  List get context => _context;

  @override
  set context(List value) {
    _context = List<dynamic>.from(value);
    _safeNotify();
  }

  @override
  int get contextSize => _contextSize;

  @override
  set contextSize(int value) {
    _contextSize = value;
  }

  @override
  int get cumulativeGenerationMs => _cumulativeGenerationMs;

  @override
  int get cumulativeTokenCount => _cumulativeTokenCount;

  @override
  String get currentChat => _currentChat;

  @override
  set currentChat(String value) {
    if (_currentChat == value) return;
    _currentChat = value;
    _safeNotify();
  }

  @override
  String get currentThoughtChunk => _currentThoughtChunk;

  @override
  Dictionary get dict => _dict;

  @override
  bool get downsampleImages => _downsampleImages;

  @override
  List<({String id, String name, String description})>
      get enabledMcpMentionTargets => _enabledMcpMentionTargets;

  @override
  bool get isAiCoreAvailable => _isAiCoreAvailable;

  @override
  bool get isContinuing => false;

  @override
  bool get isDemoMode => _isDemoMode;

  @override
  bool get isError => _isError;

  @override
  bool get isGenerating => _isGenerating;

  @override
  bool get isLoading => _isLoading;

  @override
  set isLoading(bool value) {
    if (_isLoading == value) return;
    _isLoading = value;
    _safeNotify();
  }

  @override
  bool get isSpeechAvailable => false;

  @override
  bool get isSwitchingModelConfig => _isSwitchingModelConfig;

  @override
  bool get isVoiceListening => false;

  @override
  bool get isVoiceSpeaking => false;

  @override
  String get lastPrompt => _lastPrompt;

  @override
  List get modelDownloadLog => const <dynamic>[];

  @override
  Map get modelInfo => _modelInfo;

  @override
  Uint8List? get pendingImageBytes => _pendingImageBytes;

  @override
  set pendingImageBytes(Uint8List? value) {
    _pendingImageBytes = value;
    _safeNotify();
  }

  @override
  String? get pendingImageName => _pendingImageName;

  @override
  set pendingImageName(String? value) {
    _pendingImageName = value;
    _safeNotify();
  }

  @override
  TextEditingController get prompt => _prompt;

  @override
  int? get responseGenerationTimeMs => _responseGenerationTimeMs;

  @override
  int? get responseTokenCount => _responseTokenCount;

  @override
  String get responseText => _responseText;

  @override
  ScrollController get scroller => _scroller;

  @override
  bool get showPerformanceStats => _showPerformanceStats;

  @override
  int? get speakingMessageIndex => null;

  @override
  String get status => _status;

  @override
  DateTime? get streamingMessageTime => _streamingMessageTime;

  @override
  DateTime? get streamingUserMessageTime => _streamingUserMessageTime;

  @override
  double get voiceRmsDb => 0.0;

  @override
  bool get isRemoteDisconnected => _isRemoteDisconnected;

  @override
  String? get remoteBaseUrl => _remoteBaseUrl;

  // ---------------------------------------------------------------------------
  // Scrolling
  // ---------------------------------------------------------------------------

  @override
  Future<void> scrollChatlog(Duration speed) async {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (_isDisposed || !_scroller.hasClients) return;
      final maxExtent = _scroller.position.maxScrollExtent;
      if (speed <= Duration.zero) {
        _scroller.jumpTo(maxExtent);
      } else {
        _scroller.animateTo(
          maxExtent,
          duration: speed,
          curve: Curves.easeOut,
        );
      }
    });
  }

  // ---------------------------------------------------------------------------
  // Web-safe no-op implementations for native-only features
  // ---------------------------------------------------------------------------

  @override
  Future<void> cancelVoiceInput() async {}

  @override
  void clearImageAttachment() {
    _pendingImageBytes = null;
    _pendingImageName = null;
    _safeNotify();
  }

  @override
  Future<void> pickImageAttachment() async {
    final picked = await pickWebImage();
    if (picked == null || _isDisposed) return;
    _pendingImageBytes = picked.bytes;
    _pendingImageName = picked.name;
    _safeNotify();
  }

  @override
  Future<void> setDemoMode(bool enabled, {bool seedIfEmpty = true}) async {}

  @override
  Future<void> speakMessage(String rawText, {int? messageIndex}) async {}

  @override
  Future<void> stopSpeaking() async {}

  @override
  Future<void> stopVoiceInput() async {}

  @override
  Future<void> toggleVoiceInput() async {}

  // ---------------------------------------------------------------------------
  // Disposal
  // ---------------------------------------------------------------------------

  @override
  void dispose() {
    _isDisposed = true;
    _stopPairingPoll();
    _sseConnectionGen++;
    _activeStreamGen++;
    _heartbeatTimer?.cancel();
    _heartbeatTimer = null;
    _sseReconnectTimer?.cancel();
    _sseReconnectTimer = null;
    unawaited(_sseSubscription?.cancel());
    _sseSubscription = null;
    _sseResponse?.abort();
    _sseResponse = null;
    _sseConnected = false;
    _activeStreamResponse?.abort();
    _activeStreamResponse = null;
    _prompt.dispose();
    _scroller.dispose();
    super.dispose();
  }
}
