import 'dart:async';
import 'dart:convert';

import 'package:geminilocal/services/internal_tools/internal_tool_formatter.dart';
import 'package:geminilocal/services/internal_tools/internal_tool_registry.dart';

/// Metadata for a public SearXNG instance discovered via searx.space.
class SearxngInstanceInfo {
  const SearxngInstanceInfo({
    required this.url,
    required this.host,
    required this.uptimeDay,
    required this.latencyMs,
    required this.workingEngines,
    this.analytics = false,
  });

  final String url;
  final String host;
  final double uptimeDay;
  final int latencyMs;
  final int workingEngines;
  final bool analytics;
}

/// Executes web searches via SearXNG (with searx.space discovery, instance
/// health testing, and Wikipedia OpenSearch fallback).
class WebSearchTool {
  static const Duration searxSpaceCacheTtl = Duration(minutes: 15);
  static const List<String> defaultSearxngSeedInstances = [
    'https://search.inetol.net',
    'https://priv.au',
    'https://searx.be',
  ];

  final InternalHttpGetFn _httpGet;
  final OnlineCheckFn _checkOnline;
  final bool Function(String moduleId) _isModuleEnabled;
  final String? Function()? _searxngInstanceUrlProvider;
  final Future<Map<String, dynamic>> Function(String query, {String lang})
      _wikipediaSummary;

  List<SearxngInstanceInfo>? _cachedSearxInstances;
  DateTime? _cachedSearxInstancesAt;

  WebSearchTool({
    required InternalHttpGetFn httpGet,
    required OnlineCheckFn checkOnline,
    required bool Function(String moduleId) isModuleEnabled,
    required Future<Map<String, dynamic>> Function(String query, {String lang})
        wikipediaSummary,
    String? Function()? searxngInstanceUrlProvider,
  })  : _httpGet = httpGet,
        _checkOnline = checkOnline,
        _isModuleEnabled = isModuleEnabled,
        _wikipediaSummary = wikipediaSummary,
        _searxngInstanceUrlProvider = searxngInstanceUrlProvider;

  static String? _normalizeInstanceUrl(String raw) {
    var trimmed = raw.trim();
    while (trimmed.endsWith('/')) {
      trimmed = trimmed.substring(0, trimmed.length - 1);
    }
    if (trimmed.isEmpty) return null;
    final uri = Uri.tryParse(trimmed);
    if (uri == null ||
        (uri.scheme != 'http' && uri.scheme != 'https') ||
        uri.host.isEmpty) {
      return null;
    }
    return trimmed;
  }

  /// Fallback search using Wikipedia OpenSearch + top article summary, capped at <= 900 chars.
  Future<Map<String, dynamic>?> _wikipediaOpenSearchFallback(
    String trimmedQuery,
  ) async {
    try {
      final openSearchUri = Uri.https(
        'en.wikipedia.org',
        '/w/api.php',
        {
          'action': 'opensearch',
          'search': trimmedQuery,
          'limit': '4',
          'namespace': '0',
          'format': 'json',
        },
      );
      final openRes = await _httpGet(openSearchUri);
      if (openRes.statusCode != 200) return null;

      final decoded = jsonDecode(openRes.body);
      if (decoded is! List || decoded.length < 2) return null;

      final rawTitles = decoded[1];
      if (rawTitles is! List || rawTitles.isEmpty) return null;

      final titles = rawTitles
          .map((e) => e?.toString().trim() ?? '')
          .where((t) => t.isNotEmpty)
          .toList();
      if (titles.isEmpty) return null;

      final descriptions = decoded.length > 2 && decoded[2] is List
          ? (decoded[2] as List)
              .map((e) => e?.toString().trim() ?? '')
              .toList()
          : const <String>[];
      final urls = decoded.length > 3 && decoded[3] is List
          ? (decoded[3] as List)
              .map((e) => e?.toString().trim() ?? '')
              .toList()
          : const <String>[];

      final topTitle = titles.first;
      final summary = await _wikipediaSummary(topTitle, lang: 'en');

      String heading = topTitle;
      String abstractText = '';
      String definition = '';
      String url = urls.isNotEmpty ? urls.first : '';

      if (summary['found'] == true) {
        heading = summary['title']?.toString().trim().isNotEmpty == true
            ? summary['title'].toString().trim()
            : topTitle;
        abstractText = summary['extract']?.toString().trim() ?? '';
        definition = summary['description']?.toString().trim() ?? '';
        if (summary['url']?.toString().trim().isNotEmpty == true) {
          url = summary['url'].toString().trim();
        }
      } else if (descriptions.isNotEmpty && descriptions.first.isNotEmpty) {
        abstractText = descriptions.first;
      }

      final related = <String>[];
      for (var i = 1; i < titles.length && related.length < 3; i++) {
        final t = titles[i];
        final desc = i < descriptions.length ? descriptions[i] : '';
        final entry = desc.isNotEmpty ? '$t — $desc' : t;
        related.add(InternalToolFormatter.truncate(entry, 140));
      }

      if (abstractText.isEmpty && definition.isEmpty && related.isEmpty) {
        related.add(InternalToolFormatter.truncate(topTitle, 140));
      }

      final result = <String, dynamic>{
        'found': true,
        'source': 'wikipedia_fallback',
        if (heading.isNotEmpty)
          'heading': InternalToolFormatter.truncate(heading, 100),
        if (abstractText.isNotEmpty)
          'abstract': InternalToolFormatter.truncate(abstractText, 420),
        if (definition.isNotEmpty)
          'definition': InternalToolFormatter.truncate(definition, 180),
        if (url.isNotEmpty) 'url': InternalToolFormatter.truncate(url, 160),
        if (related.isNotEmpty) 'related': related,
      };
      InternalToolFormatter.compactSearchResult(result, maxChars: 900);
      return result;
    } catch (_) {
      return null;
    }
  }

