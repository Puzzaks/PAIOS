import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_markdown_plus/flutter_markdown_plus.dart';
import 'package:http/http.dart' as http;
import 'package:m3x_chat/m3x_chat.dart';

void main() {
  WidgetsFlutterBinding.ensureInitialized();
  runApp(const PaiosWebApp());
}

/// Root Material 3 application for the PAIOS Local AI Web UI.
class PaiosWebApp extends StatefulWidget {
  const PaiosWebApp({super.key});

  @override
  State<PaiosWebApp> createState() => _PaiosWebAppState();
}

class _PaiosWebAppState extends State<PaiosWebApp> {
  ThemeMode _themeMode = ThemeMode.dark;
  bool _hasUserToggledTheme = false;
  bool _hasSyncedInitialBrightness = false;
  String _lastThemeSignature = '';
  ColorScheme? _syncedLightScheme;
  ColorScheme? _syncedDarkScheme;

  void _toggleTheme() {
    setState(() {
      _hasUserToggledTheme = true;
      _themeMode =
          _themeMode == ThemeMode.dark ? ThemeMode.light : ThemeMode.dark;
    });
  }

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

    setState(() {
      _lastThemeSignature = signature;
      if (phoneBrightness == Brightness.light) {
        _syncedLightScheme = phoneScheme;
        _syncedDarkScheme ??= ColorScheme.fromSeed(
          seedColor: seed,
          brightness: Brightness.dark,
        );
      } else {
        _syncedDarkScheme = phoneScheme;
        _syncedLightScheme ??= ColorScheme.fromSeed(
          seedColor: seed,
          brightness: Brightness.light,
        );
      }

      if (!_hasSyncedInitialBrightness) {
        _hasSyncedInitialBrightness = true;
        if (!_hasUserToggledTheme) {
          _themeMode = phoneBrightness == Brightness.light
              ? ThemeMode.light
              : ThemeMode.dark;
        }
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    final darkScheme = _syncedDarkScheme ??
        ColorScheme.fromSeed(
          seedColor: const Color(0xFF7C83FF),
          brightness: Brightness.dark,
          surface: const Color(0xFF121212),
        );
    final lightScheme = _syncedLightScheme ??
        ColorScheme.fromSeed(
          seedColor: const Color(0xFF4F46E5),
          brightness: Brightness.light,
        );

    return MaterialApp(
      title: 'PAIOS — Local AI',
      debugShowCheckedModeBanner: false,
      themeMode: _themeMode,
      theme: ThemeData(
        useMaterial3: true,
        colorScheme: lightScheme,
        scaffoldBackgroundColor: lightScheme.surface,
      ),
      darkTheme: ThemeData(
        useMaterial3: true,
        colorScheme: darkScheme,
        scaffoldBackgroundColor: darkScheme.surface,
      ),
      home: PaiosWebHomePage(
        isDarkMode: _themeMode == ThemeMode.dark,
        onToggleTheme: _toggleTheme,
        onThemeSynced: _applyPhoneTheme,
      ),
    );
  }
}

class _ServerHealth {
  final bool online;
  final String modelName;
  final bool isDemoMode;
  final bool isGenerating;
  final int activeToolsCount;
  final int requestsServed;

  const _ServerHealth({
    required this.online,
    this.modelName = '',
    this.isDemoMode = false,
    this.isGenerating = false,
    this.activeToolsCount = 0,
    this.requestsServed = 0,
  });

  static const offline = _ServerHealth(online: false);
}

class _PhoneChatSummary {
  final String id;
  final String name;
  final int messageCount;
  final String updatedRaw;
  final bool pinned;

  const _PhoneChatSummary({
    required this.id,
    required this.name,
    required this.messageCount,
    required this.updatedRaw,
    required this.pinned,
  });
}

class _ChatMessage {
  final bool isUser;
  String text;
  String thoughtProcess;
  final String author;
  final String? timeRaw;
  final DateTime? timestamp;
  final String? imageUrl;
  bool isStreaming;
  bool isError = false;

  _ChatMessage({
    required this.isUser,
    required this.text,
    this.thoughtProcess = '',
    this.author = 'PAIOS',
    this.timeRaw,
    this.timestamp,
    this.imageUrl,
    this.isStreaming = false,
  });
}

enum _ToolMessageKind { toolCall, toolResult, toolError }

class _ToolMessageInfo {
  final _ToolMessageKind kind;
  final String title;
  final String? badge;
  final String prettyPayload;

  const _ToolMessageInfo({
    required this.kind,
    required this.title,
    this.badge,
    required this.prettyPayload,
  });
}

class PaiosWebHomePage extends StatefulWidget {
  final bool isDarkMode;
  final VoidCallback onToggleTheme;
  final ValueChanged<Map<String, dynamic>> onThemeSynced;

  const PaiosWebHomePage({
    super.key,
    required this.isDarkMode,
    required this.onToggleTheme,
    required this.onThemeSynced,
  });

  @override
  State<PaiosWebHomePage> createState() => _PaiosWebHomePageState();
}

class _PaiosWebHomePageState extends State<PaiosWebHomePage> {
  static const double _wideBreakpoint = 800.0;
  static const double _sidebarWidth = 280.0;
  static const Map<String, String> _clientHeaders = <String, String>{
    'X-PAIOS-Client': 'PAIOS Web UI',
  };

  late final String _baseUrl;
  _ServerHealth _health = _ServerHealth.offline;
  List<String> _models = <String>['paios-local'];
  String _selectedModel = 'paios-local';
  List<_PhoneChatSummary> _chats = <_PhoneChatSummary>[];
  String? _activeChatId;
  String _activeChatUpdatedRaw = '';
  int _activeChatMessageCount = 0;
  String _currentChatTitle = 'New Chat';
  String _activeSessionId = '';
  final List<_ChatMessage> _messages = <_ChatMessage>[];

  bool _isRefreshing = false;
  bool _isLoadingChat = false;
  bool _isStreaming = false;
  bool _isDisconnected = false;
  bool _isHealthPollInFlight = false;
  bool _isChatsPollInFlight = false;
  bool _isSyncingActiveChat = false;
  String? _pendingSilentRefreshChatId;
  bool _sseConnected = false;
  bool _isDisposed = false;
  int _sseConnectionGen = 0;
  int _consecutiveHealthFailures = 0;
  Timer? _heartbeatTimer;
  Timer? _sseReconnectTimer;
  http.Client? _activeStreamClient;
  http.Client? _sseClient;
  StreamSubscription<String>? _sseSubscription;

  bool get _isSending => _isStreaming;

  final TextEditingController _composerController = TextEditingController();
  final ScrollController _scrollController = ScrollController();
  late final FocusNode _composerFocusNode;
  final GlobalKey<ScaffoldState> _scaffoldKey = GlobalKey<ScaffoldState>();

  @override
  void initState() {
    super.initState();
    _baseUrl = _detectDefaultBaseUrl();
    _activeSessionId = _newSessionId();
    _composerFocusNode = FocusNode(onKeyEvent: _handleComposerKeyEvent);
    _refreshAll();
    unawaited(_connectSseEvents());
    _heartbeatTimer = Timer.periodic(
      const Duration(seconds: 5),
      (_) => _onHeartbeatTick(),
    );
  }

  void _onHeartbeatTick() {
    unawaited(_fetchHealth(isHeartbeat: true));
    if (!_sseConnected && !_isSending) {
      unawaited(_fetchChats(syncActiveIfChanged: true));
    }
  }

  Future<void> _connectSseEvents() async {
    if (_isDisposed || !mounted) return;
    _sseReconnectTimer?.cancel();
    _sseReconnectTimer = null;

    final int gen = ++_sseConnectionGen;
    unawaited(_sseSubscription?.cancel());
    _sseSubscription = null;
    _sseClient?.close();
    _sseClient = null;
    _sseConnected = false;

    final client = http.Client();
    _sseClient = client;

    try {
      final req = http.Request(
        'GET',
        Uri.parse('$_baseUrl/paios/v1/events'),
      );
      req.headers.addAll(_clientHeaders);
      req.headers['Accept'] = 'text/event-stream';
      req.headers['Cache-Control'] = 'no-cache';

      final streamedResponse = await client.send(req);
      if (_isDisposed || !mounted || gen != _sseConnectionGen) {
        client.close();
        return;
      }

      if (streamedResponse.statusCode < 200 ||
          streamedResponse.statusCode >= 300) {
        client.close();
        if (gen == _sseConnectionGen) {
          _sseClient = null;
          _sseConnected = false;
          _scheduleSseReconnect();
        }
        return;
      }

      _sseConnected = true;

      String currentEvent = '';
      final List<String> dataLines = <String>[];

      _sseSubscription = streamedResponse.stream
          .transform(utf8.decoder)
          .transform(const LineSplitter())
          .listen(
            (String line) {
              if (_isDisposed || !mounted || gen != _sseConnectionGen) return;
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
              _sseClient?.close();
              _sseClient = null;
              _scheduleSseReconnect();
            },
            onDone: () {
              if (gen != _sseConnectionGen) return;
              _sseConnected = false;
              _sseSubscription = null;
              _sseClient?.close();
              _sseClient = null;
              _scheduleSseReconnect();
            },
            cancelOnError: true,
          );
    } catch (_) {
      client.close();
      if (gen == _sseConnectionGen) {
        _sseClient = null;
        _sseSubscription = null;
        _sseConnected = false;
        _scheduleSseReconnect();
      }
    }
  }

  void _handleSseEvent(String eventName, String dataStr) {
    if (_isDisposed || !mounted) return;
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

    if (!_isSending) {
      unawaited(_fetchChats());
      if (_activeChatId != null &&
          (chatId == null || chatId.isEmpty || chatId == _activeChatId)) {
        unawaited(_refreshActiveChatSilently(_activeChatId!));
      }
    }
  }

  void _scheduleSseReconnect() {
    if (_isDisposed || !mounted) return;
    _sseReconnectTimer?.cancel();
    _sseReconnectTimer = Timer(const Duration(seconds: 3), () {
      _sseReconnectTimer = null;
      if (!_isDisposed && mounted && !_sseConnected) {
        unawaited(_connectSseEvents());
      }
    });
  }

  @override
  void dispose() {
    _isDisposed = true;
    _sseConnectionGen++;
    _heartbeatTimer?.cancel();
    _sseReconnectTimer?.cancel();
    _sseReconnectTimer = null;
    unawaited(_sseSubscription?.cancel());
    _sseSubscription = null;
    _sseClient?.close();
    _sseClient = null;
    _sseConnected = false;
    _activeStreamClient?.close();
    _composerController.dispose();
    _scrollController.dispose();
    _composerFocusNode.dispose();
    super.dispose();
  }

  String _detectDefaultBaseUrl() {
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

  String _normalizeBaseUrl(String raw) {
    var cleaned = raw.trim();
    if (cleaned.isEmpty) return 'http://127.0.0.1:11435';
    if (!cleaned.startsWith('http://') && !cleaned.startsWith('https://')) {
      cleaned = 'http://$cleaned';
    }
    return cleaned.replaceAll(RegExp(r'/+$'), '');
  }

  String _newSessionId() => 'web_${DateTime.now().millisecondsSinceEpoch}';

  KeyEventResult _handleComposerKeyEvent(FocusNode node, KeyEvent event) {
    if (event is KeyDownEvent &&
        (event.logicalKey == LogicalKeyboardKey.enter ||
            event.logicalKey == LogicalKeyboardKey.numpadEnter)) {
      final isShift = HardwareKeyboard.instance.isShiftPressed;
      if (!isShift) {
        if (!_isStreaming && _composerController.text.trim().isNotEmpty) {
          _sendMessage();
        }
        return KeyEventResult.handled;
      }
    }
    return KeyEventResult.ignored;
  }

  Future<void> _refreshAll() async {
    if (_isRefreshing) return;
    setState(() => _isRefreshing = true);
    await Future.wait<void>(<Future<void>>[
      _fetchHealth(),
      _fetchTheme(),
      _fetchModels(),
      _fetchChats(syncActiveIfChanged: true),
    ]);
    if (mounted) {
      setState(() => _isRefreshing = false);
    }
  }

  Future<void> _fetchTheme() async {
    try {
      final resp = await http
          .get(
            Uri.parse('$_baseUrl/paios/v1/theme'),
            headers: _clientHeaders,
          )
          .timeout(const Duration(seconds: 5));
      if (resp.statusCode >= 200 && resp.statusCode < 300) {
        final decoded = jsonDecode(resp.body);
        if (decoded is Map) {
          final map = Map<String, dynamic>.from(decoded);
          final rawTheme = map['theme'];
          final themeMap = rawTheme is Map
              ? Map<String, dynamic>.from(rawTheme)
              : map;
          if (themeMap.isNotEmpty && mounted) {
            widget.onThemeSynced(themeMap);
          }
        }
      }
    } catch (_) {}
  }

  String _extractModelName(Map<String, dynamic> map) {
    final activeModelName = map['activeModelName'];
    if (activeModelName is String && activeModelName.trim().isNotEmpty) {
      return activeModelName.trim();
    }

    final modelInfo = map['modelInfo'];
    if (modelInfo is Map) {
      final candidate = modelInfo['name'] ??
          modelInfo['variant'] ??
          modelInfo['model'] ??
          modelInfo['status'];
      if (candidate != null && candidate.toString().trim().isNotEmpty) {
        return candidate.toString().trim();
      }
    } else if (modelInfo is String && modelInfo.trim().isNotEmpty) {
      return modelInfo.trim();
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
    bool hadConnectionError = false;
    try {
      final resp = await http
          .get(
            Uri.parse('$_baseUrl/health'),
            headers: _clientHeaders,
          )
          .timeout(const Duration(seconds: 4));
      if (resp.statusCode >= 200 && resp.statusCode < 300) {
        final decoded = jsonDecode(resp.body);
        if (decoded is Map) {
          final map = Map<String, dynamic>.from(decoded);
          final online = map['running'] == true || map['ok'] == true;
          final modelName = _extractModelName(map);
          final isDemo = map['isDemoMode'] == true;
          final isGen = map['isGenerating'] == true;
          final toolsCount = (map['activeToolsCount'] as num?)?.toInt() ?? 0;
          final requestsServed = (map['requestsServed'] as num?)?.toInt() ?? 0;

          if (!mounted) return;
          final wasDisconnected = _isDisconnected;
          setState(() {
            _consecutiveHealthFailures = 0;
            _isDisconnected = false;
            _health = _ServerHealth(
              online: online,
              modelName: modelName,
              isDemoMode: isDemo,
              isGenerating: isGen,
              activeToolsCount: toolsCount,
              requestsServed: requestsServed,
            );
          });
          if (wasDisconnected && online) {
            unawaited(_fetchTheme());
            unawaited(_fetchModels());
            unawaited(_fetchChats(syncActiveIfChanged: true));
            if (!_sseConnected) {
              unawaited(_connectSseEvents());
            }
          }
          return;
        }
      }
    } catch (_) {
      hadConnectionError = true;
    } finally {
      _isHealthPollInFlight = false;
    }

    if (mounted) {
      setState(() {
        _consecutiveHealthFailures += 1;
        if (hadConnectionError || _consecutiveHealthFailures >= 2) {
          _isDisconnected = true;
        }
        _health = _ServerHealth.offline;
      });
    }
  }

  Future<void> _reconnect() async {
    await _refreshAll();
    if (!_sseConnected) {
      unawaited(_connectSseEvents());
    }
  }

  Future<void> _fetchModels() async {
    try {
      final resp = await http
          .get(
            Uri.parse('$_baseUrl/v1/models'),
            headers: _clientHeaders,
          )
          .timeout(const Duration(seconds: 6));
      if (resp.statusCode >= 200 && resp.statusCode < 300) {
        final decoded = jsonDecode(resp.body);
        final rawList = decoded is Map ? decoded['data'] : decoded;
        if (rawList is List) {
          final parsed = <String>[];
          for (final item in rawList) {
            if (item is Map && item['id'] != null) {
              final id = item['id'].toString().trim();
              if (id.isNotEmpty && !parsed.contains(id)) {
                parsed.add(id);
              }
            } else if (item is String && item.trim().isNotEmpty) {
              if (!parsed.contains(item.trim())) {
                parsed.add(item.trim());
              }
            }
          }
          if (parsed.isNotEmpty && mounted) {
            setState(() {
              _models = parsed;
              if (!_models.contains(_selectedModel)) {
                _selectedModel = _models.contains('paios-local')
                    ? 'paios-local'
                    : _models.first;
              }
            });
          }
        }
      }
    } catch (_) {}
  }

  Future<void> _fetchChats({bool syncActiveIfChanged = false}) async {
    if (syncActiveIfChanged && _isChatsPollInFlight) return;
    _isChatsPollInFlight = true;
    try {
      final resp = await http
          .get(
            Uri.parse('$_baseUrl/paios/v1/chats'),
            headers: _clientHeaders,
          )
          .timeout(const Duration(seconds: 8));
      if (resp.statusCode >= 200 && resp.statusCode < 300) {
        final decoded = jsonDecode(resp.body);
        dynamic rawList;
        if (decoded is List) {
          rawList = decoded;
        } else if (decoded is Map) {
          rawList = decoded['chats'] ?? decoded['data'] ?? decoded['items'];
        }
        if (rawList is List) {
          final parsed = <_PhoneChatSummary>[];
          for (final entry in rawList) {
            if (entry is! Map) continue;
            final map = Map<String, dynamic>.from(entry);
            final id = (map['id'] ?? map['key'] ?? map['chatKey'] ?? '')
                .toString()
                .trim();
            if (id.isEmpty) continue;
            final name =
                (map['name'] ?? map['title'] ?? 'Untitled Chat').toString().trim();
            final count = (map['messageCount'] as num?)?.toInt() ??
                (map['count'] as num?)?.toInt() ??
                0;
            final updated =
                (map['updated'] ?? map['created'] ?? '').toString().trim();
            final pinned = map['pinned'] == true;
            parsed.add(
              _PhoneChatSummary(
                id: id,
                name: name.isEmpty ? 'Untitled Chat' : name,
                messageCount: count,
                updatedRaw: updated,
                pinned: pinned,
              ),
            );
          }
          if (!mounted) return;
          _PhoneChatSummary? activeSummary;
          if (_activeChatId != null) {
            for (final c in parsed) {
              if (c.id == _activeChatId) {
                activeSummary = c;
                break;
              }
            }
          }
          setState(() {
            _chats = parsed;
            if (activeSummary != null && activeSummary.name.isNotEmpty) {
              _currentChatTitle = activeSummary.name;
            }
          });
          if (syncActiveIfChanged &&
              activeSummary != null &&
              !_isSending &&
              !_isLoadingChat &&
              !_isSyncingActiveChat) {
            final changed = activeSummary.updatedRaw != _activeChatUpdatedRaw ||
                activeSummary.messageCount != _activeChatMessageCount;
            if (changed) {
              unawaited(_refreshActiveChatSilently(activeSummary.id));
            }
          }
        }
      }
    } catch (_) {
    } finally {
      _isChatsPollInFlight = false;
    }
  }

  Future<void> _refreshActiveChatSilently(String chatId) async {
    if (_isSending) return;
    if (_isSyncingActiveChat) {
      _pendingSilentRefreshChatId = chatId;
      return;
    }
    _isSyncingActiveChat = true;
    try {
      final encodedId = Uri.encodeComponent(chatId);
      final resp = await http
          .get(
            Uri.parse('$_baseUrl/paios/v1/chats/$encodedId'),
            headers: _clientHeaders,
          )
          .timeout(const Duration(seconds: 10));
      if (resp.statusCode >= 200 && resp.statusCode < 300) {
        final decoded = jsonDecode(resp.body);
        if (decoded is Map) {
          final map = Map<String, dynamic>.from(decoded);
          final chatObj = map['chat'] is Map
              ? Map<String, dynamic>.from(map['chat'] as Map)
              : map;
          final title =
              (chatObj['name'] ?? chatObj['title'] ?? _currentChatTitle)
                  .toString()
                  .trim();
          final updatedRaw =
              (chatObj['updated'] ?? chatObj['created'] ?? '').toString().trim();
          final dynamic rawHistory =
              chatObj['history'] ?? map['history'] ?? map['messages'];
          final parsedMessages = _parseHistoryMessages(rawHistory);
          final msgCount = (chatObj['messageCount'] as num?)?.toInt() ??
              (chatObj['count'] as num?)?.toInt() ??
              parsedMessages.length;

          if (!mounted || _isSending || _activeChatId != chatId) return;

          final bool hadNewMessages = parsedMessages.length > _messages.length;
          bool isNearBottom = true;
          if (_scrollController.hasClients) {
            final pos = _scrollController.position;
            isNearBottom = (pos.maxScrollExtent - pos.pixels) < 120.0;
          }

          setState(() {
            if (title.isNotEmpty) {
              _currentChatTitle = title;
            }
            _activeChatUpdatedRaw = updatedRaw;
            _activeChatMessageCount = msgCount;
            _messages
              ..clear()
              ..addAll(parsedMessages);
          });

          if (hadNewMessages && isNearBottom) {
            _scrollToBottom();
          }
        }
      }
    } catch (_) {
    } finally {
      _isSyncingActiveChat = false;
      final pendingId = _pendingSilentRefreshChatId;
      _pendingSilentRefreshChatId = null;
      if (pendingId != null &&
          mounted &&
          !_isSending &&
          _activeChatId == pendingId) {
        unawaited(_refreshActiveChatSilently(pendingId));
      }
    }
  }

  Future<void> _openPhoneChat(_PhoneChatSummary chat, {bool closeDrawer = false}) async {
    if (closeDrawer && (_scaffoldKey.currentState?.isDrawerOpen ?? false)) {
      Navigator.of(context).pop();
    }
    if (_isStreaming) {
      _stopStreaming();
    }
    setState(() {
      _activeChatId = chat.id;
      _activeChatUpdatedRaw = chat.updatedRaw;
      _activeChatMessageCount = chat.messageCount;
      _currentChatTitle = chat.name;
      _activeSessionId = chat.id;
      _isLoadingChat = true;
      _messages.clear();
    });

    try {
      final encodedId = Uri.encodeComponent(chat.id);
      final resp = await http
          .get(
            Uri.parse('$_baseUrl/paios/v1/chats/$encodedId'),
            headers: _clientHeaders,
          )
          .timeout(const Duration(seconds: 10));
      if (resp.statusCode >= 200 && resp.statusCode < 300) {
        final decoded = jsonDecode(resp.body);
        if (decoded is Map) {
          final map = Map<String, dynamic>.from(decoded);
          final chatObj = map['chat'] is Map
              ? Map<String, dynamic>.from(map['chat'] as Map)
              : map;
          final title =
              (chatObj['name'] ?? chatObj['title'] ?? chat.name).toString().trim();
          final updatedRaw =
              (chatObj['updated'] ?? chatObj['created'] ?? chat.updatedRaw)
                  .toString()
                  .trim();
          final dynamic rawHistory =
              chatObj['history'] ?? map['history'] ?? map['messages'];
          final parsedMessages = _parseHistoryMessages(rawHistory);
          final msgCount = (chatObj['messageCount'] as num?)?.toInt() ??
              (chatObj['count'] as num?)?.toInt() ??
              parsedMessages.length;
          if (!mounted) return;
          setState(() {
            _currentChatTitle = title.isEmpty ? chat.name : title;
            _activeChatUpdatedRaw = updatedRaw;
            _activeChatMessageCount = msgCount;
            _messages
              ..clear()
              ..addAll(parsedMessages);
            _isLoadingChat = false;
          });
          _scrollToBottom(immediate: true);
          return;
        }
      }
      if (!mounted) return;
      setState(() => _isLoadingChat = false);
      _showSnack('Failed to load chat (${resp.statusCode})');
    } catch (e) {
      if (!mounted) return;
      setState(() => _isLoadingChat = false);
      _showSnack('Could not load chat: $e');
    }
  }

  DateTime? _parseMessageTimestamp(dynamic raw) {
    if (raw == null) return null;
    if (raw is DateTime) return raw;
    if (raw is int) return DateTime.fromMillisecondsSinceEpoch(raw);
    if (raw is num) return DateTime.fromMillisecondsSinceEpoch(raw.toInt());
    if (raw is String) {
      final trimmed = raw.trim();
      if (trimmed.isEmpty) return null;
      final asInt = int.tryParse(trimmed);
      if (asInt != null) {
        return DateTime.fromMillisecondsSinceEpoch(asInt);
      }
      final asDouble = double.tryParse(trimmed);
      if (asDouble != null && asDouble.isFinite) {
        return DateTime.fromMillisecondsSinceEpoch(asDouble.toInt());
      }
      return DateTime.tryParse(trimmed);
    }
    return null;
  }

  List<_ChatMessage> _parseHistoryMessages(dynamic rawHistory) {
    dynamic listCandidate = rawHistory;
    if (rawHistory is String && rawHistory.trim().isNotEmpty) {
      try {
        listCandidate = jsonDecode(rawHistory);
      } catch (_) {
        return <_ChatMessage>[];
      }
    }
    if (listCandidate is! List) return <_ChatMessage>[];

    final result = <_ChatMessage>[];
    for (final item in listCandidate) {
      if (item is! Map) continue;
      final m = Map<String, dynamic>.from(item);
      final userField = (m['user'] ?? m['role'] ?? '').toString().trim();
      final isUser =
          userField == 'User' || userField.toLowerCase() == 'user';
      final messageText =
          (m['message'] ?? m['content'] ?? '').toString();
      final thought = (m['thoughtProcess'] ??
              m['thoughts'] ??
              m['reasoning_content'] ??
              m['thought'] ??
              '')
          .toString()
          .trim();
      final author = (m['author'] ?? (isUser ? 'You' : 'PAIOS'))
          .toString()
          .trim();
      final rawTime = m['time'] ?? m['timestamp'];
      final timeRaw = rawTime?.toString();
      final timestamp = _parseMessageTimestamp(rawTime);
      final rawImageUrl =
          (m['imageUrl'] ?? m['image_url'] ?? '').toString().trim();

      if (messageText.isEmpty && thought.isEmpty && rawImageUrl.isEmpty) {
        continue;
      }
      result.add(
        _ChatMessage(
          isUser: isUser,
          text: messageText,
          thoughtProcess: thought,
          author: author.isEmpty ? (isUser ? 'You' : 'PAIOS') : author,
          timeRaw: timeRaw,
          timestamp: timestamp,
          imageUrl: rawImageUrl.isEmpty ? null : rawImageUrl,
        ),
      );
    }
    return result;
  }

  void _startNewChat({bool closeDrawer = false}) {
    if (closeDrawer && (_scaffoldKey.currentState?.isDrawerOpen ?? false)) {
      Navigator.of(context).pop();
    }
    if (_isStreaming) {
      _stopStreaming();
    }
    setState(() {
      _activeChatId = null;
      _activeChatUpdatedRaw = '';
      _activeChatMessageCount = 0;
      _currentChatTitle = 'New Chat';
      _activeSessionId = _newSessionId();
      _messages.clear();
    });
    _composerFocusNode.requestFocus();
  }

  void _stopStreaming() {
    _activeStreamClient?.close();
    _activeStreamClient = null;
    if (mounted) {
      setState(() {
        _isStreaming = false;
        for (final msg in _messages) {
          msg.isStreaming = false;
        }
      });
    }
  }

  Future<void> _sendMessage([String? presetPrompt]) async {
    final text = (presetPrompt ?? _composerController.text).trim();
    if (text.isEmpty || _isStreaming) return;

    if (presetPrompt == null) {
      _composerController.clear();
    }

    final now = DateTime.now();
    final userMsg = _ChatMessage(
      isUser: true,
      text: text,
      author: 'You',
      timestamp: now,
    );
    final assistantMsg = _ChatMessage(
      isUser: false,
      text: '',
      thoughtProcess: '',
      author: _selectedModel == 'paios-local' ? 'PAIOS' : _selectedModel,
      timestamp: now,
      isStreaming: true,
    );

    setState(() {
      if (_messages.isEmpty && _currentChatTitle == 'New Chat') {
        _currentChatTitle = text.replaceAll(RegExp(r'\s+'), ' ').trim();
      }
      _messages.add(userMsg);
      _messages.add(assistantMsg);
      _isStreaming = true;
    });
    _scrollToBottom();

    // Build OpenAI-compatible conversation history up to and including the new user prompt.
    final payloadMessages = <Map<String, String>>[];
    for (int i = 0; i < _messages.length - 1; i++) {
      final msg = _messages[i];
      if (msg.isError) continue;
      payloadMessages.add(<String, String>{
        'role': msg.isUser ? 'user' : 'assistant',
        'content': msg.text,
      });
    }

    final client = http.Client();
    _activeStreamClient = client;
    String? capturedChatId;

    try {
      final req = http.Request(
        'POST',
        Uri.parse('$_baseUrl/v1/chat/completions'),
      );
      req.headers.addAll(_clientHeaders);
      req.headers['Content-Type'] = 'application/json';
      req.headers['Accept'] = 'text/event-stream, application/json';
      req.body = jsonEncode(<String, dynamic>{
        'model': _selectedModel,
        'messages': payloadMessages,
        'session_id': _activeChatId ?? _activeSessionId,
        'stream': true,
      });

      final streamedResponse = await client.send(req);
      if (streamedResponse.statusCode < 200 ||
          streamedResponse.statusCode >= 300) {
        final errBody = await streamedResponse.stream.bytesToString();
        String errText = 'HTTP ${streamedResponse.statusCode}';
        try {
          final errJson = jsonDecode(errBody);
          if (errJson is Map && errJson['error'] is Map) {
            errText =
                errJson['error']['message']?.toString() ?? errText;
          } else if (errBody.trim().isNotEmpty) {
            errText = '$errText: ${errBody.trim()}';
          }
        } catch (_) {
          if (errBody.trim().isNotEmpty) {
            errText = '$errText: ${errBody.trim()}';
          }
        }
        throw Exception(errText);
      }

      final contentType =
          (streamedResponse.headers['content-type'] ?? '').toLowerCase();

      if (contentType.contains('application/json') &&
          !contentType.contains('text/event-stream')) {
        // Non-streaming JSON fallback.
        final bodyStr = await streamedResponse.stream.bytesToString();
        final id = _applyCompletionJson(bodyStr, assistantMsg);
        if (id != null && id.isNotEmpty) {
          capturedChatId = id;
        }
      } else {
        // SSE stream parsing.
        final rawBuffer = StringBuffer();
        bool sawSseData = false;

        await for (final line in streamedResponse.stream
            .transform(utf8.decoder)
            .transform(const LineSplitter())) {
          if (!mounted) break;
          rawBuffer.writeln(line);
          final trimmed = line.trim();
          if (trimmed.isEmpty) continue;
          if (!trimmed.startsWith('data:')) continue;

          sawSseData = true;
          final dataPayload = trimmed.substring(5).trim();
          if (dataPayload == '[DONE]') {
            break;
          }
          final id = _applySsePayload(dataPayload, assistantMsg);
          if (id != null && id.isNotEmpty) {
            capturedChatId = id;
          }
        }

        // Fallback if server returned raw JSON without SSE content-type header.
        if (!sawSseData && rawBuffer.toString().trim().isNotEmpty) {
          final id =
              _applyCompletionJson(rawBuffer.toString().trim(), assistantMsg);
          if (id != null && id.isNotEmpty) {
            capturedChatId = id;
          }
        }
      }

      if (mounted) {
        setState(() {
          assistantMsg.isStreaming = false;
          if (assistantMsg.text.trim().isEmpty &&
              assistantMsg.thoughtProcess.trim().isEmpty) {
            assistantMsg.text = '_No response returned._';
          }
          _isStreaming = false;
          if (capturedChatId != null && capturedChatId.isNotEmpty) {
            _activeChatId = capturedChatId;
            _activeSessionId = capturedChatId;
          }
        });
        _scrollToBottom();
        final String? refreshId = _activeChatId;
        if (refreshId != null && refreshId.isNotEmpty) {
          unawaited(_refreshActiveChatSilently(refreshId));
        }
        unawaited(_fetchChats());
        unawaited(_fetchHealth());
      }
    } catch (e) {
      if (!mounted) return;
      final wasCancelled = _activeStreamClient != client;
      setState(() {
        assistantMsg.isStreaming = false;
        _isStreaming = false;
        if (!wasCancelled) {
          assistantMsg.isError = true;
          if (assistantMsg.text.trim().isEmpty) {
            assistantMsg.text = 'Error: $e';
          } else {
            assistantMsg.text = '${assistantMsg.text}\n\n_Error: ${e}_';
          }
        }
      });
    } finally {
      if (_activeStreamClient == client) {
        _activeStreamClient = null;
      }
      client.close();
    }
  }

  String? _extractPaiosChatId(Map<dynamic, dynamic> decoded) {
    final raw = decoded['paios_chat_id'] ??
        decoded['chat_id'] ??
        decoded['chatKey'];
    if (raw == null) return null;
    final trimmed = raw.toString().trim();
    return trimmed.isEmpty ? null : trimmed;
  }

  String? _applySsePayload(String jsonStr, _ChatMessage target) {
    try {
      final decoded = jsonDecode(jsonStr);
      if (decoded is! Map) return null;
      final capturedId = _extractPaiosChatId(decoded);
      final choices = decoded['choices'];
      if (choices is! List || choices.isEmpty) return capturedId;
      final first = choices.first;
      if (first is! Map) return capturedId;

      final delta = first['delta'];
      final message = first['message'];
      String contentChunk = '';
      String reasoningChunk = '';

      if (delta is Map) {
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
        }
      }

      if (contentChunk.isNotEmpty || reasoningChunk.isNotEmpty) {
        setState(() {
          if (contentChunk.isNotEmpty) {
            target.text += contentChunk;
          }
          if (reasoningChunk.isNotEmpty) {
            target.thoughtProcess += reasoningChunk;
          }
        });
        _scrollToBottom();
      }
      return capturedId;
    } catch (_) {
      // Ignore malformed/partial SSE keep-alive lines.
      return null;
    }
  }

  String? _applyCompletionJson(String bodyStr, _ChatMessage target) {
    try {
      final decoded = jsonDecode(bodyStr);
      if (decoded is! Map) return null;
      final capturedId = _extractPaiosChatId(decoded);
      final choices = decoded['choices'];
      if (choices is! List || choices.isEmpty) return capturedId;
      final first = choices.first;
      if (first is! Map) return capturedId;
      final msg = first['message'];
      if (msg is Map) {
        final content = (msg['content'] ?? '').toString();
        final reasoning =
            (msg['reasoning_content'] ?? msg['thought'] ?? '').toString();
        if (mounted) {
          setState(() {
            target.text = content;
            if (reasoning.isNotEmpty) {
              target.thoughtProcess = reasoning;
            }
          });
        }
      }
      return capturedId;
    } catch (_) {
      return null;
    }
  }

  void _scrollToBottom({bool immediate = false}) {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!_scrollController.hasClients) return;
      final maxExtent = _scrollController.position.maxScrollExtent;
      if (immediate) {
        _scrollController.jumpTo(maxExtent);
      } else {
        _scrollController.animateTo(
          maxExtent,
          duration: const Duration(milliseconds: 180),
          curve: Curves.easeOut,
        );
      }
    });
  }

