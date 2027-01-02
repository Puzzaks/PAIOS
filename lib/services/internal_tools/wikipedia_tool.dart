import 'dart:async';
import 'dart:convert';

import 'package:geminilocal/services/internal_tools/internal_tool_formatter.dart';
import 'package:geminilocal/services/internal_tools/internal_tool_registry.dart';

/// Executes Wikipedia search, summary, and targeted article section lookups.
class WikipediaTool {
  final InternalHttpGetFn _httpGet;
  final OnlineCheckFn _checkOnline;
  final Duration readerAgentTimeout;

  WikipediaTool({
    required InternalHttpGetFn httpGet,
    required OnlineCheckFn checkOnline,
    required this.readerAgentTimeout,
  })  : _httpGet = httpGet,
        _checkOnline = checkOnline;

  static String _sanitizeLang(String lang) {
    final cleaned = lang.trim().toLowerCase();
    if (RegExp(r'^[a-z]{2,3}(-[a-z0-9]{2,8})?$').hasMatch(cleaned)) {
      return cleaned;
    }
    return 'en';
  }

  /// Searches Wikipedia titles via REST v1, preferring an exact title/key match over top rank.
  Future<String?> _searchBestWikipediaTitle(
    String query,
    String safeLang,
  ) async {
    final searchUri = Uri.https(
      '$safeLang.wikipedia.org',
      '/w/rest.php/v1/search/title',
      {'q': query, 'limit': '3'},
    );
    final res = await _httpGet(searchUri);
    if (res.statusCode != 200) return null;
    final decoded = jsonDecode(res.body);
    if (decoded is! Map<String, dynamic>) return null;
    final pages = decoded['pages'];
    if (pages is! List || pages.isEmpty) return null;

    final queryLower = query.toLowerCase();
    String? fallbackTitle;
    for (final item in pages) {
      if (item is! Map) continue;
      final title = item['title']?.toString().trim() ?? '';
      final key = item['key']?.toString().trim() ?? '';
      final candidate = key.isNotEmpty ? key : title;
      if (candidate.isEmpty) continue;
      fallbackTitle ??= candidate;
      if (title.toLowerCase() == queryLower || key.toLowerCase() == queryLower) {
        return candidate;
      }
    }
    return fallbackTitle;
  }