  /// Fetches healthy public SearXNG instances from `https://searx.space/data/instances.json`,
  /// cached in memory for 15 minutes unless [forceRefresh] is true.
  Future<List<SearxngInstanceInfo>> fetchSearxSpaceInstances({
    bool forceRefresh = false,
  }) async {
    final cached = _cachedSearxInstances;
    final cachedAt = _cachedSearxInstancesAt;
    if (!forceRefresh &&
        cached != null &&
        cachedAt != null &&
        DateTime.now().difference(cachedAt) < searxSpaceCacheTtl) {
      return List<SearxngInstanceInfo>.unmodifiable(cached);
    }

    try {
      final res =
          await _httpGet(Uri.parse('https://searx.space/data/instances.json'));
      if (res.statusCode != 200) {
        return List<SearxngInstanceInfo>.unmodifiable(cached ?? const []);
      }

      final decoded = jsonDecode(res.body);
      if (decoded is! Map<String, dynamic>) {
        return List<SearxngInstanceInfo>.unmodifiable(cached ?? const []);
      }
      final rawInstances = decoded['instances'];
      if (rawInstances is! Map) {
        return List<SearxngInstanceInfo>.unmodifiable(cached ?? const []);
      }

      final list = <SearxngInstanceInfo>[];
      for (final entry in rawInstances.entries) {
        final normalizedUrl = _normalizeInstanceUrl(entry.key.toString());
        if (normalizedUrl == null || !normalizedUrl.startsWith('https://')) {
          continue;
        }
        final meta = entry.value;
        if (meta is! Map) continue;

        final networkType = meta['network_type']?.toString().toLowerCase();
        if (networkType != 'normal') continue;

        final httpMap = meta['http'];
        if (httpMap is! Map ||
            httpMap['status_code'] != 200 ||
            httpMap['error'] != null) {
          continue;
        }

        if (meta['analytics'] != false) continue;

        final timing = meta['timing'];
        final searchTiming = timing is Map ? timing['search'] : null;
        final searchError = searchTiming is Map ? searchTiming['error'] : null;
        final workingEngines =
            (searchTiming is Map && searchTiming['working_engines'] is num)
                ? (searchTiming['working_engines'] as num).toInt()
                : 0;
        final successPct =
            (searchTiming is Map && searchTiming['success_percentage'] is num)
                ? (searchTiming['success_percentage'] as num).toDouble()
                : null;

        final searchHealthy = searchError == null &&
            (successPct == null || successPct >= 50.0);
        if (!searchHealthy &&
            !(workingEngines > 0 &&
                (successPct == null || successPct >= 50.0))) {
          continue;
        }

        final uptimeMap = meta['uptime'];
        final uptimeDay =
            (uptimeMap is Map && uptimeMap['uptimeDay'] is num)
                ? (uptimeMap['uptimeDay'] as num).toDouble()
                : 0.0;

        double? searchMedian;
        if (searchTiming is Map && searchTiming['all'] is Map) {
          final m = (searchTiming['all'] as Map)['median'];
          if (m is num) searchMedian = m.toDouble();
        }
        double? initialValue;
        final initialTiming = timing is Map ? timing['initial'] : null;
        if (initialTiming is Map && initialTiming['all'] is Map) {
          final v = (initialTiming['all'] as Map)['value'];
          if (v is num) initialValue = v.toDouble();
        }
        final latencyMs = ((searchMedian ?? initialValue ?? 1.5) * 1000).round();

        final host = Uri.parse(normalizedUrl).host;
        list.add(
          SearxngInstanceInfo(
            url: normalizedUrl,
            host: host,
            uptimeDay: uptimeDay,
            latencyMs: latencyMs,
            workingEngines: workingEngines,
            analytics: false,
          ),
        );
      }

      list.sort((a, b) {
        final aHigh = a.uptimeDay >= 98.0;
        final bHigh = b.uptimeDay >= 98.0;
        if (aHigh != bHigh) return aHigh ? -1 : 1;
        if (aHigh && bHigh) {
          final byLatency = a.latencyMs.compareTo(b.latencyMs);
          if (byLatency != 0) return byLatency;
          return b.uptimeDay.compareTo(a.uptimeDay);
        }
        final byUptime = b.uptimeDay.compareTo(a.uptimeDay);
        if (byUptime != 0) return byUptime;
        return a.latencyMs.compareTo(b.latencyMs);
      });

      _cachedSearxInstances = list;
      _cachedSearxInstancesAt = DateTime.now();
      return List<SearxngInstanceInfo>.unmodifiable(list);
    } catch (_) {
      return List<SearxngInstanceInfo>.unmodifiable(cached ?? const []);
    }
  }

