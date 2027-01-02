import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:http/http.dart' as http;
import 'package:m3x_mesh/m3x_mesh.dart';
import 'package:path_provider/path_provider.dart';

/// Structured result returned by [DocService.searchDoc] and [DocService.searchAll].
class DocSearchResult {
  final bool found;
  final String title;
  final String sectionTitle;
  final String pageId;
  final String pageTitle;
  final String category;
  final String content;
  final double score;

  const DocSearchResult({
    required this.found,
    required this.title,
    this.sectionTitle = '',
    this.pageId = '',
    this.pageTitle = '',
    this.category = '',
    required this.content,
    this.score = 0.0,
  });

  Map<String, dynamic> toJson() => {
    'found': found,
    'title': title,
    'sectionTitle': sectionTitle.isNotEmpty ? sectionTitle : title,
    'pageId': pageId,
    'pageTitle': pageTitle,
    'category': category,
    'content': content,
    'score': score,
  };
}

/// A parsed markdown section chunked by `## ` heading.
class DocSection {
  final String id;
  final String title;
  final String content;
  final String pageId;

  const DocSection({
    required this.id,
    required this.title,
    required this.content,
    this.pageId = '',
  });
}

/// Model representing a full documentation page in the 3-Tier SWR system.
class DocPage {
  final String id;
  final String category;
  final String title;
  final String icon;
  final String content;
  final List<DocSection> sections;
  final bool isOfflineFallback;
  final DateTime? lastUpdated;
  final String? remoteUrl;
  final String? officialUrl;
  final String? bundledAsset;

  const DocPage({
    required this.id,
    this.category = DocService.categoryMlKit,
    required this.title,
    required this.icon,
    required this.content,
    required this.sections,
    this.isOfflineFallback = false,
    this.lastUpdated,
    this.remoteUrl,
    this.officialUrl,
    this.bundledAsset,
  });

  DocPage copyWith({
    String? id,
    String? category,
    String? title,
    String? icon,
    String? content,
    List<DocSection>? sections,
    bool? isOfflineFallback,
    DateTime? lastUpdated,
    String? remoteUrl,
    String? officialUrl,
    String? bundledAsset,
  }) {
    return DocPage(
      id: id ?? this.id,
      category: category ?? this.category,
      title: title ?? this.title,
      icon: icon ?? this.icon,
      content: content ?? this.content,
      sections: sections ?? this.sections,
      isOfflineFallback: isOfflineFallback ?? this.isOfflineFallback,
      lastUpdated: lastUpdated ?? this.lastUpdated,
      remoteUrl: remoteUrl ?? this.remoteUrl,
      officialUrl: officialUrl ?? this.officialUrl,
      bundledAsset: bundledAsset ?? this.bundledAsset,
    );
  }
}

/// Service providing bundled and remote PAIOS Wiki & Google ML Kit GenAI / AICore documentation,
/// 3-Tier SWR caching (Bundled -> Disk Cache -> Background Remote SWR),
/// cross-page global search & term-frequency scoring, and agentic mesh tool registration.
class DocService with ChangeNotifier {
  static final DocService instance = DocService._internal();
  DocService._internal();
  factory DocService() => instance;

  static const String manifestAssetPath = 'assets/docs/docs_manifest.json';
  static const String assetPath = 'assets/docs/genai.md.txt';
  static const String categoryPaiosWiki = 'paios_wiki';
  static const String categoryMlKit = 'mlkit_genai';

  /// Testing injection hooks
  @visibleForTesting
  Directory? customCacheDirectory;
  @visibleForTesting
  http.Client? customHttpClient;

  final Map<String, DocPage> _pages = {};
  String _selectedPageId = 'devices';
  bool _isLoaded = false;
  bool _isSyncing = false;

  bool get isLoaded => _isLoaded;
  bool get isSyncing => _isSyncing;

  /// All documentation pages across all categories (PAIOS Wiki + ML Kit GenAI).
  List<DocPage> get allPages => List.unmodifiable(_pages.values);

  /// ML Kit GenAI & AICore reference pages (preserved for backwards compatibility).
  List<DocPage> get pages => List.unmodifiable(
        _pages.values.where((p) => p.category == categoryMlKit),
      );

  /// PAIOS Wiki & Guides pages backed by 3-Tier SWR caching.
  List<DocPage> get wikiPages => List.unmodifiable(
        _pages.values.where((p) => p.category == categoryPaiosWiki),
      );