  void _showSnack(String message) {
    if (!mounted) return;
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(
        SnackBar(
          content: Text(message),
          behavior: SnackBarBehavior.floating,
          duration: const Duration(seconds: 2),
        ),
      );
  }

  String _formatChatSubtitle(_PhoneChatSummary chat) {
    final parts = <String>[];
    if (chat.messageCount > 0) {
      parts.add('${chat.messageCount} msg${chat.messageCount == 1 ? '' : 's'}');
    }
    final tsMs = int.tryParse(chat.updatedRaw);
    if (tsMs != null && tsMs > 0) {
      final dt = DateTime.fromMillisecondsSinceEpoch(tsMs);
      final now = DateTime.now();
      if (dt.year == now.year && dt.month == now.month && dt.day == now.day) {
        final hh = dt.hour.toString().padLeft(2, '0');
        final mm = dt.minute.toString().padLeft(2, '0');
        parts.add('$hh:$mm');
      } else {
        parts.add('${dt.month}/${dt.day}');
      }
    }
    return parts.isEmpty ? 'Synced from phone' : parts.join(' · ');
  }

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (context, constraints) {
        final isWide = constraints.maxWidth >= _wideBreakpoint;
        if (isWide) {
          return Scaffold(
            key: _scaffoldKey,
            body: Row(
              children: [
                SizedBox(
                  width: _sidebarWidth,
                  child: _buildSidebar(isInDrawer: false),
                ),
                const VerticalDivider(width: 1, thickness: 1),
                Expanded(child: _buildChatPane(isWide: true)),
              ],
            ),
          );
        }

        return Scaffold(
          key: _scaffoldKey,
          drawer: Drawer(
            width: _sidebarWidth + 16,
            child: _buildSidebar(isInDrawer: true),
          ),
          body: _buildChatPane(isWide: false),
        );
      },
    );
  }

  Widget _buildSidebar({required bool isInDrawer}) {
    final theme = Theme.of(context);
    final cs = theme.colorScheme;

    return Material(
      color: cs.surfaceContainerLow,
      child: SafeArea(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            // Branding header
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 16, 12, 10),
              child: Row(
                children: [
                  Container(
                    width: 36,
                    height: 36,
                    decoration: BoxDecoration(
                      color: cs.primaryContainer,
                      borderRadius: BorderRadius.circular(10),
                    ),
                    child: Icon(
                      Icons.auto_awesome_rounded,
                      size: 20,
                      color: cs.onPrimaryContainer,
                    ),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          'PAIOS',
                          style: theme.textTheme.titleMedium?.copyWith(
                            fontWeight: FontWeight.w700,
                            letterSpacing: 0.4,
                          ),
                        ),
                        Text(
                          'Local AI Server',
                          style: theme.textTheme.labelSmall?.copyWith(
                            color: cs.onSurfaceVariant,
                          ),
                        ),
                      ],
                    ),
                  ),
                  IconButton(
                    tooltip: 'Refresh server & chats',
                    onPressed: _isRefreshing ? null : _refreshAll,
                    icon: _isRefreshing
                        ? const SizedBox(
                            width: 16,
                            height: 16,
                            child: CircularProgressIndicator(strokeWidth: 2),
                          )
                        : const Icon(Icons.refresh_rounded, size: 20),
                  ),
                ],
              ),
            ),

            // Connection status pill
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 14),
              child: _buildStatusPill(theme),
            ),
            const SizedBox(height: 12),

            // New Chat button
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 14),
              child: FilledButton.tonalIcon(
                onPressed: () => _startNewChat(closeDrawer: isInDrawer),
                icon: const Icon(Icons.add_rounded, size: 18),
                label: const Text('New Chat'),
                style: FilledButton.styleFrom(
                  minimumSize: const Size.fromHeight(42),
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(12),
                  ),
                ),
              ),
            ),
            const SizedBox(height: 12),

            // Model selector
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 14),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    'MODEL',
                    style: theme.textTheme.labelSmall?.copyWith(
                      color: cs.onSurfaceVariant,
                      fontWeight: FontWeight.w600,
                      letterSpacing: 0.8,
                    ),
                  ),
                  const SizedBox(height: 6),
                  Container(
                    padding: const EdgeInsets.symmetric(horizontal: 12),
                    decoration: BoxDecoration(
                      color: cs.surfaceContainerHigh,
                      borderRadius: BorderRadius.circular(12),
                      border: Border.all(
                        color: cs.outlineVariant.withValues(alpha: 0.5),
                      ),
                    ),
                    child: DropdownButtonHideUnderline(
                      child: DropdownButton<String>(
                        value: _models.contains(_selectedModel)
                            ? _selectedModel
                            : _models.first,
                        isExpanded: true,
                        borderRadius: BorderRadius.circular(12),
                        style: theme.textTheme.bodyMedium?.copyWith(
                          color: cs.onSurface,
                        ),
                        items: _models
                            .map(
                              (m) => DropdownMenuItem<String>(
                                value: m,
                                child: Text(
                                  m,
                                  overflow: TextOverflow.ellipsis,
                                ),
                              ),
                            )
                            .toList(),
                        onChanged: _isStreaming
                            ? null
                            : (value) {
                                if (value != null) {
                                  setState(() => _selectedModel = value);
                                }
                              },
                      ),
                    ),
                  ),
                ],
              ),
            ),

            const SizedBox(height: 16),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 16),
              child: Row(
                children: [
                  Text(
                    'PHONE CHATS',
                    style: theme.textTheme.labelSmall?.copyWith(
                      color: cs.onSurfaceVariant,
                      fontWeight: FontWeight.w600,
                      letterSpacing: 0.8,
                    ),
                  ),
                  const Spacer(),
                  if (_chats.isNotEmpty)
                    Text(
                      '${_chats.length}',
                      style: theme.textTheme.labelSmall?.copyWith(
                        color: cs.onSurfaceVariant,
                      ),
                    ),
                ],
              ),
            ),
            const SizedBox(height: 6),

            // Synced chats list
            Expanded(
              child: _chats.isEmpty
                  ? Center(
                      child: Padding(
                        padding: const EdgeInsets.all(20),
                        child: Text(
                          _health.online
                              ? 'No synced chats yet.\nStart a conversation!'
                              : 'Connect to your phone to view synced chats.',
                          textAlign: TextAlign.center,
                          style: theme.textTheme.bodySmall?.copyWith(
                            color: cs.onSurfaceVariant,
                          ),
                        ),
                      ),
                    )
                  : ListView.builder(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 8,
                        vertical: 4,
                      ),
                      itemCount: _chats.length,
                      itemBuilder: (context, index) {
                        final chat = _chats[index];
                        final selected = chat.id == _activeChatId;
                        return Padding(
                          padding: const EdgeInsets.only(bottom: 2),
                          child: ListTile(
                            dense: true,
                            selected: selected,
                            selectedTileColor:
                                cs.secondaryContainer.withValues(alpha: 0.7),
                            shape: RoundedRectangleBorder(
                              borderRadius: BorderRadius.circular(10),
                            ),
                            leading: Icon(
                              chat.pinned
                                  ? Icons.push_pin_rounded
                                  : Icons.chat_bubble_outline_rounded,
                              size: 17,
                              color: selected
                                  ? cs.onSecondaryContainer
                                  : cs.onSurfaceVariant,
                            ),
                            title: Text(
                              chat.name,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: theme.textTheme.bodyMedium?.copyWith(
                                fontWeight: selected
                                    ? FontWeight.w600
                                    : FontWeight.normal,
                              ),
                            ),
                            subtitle: Text(
                              _formatChatSubtitle(chat),
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: theme.textTheme.labelSmall?.copyWith(
                                color: cs.onSurfaceVariant,
                              ),
                            ),
                            onTap: () => _openPhoneChat(
                              chat,
                              closeDrawer: isInDrawer,
                            ),
                          ),
                        );
                      },
                    ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildStatusPill(ThemeData theme) {
    final cs = theme.colorScheme;
    final online = _health.online;
    final busy = _health.isGenerating || _isStreaming;
    final statusColor = online ? const Color(0xFF22C55E) : cs.error;

    return Container(
      padding: const EdgeInsets.all(10),
      decoration: BoxDecoration(
        color: cs.surfaceContainerHigh,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(
          color: statusColor.withValues(alpha: 0.35),
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Container(
                width: 8,
                height: 8,
                decoration: BoxDecoration(
                  color: statusColor,
                  shape: BoxShape.circle,
                ),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  online ? 'Server Running' : 'Server Offline',
                  style: theme.textTheme.labelMedium?.copyWith(
                    fontWeight: FontWeight.w700,
                    color: online ? cs.onSurface : cs.error,
                  ),
                ),
              ),
              if (_health.isDemoMode)
                Container(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                  decoration: BoxDecoration(
                    color: cs.tertiaryContainer,
                    borderRadius: BorderRadius.circular(6),
                  ),
                  child: Text(
                    'DEMO',
                    style: theme.textTheme.labelSmall?.copyWith(
                      color: cs.onTertiaryContainer,
                      fontWeight: FontWeight.w700,
                      fontSize: 10,
                    ),
                  ),
                ),
              const SizedBox(width: 4),
              InkWell(
                borderRadius: BorderRadius.circular(6),
                onTap: _isRefreshing ? null : _fetchHealth,
                child: Padding(
                  padding: const EdgeInsets.all(2),
                  child: Icon(
                    Icons.sync_rounded,
                    size: 15,
                    color: cs.onSurfaceVariant,
                  ),
                ),
              ),
            ],
          ),
          if (online) ...[
            if (_health.modelName.isNotEmpty) ...[
              const SizedBox(height: 5),
              Text(
                _health.modelName,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: theme.textTheme.labelSmall?.copyWith(
                  color: cs.onSurfaceVariant,
                ),
              ),
            ],
            const SizedBox(height: 6),
            Row(
              children: [
                if (busy) ...[
                  SizedBox(
                    width: 10,
                    height: 10,
                    child: CircularProgressIndicator(
                      strokeWidth: 1.8,
                      color: cs.primary,
                    ),
                  ),
                  const SizedBox(width: 5),
                  Text(
                    'Generating',
                    style: theme.textTheme.labelSmall?.copyWith(
                      color: cs.primary,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ] else ...[
                  Icon(
                    Icons.bolt_rounded,
                    size: 13,
                    color: cs.onSurfaceVariant,
                  ),
                  const SizedBox(width: 3),
                  Text(
                    'Idle',
                    style: theme.textTheme.labelSmall?.copyWith(
                      color: cs.onSurfaceVariant,
                    ),
                  ),
                ],
                const Spacer(),
                Icon(
                  Icons.bar_chart_rounded,
                  size: 13,
                  color: cs.onSurfaceVariant,
                ),
                const SizedBox(width: 3),
                Text(
                  '${_health.requestsServed} reqs',
                  style: theme.textTheme.labelSmall?.copyWith(
                    color: cs.onSurfaceVariant,
                  ),
                ),
              ],
            ),
          ],
        ],
      ),
    );
  }

  Widget _buildChatPane({required bool isWide}) {
    final theme = Theme.of(context);
    final cs = theme.colorScheme;

    return Column(
      children: [
        // Top bar
        Container(
          height: 58,
          padding: const EdgeInsets.symmetric(horizontal: 12),
          decoration: BoxDecoration(
            color: cs.surface,
            border: Border(
              bottom: BorderSide(
                color: cs.outlineVariant.withValues(alpha: 0.35),
              ),
            ),
          ),
          child: Row(
            children: [
              if (!isWide)
                IconButton(
                  tooltip: 'Open sidebar',
                  icon: const Icon(Icons.menu_rounded),
                  onPressed: () => _scaffoldKey.currentState?.openDrawer(),
                ),
              Expanded(
                child: Column(
                  mainAxisAlignment: MainAxisAlignment.center,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      _currentChatTitle,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: theme.textTheme.titleSmall?.copyWith(
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                    Text(
                      '$_selectedModel · $_baseUrl',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: theme.textTheme.labelSmall?.copyWith(
                        color: cs.onSurfaceVariant,
                      ),
                    ),
                  ],
                ),
              ),
              IconButton(
                tooltip: widget.isDarkMode
                    ? 'Switch to light theme'
                    : 'Switch to dark theme',
                onPressed: widget.onToggleTheme,
                icon: Icon(
                  widget.isDarkMode
                      ? Icons.light_mode_rounded
                      : Icons.dark_mode_rounded,
                  size: 20,
                ),
              ),
            ],
          ),
        ),

        if (_isDisconnected) _buildDisconnectedBanner(theme),

        // Messages area
        Expanded(
          child: _isLoadingChat
              ? const Center(child: CircularProgressIndicator())
              : _messages.isEmpty
                  ? _buildEmptyState(theme)
                  : Center(
                      child: ConstrainedBox(
                        constraints: const BoxConstraints(maxWidth: 860),
                        child: ListView.builder(
                          controller: _scrollController,
                          padding: const EdgeInsets.symmetric(
                            horizontal: 14,
                            vertical: 16,
                          ),
                          itemCount: _messages.length,
                          itemBuilder: (context, index) {
                            return _buildMessageBubble(theme, _messages[index]);
                          },
                        ),
                      ),
                    ),
        ),

        // Bottom composer
        _buildComposer(theme),
      ],
    );
  }

  Widget _buildEmptyState(ThemeData theme) {
    final cs = theme.colorScheme;
    final suggestions = <String>[
      'What tools do you have available right now?',
      'Summarize what PAIOS Local AI can do on-device.',
      'Write a clean Dart function to debounce search input.',
    ];

    return Center(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 600),
        child: SingleChildScrollView(
          padding: const EdgeInsets.all(24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Container(
                width: 56,
                height: 56,
                decoration: BoxDecoration(
                  color: cs.primaryContainer,
                  borderRadius: BorderRadius.circular(16),
                ),
                child: Icon(
                  Icons.auto_awesome_rounded,
                  size: 28,
                  color: cs.onPrimaryContainer,
                ),
              ),
              const SizedBox(height: 16),
              Text(
                'PAIOS — Local AI',
                style: theme.textTheme.headlineSmall?.copyWith(
                  fontWeight: FontWeight.w700,
                ),
              ),
              const SizedBox(height: 6),
              Text(
                _health.online
                    ? 'Connected to your phone on $_baseUrl using $_selectedModel.'
                    : 'Server appears offline at $_baseUrl. Reopen PAIOS on your phone or check your connection.',
                textAlign: TextAlign.center,
                style: theme.textTheme.bodyMedium?.copyWith(
                  color: cs.onSurfaceVariant,
                ),
              ),
              const SizedBox(height: 24),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                alignment: WrapAlignment.center,
                children: suggestions
                    .map(
                      (prompt) => ActionChip(
                        label: Text(prompt),
                        onPressed: _isStreaming
                            ? null
                            : () => _sendMessage(prompt),
                      ),
                    )
                    .toList(),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildDisconnectedBanner(ThemeData theme) {
    final cs = theme.colorScheme;
    return Material(
      color: cs.errorContainer,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
        child: Row(
          children: [
            Icon(
              Icons.cloud_off_rounded,
              size: 18,
              color: cs.onErrorContainer,
            ),
            const SizedBox(width: 10),
            Expanded(
              child: Text(
                'Disconnected from PAIOS — reopen PAIOS on your phone or check your connection',
                style: theme.textTheme.bodySmall?.copyWith(
                  color: cs.onErrorContainer,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ),
            const SizedBox(width: 10),
            FilledButton.tonal(
              onPressed: _isRefreshing ? null : _reconnect,
              style: FilledButton.styleFrom(
                backgroundColor: cs.error,
                foregroundColor: cs.onError,
                visualDensity: VisualDensity.compact,
                padding: const EdgeInsets.symmetric(
                  horizontal: 12,
                  vertical: 6,
                ),
              ),
              child: const Text('Reconnect'),
            ),
          ],
        ),
      ),
    );
  }

  _ToolMessageInfo? _detectToolMessage(_ChatMessage msg) {
    final trimmed = msg.text.trim();
    if (trimmed.isEmpty) return null;

    final upper = trimmed.toUpperCase();
    if (upper.startsWith('[TOOL RESULT:') || upper.startsWith('[TOOL ERROR:')) {
      final isError = upper.startsWith('[TOOL ERROR:');
      final prefixLen = isError ? '[TOOL ERROR:'.length : '[TOOL RESULT:'.length;
      final rest = trimmed.substring(prefixLen).trim();

      String title = isError ? 'Tool Error' : 'Tool Result';
      String payload = rest;

      final firstBracket = rest.indexOf(']');
      if (firstBracket >= 0) {
        final headerPart = rest.substring(0, firstBracket).trim();
        final afterBracket = rest.substring(firstBracket + 1).trim();
        if (headerPart.isNotEmpty &&
            headerPart.length <= 48 &&
            !headerPart.contains('{') &&
            !headerPart.contains('\n')) {
          title = '$title · $headerPart';
          payload = afterBracket.isNotEmpty ? afterBracket : headerPart;
        } else if (rest.endsWith(']') && afterBracket.isEmpty) {
          payload = rest.substring(0, rest.length - 1).trim();
        }
      }

      final pretty = _tryPrettyPrintJson(payload.isEmpty ? trimmed : payload);
      return _ToolMessageInfo(
        kind: isError
            ? _ToolMessageKind.toolError
            : _ToolMessageKind.toolResult,
        title: title,
        badge: isError ? 'ERROR' : 'RESULT',
        prettyPayload: pretty,
      );
    }

    String jsonCandidate = trimmed;
    if (jsonCandidate.startsWith('```')) {
      final fenceMatch = RegExp(
        r'^```(?:json)?\s*([\s\S]*?)\s*```$',
        caseSensitive: false,
      ).firstMatch(jsonCandidate);
      if (fenceMatch != null) {
        jsonCandidate = (fenceMatch.group(1) ?? '').trim();
      }
    }

    if (jsonCandidate.startsWith('{') && jsonCandidate.endsWith('}')) {
      try {
        final decoded = jsonDecode(jsonCandidate);
        if (decoded is Map &&
            (decoded.containsKey('tool') || decoded.containsKey('action'))) {
          final toolName = (decoded['tool'] ?? decoded['action'] ?? '')
              .toString()
              .trim();
          final appName = (decoded['app'] ?? '').toString().trim();
          final title = toolName.isNotEmpty ? toolName : 'Tool Call';
          final pretty = const JsonEncoder.withIndent('  ').convert(decoded);
          return _ToolMessageInfo(
            kind: _ToolMessageKind.toolCall,
            title: title,
            badge: appName.isNotEmpty ? appName : 'TOOL',
            prettyPayload: pretty,
          );
        }
      } catch (_) {}
    }

    return null;
  }

  String _tryPrettyPrintJson(String raw) {
    final trimmed = raw.trim();
    if ((trimmed.startsWith('{') && trimmed.endsWith('}')) ||
        (trimmed.startsWith('[') && trimmed.endsWith(']'))) {
      try {
        final decoded = jsonDecode(trimmed);
        return const JsonEncoder.withIndent('  ').convert(decoded);
      } catch (_) {}
    }
    return trimmed;
  }

  Widget _buildToolChip(
    ThemeData theme,
    _ChatMessage msg,
    _ToolMessageInfo info,
  ) {
    final cs = theme.colorScheme;
    final isError = info.kind == _ToolMessageKind.toolError;
    final isCall = info.kind == _ToolMessageKind.toolCall;

    final IconData icon = isError
        ? Icons.error_outline_rounded
        : (isCall ? Icons.build_rounded : Icons.terminal_rounded);
    final Color accentColor = isError
        ? cs.error
        : (isCall ? cs.primary : cs.tertiary);
    final Color bgColor = isError
        ? cs.errorContainer.withValues(alpha: 0.45)
        : cs.surfaceContainerHigh;
    final Color borderColor = isError
        ? cs.error.withValues(alpha: 0.45)
        : cs.outlineVariant.withValues(alpha: 0.55);
    final Color badgeBg = isError
        ? cs.errorContainer
        : (isCall ? cs.primaryContainer : cs.secondaryContainer);
    final Color badgeFg = isError
        ? cs.onErrorContainer
        : (isCall ? cs.onPrimaryContainer : cs.onSecondaryContainer);

    return Align(
      alignment: Alignment.centerLeft,
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 680),
        child: Padding(
          padding: const EdgeInsets.only(bottom: 10),
          child: Container(
            decoration: BoxDecoration(
              color: bgColor,
              borderRadius: BorderRadius.circular(14),
              border: Border.all(color: borderColor),
            ),
            child: Theme(
              data: theme.copyWith(dividerColor: Colors.transparent),
              child: ExpansionTile(
                initiallyExpanded: false,
                dense: true,
                visualDensity: VisualDensity.compact,
                tilePadding: const EdgeInsets.symmetric(
                  horizontal: 12,
                  vertical: 0,
                ),
                childrenPadding: const EdgeInsets.fromLTRB(12, 0, 12, 10),
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(14),
                ),
                collapsedShape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(14),
                ),
                leading: Icon(icon, size: 17, color: accentColor),
                title: Row(
                  children: [
                    Flexible(
                      child: Text(
                        info.title,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: theme.textTheme.labelLarge?.copyWith(
                          fontFamily: isCall ? 'monospace' : null,
                          fontWeight: FontWeight.w600,
                          color: isError ? cs.onErrorContainer : cs.onSurface,
                        ),
                      ),
                    ),
                    if (info.badge != null && info.badge!.isNotEmpty) ...[
                      const SizedBox(width: 8),
                      Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 6,
                          vertical: 2,
                        ),
                        decoration: BoxDecoration(
                          color: badgeBg,
                          borderRadius: BorderRadius.circular(6),
                        ),
                        child: Text(
                          info.badge!,
                          style: theme.textTheme.labelSmall?.copyWith(
                            color: badgeFg,
                            fontWeight: FontWeight.w700,
                            fontSize: 10,
                          ),
                        ),
                      ),
                    ],
                  ],
                ),
                children: [
                  if (msg.thoughtProcess.trim().isNotEmpty) ...[
                    Align(
                      alignment: Alignment.centerLeft,
                      child: Padding(
                        padding: const EdgeInsets.only(bottom: 8),
                        child: Text(
                          msg.thoughtProcess.trim(),
                          style: theme.textTheme.bodySmall?.copyWith(
                            color: cs.onSurfaceVariant,
                            fontStyle: FontStyle.italic,
                          ),
                        ),
                      ),
                    ),
                  ],
                  Container(
                    width: double.infinity,
                    padding: const EdgeInsets.all(10),
                    decoration: BoxDecoration(
                      color: cs.surfaceContainerLowest,
                      borderRadius: BorderRadius.circular(10),
                      border: Border.all(
                        color: cs.outlineVariant.withValues(alpha: 0.4),
                      ),
                    ),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        Row(
                          children: [
                            Text(
                              isCall ? 'PAYLOAD' : 'OUTPUT',
                              style: theme.textTheme.labelSmall?.copyWith(
                                color: cs.onSurfaceVariant,
                                fontWeight: FontWeight.w600,
                                letterSpacing: 0.6,
                                fontSize: 10,
                              ),
                            ),
                            const Spacer(),
                            InkWell(
                              borderRadius: BorderRadius.circular(6),
                              onTap: () {
                                Clipboard.setData(
                                  ClipboardData(text: info.prettyPayload),
                                );
                                _showSnack('Copied to clipboard');
                              },
                              child: Padding(
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 6,
                                  vertical: 2,
                                ),
                                child: Row(
                                  mainAxisSize: MainAxisSize.min,
                                  children: [
                                    Icon(
                                      Icons.copy_rounded,
                                      size: 13,
                                      color: cs.onSurfaceVariant,
                                    ),
                                    const SizedBox(width: 4),
                                    Text(
                                      'Copy',
                                      style: theme.textTheme.labelSmall
                                          ?.copyWith(
                                        color: cs.onSurfaceVariant,
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                            ),
                          ],
                        ),
                        const SizedBox(height: 6),
                        SelectableText(
                          info.prettyPayload,
                          style: theme.textTheme.bodySmall?.copyWith(
                            fontFamily: 'monospace',
                            fontSize: 12,
                            height: 1.4,
                            color: cs.onSurface,
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  String _resolveImageUrl(String rawUrl) {
    final trimmed = rawUrl.trim();
    if (trimmed.startsWith('http://') ||
        trimmed.startsWith('https://') ||
        trimmed.startsWith('data:')) {
      return trimmed;
    }
    if (trimmed.startsWith('/')) {
      return '$_baseUrl$trimmed';
    }
    return '$_baseUrl/$trimmed';
  }

  void _showFullScreenNetworkImage(String imageUrl) {
    showDialog<void>(
      context: context,
      barrierColor: Colors.black87,
      builder: (dialogContext) {
        return Dialog.fullscreen(
          backgroundColor: Colors.black87,
          child: Stack(
            children: [
              Positioned.fill(
                child: InteractiveViewer(
                  minScale: 0.5,
                  maxScale: 5.0,
                  child: Center(
                    child: Image.network(
                      imageUrl,
                      fit: BoxFit.contain,
                      errorBuilder: (context, error, stackTrace) {
                        return const Column(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Icon(
                              Icons.broken_image_outlined,
                              color: Colors.white70,
                              size: 48,
                            ),
                            SizedBox(height: 10),
                            Text(
                              'Image unavailable',
                              style: TextStyle(color: Colors.white70),
                            ),
                          ],
                        );
                      },
                    ),
                  ),
                ),
              ),
              Positioned(
                top: 16,
                right: 16,
                child: SafeArea(
                  child: IconButton.filledTonal(
                    icon: const Icon(Icons.close_rounded),
                    tooltip: 'Close',
                    onPressed: () => Navigator.of(dialogContext).pop(),
                  ),
                ),
              ),
            ],
          ),
        );
      },
    );
  }

  Widget _buildNetworkImageThumbnail(
    ThemeData theme,
    String imageUrl, {
    required bool isUser,
  }) {
    final cs = theme.colorScheme;
    final Color fallbackBg = isUser
        ? cs.onSecondary.withValues(alpha: 0.12)
        : cs.surfaceContainerHighest;
    final Color fallbackFg =
        isUser ? cs.onSecondary.withValues(alpha: 0.85) : cs.onSurfaceVariant;

    return GestureDetector(
      onTap: () => _showFullScreenNetworkImage(imageUrl),
      child: MouseRegion(
        cursor: SystemMouseCursors.click,
        child: ClipRRect(
          borderRadius: BorderRadius.circular(12),
          child: ConstrainedBox(
            constraints: const BoxConstraints(
              maxHeight: 220,
              maxWidth: 320,
            ),
            child: Image.network(
              imageUrl,
              fit: BoxFit.cover,
              loadingBuilder: (context, child, loadingProgress) {
                if (loadingProgress == null) return child;
                return Container(
                  width: 180,
                  height: 120,
                  color: fallbackBg,
                  alignment: Alignment.center,
                  child: SizedBox(
                    width: 22,
                    height: 22,
                    child: CircularProgressIndicator(
                      strokeWidth: 2,
                      color: fallbackFg,
                    ),
                  ),
                );
              },
              errorBuilder: (context, error, stackTrace) {
                return Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 14,
                    vertical: 12,
                  ),
                  decoration: BoxDecoration(
                    color: fallbackBg,
                    borderRadius: BorderRadius.circular(12),
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(
                        Icons.broken_image_outlined,
                        size: 18,
                        color: fallbackFg,
                      ),
                      const SizedBox(width: 8),
                      Text(
                        'Image unavailable',
                        style: theme.textTheme.labelMedium?.copyWith(
                          color: fallbackFg,
                        ),
                      ),
                    ],
                  ),
                );
              },
            ),
          ),
        ),
      ),
    );
  }

  MarkdownStyleSheet _buildAiMarkdownStyleSheet(
    ThemeData theme, {
    required bool isError,
  }) {
    final cs = theme.colorScheme;
    final textColor = isError ? cs.error : cs.onSurface;
    final codeStyle = (theme.textTheme.bodyMedium ?? const TextStyle()).copyWith(
      fontFamily: 'monospace',
      fontSize: 12.5,
      color: textColor,
      backgroundColor: Colors.transparent,
    );
    return MarkdownStyleSheet.fromTheme(theme).copyWith(
      p: theme.textTheme.bodyMedium?.copyWith(
        color: textColor,
        height: 1.45,
      ),
      a: TextStyle(
        color: cs.primary,
        decoration: TextDecoration.underline,
        decorationColor: cs.primary,
      ),
      code: codeStyle,
      codeblockPadding: const EdgeInsets.all(10),
      codeblockDecoration: BoxDecoration(
        color: cs.surfaceContainerHighest.withValues(alpha: 0.7),
        borderRadius: BorderRadius.circular(10),
        border: Border.all(
          color: cs.outlineVariant.withValues(alpha: 0.35),
        ),
      ),
      blockquotePadding:
          const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
      blockquoteDecoration: BoxDecoration(
        color: cs.surfaceContainerHighest.withValues(alpha: 0.4),
        borderRadius: BorderRadius.circular(8),
        border: Border(
          left: BorderSide(color: cs.primary, width: 3),
        ),
      ),
    );
  }

  Widget _buildMessageBubble(ThemeData theme, _ChatMessage msg) {
    final toolInfo = _detectToolMessage(msg);
    if (toolInfo != null) {
      return _buildToolChip(theme, msg, toolInfo);
    }

    final trimmedThought = msg.thoughtProcess.trim();
    final hasThought = trimmedThought.isNotEmpty;
    final waitingFirstToken = msg.isStreaming && msg.text.isEmpty;
    final rawImageUrl = msg.imageUrl?.trim() ?? '';
    final String? resolvedImageUrl =
        rawImageUrl.isNotEmpty ? _resolveImageUrl(rawImageUrl) : null;

    final chatMessage = ChatMessage(
      sender: msg.isUser ? 'User' : 'Gemini',
      message: msg.text,
      isUser: msg.isUser,
      author: msg.author,
      timestamp: msg.timestamp,
      thoughts: hasThought ? trimmedThought : null,
      isThinkingStreaming: msg.isStreaming && hasThought && msg.text.isEmpty,
      isLoading: waitingFirstToken,
      loadingLabel: waitingFirstToken ? 'Thinking…' : null,
    );

    final aiStyleSheet = _buildAiMarkdownStyleSheet(
      theme,
      isError: msg.isError,
    );

    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 2),
      child: ChatMessageBubble(
        showAvatar: false,
        thoughtProcessLabel: 'Thought process',
        thinkingInProgressLabel: 'Thinking…',
        markdownStyleSheet: msg.isUser ? null : aiStyleSheet,
        message: chatMessage,
        customContent: resolvedImageUrl != null
            ? _buildNetworkImageThumbnail(
                theme,
                resolvedImageUrl,
                isUser: msg.isUser,
              )
            : null,
      ),
    );
  }

  Widget _buildComposer(ThemeData theme) {
    final cs = theme.colorScheme;

    return Container(
      padding: const EdgeInsets.fromLTRB(16, 10, 16, 14),
      decoration: BoxDecoration(
        color: cs.surface,
        border: Border(
          top: BorderSide(
            color: cs.outlineVariant.withValues(alpha: 0.35),
          ),
        ),
      ),
      child: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 820),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.end,
            children: [
              Expanded(
                child: TextField(
                  controller: _composerController,
                  focusNode: _composerFocusNode,
                  minLines: 1,
                  maxLines: 6,
                  textInputAction: TextInputAction.newline,
                  keyboardType: TextInputType.multiline,
                  decoration: InputDecoration(
                    hintText:
                        'Message $_selectedModel… (Enter to send, Shift+Enter for newline)',
                    filled: true,
                    fillColor: cs.surfaceContainerHigh,
                    contentPadding: const EdgeInsets.symmetric(
                      horizontal: 16,
                      vertical: 12,
                    ),
                    border: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(18),
                      borderSide: BorderSide.none,
                    ),
                  ),
                ),
              ),
              const SizedBox(width: 10),
              if (_isStreaming)
                FilledButton(
                  onPressed: _stopStreaming,
                  style: FilledButton.styleFrom(
                    backgroundColor: cs.errorContainer,
                    foregroundColor: cs.onErrorContainer,
                    minimumSize: const Size(48, 48),
                    padding: EdgeInsets.zero,
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(16),
                    ),
                  ),
                  child: const Tooltip(
                    message: 'Stop generating',
                    child: Icon(Icons.stop_rounded),
                  ),
                )
              else
                FilledButton(
                  onPressed: () => _sendMessage(),
                  style: FilledButton.styleFrom(
                    minimumSize: const Size(48, 48),
                    padding: EdgeInsets.zero,
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(16),
                    ),
                  ),
                  child: const Tooltip(
                    message: 'Send message',
                    child: Icon(Icons.arrow_upward_rounded),
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }
}