  /// Tests a SearXNG instance URL for working JSON API support and measures latency.
  Future<({bool ok, int latencyMs, int resultCount, String? error})>
      testSearxngInstance(String baseUrl) async {
    final normalized = _normalizeInstanceUrl(baseUrl);
    if (normalized == null) {
      return (
        ok: false,
        latencyMs: 0,
        resultCount: 0,
        error: 'Invalid URL (must start with http:// or https://)',
      );
    }

    final uri = Uri.parse('$normalized/search').replace(
      queryParameters: const {'q': 'flutter', 'format': 'json'},
    );
    final sw = Stopwatch()..start();
    try {
      final res = await _httpGet(uri);
      sw.stop();
      if (res.statusCode == 403) {
        return (
          ok: false,
          latencyMs: sw.elapsedMilliseconds,
          resultCount: 0,
          error: 'JSON API disabled (HTTP 403)',
        );
      }
      if (res.statusCode == 429) {
        return (
          ok: false,
          latencyMs: sw.elapsedMilliseconds,
          resultCount: 0,
          error: 'Rate limited (HTTP 429)',
        );
      }
      if (res.statusCode != 200) {
        return (
          ok: false,
          latencyMs: sw.elapsedMilliseconds,
          resultCount: 0,
          error: 'HTTP ${res.statusCode}',
        );
      }

      try {
        final decoded = jsonDecode(res.body);
        if (decoded is! Map<String, dynamic> || decoded['results'] is! List) {
          return (
            ok: false,
            latencyMs: sw.elapsedMilliseconds,
            resultCount: 0,
            error: 'Non-JSON response (HTML/bot check)',
          );
        }
        final results = decoded['results'] as List;
        return (
          ok: true,
          latencyMs: sw.elapsedMilliseconds,
          resultCount: results.length,
          error: null,
        );
      } catch (_) {
        return (
          ok: false,
          latencyMs: sw.elapsedMilliseconds,
          resultCount: 0,
          error: 'Non-JSON response (HTML/bot check)',
        );
      }
    } on TimeoutException {
      sw.stop();
      return (
        ok: false,
        latencyMs: sw.elapsedMilliseconds,
        resultCount: 0,
        error: 'Request timed out',
      );
    } catch (e) {
      sw.stop();
      return (
        ok: false,
        latencyMs: sw.elapsedMilliseconds,
        resultCount: 0,
        error: 'Network error: $e',
      );
    }
  }