  /// Returns all pages belonging to [category].
  List<DocPage> pagesForCategory(String category) => List.unmodifiable(
        _pages.values.where((p) => p.category == category),
      );

  /// Ordered distinct categories available in the loaded manifest.
  List<String> get categories {
    final found = <String>[];
    if (_pages.values.any((p) => p.category == categoryPaiosWiki)) {
      found.add(categoryPaiosWiki);
    }
    if (_pages.values.any((p) => p.category == categoryMlKit)) {
      found.add(categoryMlKit);
    }
    for (final p in _pages.values) {
      if (!found.contains(p.category)) {
        found.add(p.category);
      }
    }
    return List.unmodifiable(found);
  }

  String get selectedPageId => _selectedPageId;
  String get selectedCategory => currentPage?.category ?? categoryMlKit;

  DocPage? get currentPage =>
      _pages[_selectedPageId] ?? (_pages.isNotEmpty ? _pages.values.first : null);

  /// Backwards-compatible accessors returning active page's content and sections.
  String get rawMarkdown => currentPage?.content ?? '';
  List<DocSection> get sections =>
      currentPage?.sections ?? (_pages.isNotEmpty ? _pages.values.first.sections : const []);
  List<DocSection> get allSections =>
      _pages.values.expand((p) => p.sections).toList();

  /// Changes the currently viewed documentation page.
  void selectPage(String id) {
    if (_pages.containsKey(id) && _selectedPageId != id) {
      _selectedPageId = id;
      notifyListeners();
    }
  }

  /// Switches to the first page in [category] if the active page is in another category.
  void selectCategory(String category) {
    final current = currentPage;
    if (current != null && current.category == category) return;
    for (final page in _pages.values) {
      if (page.category == category) {
        _selectedPageId = page.id;
        notifyListeners();
        return;
      }
    }
  }

  /// Resolves the local cache directory for documentation pages.
  Future<Directory?> _getCacheDirectory() async {
    if (customCacheDirectory != null) return customCacheDirectory;
    try {
      final docDir = await getApplicationDocumentsDirectory();
      final cacheDir = Directory('${docDir.path}/docs_cache');
      if (!await cacheDir.exists()) {
        await cacheDir.create(recursive: true);
      }
      return cacheDir;
    } catch (e) {
      debugPrint('[DocService] Failed to resolve cache directory: $e');
      return null;
    }
  }

  /// Default fallback manifest if asset loading fails.
  static const List<Map<String, dynamic>> _fallbackManifest = [
    {
      "id": "devices",
      "title": "Supported Devices & Hardware",
      "bundledAsset": "assets/docs/genai.md.txt",
      "remoteUrl": "https://raw.githubusercontent.com/Puzzaks/PAIOS/main/assets/docs/genai.md.txt",
      "icon": "devices"
    },
    {
      "id": "aicore_preview",
      "title": "AICore Developer Preview",
      "remoteUrl": "https://developers.google.com/ml-kit/genai/aicore-dev-preview.md.txt",
      "icon": "science"
    },
    {
      "id": "agent_api",
      "title": "ML Kit GenAI Agent Workflows",
      "remoteUrl": "https://developers.google.com/ml-kit/genai/agent/android.md.txt",
      "icon": "smart_toy"
    },
    {
      "id": "tts_api",
      "title": "On-Device Neural Text-to-Speech",
      "remoteUrl": "https://developers.google.com/ml-kit/genai/text-to-speech/android.md.txt",
      "icon": "record_voice_over"
    },
    {
      "id": "direct_model",
      "title": "Direct Model Access & Prompt API",
      "remoteUrl": "https://developers.google.com/ml-kit/genai/prompt-api.md.txt",
      "icon": "terminal"
    },
    {
      "id": "structured_output",
      "title": "Structured Output & Function Calling",
      "remoteUrl": "https://developers.google.com/ml-kit/genai/structured-output.md.txt",
      "icon": "data_object"
    },
    {
      "id": "speech_recognition",
      "title": "Speech Recognition & Translation",
      "remoteUrl": "https://developers.google.com/ml-kit/genai/speech-recognition/android.md.txt",
      "icon": "translate"
    },
    {
      "id": "summarization",
      "title": "On-Device Summarization & Rewriting",
      "remoteUrl": "https://developers.google.com/ml-kit/genai/summarization.md.txt",
      "icon": "auto_stories"
    }
  ];

