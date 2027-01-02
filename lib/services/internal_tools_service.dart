import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:geminilocal/services/internal_tools/internal_tool_formatter.dart';
import 'package:geminilocal/services/internal_tools/internal_tool_registry.dart';
import 'package:geminilocal/services/internal_tools/weather_tool.dart';
import 'package:geminilocal/services/internal_tools/web_search_tool.dart';
import 'package:geminilocal/services/internal_tools/wikipedia_tool.dart';

export 'package:geminilocal/services/internal_tools/internal_tool_registry.dart'
    show
        InternalExtensionModule,
        InternalToolSpec,
        OnlineCheckFn,
        ReaderAgentFn;
export 'package:geminilocal/services/internal_tools/web_search_tool.dart'
    show SearxngInstanceInfo;

typedef HttpClientFactory = HttpClient Function();

/// Pure-Dart service providing PAIOS built-in extension metadata, module gating
/// helpers, connectivity checks, and lightweight online lookup tools
/// (Wikipedia, Web Search via SearXNG, Open-Meteo Weather).
class InternalToolsService {
  static const String userAgent = 'PAIOS/1.7 (https://github.com/Puzzaks/PAIOS)';
  static const Duration defaultTimeout = Duration(seconds: 6);
  static const Duration onlineCheckTimeout = Duration(seconds: 2);
  static const Duration defaultReaderAgentTimeout = Duration(seconds: 25);
  static const Duration searxSpaceCacheTtl = WebSearchTool.searxSpaceCacheTtl;
  static const List<String> defaultSearxngSeedInstances =
      WebSearchTool.defaultSearxngSeedInstances;

  static const String moduleDocs = InternalToolRegistry.moduleDocs;
  static const String moduleDevice = InternalToolRegistry.moduleDevice;
  static const String moduleWikipedia = InternalToolRegistry.moduleWikipedia;
  static const String moduleSearch = InternalToolRegistry.moduleSearch;
  static const String moduleWeather = InternalToolRegistry.moduleWeather;
  static const String moduleHandoff = InternalToolRegistry.moduleHandoff;

  static const String toolEscalateToCloud =
      InternalToolRegistry.toolEscalateToCloud;
  static const InternalToolSpec escalateToCloudToolSpec =
      InternalToolRegistry.escalateToCloudToolSpec;
  static const List<InternalToolSpec> coreTools =
      InternalToolRegistry.coreTools;

  static String prefKeyForModule(String moduleId) =>
      InternalToolRegistry.prefKeyForModule(moduleId);

  static String flutterPrefKeyForModule(String moduleId) =>
      InternalToolRegistry.flutterPrefKeyForModule(moduleId);

  /// All toggleable internal PAIOS extension modules and their tool schemas.
  static const List<InternalExtensionModule> modules =
      InternalToolRegistry.modules;

  static InternalExtensionModule? moduleById(String id) =>
      InternalToolRegistry.moduleById(id);

  static InternalExtensionModule? moduleForTool(String toolName) =>
      InternalToolRegistry.moduleForTool(toolName);

  static bool isInternalModuleId(String id) =>
      InternalToolRegistry.isInternalModuleId(id);

  static bool isInternalToolName(String toolName) =>
      InternalToolRegistry.isInternalToolName(toolName);

  static bool defaultEnabledForModule(String moduleId) =>
      InternalToolRegistry.defaultEnabledForModule(moduleId);

  /// Resolves module enabled state using a generic boolean preference reader
  /// (compatible with both Hive and Android `FlutterSharedPreferences`).
  static bool isModuleEnabledFromLookup(
    String moduleId,
    bool? Function(String key) readBool,
  ) =>
      InternalToolRegistry.isModuleEnabledFromLookup(moduleId, readBool);

  static List<InternalToolSpec> getEnabledToolSpecs(
    bool Function(String moduleId) isEnabled, {
    bool includeCoreTools = false,
  }) =>
      InternalToolRegistry.getEnabledToolSpecs(
        isEnabled,
        includeCoreTools: includeCoreTools,
      );

  final HttpClientFactory _httpClientFactory;
  final OnlineCheckFn? _onlineCheckFn;
  final Duration timeout;
  final Duration readerAgentTimeout;
  final bool Function(String moduleId)? _isModuleEnabled;
  final String? Function()? _searxngInstanceUrlProvider;

  late final WikipediaTool _wikipediaTool = WikipediaTool(
    httpGet: _get,
    checkOnline: checkOnline,
    readerAgentTimeout: readerAgentTimeout,
  );

  late final WebSearchTool _webSearchTool = WebSearchTool(
    httpGet: _get,
    checkOnline: checkOnline,
    isModuleEnabled: isModuleEnabled,
    wikipediaSummary: wikipediaSummary,
    searxngInstanceUrlProvider: _searxngInstanceUrlProvider,
  );

  late final WeatherTool _weatherTool = WeatherTool(
    httpGet: _get,
    checkOnline: checkOnline,
  );