  /// Fetches a concise summary from Wikipedia REST API.
  Future<Map<String, dynamic>> summary(
    String query, {
    String lang = 'en',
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

    final safeLang = _sanitizeLang(lang);
    try {
      final bestKey = await _searchBestWikipediaTitle(trimmedQuery, safeLang);
      if (bestKey == null) {
        return {
          'found': false,
          'query': trimmedQuery,
          'message': 'No Wikipedia article found for "$trimmedQuery".',
        };
      }

      final summaryUri = Uri(
        scheme: 'https',
        host: '$safeLang.wikipedia.org',
        pathSegments: ['api', 'rest_v1', 'page', 'summary', bestKey],
      );
      final summaryRes = await _httpGet(summaryUri);
      if (summaryRes.statusCode == 404) {
        return {
          'found': false,
          'query': trimmedQuery,
          'message': 'Wikipedia summary not found for "$bestKey".',
        };
      }
      if (summaryRes.statusCode != 200) {
        return {
          'found': false,
          'error': 'http_${summaryRes.statusCode}',
          'message':
              'Wikipedia summary request failed with status ${summaryRes.statusCode}.',
        };
      }

      final decoded = jsonDecode(summaryRes.body);
      if (decoded is! Map<String, dynamic>) {
        return {
          'found': false,
          'error': 'invalid_response',
          'message': 'Unexpected Wikipedia response format.',
        };
      }

      final title = decoded['title']?.toString().trim() ?? bestKey;
      final description = decoded['description']?.toString().trim() ?? '';
      final extract = decoded['extract']?.toString().trim() ?? '';
      if (extract.isEmpty) {
        return {
          'found': false,
          'title': title,
          'message': 'No summary text available for "$title".',
        };
      }

      final contentUrls = decoded['content_urls'];
      String url =
          'https://$safeLang.wikipedia.org/wiki/${Uri.encodeComponent(bestKey)}';
      if (contentUrls is Map) {
        final desktop = contentUrls['desktop'];
        final mobile = contentUrls['mobile'];
        if (desktop is Map && desktop['page'] != null) {
          url = desktop['page'].toString();
        } else if (mobile is Map && mobile['page'] != null) {
          url = mobile['page'].toString();
        }
      }

      return {
        'found': true,
        'title': title,
        if (description.isNotEmpty) 'description': description,
        'extract': InternalToolFormatter.truncate(extract, 800),
        'url': url,
      };
    } on TimeoutException {
      return {
        'found': false,
        'error': 'timeout',
        'message': 'Wikipedia request timed out.',
      };
    } catch (e) {
      return {
        'found': false,
        'error': 'request_failed',
        'message': 'Wikipedia lookup failed: $e',
      };
    }
  }

  /// Splits MediaWiki plaintext extract into sections/paragraphs and ranks chunks
  /// matching keywords from [question] and [query], capping total length at [maxChars].
  static String rankWikipediaSections(
    String fullText,
    String question,
    String query, {
    int maxChars = 2200,
  }) {
    final normalized = fullText.trim();
    if (normalized.isEmpty) return '';

    final rawKeywords = '$question $query'
        .toLowerCase()
        .split(RegExp(r'[^a-z0-9\p{L}]+', unicode: true))
        .where((w) => w.length > 2 && !_stopWords.contains(w))
        .toSet()
        .toList();
    final questionPhrase = question.trim().toLowerCase();

    final chunks = <_ScoredChunk>[];
    final headingRegex = RegExp(r'^={2,}\s*(.+?)\s*={2,}$', multiLine: true);
    final matches = headingRegex.allMatches(normalized).toList();

    final rawSections = <({String heading, String body})>[];
    if (matches.isEmpty) {
      rawSections.add((heading: '', body: normalized));
    } else {
      if (matches.first.start > 0) {
        final lead = normalized.substring(0, matches.first.start).trim();
        if (lead.isNotEmpty) {
          rawSections.add((heading: 'Overview', body: lead));
        }
      }
      for (var i = 0; i < matches.length; i++) {
        final m = matches[i];
        final heading = m.group(1)?.trim() ?? '';
        final bodyStart = m.end;
        final bodyEnd =
            (i + 1 < matches.length) ? matches[i + 1].start : normalized.length;
        final body = normalized.substring(bodyStart, bodyEnd).trim();
        if (body.isNotEmpty &&
            !_ignoredSectionHeadings.contains(heading.toLowerCase())) {
          rawSections.add((heading: heading, body: body));
        }
      }
    }

    var order = 0;
    for (final sec in rawSections) {
      final paragraphs = sec.body.split(RegExp(r'\n\s*\n+'));
      for (final para in paragraphs) {
        final trimmed = para.trim();
        if (trimmed.isEmpty) continue;
        final headingLower = sec.heading.toLowerCase();
        final textLower = trimmed.toLowerCase();
        var score = sec.heading == 'Overview' ? 1 : 0;
        if (questionPhrase.length > 4 && textLower.contains(questionPhrase)) {
          score += 8;
        }
        for (final kw in rawKeywords) {
          if (headingLower.contains(kw)) score += 5;
          if (textLower.contains(kw)) score += 2;
        }
        final formatted =
            sec.heading.isNotEmpty ? '## ${sec.heading}\n$trimmed' : trimmed;
        chunks.add(_ScoredChunk(order: order++, score: score, text: formatted));
      }
    }

    if (chunks.isEmpty) return InternalToolFormatter.truncate(normalized, maxChars);

    chunks.sort((a, b) {
      final byScore = b.score.compareTo(a.score);
      return byScore != 0 ? byScore : a.order.compareTo(b.order);
    });

    final selected = <_ScoredChunk>[];
    var totalLen = 0;
    for (final chunk in chunks) {
      if (selected.isNotEmpty && chunk.score == 0) {
        continue;
      }
      final sepLen = selected.isEmpty ? 0 : 2;
      if (totalLen + sepLen + chunk.text.length <= maxChars) {
        selected.add(chunk);
        totalLen += sepLen + chunk.text.length;
      } else if (selected.isEmpty) {
        selected.add(
          _ScoredChunk(
            order: chunk.order,
            score: chunk.score,
            text: InternalToolFormatter.truncate(chunk.text, maxChars),
          ),
        );
        break;
      }
    }

    if (selected.isEmpty) {
      return InternalToolFormatter.truncate(normalized, maxChars);
    }

    selected.sort((a, b) => a.order.compareTo(b.order));
    return selected.map((c) => c.text).join('\n\n');
  }

  /// Searches a Wikipedia article for sections matching [question], optionally
  /// passing substantial extracts (>500 chars) through [readerAgent].
  Future<Map<String, dynamic>> details(
    String query,
    String question, {
    String lang = 'en',
    ReaderAgentFn? readerAgent,
  }) async {
    final trimmedQuery = query.trim();
    final trimmedQuestion = question.trim();
    if (trimmedQuery.isEmpty || trimmedQuestion.isEmpty) {
      return {
        'found': false,
        'error': 'invalid_arguments',
        'message': 'Both query and question must not be empty.',
      };
    }
    if (!await _checkOnline()) {
      return InternalToolFormatter.offlineErrorMap();
    }

    final safeLang = _sanitizeLang(lang);
    try {
      final bestKey = await _searchBestWikipediaTitle(trimmedQuery, safeLang);
      if (bestKey == null) {
        return {
          'found': false,
          'query': trimmedQuery,
          'message': 'No Wikipedia article found for "$trimmedQuery".',
        };
      }

      final extractUri = Uri.https(
        '$safeLang.wikipedia.org',
        '/w/api.php',
        {
          'action': 'query',
          'prop': 'extracts',
          'explaintext': '1',
          'titles': bestKey,
          'format': 'json',
          'redirects': '1',
        },
      );
      final res = await _httpGet(extractUri);
      if (res.statusCode != 200) {
        return {
          'found': false,
          'error': 'http_${res.statusCode}',
          'message':
              'Wikipedia details request failed with status ${res.statusCode}.',
        };
      }

      final decoded = jsonDecode(res.body);
      if (decoded is! Map<String, dynamic>) {
        return {
          'found': false,
          'error': 'invalid_response',
          'message': 'Unexpected Wikipedia API response.',
        };
      }

      final queryNode = decoded['query'];
      final pagesNode = queryNode is Map ? queryNode['pages'] : null;
      if (pagesNode is! Map || pagesNode.isEmpty) {
        return {
          'found': false,
          'query': trimmedQuery,
          'message': 'No detailed Wikipedia content found for "$trimmedQuery".',
        };
      }

      Map? pageMap;
      for (final entry in pagesNode.entries) {
        if (entry.key.toString() == '-1') continue;
        if (entry.value is Map && (entry.value as Map)['missing'] == null) {
          pageMap = entry.value as Map;
          break;
        }
      }

      final extract = pageMap?['extract']?.toString().trim() ?? '';
      final resolvedTitle = pageMap?['title']?.toString().trim() ?? bestKey;
      if (extract.isEmpty) {
        return {
          'found': false,
          'title': resolvedTitle,
          'message': 'No plaintext extract available for "$resolvedTitle".',
        };
      }

      final rankedText = rankWikipediaSections(
        extract,
        trimmedQuestion,
        trimmedQuery,
        maxChars: 2200,
      );

      final pageUrl =
          'https://$safeLang.wikipedia.org/wiki/${Uri.encodeComponent(resolvedTitle.replaceAll(' ', '_'))}';

      if (readerAgent != null && rankedText.length > 500) {
        try {
          final condensed = (await readerAgent(rankedText, trimmedQuestion)
                  .timeout(readerAgentTimeout))
              .trim();
          if (condensed.isNotEmpty) {
            return {
              'found': true,
              'title': resolvedTitle,
              'question': trimmedQuestion,
              'condensed': true,
              'details': InternalToolFormatter.truncate(condensed, 1200),
              'url': pageUrl,
            };
          }
        } catch (_) {
          // Fall back cleanly to the ranked excerpt if the reader agent times out or fails.
        }
      }

      return {
        'found': true,
        'title': resolvedTitle,
        'question': trimmedQuestion,
        'condensed': false,
        'details': InternalToolFormatter.truncate(rankedText, 1200),
        'url': pageUrl,
      };
    } on TimeoutException {
      return {
        'found': false,
        'error': 'timeout',
        'message': 'Wikipedia details request timed out.',
      };
    } catch (e) {
      return {
        'found': false,
        'error': 'request_failed',
        'message': 'Wikipedia details lookup failed: $e',
      };
    }
  }

  static const Set<String> _stopWords = {
    'the',
    'and',
    'for',
    'are',
    'but',
    'not',
    'you',
    'all',
    'can',
    'had',
    'her',
    'was',
    'one',
    'our',
    'out',
    'has',
    'his',
    'how',
    'its',
    'may',
    'new',
    'now',
    'old',
    'see',
    'two',
    'way',
    'who',
    'did',
    'get',
    'let',
    'say',
    'she',
    'too',
    'use',
    'what',
    'when',
    'where',
    'which',
    'while',
    'with',
    'from',
    'that',
    'this',
    'they',
    'have',
    'were',
    'been',
    'will',
    'would',
    'could',
    'should',
    'about',
    'into',
    'there',
    'their',
    'them',
    'then',
    'than',
    'does',
  };

  static const Set<String> _ignoredSectionHeadings = {
    'references',
    'external links',
    'see also',
    'further reading',
    'notes',
    'bibliography',
  };
}

/// Paragraph chunk paired with original document order and keyword relevance score.
class _ScoredChunk {
  final int order;
  final int score;
  final String text;

  const _ScoredChunk({
    required this.order,
    required this.score,
    required this.text,
  });
}