  /// Loads manifest, checks Tier 2 (Disk Cache), falls back to Tier 1 (Bundled Assets),
  /// and prepares all pages for immediate 0ms offline availability.
  Future<void> initialize([String? customAssetPath, bool force = false]) async {
    if (_isLoaded && customAssetPath == null && !force) return;

    List<Map<String, dynamic>> manifestList = _fallbackManifest;
    try {
      final manifestJson = await rootBundle.loadString(manifestAssetPath);
      final decoded = jsonDecode(manifestJson);
      if (decoded is List) {
        manifestList = decoded.map((e) => Map<String, dynamic>.from(e as Map)).toList();
      }
    } catch (e) {
      // Use fallback manifest on read error
      debugPrint('[DocService] Failed to load docs manifest, using fallback: $e');
    }

    final cacheDir = await _getCacheDirectory();
    _pages.clear();

    for (final item in manifestList) {
      final id = item['id'] as String;
      final category = (item['category'] as String?) ?? categoryMlKit;
      final title = item['title'] as String;
      final icon = (item['icon'] as String?) ?? 'article';
      final bundledAsset = item['bundledAsset'] as String?;
      final remoteUrl = item['remoteUrl'] as String?;
      final officialUrl = item['officialUrl'] as String?;

      String content = '';
      bool isOfflineFallback = false;
      DateTime? lastUpdated;

      // Tier 2: Disk Cache
      if (cacheDir != null) {
        try {
          final cacheFile = File('${cacheDir.path}/$id.md.txt');
          if (await cacheFile.exists()) {
            final diskText = await cacheFile.readAsString();
            if (diskText.trim().isNotEmpty && !_isHtml(diskText)) {
              content = diskText;
              isOfflineFallback = false;
              lastUpdated = await cacheFile.lastModified();
            }
          }
        } catch (e) {
          debugPrint('[DocService] Failed to read disk cache for $id: $e');
        }
      }

      // Tier 1: Bundled Asset (if not in disk cache)
      if (content.isEmpty && (bundledAsset != null || (customAssetPath != null && id == 'devices'))) {
        try {
          final loadPath = (id == 'devices' && customAssetPath != null)
              ? customAssetPath
              : (bundledAsset ?? assetPath);
          content = await rootBundle.loadString(loadPath);
          isOfflineFallback = true;
        } catch (e) {
          debugPrint('[DocService] Failed to load bundled asset for $id: $e');
        }
      }

      // Offline placeholder content if not yet cached
      if (content.isEmpty) {
        content = _getFallbackContent(id, title);
        isOfflineFallback = true;
      }

      final sections = _parseSections(content, pageId: id);
      _pages[id] = DocPage(
        id: id,
        category: category,
        title: title,
        icon: icon,
        content: content,
        sections: sections,
        isOfflineFallback: isOfflineFallback,
        lastUpdated: lastUpdated,
        remoteUrl: remoteUrl,
        officialUrl: officialUrl,
        bundledAsset: bundledAsset,
      );
    }

    if (_pages.containsKey('devices')) {
      _selectedPageId = 'devices';
    } else if (_pages.isNotEmpty) {
      _selectedPageId = _pages.keys.first;
    }

    _isLoaded = true;
    notifyListeners();
  }

  /// Parses markdown into indexed sections split by `## ` headings.
  List<DocSection> _parseSections(String markdown, {String pageId = ''}) {
    final sections = <DocSection>[];
    final headerRegex = RegExp(r'(?:^|\n)##\s+([^\n]+)');
    final matches = headerRegex.allMatches(markdown).toList();

    for (int i = 0; i < matches.length; i++) {
      final match = matches[i];
      final title = match.group(1)?.trim() ?? 'Section ${i + 1}';
      final id = title.toLowerCase().replaceAll(RegExp(r'[^\w]+'), '_');

      final startPos = match.end;
      final endPos = (i + 1 < matches.length) ? matches[i + 1].start : markdown.length;
      final content = markdown.substring(startPos, endPos).trim();

      sections.add(DocSection(
        id: id,
        title: title,
        content: content,
        pageId: pageId,
      ));
    }

    if (sections.isEmpty && markdown.trim().isNotEmpty) {
      sections.add(DocSection(
        id: 'overview',
        title: 'Overview',
        content: markdown.trim(),
        pageId: pageId,
      ));
    }

    return sections;
  }