  /// Queries a SearXNG instance's JSON API, compacts answers/results to <= 950 chars,
  /// and flags `markFailed` on 403/429/5xx or non-JSON bot-challenge responses.
  Future<({Map<String, dynamic>? result, bool markFailed})>
      _querySearxngInstance(String baseUrl, String trimmedQuery) async {
    try {
      final uri = Uri.parse('$baseUrl/search').replace(
        queryParameters: {'q': trimmedQuery, 'format': 'json'},
      );
      final res = await _httpGet(uri);
      if (res.statusCode == 403 || res.statusCode == 429) {
        return (result: null, markFailed: true);
      }
      if (res.statusCode != 200) {
        return (result: null, markFailed: res.statusCode >= 500);
      }

      dynamic decoded;
      try {
        decoded = jsonDecode(res.body);
      } catch (_) {
        return (result: null, markFailed: true);
      }
      if (decoded is! Map<String, dynamic>) {
        return (result: null, markFailed: true);
      }

      String answer = '';
      final rawAnswers = decoded['answers'];
      if (rawAnswers is List) {
        for (final item in rawAnswers) {
          final text = item is Map
              ? (item['answer'] ?? item['content'] ?? '').toString().trim()
              : (item?.toString().trim() ?? '');
          if (text.isNotEmpty) {
            answer = text;
            break;
          }
        }
      }

      if (answer.isEmpty) {
        final rawInfoboxes = decoded['infoboxes'];
        if (rawInfoboxes is List) {
          for (final box in rawInfoboxes) {
            if (box is! Map) continue;
            final content = box['content']?.toString().trim() ?? '';
            final title = box['infobox']?.toString().trim() ?? '';
            if (content.isNotEmpty) {
              answer = title.isNotEmpty ? '$title: $content' : content;
              break;
            }
          }
        }
      }

      final compactResults = <Map<String, dynamic>>[];
      final rawResults = decoded['results'];
      if (rawResults is List) {
        for (final item in rawResults) {
          if (compactResults.length >= 4) break;
          if (item is! Map) continue;
          final title = item['title']?.toString().trim() ?? '';
          final snippet =
              (item['content'] ?? item['snippet'] ?? '').toString().trim();
          final url = item['url']?.toString().trim() ?? '';
          if (title.isEmpty && snippet.isEmpty) continue;
          compactResults.add({
            if (title.isNotEmpty) 'title': InternalToolFormatter.truncate(title, 90),
            if (snippet.isNotEmpty)
              'snippet': InternalToolFormatter.truncate(snippet, 160),
            if (url.isNotEmpty) 'url': InternalToolFormatter.truncate(url, 140),
          });
        }
      }

      if (answer.isEmpty && compactResults.isEmpty) {
        return (result: null, markFailed: false);
      }

      final host = Uri.tryParse(baseUrl)?.host ?? baseUrl;
      final payload = <String, dynamic>{
        'found': true,
        'source': 'searxng',
        'instance': host,
        'query': trimmedQuery,
        if (answer.isNotEmpty) 'answer': InternalToolFormatter.truncate(answer, 220),
        if (compactResults.isNotEmpty) 'results': compactResults,
      };
      InternalToolFormatter.compactSearchResult(payload, maxChars: 950);
      return (result: payload, markFailed: false);
    } catch (_) {
      return (result: null, markFailed: true);
    }
  }

  /// Searches the live web via a configured self-hosted SearXNG instance,
  /// or falls back directly to Wikipedia OpenSearch when no custom instance is
  /// configured (or if the configured instance fails / returns no results).
  Future<Map<String, dynamic>> webSearch(
    String query, {
    String? instanceUrl,
    bool? wikipediaEnabled,
  }) async {
    final trimmedQuery = query.trim();
    if (trimmedQuery.isEmpty) {
      return {
        'found': false,
        'error': 'invalid_arguments',
        'message': 'Query must not be empty.',
      };
    }
    if (!await _checkOnline()) {
      return InternalToolFormatter.offlineErrorMap();
    }

    final rawConfigured =
        (instanceUrl ?? _searxngInstanceUrlProvider?.call())?.trim();
    final configuredBase =
        (rawConfigured != null && rawConfigured.isNotEmpty)
            ? _normalizeInstanceUrl(rawConfigured)
            : null;

    if (configuredBase != null) {
      final attempt = await _querySearxngInstance(configuredBase, trimmedQuery);
      if (attempt.result != null) {
        return attempt.result!;
      }
    }

    final wikiFallback = await _wikipediaOpenSearchFallback(trimmedQuery);
    if (wikiFallback != null) {
      return wikiFallback;
    }

    final canSuggestWiki =
        wikipediaEnabled ?? _isModuleEnabled(InternalToolRegistry.moduleWikipedia);
    return {
      'found': false,
      'query': trimmedQuery,
      'message': canSuggestWiki
          ? 'No web search results found; try wikipedia_summary or rephrase query.'
          : 'No web search results found; try rephrasing your query.',
    };
  }
}