  InternalToolsService({
    HttpClientFactory? httpClientFactory,
    OnlineCheckFn? onlineCheckFn,
    this.timeout = defaultTimeout,
    this.readerAgentTimeout = defaultReaderAgentTimeout,
    bool Function(String moduleId)? isModuleEnabled,
    String? Function()? searxngInstanceUrlProvider,
  })  : _httpClientFactory = httpClientFactory ?? (() => HttpClient()),
        _onlineCheckFn = onlineCheckFn,
        _isModuleEnabled = isModuleEnabled,
        _searxngInstanceUrlProvider = searxngInstanceUrlProvider;

  bool isModuleEnabled(String moduleId) =>
      _isModuleEnabled?.call(moduleId) ?? true;

  static Map<String, dynamic> offlineErrorMap() =>
      InternalToolFormatter.offlineErrorMap();

  /// Non-ICMP reachability check racing DNS lookup and TCP 1.1.1.1:53 in
  /// parallel, returning on first success or bounded by [onlineCheckTimeout].
  Future<bool> checkOnline() async {
    final onlineFn = _onlineCheckFn;
    if (onlineFn != null) {
      try {
        return await onlineFn();
      } catch (_) {
        return false;
      }
    }

    final completer = Completer<bool>();
    int remaining = 2;
    Socket? tcpSocket;

    void finishSuccess() {
      if (!completer.isCompleted) {
        completer.complete(true);
      }
    }

    void finishFailure() {
      remaining--;
      if (remaining <= 0 && !completer.isCompleted) {
        completer.complete(false);
      }
    }

    InternetAddress.lookup('dns.google').timeout(onlineCheckTimeout).then((addrs) {
      if (addrs.isNotEmpty) {
        finishSuccess();
      } else {
        finishFailure();
      }
    }).catchError((_) => finishFailure());

    Socket.connect('1.1.1.1', 53, timeout: onlineCheckTimeout).then((sock) {
      tcpSocket = sock;
      try {
        sock.destroy();
      } catch (_) {}
      finishSuccess();
    }).catchError((_) => finishFailure());

    try {
      return await completer.future.timeout(
        onlineCheckTimeout,
        onTimeout: () => false,
      );
    } finally {
      try {
        tcpSocket?.destroy();
      } catch (_) {}
    }
  }

  Future<({int statusCode, String body})> _get(Uri uri) async {
    final client = _httpClientFactory();
    client.connectionTimeout = timeout;
    try {
      final request = await client.getUrl(uri).timeout(timeout);
      request.headers.set(HttpHeaders.userAgentHeader, userAgent);
      request.headers.set(HttpHeaders.acceptHeader, 'application/json');
      final response = await request.close().timeout(timeout);
      final body = await utf8.decoder.bind(response).join().timeout(timeout);
      return (statusCode: response.statusCode, body: body);
    } finally {
      client.close(force: true);
    }
  }

  /// Fetches a concise summary from Wikipedia REST API.
  Future<Map<String, dynamic>> wikipediaSummary(
    String query, {
    String lang = 'en',
  }) =>
      _wikipediaTool.summary(query, lang: lang);

  /// Splits MediaWiki plaintext extract into sections/paragraphs and ranks chunks
  /// matching keywords from [question] and [query], capping total length at [maxChars].
  static String rankWikipediaSections(
    String fullText,
    String question,
    String query, {
    int maxChars = 2200,
  }) =>
      WikipediaTool.rankWikipediaSections(
        fullText,
        question,
        query,
        maxChars: maxChars,
      );

  /// Searches a Wikipedia article for sections matching [question], optionally
  /// passing substantial extracts (>500 chars) through [readerAgent].
  Future<Map<String, dynamic>> wikipediaDetails(
    String query,
    String question, {
    String lang = 'en',
    ReaderAgentFn? readerAgent,
  }) =>
      _wikipediaTool.details(
        query,
        question,
        lang: lang,
        readerAgent: readerAgent,
      );

  /// Fetches healthy public SearXNG instances from `https://searx.space/data/instances.json`,
  /// cached in memory for 15 minutes unless [forceRefresh] is true.
  Future<List<SearxngInstanceInfo>> fetchSearxSpaceInstances({
    bool forceRefresh = false,
  }) =>
      _webSearchTool.fetchSearxSpaceInstances(forceRefresh: forceRefresh);

  /// Tests a SearXNG instance URL for working JSON API support and measures latency.
  Future<({bool ok, int latencyMs, int resultCount, String? error})>
      testSearxngInstance(String baseUrl) =>
          _webSearchTool.testSearxngInstance(baseUrl);

  /// Searches the live web via a configured self-hosted SearXNG instance,
  /// or falls back directly to Wikipedia OpenSearch when no custom instance is
  /// configured (or if the configured instance fails / returns no results).
  Future<Map<String, dynamic>> webSearch(
    String query, {
    String? instanceUrl,
    bool? wikipediaEnabled,
  }) =>
      _webSearchTool.webSearch(
        query,
        instanceUrl: instanceUrl,
        wikipediaEnabled: wikipediaEnabled,
      );

  /// Backwards-compatible alias delegating to [webSearch].
  Future<Map<String, dynamic>> duckDuckGoSearch(
    String query, {
    bool? wikipediaEnabled,
  }) =>
      webSearch(query, wikipediaEnabled: wikipediaEnabled);