  /// Tier 3: Asynchronous background SWR documentation synchronization.
  /// Fetches remote pure markdown directly from Google's `.md.txt` endpoints,
  /// saves to disk cache, and updates in-memory pages.
  /// If offline or if the remote endpoint times out or errors, cleanly catches errors
  /// and preserves Tier 1 or Tier 2 content without blocking.
  Future<void> syncRemoteDocs({bool force = false}) async {
    if (_isSyncing && !force) return;
    _isSyncing = true;
    notifyListeners();

    try {
      final cacheDir = await _getCacheDirectory();
      final client = customHttpClient ?? http.Client();

      for (final page in _pages.values.toList()) {
        final url = page.remoteUrl;
        if (url == null || url.isEmpty) continue;

        try {
          final response = await client
              .get(Uri.parse(url))
              .timeout(const Duration(seconds: 4));

          if (response.statusCode == 200) {
            final body = utf8.decode(response.bodyBytes).trim();
            if (body.isNotEmpty && !_isHtml(body)) {
              if (cacheDir != null) {
                try {
                  final cacheFile = File('${cacheDir.path}/${page.id}.md.txt');
                  await cacheFile.writeAsString(body);
                } catch (e) {
                  debugPrint(
                    '[DocService] Failed to write disk cache for ${page.id}: $e',
                  );
                }
              }

              _pages[page.id] = page.copyWith(
                content: body,
                sections: _parseSections(body, pageId: page.id),
                isOfflineFallback: false,
                lastUpdated: DateTime.now(),
              );
              notifyListeners();
            }
          }
        } catch (e) {
          // Silently preserve Tier 1 or Tier 2
          debugPrint('[DocService] Remote sync failed for ${page.id}: $e');
        }
      }
    } finally {
      _isSyncing = false;
      notifyListeners();
    }
  }

  /// Manually clears the disk cache and refreshes a specific documentation page from remote.
  /// Fetches Google's pure `.md.txt` endpoint directly.
  /// If remote fetch succeeds, saves to disk cache, marks isOfflineFallback: false,
  /// updates lastUpdated, and notifies listeners.
  /// If remote fetch fails or is offline, reloads from bundled asset, marks isOfflineFallback: true,
  /// updates lastUpdated, and notifies listeners.
  Future<bool> refreshDoc(String id) async {
    final page = _pages[id];
    if (page == null) return false;

    _isSyncing = true;
    notifyListeners();

    bool success = false;
    try {
      final cacheDir = await _getCacheDirectory();
      if (cacheDir != null) {
        try {
          final cacheFile = File('${cacheDir.path}/$id.md.txt');
          if (await cacheFile.exists()) {
            await cacheFile.delete();
          }
        } catch (_) {
          // Best-effort cleanup of stale cache file before refresh.
        }
      }

      final client = customHttpClient ?? http.Client();
      final url = page.remoteUrl;

      if (url != null && url.isNotEmpty) {
        try {
          final response = await client
              .get(Uri.parse(url))
              .timeout(const Duration(seconds: 4));

          if (response.statusCode == 200) {
            final body = utf8.decode(response.bodyBytes).trim();
            if (body.isNotEmpty && !_isHtml(body)) {
              if (cacheDir != null) {
                try {
                  final cacheFile = File('${cacheDir.path}/$id.md.txt');
                  await cacheFile.writeAsString(body);
                } catch (e) {
                  debugPrint(
                    '[DocService] Failed to write disk cache for $id: $e',
                  );
                }
              }

              _pages[id] = page.copyWith(
                content: body,
                sections: _parseSections(body, pageId: id),
                isOfflineFallback: false,
                lastUpdated: DateTime.now(),
              );
              success = true;
            }
          }
        } catch (e) {
          debugPrint('[DocService] Remote refresh failed for $id: $e');
        }
      }

      if (!success) {
        // Fall back to bundled asset cleanly
        String content = '';
        if (page.bundledAsset != null) {
          try {
            content = await rootBundle.loadString(page.bundledAsset!);
          } catch (e) {
            debugPrint(
              '[DocService] Failed to load bundled fallback asset for $id: $e',
            );
          }
        }
        if (content.isEmpty) {
          content = page.content;
        }

        _pages[id] = page.copyWith(
          content: content,
          sections: _parseSections(content, pageId: id),
          isOfflineFallback: true,
          lastUpdated: DateTime.now(),
        );
      }
    } finally {
      _isSyncing = false;
      notifyListeners();
    }
    return success;
  }

