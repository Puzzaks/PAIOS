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

  // ---------------------------------------------------------------------------
  // Session Pairing & Authentication
  // ---------------------------------------------------------------------------

  void _stopPairingPoll() {
    _pairingPollTimer?.cancel();
    _pairingPollTimer = null;
    _isPairingPollInFlight = false;
  }

  void _handleUnauthorized() {
    _apiToken = null;
    clearStoredWebToken();
    _sseConnectionGen++;
    _sseReconnectTimer?.cancel();
    _sseReconnectTimer = null;
    unawaited(_sseSubscription?.cancel());
    _sseSubscription = null;
    _sseResponse?.abort();
    _sseResponse = null;
    _sseConnected = false;
    if (!_requiresPairing) {
      _requiresPairing = true;
    }
    _safeNotify();
  }

  /// Requests a 6-digit pairing code from the PAIOS host
  /// (`POST /paios/v1/pair/request`) and polls `GET /paios/v1/pair/status/<id>`
  /// until the user approves, denies, or the request expires.
  Future<void> requestPairing({String? deviceName}) async {
    if (_isDisposed) return;
    _stopPairingPoll();
    _isPairingPending = true;
    _pairingError = null;
    _pairingCode = null;
    _pairingRequestId = null;
    _pairingExpiresInSec = null;
    _safeNotify();

    final trimmedLabel = deviceName?.trim() ?? '';
    try {
      final resp = await http
          .post(
            Uri.parse('$_remoteBaseUrl/paios/v1/pair/request'),
            headers: <String, String>{
              ..._clientHeaders,
              'Content-Type': 'application/json',
            },
            body: jsonEncode(<String, dynamic>{
              'label': trimmedLabel.isNotEmpty ? trimmedLabel : 'PAIOS Web UI',
            }),
          )
          .timeout(const Duration(seconds: 8));

      if (_isDisposed) return;
      if (resp.statusCode >= 200 && resp.statusCode < 300) {
        final decoded = jsonDecode(resp.body);
        if (decoded is Map) {
          final requestId = decoded['request_id']?.toString().trim() ?? '';
          final code = decoded['code']?.toString().trim() ?? '';
          final expires = (decoded['expires_in_seconds'] as num?)?.toInt();
          if (requestId.isNotEmpty && code.isNotEmpty) {
            _pairingRequestId = requestId;
            _pairingCode = code;
            _pairingExpiresInSec = expires;
            _pairingError = null;
            _safeNotify();

            _pairingPollTimer = Timer.periodic(
              const Duration(milliseconds: 1500),
              (_) => unawaited(_pollPairingStatus()),
            );
            return;
          }
        }
        _isPairingPending = false;
        _pairingError = 'Unexpected pairing response from host.';
        _safeNotify();
      } else {
        _isPairingPending = false;
        _pairingError = 'Failed to request pairing code (HTTP ${resp.statusCode}).';
        _safeNotify();
      }
    } catch (_) {
      if (_isDisposed) return;
      _isPairingPending = false;
      _pairingError = 'Could not reach PAIOS host to start pairing.';
      _safeNotify();
    }
  }

  Future<void> _pollPairingStatus() async {
    if (_isDisposed ||
        !_isPairingPending ||
        _pairingRequestId == null ||
        _isPairingPollInFlight) {
      return;
    }
    _isPairingPollInFlight = true;
    final currentRequestId = _pairingRequestId!;
    try {
      final resp = await http
          .get(
            Uri.parse(
              '$_remoteBaseUrl/paios/v1/pair/status/${Uri.encodeComponent(currentRequestId)}',
            ),
            headers: _clientHeaders,
          )
          .timeout(const Duration(seconds: 5));

      if (_isDisposed || _pairingRequestId != currentRequestId) return;

      if (resp.statusCode == 404) {
        _stopPairingPoll();
        _isPairingPending = false;
        _pairingCode = null;
        _pairingRequestId = null;
        _pairingExpiresInSec = null;
        _pairingError = 'Pairing request expired. Please request a new code.';
        _safeNotify();
        return;
      }

      if (resp.statusCode >= 200 && resp.statusCode < 300) {
        final decoded = jsonDecode(resp.body);
        if (decoded is! Map) return;
        final status = decoded['status']?.toString().trim().toLowerCase() ?? '';
        if (status == 'pending') {
          final remaining = (decoded['expires_in_seconds'] as num?)?.toInt();
          if (remaining != null && remaining != _pairingExpiresInSec) {
            _pairingExpiresInSec = remaining;
            _safeNotify();
          }
          return;
        }

        if (status == 'approved') {
          _stopPairingPoll();
          final token = decoded['token']?.toString().trim() ?? '';
          if (token.isEmpty) {
            _isPairingPending = false;
            _pairingCode = null;
            _pairingRequestId = null;
            _pairingExpiresInSec = null;
            _pairingError =
                'Pairing was approved, but no session token was returned. Please retry.';
            _safeNotify();
            return;
          }

          saveStoredWebToken(token);
          _apiToken = token;
          _requiresPairing = false;
          _isPairingPending = false;
          _pairingCode = null;
          _pairingRequestId = null;
          _pairingExpiresInSec = null;
          _pairingError = null;
          _safeNotify();

          await Future.wait<void>(<Future<void>>[
            _fetchConfig(),
            _fetchHealth(),
            fetchChats(),
          ]);
          if (!_requiresPairing && !_isDisposed) {
            unawaited(_connectSseEvents());
          }
          return;
        }

        if (status == 'denied' || status == 'expired') {
          _stopPairingPoll();
          _isPairingPending = false;
          _pairingCode = null;
          _pairingRequestId = null;
          _pairingExpiresInSec = null;
          _pairingError = status == 'denied'
              ? 'Pairing request was denied on the host device.'
              : 'Pairing request expired. Please request a new code.';
          _safeNotify();
        }
      }
    } catch (_) {
      // Transient network hiccup; next poll tick will retry.
    } finally {
      _isPairingPollInFlight = false;
    }
  }

  /// Validates and stores a manually pasted Bearer token against the host.
  Future<void> submitManualToken(String token) async {
    if (_isDisposed || _isSubmittingManualToken) return;
    final trimmed = token.trim();
    if (trimmed.isEmpty) {
      _pairingError = 'Please enter a valid Bearer token.';
      _safeNotify();
      return;
    }

    _isSubmittingManualToken = true;
    _pairingError = null;
    _safeNotify();

    try {
      final resp = await http
          .get(
            Uri.parse('$_remoteBaseUrl/paios/v1/config'),
            headers: <String, String>{
              ..._clientHeaders,
              'Authorization': 'Bearer $trimmed',
            },
          )
          .timeout(const Duration(seconds: 6));

      if (_isDisposed) return;

      if (resp.statusCode >= 200 && resp.statusCode < 300) {
        _stopPairingPoll();
        saveStoredWebToken(trimmed);
        _apiToken = trimmed;
        _requiresPairing = false;
        _isPairingPending = false;
        _pairingCode = null;
        _pairingRequestId = null;
        _pairingExpiresInSec = null;
        _pairingError = null;
        _isSubmittingManualToken = false;
        _safeNotify();

        await Future.wait<void>(<Future<void>>[
          _fetchConfig(),
          _fetchHealth(),
          fetchChats(),
        ]);
        if (!_requiresPairing && !_isDisposed) {
          unawaited(_connectSseEvents());
        }
      } else if (resp.statusCode == 401) {
        _isSubmittingManualToken = false;
        _pairingError = 'Invalid or revoked Bearer token.';
        _safeNotify();
      } else {
        _isSubmittingManualToken = false;
        _pairingError = 'Could not verify token (HTTP ${resp.statusCode}).';
        _safeNotify();
      }
    } catch (_) {
      if (_isDisposed) return;
      _isSubmittingManualToken = false;
      _pairingError = 'Could not reach PAIOS host to verify token.';
      _safeNotify();
    }
  }

  void toggleThemeMode() {
    _hasUserToggledTheme = true;
    remoteThemeMode =
        remoteThemeMode == ThemeMode.dark ? ThemeMode.light : ThemeMode.dark;
    _safeNotify();
  }

  // ---------------------------------------------------------------------------
  // PaiosChatController getters & setters
  // ---------------------------------------------------------------------------

  @override
  PaiosBackendState get backendState {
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
  // Theme Sync
  // ---------------------------------------------------------------------------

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
  Future<void> fetchModels() async {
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
  Future<void> setRemoteEnableThinking(bool enabled) async {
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
  Future<void> selectRemoteModel(String modelId, {String? ownedBy}) async {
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

  // ---------------------------------------------------------------------------
  // Health & Heartbeat
  // ---------------------------------------------------------------------------

  String _extractModelName(Map<String, dynamic> map) {
    final activeModelName = map['activeModelName'];
    if (activeModelName is String && activeModelName.trim().isNotEmpty) {
      return activeModelName.trim();
    }

    final rawModelInfo = map['modelInfo'];
    if (rawModelInfo is Map) {
      final candidate = rawModelInfo['version'] ??
          rawModelInfo['name'] ??
          rawModelInfo['variant'] ??
          rawModelInfo['model'] ??
          rawModelInfo['status'];
      if (candidate != null && candidate.toString().trim().isNotEmpty) {
        return candidate.toString().trim();
      }
    } else if (rawModelInfo is String && rawModelInfo.trim().isNotEmpty) {
      return rawModelInfo.trim();
    }

    final fallback = map['model'] ?? map['activeModel'];
    if (fallback is String && fallback.trim().isNotEmpty) {
      return fallback.trim();
    }
    return '';
  }

  Future<void> _fetchHealth({bool isHeartbeat = false}) async {
    if (isHeartbeat && _isHealthPollInFlight) return;
    _isHealthPollInFlight = true;
    try {
      final resp = await http
          .get(
            Uri.parse('$_remoteBaseUrl/health'),
            headers: _requestHeaders,
          )
          .timeout(const Duration(seconds: 4));
      if (resp.statusCode >= 200 && resp.statusCode < 300) {
        final decoded = jsonDecode(resp.body);
        if (decoded is Map) {
          final map = Map<String, dynamic>.from(decoded);
          final online = map['running'] == true || map['ok'] == true;
          final activeModelName = _extractModelName(map);
          final isDemo = map['isDemoMode'] == true;
          final requireAuth = map['requireAuth'] == true;

          final wasDisconnected = _isRemoteDisconnected;
          final wasRequiresPairing = _requiresPairing;
          _consecutiveHealthFailures = 0;
          _isRemoteDisconnected = false;
          _isDemoMode = isDemo;
          _isAiCoreAvailable = online;
          if (requireAuth && (_apiToken == null || _apiToken!.isEmpty)) {
            _requiresPairing = true;
          } else if (!requireAuth && _requiresPairing) {
            _stopPairingPoll();
            _requiresPairing = false;
            _isPairingPending = false;
            _pairingCode = null;
            _pairingRequestId = null;
            _pairingExpiresInSec = null;
            _pairingError = null;
          }
          if (!online) {
            _status = 'unavailable';
          } else if (!isHeartbeat) {
            _isError = false;
            _status = 'available';
          } else if (!_isError && !_isGenerating) {
            _status = 'available';
          }
          if (activeModelName.isNotEmpty) {
            _activeModelName = activeModelName;
            _assistantAuthorLabel = activeModelName;
          }
          if (map['llamaModelLoaded'] is bool) {
            _llamaModelLoaded = map['llamaModelLoaded'] as bool;
          }
          _modelInfo = <String, dynamic>{
            'available': online,
            'status': online ? 'available' : 'unavailable',
            'version': activeModelName.isNotEmpty ? activeModelName : 'PAIOS',
            'isDemoMode': isDemo,
          };
          _safeNotify();

          if (((wasDisconnected && online) ||
                  (wasRequiresPairing && !_requiresPairing)) &&
              !_requiresPairing) {
            unawaited(_fetchConfig());
            unawaited(fetchChats());
            if (_currentChat != '0' && !_isGenerating) {
              unawaited(_refreshActiveChatSilently(_currentChat));
            }
            if (!_sseConnected) {
              unawaited(_connectSseEvents());
            }
          }
          return;
        }
      }
    } catch (_) {
      // Handled below via failure counter.
    } finally {
      _isHealthPollInFlight = false;
    }

    _consecutiveHealthFailures += 1;
    if (_consecutiveHealthFailures >= 2) {
      _isRemoteDisconnected = true;
      _isAiCoreAvailable = false;
      _status = 'unavailable';
      _safeNotify();
    }
  }

  @override
  Future<void> checkEngine({bool isAutoRetry = false}) async {
    await _fetchHealth();
  }

  @override
  Future<void> reconnectRemote() async {
    _consecutiveHealthFailures = 0;
    await _fetchHealth();
    if (_requiresPairing) return;
    await Future.wait<void>(<Future<void>>[
      _fetchConfig(),
      fetchChats(),
    ]);
    if (_requiresPairing) return;
    if (_currentChat != '0' && !_isGenerating) {
      unawaited(_refreshActiveChatSilently(_currentChat));
    }
    if (!_sseConnected) {
      unawaited(_connectSseEvents());
    }
  }

  // ---------------------------------------------------------------------------
  // Chat List & Selection
  // ---------------------------------------------------------------------------

  Future<void> fetchChats() async {
    if (_isChatsPollInFlight) return;
    _isChatsPollInFlight = true;
    try {
      final resp = await http
          .get(
            Uri.parse('$_remoteBaseUrl/paios/v1/chats'),
            headers: _requestHeaders,
          )
          .timeout(const Duration(seconds: 8));
      if (resp.statusCode == 401) {
        _handleUnauthorized();
        return;
      }
      if (resp.statusCode >= 200 && resp.statusCode < 300) {
        final decoded = jsonDecode(resp.body);
        dynamic rawList;
        if (decoded is List) {
          rawList = decoded;
        } else if (decoded is Map) {
          rawList = decoded['chats'] ?? decoded['data'] ?? decoded['items'];
        }
        if (rawList is List) {
          final updatedMap = <String, Map<String, dynamic>>{};
          for (final entry in rawList) {
            if (entry is! Map) continue;
            final map = Map<String, dynamic>.from(entry);
            final id = (map['id'] ?? map['key'] ?? map['chatKey'] ?? '')
                .toString()
                .trim();
            if (id.isEmpty || id == '0' || id == 'testing') continue;

            final rawName =
                (map['name'] ?? map['title'] ?? 'Untitled Chat').toString().trim();
            final count = (map['messageCount'] as num?)?.toInt() ??
                (map['count'] as num?)?.toInt() ??
                0;
            final created = (map['created'] ?? '').toString().trim();
            final updated =
                (map['updated'] ?? map['created'] ?? '').toString().trim();
            final existingHistory = _chats[id]?['history'];

            updatedMap[id] = <String, dynamic>{
              'id': id,
              'name': rawName.isEmpty ? 'Untitled Chat' : rawName,
              'tokens': (map['tokens'] ?? '0').toString(),
              'messageCount': count,
              'pinned': map['pinned'] == true,
              'isArchived': map['isArchived'] == true,
              'promptId': (map['promptId'] ?? '').toString(),
              'created': created,
              'updated': updated,
              'history': existingHistory ?? '[]',
            };
          }

          _chats
            ..clear()
            ..addAll(updatedMap);
          _safeNotify();
        }
      }
    } catch (_) {
    } finally {
      _isChatsPollInFlight = false;
    }
  }

  List<Map<String, dynamic>> _decodeHistoryList(dynamic rawHistory) {
    dynamic candidate = rawHistory;
    if (rawHistory is String && rawHistory.trim().isNotEmpty) {
      try {
        candidate = jsonDecode(rawHistory);
      } catch (_) {
        return <Map<String, dynamic>>[];
      }
    }
    if (candidate is! List) return <Map<String, dynamic>>[];

    final result = <Map<String, dynamic>>[];
    for (final item in candidate) {
      if (item is! Map) continue;
      final copy = Map<String, dynamic>.from(item);
      final userField = (copy['user'] ?? copy['role'] ?? '').toString().trim();
      final isUser =
          userField == 'User' || userField.toLowerCase() == 'user';
      copy['user'] = isUser
          ? 'User'
          : (userField.isEmpty ? 'Model' : userField);
      final rawMessage = (copy['message'] ?? copy['content'] ?? '').toString();
      if (copy['time'] == null && copy['timestamp'] != null) {
        copy['time'] = copy['timestamp'];
      }
      if (copy['author'] == null || copy['author'].toString().trim().isEmpty) {
        copy['author'] = isUser ? 'User' : _assistantAuthorLabel;
      }
      final thought = copy['thoughtProcess'] ??
          copy['thoughts'] ??
          copy['reasoning_content'] ??
          copy['thought'];
      if (thought != null && thought.toString().trim().isNotEmpty) {
        copy['thoughtProcess'] = thought.toString();
      }
      if (!isUser && rawMessage.isNotEmpty) {
        final split = splitThinkTags(rawMessage, isFinal: true);
        copy['message'] = split.answer;
        if (split.thought.trim().isNotEmpty) {
          final existingThought =
              (copy['thoughtProcess'] ?? '').toString().trim();
          if (existingThought.isEmpty) {
            copy['thoughtProcess'] = split.thought.trim();
          }
        }
      } else {
        copy['message'] = rawMessage;
      }
      final imageUrl = copy['imageUrl'] ?? copy['image_url'];
      if (imageUrl != null && imageUrl.toString().trim().isNotEmpty) {
        copy['imageUrl'] = imageUrl.toString().trim();
      }
      result.add(copy);
    }
    return result;
  }

  @override
  Future<void> selectChat(String chatId) async {
    if (_isGenerating) {
      await cancelGeneration();
    }
    _currentChat = chatId;
    _isError = false;
    _isLoading = false;
    _isGenerating = false;
    _lastPrompt = '';
    _responseText = '';
    _currentThoughtChunk = '';
    _rawStreamContentBuffer = '';
    _explicitReasoningBuffer = '';
    _streamingMessageTime = null;
    _streamingUserMessageTime = null;
    _context = <dynamic>[];
    _contextSize = 0;
    _safeNotify();

    await _loadChatDetail(chatId, scrollToEnd: true);
  }

  Future<void> _refreshActiveChatSilently(String chatId) async {
    if (_isGenerating || _currentChat != chatId) return;
    if (_isSyncingActiveChat) {
      _pendingSilentRefreshChatId = chatId;
      return;
    }
    _isSyncingActiveChat = true;
    try {
      await _loadChatDetail(chatId, scrollToEnd: false);
    } finally {
      _isSyncingActiveChat = false;
      final pending = _pendingSilentRefreshChatId;
      _pendingSilentRefreshChatId = null;
      if (pending != null &&
          !_isDisposed &&
          !_isGenerating &&
          _currentChat == pending) {
        unawaited(_refreshActiveChatSilently(pending));
      }
    }
  }

  Future<void> _loadChatDetail(
    String chatId, {
    required bool scrollToEnd,
  }) async {
    try {
      final encodedId = Uri.encodeComponent(chatId);
      final resp = await http
          .get(
            Uri.parse('$_remoteBaseUrl/paios/v1/chats/$encodedId'),
            headers: _requestHeaders,
          )
          .timeout(const Duration(seconds: 10));
      if (resp.statusCode == 401) {
        _handleUnauthorized();
        return;
      }
      if (resp.statusCode >= 200 && resp.statusCode < 300) {
        final decoded = jsonDecode(resp.body);
        if (decoded is Map) {
          final map = Map<String, dynamic>.from(decoded);
          final chatObj = map['chat'] is Map
              ? Map<String, dynamic>.from(map['chat'] as Map)
              : map;
          final rawHistory =
              chatObj['history'] ?? map['history'] ?? map['messages'];
          final parsedHistory = _decodeHistoryList(rawHistory);

          if (_isDisposed || _currentChat != chatId) return;

          final previousCount = _context.length;
          _context = parsedHistory;
          _contextSize = parsedHistory.length;

          final existing = _chats[chatId];
          _chats[chatId] = <String, dynamic>{
            'id': chatId,
            'name': (chatObj['name'] ??
                    chatObj['title'] ??
                    existing?['name'] ??
                    'Untitled Chat')
                .toString()
                .trim(),
            'tokens': (chatObj['tokens'] ?? existing?['tokens'] ?? '0')
                .toString(),
            'messageCount': (chatObj['messageCount'] as num?)?.toInt() ??
                parsedHistory.length,
            'pinned': chatObj['pinned'] == true || existing?['pinned'] == true,
            'isArchived': chatObj['isArchived'] == true ||
                existing?['isArchived'] == true,
            'promptId':
                (chatObj['promptId'] ?? existing?['promptId'] ?? '').toString(),
            'created':
                (chatObj['created'] ?? existing?['created'] ?? '').toString(),
            'updated': (chatObj['updated'] ??
                    chatObj['created'] ??
                    existing?['updated'] ??
                    '')
                .toString(),
            'history': jsonEncode(parsedHistory),
          };

          _safeNotify();

          if (scrollToEnd || parsedHistory.length > previousCount) {
            scrollChatlog(
              scrollToEnd ? Duration.zero : const Duration(milliseconds: 180),
            );
          }
        }
      }
    } catch (_) {}
  }

  @override
  void startNewChat() {
    if (_isGenerating) {
      unawaited(cancelGeneration());
    }
    _currentChat = '0';
    _context = <dynamic>[];
    _contextSize = 0;
    _responseText = '';
    _currentThoughtChunk = '';
    _rawStreamContentBuffer = '';
    _explicitReasoningBuffer = '';
    _lastPrompt = '';
    _isError = false;
    _isLoading = false;
    _isGenerating = false;
    _streamingMessageTime = null;
    _streamingUserMessageTime = null;
    _safeNotify();
  }

  // ---------------------------------------------------------------------------
  // Instant SSE Sync (/paios/v1/events)
  // ---------------------------------------------------------------------------

  Future<void> _connectSseEvents() async {
    if (_isDisposed) return;
    _sseReconnectTimer?.cancel();
    _sseReconnectTimer = null;

    final int gen = ++_sseConnectionGen;
    unawaited(_sseSubscription?.cancel());
    _sseSubscription = null;
    _sseResponse?.abort();
    _sseResponse = null;
    _sseConnected = false;

    StreamHttpResponse? response;
    try {
      response = await openStreamingRequest(
        method: 'GET',
        url: '$_remoteBaseUrl/paios/v1/events',
        headers: <String, String>{
          ..._requestHeaders,
          'Accept': 'text/event-stream',
          'Cache-Control': 'no-cache',
        },
      );
      if (_isDisposed || gen != _sseConnectionGen) {
        response.abort();
        return;
      }

      if (response.statusCode == 401) {
        response.abort();
        if (gen == _sseConnectionGen) {
          _handleUnauthorized();
        }
        return;
      }

      if (response.statusCode < 200 || response.statusCode >= 300) {
        response.abort();
        if (gen == _sseConnectionGen) {
          _sseResponse = null;
          _sseConnected = false;
          _scheduleSseReconnect();
        }
        return;
      }

      _sseResponse = response;
      _sseConnected = true;

      String currentEvent = '';
      final List<String> dataLines = <String>[];

      _sseSubscription = response.textStream
          .transform(const LineSplitter())
          .listen(
            (String line) {
              if (_isDisposed || gen != _sseConnectionGen) return;
              if (line.isEmpty) {
                if (currentEvent.isNotEmpty || dataLines.isNotEmpty) {
                  _handleSseEvent(currentEvent, dataLines.join('\n'));
                }
                currentEvent = '';
                dataLines.clear();
                return;
              }
              if (line.startsWith(':')) return;
              if (line.startsWith('event:')) {
                currentEvent = line.substring(6).trim();
              } else if (line.startsWith('data:')) {
                var payload = line.substring(5);
                if (payload.startsWith(' ')) {
                  payload = payload.substring(1);
                }
                dataLines.add(payload);
              }
            },
            onError: (_) {
              if (gen != _sseConnectionGen) return;
              _sseConnected = false;
              _sseSubscription = null;
              _sseResponse?.abort();
              _sseResponse = null;
              _scheduleSseReconnect();
            },
            onDone: () {
              if (gen != _sseConnectionGen) return;
              _sseConnected = false;
              _sseSubscription = null;
              _sseResponse?.abort();
              _sseResponse = null;
              _scheduleSseReconnect();
            },
            cancelOnError: true,
          );
    } catch (_) {
      response?.abort();
      if (gen == _sseConnectionGen) {
        _sseResponse?.abort();
        _sseResponse = null;
        _sseSubscription = null;
        _sseConnected = false;
        _scheduleSseReconnect();
      }
    }
  }

  void _handleSseEvent(String eventName, String dataStr) {
    if (_isDisposed) return;
    if (eventName == 'config_changed') {
      unawaited(_fetchConfig());
      return;
    }
    if (eventName == 'wake_waiting') {
      if (_isGenerating) {
        _status = 'Waiting for PAIOS to open on phone…';
        _safeNotify();
      }
      return;
    }
    if (eventName != 'chat_updated') return;

    String? chatId;
    if (dataStr.trim().isNotEmpty) {
      try {
        final decoded = jsonDecode(dataStr);
        if (decoded is Map) {
          final rawId = decoded['chatId'] ??
              decoded['chat_id'] ??
              decoded['id'] ??
              decoded['chatKey'];
          if (rawId != null) {
            final trimmed = rawId.toString().trim();
            if (trimmed.isNotEmpty) {
              chatId = trimmed;
            }
          }
        }
      } catch (_) {}
    }

    if (!_isGenerating) {
      unawaited(fetchChats());
      if (_currentChat != '0' &&
          (chatId == null || chatId.isEmpty || chatId == _currentChat)) {
        unawaited(_refreshActiveChatSilently(_currentChat));
      }
    }
  }

  void _scheduleSseReconnect() {
    if (_isDisposed || _requiresPairing) return;
    _sseReconnectTimer?.cancel();
    _sseReconnectTimer = Timer(const Duration(seconds: 3), () {
      _sseReconnectTimer = null;
      if (!_isDisposed && !_requiresPairing && !_sseConnected) {
        unawaited(_connectSseEvents());
      }
    });
  }

  // ---------------------------------------------------------------------------
  // Sending & Streaming (/v1/chat/completions)
  // ---------------------------------------------------------------------------

  String? _extractPaiosChatId(Map<dynamic, dynamic> decoded) {
    final raw =
        decoded['paios_chat_id'] ?? decoded['chat_id'] ?? decoded['chatKey'];
    if (raw == null) return null;
    final trimmed = raw.toString().trim();
    return trimmed.isEmpty ? null : trimmed;
  }

  void _clearTransientSubAgentStatus() {
    if (_status.startsWith('Routing ') ||
        _status.startsWith('Calling ') ||
        _status.startsWith('Distilling ')) {
      _status = '';
    }
  }

  void _applySsePayload(
    String jsonStr, {
    required Stopwatch stopwatch,
    required bool Function() isViewingRequestChat,
    required void Function(String resolvedChatId) onResolvedChatId,
    required int Function() incrementTokenChunks,
    bool isFinal = false,
  }) {
    try {
      final decoded = jsonDecode(jsonStr);
      if (decoded is! Map) return;
      if (decoded['error'] != null) {
        final errObj = decoded['error'];
        String errMsg = 'Request failed';
        if (errObj is Map &&
            errObj['message'] != null &&
            errObj['message'].toString().trim().isNotEmpty) {
          errMsg = errObj['message'].toString().trim();
        } else if (errObj.toString().trim().isNotEmpty) {
          errMsg = errObj.toString().trim();
        }
        throw _RemoteApiException(errMsg);
      }

      final id = _extractPaiosChatId(decoded);
      if (id != null && id.isNotEmpty) {
        onResolvedChatId(id);
      }

      final choices = decoded['choices'];
      String contentChunk = '';
      String reasoningChunk = '';
      bool mutated = false;

      if (choices is List && choices.isNotEmpty) {
        final first = choices.first;
        if (first is Map) {
          final delta = first['delta'];
          final message = first['message'];

          if (delta is Map) {
            final statusRaw = delta['paios_status'];
            if (statusRaw is String &&
                statusRaw.trim().isNotEmpty &&
                isViewingRequestChat()) {
              _status = statusRaw.trim();
              mutated = true;
            }

            final toolCallRaw = delta['paios_tool_call'];
            if (toolCallRaw != null && isViewingRequestChat()) {
              if (_isLoading) {
                _isLoading = false;
              }
              // Discard any stray pre-tool-call stream draft (e.g. a leading `{`)
              // so it does not linger as a ghost AI bubble beside the tool pill.
              _responseText = '';
              _rawStreamContentBuffer = '';
              final toolCallJson =
                  toolCallRaw is String ? toolCallRaw : jsonEncode(toolCallRaw);
              final isDuplicate = _context.isNotEmpty &&
                  _context.last is Map &&
                  _context.last['user'] == 'Gemini' &&
                  _context.last['message'] == toolCallJson;
              if (!isDuplicate) {
                _context = List<dynamic>.from(_context)
                  ..add(<String, dynamic>{
                    'user': 'Gemini',
                    'message': toolCallJson,
                    'time': DateTime.now().millisecondsSinceEpoch,
                    'author': _assistantAuthorLabel,
                  });
                _contextSize = _context.length;
              }
              mutated = true;
            }

            final toolResultRaw = delta['paios_tool_result'];
            if (toolResultRaw != null && isViewingRequestChat()) {
              if (_isLoading) {
                _isLoading = false;
              }
              final resultJson = toolResultRaw is String
                  ? toolResultRaw
                  : jsonEncode(toolResultRaw);
              _context = List<dynamic>.from(_context)
                ..add(<String, dynamic>{
                  'user': 'System',
                  'message': '[TOOL RESULT: $resultJson]',
                  'time': DateTime.now().millisecondsSinceEpoch,
                });
              _contextSize = _context.length;
              _clearTransientSubAgentStatus();
              mutated = true;
            }

            if (delta['content'] != null) {
              contentChunk = delta['content'].toString();
            }
            if (delta['reasoning_content'] != null) {
              reasoningChunk = delta['reasoning_content'].toString();
            } else if (delta['thought'] != null) {
              reasoningChunk = delta['thought'].toString();
            }
          } else if (message is Map) {
            if (message['content'] != null) {
              contentChunk = message['content'].toString();
            }
            if (message['reasoning_content'] != null) {
              reasoningChunk = message['reasoning_content'].toString();
            } else if (message['thought'] != null) {
              reasoningChunk = message['thought'].toString();
            }
          }
        }
      }

      if ((contentChunk.isNotEmpty || reasoningChunk.isNotEmpty) &&
          isViewingRequestChat()) {
        if (_isLoading) {
          _isLoading = false;
        }
        if (contentChunk.isNotEmpty) {
          _clearTransientSubAgentStatus();
          _rawStreamContentBuffer += contentChunk;
          final chunks = incrementTokenChunks();
          _responseTokenCount = chunks;
        }
        if (reasoningChunk.isNotEmpty) {
          _explicitReasoningBuffer += reasoningChunk;
        }
        final split = splitThinkTags(
          _rawStreamContentBuffer,
          isFinal: isFinal,
        );
        _responseText = split.answer;
        final inlineThought = split.thought;
        if (_explicitReasoningBuffer.isNotEmpty && inlineThought.isNotEmpty) {
          _currentThoughtChunk = '$_explicitReasoningBuffer\n$inlineThought';
        } else if (_explicitReasoningBuffer.isNotEmpty) {
          _currentThoughtChunk = _explicitReasoningBuffer;
        } else {
          _currentThoughtChunk = inlineThought;
        }
        _responseGenerationTimeMs = stopwatch.elapsedMilliseconds;
        mutated = true;
      }

      final rawTrace = decoded['paios_trace'];
      if (rawTrace is Map && isViewingRequestChat()) {
        final int? ttftMs = (rawTrace['ttft_ms'] as num?)?.toInt();
        final double? tokPerSec =
            (rawTrace['tokens_per_sec'] as num?)?.toDouble();
        final int? tokenCount = (rawTrace['token_count'] as num?)?.toInt();
        final int? totalMs = (rawTrace['total_ms'] as num?)?.toInt();

        if (tokenCount != null && tokenCount > 0) {
          _responseTokenCount = tokenCount;
        }
        if (totalMs != null && totalMs >= 0) {
          _responseGenerationTimeMs = totalMs;
        }

        if (ttftMs != null || tokPerSec != null || tokenCount != null) {
          final String committedText = _responseText.isNotEmpty
              ? _responseText
              : (rawTrace['committed_text']?.toString() ?? '');
          if (committedText.trim().isNotEmpty ||
              _currentThoughtChunk.trim().isNotEmpty) {
            final nextContext = List<dynamic>.from(_context);
            final bool matchesLast = nextContext.isNotEmpty &&
                nextContext.last is Map &&
                ((nextContext.last as Map)['user'] == 'Gemini' ||
                    (nextContext.last as Map)['user'] == 'Model') &&
                (nextContext.last as Map)['message']?.toString() ==
                    committedText;
            if (matchesLast) {
              final updated = Map<String, dynamic>.from(
                nextContext.last as Map,
              );
              if (ttftMs != null) updated['ttftMs'] = ttftMs;
              if (tokPerSec != null) updated['tokPerSec'] = tokPerSec;
              if (tokenCount != null) updated['tokenCount'] = tokenCount;
              nextContext[nextContext.length - 1] = updated;
            } else {
              nextContext.add(<String, dynamic>{
                'user': 'Gemini',
                'message': committedText,
                'time': (_streamingMessageTime ?? DateTime.now())
                    .millisecondsSinceEpoch,
                'author': _assistantAuthorLabel,
                if (_currentThoughtChunk.trim().isNotEmpty)
                  'thoughtProcess': _currentThoughtChunk.trim(),
                if (ttftMs != null) 'ttftMs': ttftMs,
                if (tokPerSec != null) 'tokPerSec': tokPerSec,
                if (tokenCount != null) 'tokenCount': tokenCount,
              });
            }
            _context = nextContext;
            _contextSize = _context.length;
            mutated = true;
          }
        }
      }

      if (mutated) {
        _safeNotify();
        scrollChatlog(const Duration(milliseconds: 100));
      }
    } on _RemoteApiException {
      rethrow;
    } catch (_) {
      // Ignore malformed/partial SSE keep-alive lines.
    }
  }

  @override
  Future<void> generateStream() async {
    final text = _prompt.text.trim();
    if ((text.isEmpty && _pendingImageBytes == null) || _isGenerating) return;

    final effectivePrompt = text.isNotEmpty ? text : 'Describe this image';
    final attachedBytes = _pendingImageBytes;
    final attachedName = _pendingImageName;
    _pendingImageBytes = null;
    _pendingImageName = null;

    _prompt.clear();
    final now = DateTime.now();
    final nowMs = now.millisecondsSinceEpoch;

    // Build OpenAI-compatible message history from current context + new prompt
    // before appending the user message to _context.
    final payloadMessages = <Map<String, dynamic>>[];
    for (final item in _context) {
      if (item is! Map) continue;
      final userField = (item['user'] ?? item['role'] ?? '').toString().trim();
      final isUser =
          userField == 'User' || userField.toLowerCase() == 'user';
      final content = (item['message'] ?? item['content'] ?? '').toString();
      if (content.trim().isEmpty) continue;
      payloadMessages.add(<String, dynamic>{
        'role': isUser ? 'user' : 'assistant',
        'content': content,
      });
    }
    if (attachedBytes != null) {
      String mime = 'image/jpeg';
      final lowerName = (attachedName ?? '').toLowerCase();
      if (lowerName.endsWith('.png')) {
        mime = 'image/png';
      } else if (lowerName.endsWith('.webp')) {
        mime = 'image/webp';
      } else if (lowerName.endsWith('.gif')) {
        mime = 'image/gif';
      } else if (lowerName.endsWith('.jpg') || lowerName.endsWith('.jpeg')) {
        mime = 'image/jpeg';
      }
      final dataUri = 'data:$mime;base64,${base64Encode(attachedBytes)}';
      payloadMessages.add(<String, dynamic>{
        'role': 'user',
        'content': <Map<String, dynamic>>[
          <String, dynamic>{'type': 'text', 'text': effectivePrompt},
          <String, dynamic>{
            'type': 'image_url',
            'image_url': <String, dynamic>{'url': dataUri},
          },
        ],
      });
    } else {
      payloadMessages.add(<String, dynamic>{
        'role': 'user',
        'content': effectivePrompt,
      });
    }

    // Immediately create a placeholder chat if starting from the empty state
    // so the sidebar and ChatPage transition out of the mock empty view at once.
    String? tempId;
    if (_currentChat == '0') {
      tempId = 'web_$nowMs';
      _currentChat = tempId;
      _chats[tempId] = <String, dynamic>{
        'id': tempId,
        'name': effectivePrompt,
        'tokens': '0',
        'messageCount': 1,
        'pinned': false,
        'isArchived': false,
        'promptId': 'default',
        'created': nowMs,
        'updated': nowMs,
        'history': '[]',
      };
    }

    // Append user message directly into _context and leave _lastPrompt empty
    // to prevent duplicate user bubbles during streaming.
    _context = List<dynamic>.from(_context)
      ..add(<String, dynamic>{
        'user': 'User',
        'message': effectivePrompt,
        'time': nowMs,
      });
    _contextSize = _context.length;

    final String requestChatId = _currentChat;
    String activeRequestChatId = requestChatId;
    bool isViewingRequestChat() => _currentChat == activeRequestChatId;

    _isGenerating = true;
    _isLoading = true;
    _isError = false;
    _status = '';
    _lastPrompt = '';
    _streamingUserMessageTime = now;
    _streamingMessageTime = now;
    _responseText = '';
    _currentThoughtChunk = '';
    _rawStreamContentBuffer = '';
    _explicitReasoningBuffer = '';
    _responseGenerationTimeMs = 0;
    _responseTokenCount = 0;
    _safeNotify();

    scrollChatlog(const Duration(milliseconds: 120));

    final int streamGen = ++_activeStreamGen;
    StreamHttpResponse? streamResp;
    final stopwatch = Stopwatch()..start();
    String? capturedChatId;
    int tokenChunks = 0;

    void handleResolvedChatId(String resolvedChatId) {
      capturedChatId = resolvedChatId;
      if (resolvedChatId == activeRequestChatId) return;
      final previousTempId = tempId;
      if (previousTempId != null && resolvedChatId != previousTempId) {
        final tempEntry = _chats.remove(previousTempId);
        if (tempEntry != null && !_chats.containsKey(resolvedChatId)) {
          _chats[resolvedChatId] = <String, dynamic>{
            ...tempEntry,
            'id': resolvedChatId,
          };
        }
        tempId = null;
      }
      final viewing = isViewingRequestChat();
      activeRequestChatId = resolvedChatId;
      if (viewing) {
        _currentChat = resolvedChatId;
      }
      _safeNotify();
    }

    try {
      streamResp = await openStreamingRequest(
        method: 'POST',
        url: '$_remoteBaseUrl/v1/chat/completions',
        headers: <String, String>{
          ..._requestHeaders,
          'Content-Type': 'application/json',
          'Accept': 'text/event-stream, application/json',
        },
        body: jsonEncode(<String, dynamic>{
          'model': 'paios-local',
          'messages': payloadMessages,
          'session_id': requestChatId,
          'stream': true,
        }),
      );

      if (_isDisposed || streamGen != _activeStreamGen) {
        streamResp.abort();
        return;
      }
      _activeStreamResponse = streamResp;

      if (streamResp.statusCode == 401) {
        _handleUnauthorized();
        throw const _RemoteApiException('Session expired. Please pair again.');
      }

      if (streamResp.statusCode < 200 || streamResp.statusCode >= 300) {
        final errBody = await streamResp.textStream.join();
        String errText = 'HTTP ${streamResp.statusCode}';
        try {
          final errJson = jsonDecode(errBody);
          if (errJson is Map) {
            final errObj = errJson['error'];
            if (errObj is Map &&
                errObj['message'] != null &&
                errObj['message'].toString().trim().isNotEmpty) {
              errText = errObj['message'].toString().trim();
            } else if (errObj is String && errObj.trim().isNotEmpty) {
              errText = errObj.trim();
            } else if (errJson['message'] != null &&
                errJson['message'].toString().trim().isNotEmpty) {
              errText = errJson['message'].toString().trim();
            } else if (errBody.trim().isNotEmpty) {
              errText = '$errText: ${errBody.trim()}';
            }
          } else if (errBody.trim().isNotEmpty) {
            errText = '$errText: ${errBody.trim()}';
          }
        } catch (_) {
          if (errBody.trim().isNotEmpty) {
            errText = '$errText: ${errBody.trim()}';
          }
        }
        throw _RemoteApiException(errText);
      }

      final rawBuffer = StringBuffer();
      bool sawSseData = false;

      await for (final line
          in streamResp.textStream.transform(const LineSplitter())) {
        if (_isDisposed || streamGen != _activeStreamGen) break;
        rawBuffer.writeln(line);
        final trimmed = line.trim();
        if (trimmed.isEmpty || !trimmed.startsWith('data:')) continue;

        sawSseData = true;
        final dataPayload = trimmed.substring(5).trim();
        if (dataPayload == '[DONE]') {
          break;
        }
        _applySsePayload(
          dataPayload,
          stopwatch: stopwatch,
          isViewingRequestChat: isViewingRequestChat,
          onResolvedChatId: handleResolvedChatId,
          incrementTokenChunks: () => ++tokenChunks,
        );
      }

      if (!sawSseData && rawBuffer.toString().trim().isNotEmpty) {
        _applySsePayload(
          rawBuffer.toString().trim(),
          stopwatch: stopwatch,
          isViewingRequestChat: isViewingRequestChat,
          onResolvedChatId: handleResolvedChatId,
          incrementTokenChunks: () => ++tokenChunks,
          isFinal: true,
        );
      }

      stopwatch.stop();
      _cumulativeGenerationMs += stopwatch.elapsedMilliseconds;
      _cumulativeTokenCount += tokenChunks;

      if (_isDisposed) return;

      final wasCancelled = streamGen != _activeStreamGen;
      if (capturedChatId != null && capturedChatId!.isNotEmpty) {
        handleResolvedChatId(capturedChatId!);
      }

      if (!wasCancelled && isViewingRequestChat()) {
        _isGenerating = false;
        _isLoading = false;
        _status = '';
        _safeNotify();
      }

      if (!wasCancelled) {
        if (isViewingRequestChat() && _currentChat != '0') {
          await _loadChatDetail(_currentChat, scrollToEnd: true);
        }
        unawaited(fetchChats());
        unawaited(_fetchHealth());
      }
    } catch (e) {
      stopwatch.stop();
      if (_isDisposed) return;
      final wasCancelled = streamGen != _activeStreamGen;
      if (!wasCancelled && isViewingRequestChat()) {
        _isGenerating = false;
        _isLoading = false;
        final errorMessage = e is _RemoteApiException
            ? e.message
            : e.toString().replaceFirst(RegExp(r'^Exception:\s*'), '');
        _isError = true;
        _status = errorMessage;
        _lastPrompt = '';
        _responseText = '';
        _currentThoughtChunk = '';
        _rawStreamContentBuffer = '';
        _explicitReasoningBuffer = '';
        _streamingUserMessageTime = null;
        _streamingMessageTime = null;
        _safeNotify();
      }
    } finally {
      if (streamGen == _activeStreamGen) {
        _activeStreamResponse = null;
        if (isViewingRequestChat()) {
          _isGenerating = false;
          _isLoading = false;
          if (!_isError) {
            _status = '';
          }
          _lastPrompt = '';
          _responseText = '';
          _currentThoughtChunk = '';
          _rawStreamContentBuffer = '';
          _explicitReasoningBuffer = '';
          _streamingUserMessageTime = null;
          _streamingMessageTime = null;
          _safeNotify();
        } else {
          _clearTransientSubAgentStatus();
        }
      }
      streamResp?.abort();
    }
  }

  @override
  Future<void> cancelGeneration() async {
    _activeStreamGen++;
    final resp = _activeStreamResponse;
    _activeStreamResponse = null;
    resp?.abort();
    _isGenerating = false;
    _isLoading = false;
    _status = '';
    _lastPrompt = '';
    _responseText = '';
    _currentThoughtChunk = '';
    _rawStreamContentBuffer = '';
    _explicitReasoningBuffer = '';
    _streamingUserMessageTime = null;
    _streamingMessageTime = null;
    _safeNotify();
    try {
      final resp = await http
          .post(
            Uri.parse('$_remoteBaseUrl/paios/v1/control'),
            headers: <String, String>{
              ..._requestHeaders,
              'Content-Type': 'application/json',
            },
            body: jsonEncode(const <String, dynamic>{'action': 'cancel'}),
          )
          .timeout(const Duration(seconds: 2));
      if (resp.statusCode == 401) {
        _handleUnauthorized();
      }
    } catch (_) {}
  }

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

class _RemoteApiException implements Exception {
  final String message;
  const _RemoteApiException(this.message);

  @override
  String toString() => message;
}