  /// Maps a WMO weather interpretation code to a concise readable condition.
  static String describeWmoWeatherCode(int? code) =>
      WeatherTool.describeWmoWeatherCode(code);

  /// Geocodes [location] and fetches current conditions + 2-day forecast via Open-Meteo.
  Future<Map<String, dynamic>> weatherForecast(String location) =>
      _weatherTool.weatherForecast(location);

  /// Normalizes common small-model argument aliases (e.g. `q`/`topic`/`title`/`subject`
  /// -> `query`) and fills missing `wikipedia_details` `question` from [fallbackQuestion].
  static Map<String, dynamic> normalizeToolArgs(
    String toolName,
    Map<String, dynamic> rawArgs, {
    String? fallbackQuestion,
  }) =>
      InternalToolRegistry.normalizeToolArgs(
        toolName,
        rawArgs,
        fallbackQuestion: fallbackQuestion,
      );

  /// Builds a structured Cloud Gemini handoff recommendation payload for the
  /// built-in `escalate_to_cloud` tool so on-device models can gracefully defer
  /// tasks beyond local limits without hallucinating.
  static Map<String, dynamic> buildCloudEscalationResult({
    required String reason,
    required String summary,
    String? fallbackQuestion,
  }) {
    final cleanReason = reason.trim().isNotEmpty
        ? reason.trim()
        : 'Task exceeds on-device model capabilities';
    final cleanSummary = summary.trim().isNotEmpty
        ? summary.trim()
        : (fallbackQuestion?.trim() ?? '');
    final cleanFallback = (fallbackQuestion ?? '').trim();

    final briefSections = <String>[
      'Escalated from PAIOS (on-device assistant) to Cloud Gemini.',
      'Reason: $cleanReason',
      if (cleanSummary.isNotEmpty) 'Summary:\n$cleanSummary',
      if (cleanFallback.isNotEmpty && cleanFallback != cleanSummary)
        'User question:\n$cleanFallback',
      'Please provide a complete, accurate answer.',
    ];

    return <String, dynamic>{
      'found': true,
      'handoff_recommended': true,
      'target': 'cloud_gemini',
      'reason': cleanReason,
      'summary': cleanSummary,
      'brief': briefSections.join('\n\n'),
      'message':
          'This task is recommended for Cloud Gemini handoff ($cleanReason). '
              'Let the user know this request is beyond on-device limits and '
              'suggest tapping "Ask Google Gemini" to continue with the '
              'prepared handoff brief.',
    };
  }

  /// Executes the built-in `escalate_to_cloud` internal tool.
  Future<Map<String, dynamic>> escalateToCloud({
    required String reason,
    required String summary,
    String? fallbackQuestion,
  }) =>
      Future.value(
        buildCloudEscalationResult(
          reason: reason,
          summary: summary,
          fallbackQuestion: fallbackQuestion,
        ),
      );

  /// Dispatches an internal tool by name.
  Future<Map<String, dynamic>> executeOnlineTool(
    String toolName,
    Map<String, dynamic> args, {
    ReaderAgentFn? readerAgent,
    String? fallbackQuestion,
  }) {
    final normalizedName = toolName.trim();
    final normArgs = normalizeToolArgs(
      normalizedName,
      args,
      fallbackQuestion: fallbackQuestion,
    );
    switch (normalizedName) {
      case InternalToolRegistry.toolEscalateToCloud:
        return escalateToCloud(
          reason: normArgs['reason']?.toString() ?? '',
          summary: normArgs['summary']?.toString() ?? '',
          fallbackQuestion: fallbackQuestion,
        );
      case 'wikipedia_summary':
        return wikipediaSummary(
          normArgs['query']?.toString() ?? '',
          lang: normArgs['lang']?.toString() ?? 'en',
        );
      case 'wikipedia_details':
        final query = normArgs['query']?.toString().trim() ?? '';
        final question = normArgs['question']?.toString().trim() ?? '';
        final lang = normArgs['lang']?.toString() ?? 'en';
        if (query.isNotEmpty && question.isEmpty) {
          return wikipediaSummary(query, lang: lang);
        }
        return wikipediaDetails(
          query,
          question,
          lang: lang,
          readerAgent: readerAgent,
        );
      case 'web_search':
      case 'duckduckgo_search':
        return webSearch(normArgs['query']?.toString() ?? '');
      case 'weather_forecast':
        return weatherForecast(normArgs['location']?.toString() ?? '');
      default:
        return Future.value({
          'found': false,
          'error': 'unsupported_tool',
          'message': 'Unknown internal online tool: $toolName',
        });
    }
  }

  /// Converts a raw tool result (Map or JSON string) into clean, human-readable
  /// notes for synthesis so Gemini Nano does not echo raw JSON keys like
  /// `found`, `title`, `description`, `extract`, or `url`.
  static String formatResultForSynthesis(String toolName, dynamic rawResult) =>
      InternalToolFormatter.formatResultForSynthesis(toolName, rawResult);
}