  /// Simple heuristic stemmer for query terms.
  static String _stem(String term) {
    if (term.endsWith('ing') && term.length > 5) return term.substring(0, term.length - 3);
    if (term.endsWith('ed') && term.length > 4) return term.substring(0, term.length - 2);
    if (term.endsWith('es') && term.length > 4) return term.substring(0, term.length - 2);
    if (term.endsWith('s') && term.length > 3 && !term.endsWith('ss')) return term.substring(0, term.length - 1);
    if (term.endsWith('e') && term.length > 4) return term.substring(0, term.length - 1);
    return term;
  }

  /// Validates that a fetched response body is plain markdown and not an HTML error document.
  static bool _isHtml(String body) {
    final lower = body.toLowerCase();
    return lower.startsWith('<!doctype html') ||
        lower.startsWith('<html') ||
        (lower.contains('<head>') && lower.contains('<body>'));
  }

  /// Global Search & Local RAG across all loaded pages and sections.
  Future<DocSearchResult> searchDoc(String query) async {
    if (!_isLoaded) {
      await initialize();
    }

    final trimmed = query.trim();
    if (trimmed.isEmpty) {
      return const DocSearchResult(
        found: false,
        title: '',
        content: 'Please provide a search query to search AICore documentation.',
      );
    }

    final results = searchAll(trimmed);
    if (results.isNotEmpty && results.first.score >= 4.0) {
      return results.first;
    }

    return DocSearchResult(
      found: false,
      title: '',
      content: 'No relevant documentation found for "$query".',
    );
  }

  /// Returns all matching sections across all pages (or filtered by [category])
  /// ranked by term-frequency relevance score.
  List<DocSearchResult> searchAll(String query, {String? category}) {
    if (!_isLoaded) return const [];
    final trimmed = query.trim();
    if (trimmed.isEmpty) return const [];

    final lowerQuery = trimmed.toLowerCase();
    final rawTerms = lowerQuery
        .replaceAll(RegExp(r'[^\w\s\-]'), ' ')
        .split(RegExp(r'\s+'))
        .where((t) => t.isNotEmpty)
        .toList();

    final results = <DocSearchResult>[];

    final bool isSelfIdentityQuery = lowerQuery.contains('who are you') ||
        lowerQuery.contains('about yourself') ||
        lowerQuery.contains('tell me about yourself') ||
        lowerQuery.contains('what is paios') ||
        lowerQuery.contains('about paios');

    const stopWords = <String>{
      'requirements',
      'requirement',
      'using',
      'need',
      'much',
      'how',
      'what',
      'does',
      'can',
      'for',
      'the',
      'with',
      'about',
      'info',
      'information',
      'details',
      'please',
      'tell',
      'me',
      'my',
      'your',
      'get',
      'check',
      'find',
      'show',
      'help',
    };

    const domainKeywords = <String>{
      'aicore',
      'mcp',
      'nano',
      'paios',
      'mlkit',
      'mesh',
      'pixel',
      'error',
      'thinking',
      'audio',
      'speech',
      'summarization',
      'proofreading',
      'rewriting',
      'image',
      'prompt',
      'token',
      'quota',
      'download',
      'device',
      'devices',
      'server',
      'api',
      'web',
      'extension',
      'extensions',
      'busy',
      'background',
      'vision',
      'puzzak',
      'assistant',
      'overlay',
      'feature',
      'features',
      'v3',
      'v4',
      'privacy',
      'offline',
      'weather',
      'wikipedia',
    };

    final distinctMeaningfulTerms = rawTerms
        .where((t) =>
            (t.length >= 2 || t.startsWith('-')) && !stopWords.contains(t))
        .toSet();

    if (!isSelfIdentityQuery && distinctMeaningfulTerms.isEmpty) {
      return const [];
    }

    for (final page in _pages.values) {
      if (category != null && page.category != category) continue;
      for (final section in page.sections) {
        double score = 0.0;
        bool exactQueryMatched = false;
        bool hasDomainKeywordMatch = false;
        final matchedTerms = <String>{};
        final lowerTitle = section.title.toLowerCase();
        final lowerContent = section.content.toLowerCase();

        if (isSelfIdentityQuery) {
          if (lowerTitle.contains('paios overview')) {
            score += 120.0;
          } else if (lowerTitle.contains('paios')) {
            score += 50.0;
          }
        }

        // Exact full query match in title (highest confidence)
        if (lowerTitle.contains(lowerQuery)) {
          score += 60.0;
          exactQueryMatched = true;
        }
        // Exact full query match in content
        if (lowerContent.contains(lowerQuery)) {
          score += 30.0;
          exactQueryMatched = true;
        }

        for (final term in distinctMeaningfulTerms) {
          final stem = _stem(term);

          // Title keyword match (exact or stemmed)
          final bool inTitleExact = lowerTitle.contains(term);
          final bool inTitleStem =
              !inTitleExact && stem.length >= 4 && lowerTitle.contains(stem);
          if (inTitleExact) {
            score += 30.0;
          } else if (inTitleStem) {
            score += 20.0;
          }

          // Content term frequency (exact or stemmed)
          final termMatches = term.allMatches(lowerContent).length;
          final stemMatches = (stem != term && stem.length >= 4)
              ? stem.allMatches(lowerContent).length
              : 0;
          final effectiveMatches = termMatches > 0 ? termMatches : stemMatches;

          if (effectiveMatches > 0) {
            score += 3.0 * (effectiveMatches > 8 ? 8 : effectiveMatches);
          }

          final bool matchedThisTerm =
              inTitleExact || inTitleStem || effectiveMatches > 0;
          if (!matchedThisTerm) continue;

          matchedTerms.add(term);

          // Specific boost for domain keywords and error codes
          if (term.startsWith('-') ||
              domainKeywords.contains(term) ||
              domainKeywords.contains(stem) ||
              term.startsWith('downsampl')) {
            hasDomainKeywordMatch = true;
            if (inTitleExact || inTitleStem) {
              score += 25.0;
            } else if (effectiveMatches > 0) {
              score += 15.0;
            }
          }
        }

        final bool passesRelevanceGuard = isSelfIdentityQuery ||
            exactQueryMatched ||
            (hasDomainKeywordMatch && score >= 6.0) ||
            (distinctMeaningfulTerms.length >= 3
                ? (matchedTerms.length >= 2 && score >= 9.0)
                : (matchedTerms.isNotEmpty && score >= 6.0));

        if (passesRelevanceGuard && score >= 4.0) {
          // Prioritize the canonical hardware/error/PAIOS reference matrix on tie/overlap
          if (page.id == 'devices' &&
              (lowerTitle.contains('error taxonomy') ||
                  lowerTitle.contains('qualified device families') ||
                  lowerTitle.contains('paios overview') ||
                  lowerTitle.contains('paios extensions'))) {
            score += 15.0;
          }
          results.add(DocSearchResult(
            found: true,
            title: section.title,
            sectionTitle: section.title,
            pageId: page.id,
            pageTitle: page.title,
            category: page.category,
            content: section.content,
            score: score,
          ));
        }
      }
    }

    results.sort((a, b) => b.score.compareTo(a.score));
    return results;
  }

  /// Fallback markdown content for pages before remote sync completes.
  static String _getFallbackContent(String id, String title) {
    switch (id) {
      case 'aicore_preview':
        return '''
# AICore Developer Preview

> [!NOTE]
> This guide is synchronized dynamically from the Google ML Kit portal. Connect to the Internet to download the latest developer preview specs.

## Overview & Beta Channels
The Android AICore Developer Preview provides early access to next-generation Gemini Nano models, LoRA fine-tuned adapters, and experimental system services.

## Prerequisites & Beta Enrollment
- Android 14+ (API level 34 or higher).
- Google Play Services AICore beta enrollment.
- Supported NPU hardware accelerator (Tensor G3/G4, Snapdragon 8 Gen 3+, Dimensity 9300+).

## Offline Status
To view the full live specification, connect to Wi-Fi or cellular network. The guide will automatically synchronize in the background on app launch.
''';
      case 'agent_api':
        return '''
# ML Kit GenAI Agent Workflows

> [!NOTE]
> This guide is synchronized dynamically from the Google ML Kit portal. Connect to the Internet to download the latest agent workflow specs.

## Overview & Agent Loop
Build autonomous on-device agent pipelines using Gemini Nano tool execution, structured output schemas, and multi-turn function calling.

## Tool Calling & Registration
Register tools via M3xToolRegistry and allow local models to invoke device APIs, sensor queries, and cross-application mesh interactions.

## Offline Status
To view the full live specification, connect to Wi-Fi or cellular network. The guide will automatically synchronize in the background on app launch.
''';
      case 'tts_api':
        return '''
# On-Device Neural Text-to-Speech

> [!NOTE]
> This guide is synchronized dynamically from the Google ML Kit portal. Connect to the Internet to download the latest neural TTS specs.

## Overview & Neural Voice Engine
Low-latency, on-device neural voice synthesis powered by lightweight acoustic models and Android's native text-to-speech engine.

## Synthesizer Configuration
Configure streaming audio buffers, sample rates (24kHz), pitch, speed, and language voices for hands-free local AI conversations.

## Offline Status
To view the full live specification, connect to Wi-Fi or cellular network. The guide will automatically synchronize in the background on app launch.
''';
      case 'direct_model':
        return '''
# Direct Model Access & Prompt API

> [!NOTE]
> This guide is synchronized dynamically from the Google ML Kit portal. Connect to the Internet to download the latest Prompt API specs.

## Direct Model Architecture
Direct execution against on-device Gemini foundation models without network round-trips.

## Context Window & Sampling
Control temperature, topK, candidate counts, and system prompt contexts for deterministic local reasoning.

## Offline Status
To view the full live specification, connect to Wi-Fi or cellular network. The guide will automatically synchronize in the background on app launch.
''';
      case 'structured_output':
        return '''
# Structured Output & Function Calling

> [!NOTE]
> This guide is synchronized dynamically from the Google ML Kit portal. Connect to the Internet to download the latest structured output specs.

## JSON Schema Validation
Guarantee 100% syntactically valid JSON responses from Gemini Nano using grammar-constrained decoding.

## Tool Definitions & Dispatch
Define JSON Schema properties, required fields, and enum restrictions for programmatic tool arguments.

## Offline Status
To view the full live specification, connect to Wi-Fi or cellular network. The guide will automatically synchronize in the background on app launch.
''';
      case 'speech_recognition':
        return '''
# Speech Recognition & Translation

> [!NOTE]
> This guide is synchronized dynamically from the Google ML Kit portal. Connect to the Internet to download the latest speech recognition specs.

## On-Device Speech-to-Text
Offline acoustic transcription and language identification with low latency and zero data leakage.

## Multilingual Translation
Translate transcribed audio segments directly across supported offline language packs.

## Offline Status
To view the full live specification, connect to Wi-Fi or cellular network. The guide will automatically synchronize in the background on app launch.
''';
      case 'summarization':
        return '''
# On-Device Summarization & Rewriting

> [!NOTE]
> This guide is synchronized dynamically from the Google ML Kit portal. Connect to the Internet to download the latest summarization specs.

## Document & Conversation Summarization
Distill long multi-turn chat threads and technical documents into concise bullet points or abstractive summaries.

## Tone & Style Rewriting
Adjust text formality, conciseness, and tone entirely on-device without cloud dependencies.

## Offline Status
To view the full live specification, connect to Wi-Fi or cellular network. The guide will automatically synchronize in the background on app launch.
''';
      default:
        return '''
# $title

> [!NOTE]
> This guide is fetched from the official documentation repository. Connect to the Internet to synchronize the content.

## Overview
Documentation for $title.
''';
    }
  }

  /// Registers `query_aicore_documentation` on the provided [registry].
  void registerMeshTool(M3xToolRegistry registry) {
    registry.register(
      M3xTool(
        name: 'query_aicore_documentation',
        app: 'paios',
        description: "Searches official PAIOS, AICore, and Gemini Nano technical documentation. Never call for facts the user told you in chat history.",
        parameters: {
          'type': 'object',
          'properties': {
            'query': {
              'type': 'string',
              'description': 'Search topic, PAIOS self-info question, device model, or error code (e.g. "who are you", "tell me about yourself", "PAIOS extensions", "token limits", "-101", "Pixel 9")',
            },
          },
          'required': ['query'],
        },
        handler: (args) async {
          final query = args['query']?.toString() ?? '';
          final result = await searchDoc(query);
          return {
            'found': result.found,
            'title': result.title,
            'sectionTitle': result.sectionTitle,
            'pageId': result.pageId,
            'pageTitle': result.pageTitle,
            'content': result.content,
          };
        },
      ),
    );
  }
}
