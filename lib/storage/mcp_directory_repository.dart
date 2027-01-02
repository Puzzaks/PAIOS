import 'dart:async';
import 'dart:convert';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:hive_flutter/hive_flutter.dart';
import 'package:http/http.dart' as http;

/// Single curated remote MCP server entry loaded from the PAIOS directory.
class McpDirectoryEntry {
  final String id;
  final String name;
  final String mention;
  final String category;
  final Map<String, String> descriptionMap;
  final String url;
  final String authType;
  final bool requiresSetup;
  final String? setupHint;
  final String? homepageUrl;
  final List<String> tags;

  const McpDirectoryEntry({
    required this.id,
    required this.name,
    required this.mention,
    required this.category,
    required this.descriptionMap,
    required this.url,
    required this.authType,
    required this.requiresSetup,
    this.setupHint,
    this.homepageUrl,
    this.tags = const <String>[],
  });

  /// Returns the description localized for [lang], falling back to its base
  /// language code, `'en'`, and finally any available entry.
  String localizedDescription(String lang) {
    if (descriptionMap.isEmpty) return '';
    final normalized = lang.trim();
    if (normalized.isNotEmpty) {
      final exact = descriptionMap[normalized];
      if (exact != null && exact.trim().isNotEmpty) {
        return exact.trim();
      }
      final lower = normalized.toLowerCase();
      for (final entry in descriptionMap.entries) {
        if (entry.key.toLowerCase() == lower && entry.value.trim().isNotEmpty) {
          return entry.value.trim();
        }
      }
      final base = lower.split(RegExp(r'[-_]')).first;
      if (base.isNotEmpty && base != lower) {
        final baseMatch = descriptionMap[base];
        if (baseMatch != null && baseMatch.trim().isNotEmpty) {
          return baseMatch.trim();
        }
      }
    }
    final english = descriptionMap['en'];
    if (english != null && english.trim().isNotEmpty) {
      return english.trim();
    }
    for (final value in descriptionMap.values) {
      if (value.trim().isNotEmpty) return value.trim();
    }
    return '';
  }

  factory McpDirectoryEntry.fromJson(Map<String, dynamic> json) {
    final id = (json['id'] ?? '').toString().trim();
    final name = (json['name'] ?? '').toString().trim();
    final rawMention = (json['mention'] ?? '').toString().trim();
    final mention = rawMention.isNotEmpty
        ? rawMention.replaceFirst(RegExp(r'^@+'), '')
        : id;
    final rawCategory = (json['category'] ?? '').toString().trim();
    final category = rawCategory.isNotEmpty ? rawCategory : 'other';
    final url = (json['url'] ?? '').toString().trim();
    final rawAuthType = (json['authType'] ?? 'none').toString().trim();
    final authType = rawAuthType.isNotEmpty ? rawAuthType.toLowerCase() : 'none';
    final requiresSetup = json['requiresSetup'] == true;

    final rawSetupHint = json['setupHint']?.toString().trim();
    final setupHint =
        (rawSetupHint != null && rawSetupHint.isNotEmpty) ? rawSetupHint : null;

    final rawHomepage = json['homepageUrl']?.toString().trim();
    final homepageUrl =
        (rawHomepage != null && rawHomepage.isNotEmpty) ? rawHomepage : null;

    final descriptionMap = <String, String>{};
    final rawDesc = json['description'];
    if (rawDesc is Map) {
      for (final entry in rawDesc.entries) {
        final key = entry.key.toString().trim();
        final value = entry.value?.toString().trim() ?? '';
        if (key.isNotEmpty && value.isNotEmpty) {
          descriptionMap[key] = value;
        }
      }
    } else if (rawDesc is String && rawDesc.trim().isNotEmpty) {
      descriptionMap['en'] = rawDesc.trim();
    }

    final tags = <String>[];
    final rawTags = json['tags'];
    if (rawTags is List) {
      for (final item in rawTags) {
        final tag = item?.toString().trim() ?? '';
        if (tag.isNotEmpty) {
          tags.add(tag);
        }
      }
    }

    return McpDirectoryEntry(
      id: id.isNotEmpty ? id : name.toLowerCase().replaceAll(RegExp(r'[^a-z0-9]+'), '-'),
      name: name,
      mention: mention,
      category: category,
      descriptionMap: Map<String, String>.unmodifiable(descriptionMap),
      url: url,
      authType: authType,
      requiresSetup: requiresSetup,
      setupHint: setupHint,
      homepageUrl: homepageUrl,
      tags: List<String>.unmodifiable(tags),
    );
  }

  Map<String, dynamic> toJson() => <String, dynamic>{
        'id': id,
        'name': name,
        'mention': mention,
        'category': category,
        'description': descriptionMap,
        'url': url,
        'authType': authType,
        'requiresSetup': requiresSetup,
        if (setupHint != null) 'setupHint': setupHint,
        if (homepageUrl != null) 'homepageUrl': homepageUrl,
        'tags': tags,
      };
}

/// Repository for the curated remote MCP server directory with Hive caching,
/// bundled asset fallback, and background stale-while-revalidate refresh.
class McpDirectoryRepository extends ChangeNotifier {
  static final McpDirectoryRepository instance = McpDirectoryRepository._();

  static const String _hiveBoxName = 'paios_storage';
  static const String _cacheKey = 'cached_mcp_directory_json';
  static const String _lastFetchKey = 'cached_mcp_directory_fetched_at';
  static const String _bundledAssetPath = 'assets/data/mcp_directory.json';
  static const Duration _httpTimeout = Duration(seconds: 5);
  static const Duration _refreshThrottle = Duration(hours: 6);

  static String get remoteUrl =>
      'https://raw.githubusercontent.com/Puzzaks/PAIOS/${kDebugMode ? 'dev' : 'main'}/assets/data/mcp_directory.json';

  McpDirectoryRepository._();

  List<McpDirectoryEntry> _entries = const <McpDirectoryEntry>[];
  bool _initialized = false;
  bool _isRefreshing = false;
  DateTime? _lastFetchedAt;
  Future<void>? _initFuture;
  Future<void>? _refreshFuture;

  List<McpDirectoryEntry> get entries =>
      List<McpDirectoryEntry>.unmodifiable(_entries);

  bool get isInitialized => _initialized;

  bool get isRefreshing => _isRefreshing;

  List<String> get categories {
    final seen = <String>{};
    final out = <String>[];
    for (final entry in _entries) {
      final cat = entry.category.trim();
      if (cat.isNotEmpty && seen.add(cat.toLowerCase())) {
        out.add(cat);
      }
    }
    return List<String>.unmodifiable(out);
  }

  /// Ensures cached or bundled directory entries are loaded, then kicks off a
  /// throttled background SWR refresh.
  Future<void> ensureInitialized() async {
    if (_initialized) {
      unawaited(refresh(force: false));
      return;
    }
    if (_initFuture != null) {
      return _initFuture!;
    }
    _initFuture = _initializeInternal();
    try {
      await _initFuture;
    } finally {
      _initFuture = null;
    }
  }

  /// Hydrates directory entries from Hive cache or bundled asset, then triggers a throttled refresh.
  Future<void> _initializeInternal() async {
    final Box<dynamic>? box =
        Hive.isBoxOpen(_hiveBoxName) ? Hive.box(_hiveBoxName) : null;

    final rawFetchedAt = box?.get(_lastFetchKey);
    if (rawFetchedAt is int && rawFetchedAt > 0) {
      _lastFetchedAt = DateTime.fromMillisecondsSinceEpoch(rawFetchedAt);
    }

    // Step 1: Try cached Hive JSON first.
    final cached = box?.get(_cacheKey);
    if (cached is String && cached.trim().isNotEmpty) {
      final parsed = _parseDirectoryJson(cached);
      if (parsed.isNotEmpty) {
        _entries = List<McpDirectoryEntry>.unmodifiable(parsed);
      }
    }

    // Step 2: Fall back to bundled asset when cache is absent or empty.
    if (_entries.isEmpty) {
      try {
        final bundled = await rootBundle.loadString(_bundledAssetPath);
        final parsed = _parseDirectoryJson(bundled);
        if (parsed.isNotEmpty) {
          _entries = List<McpDirectoryEntry>.unmodifiable(parsed);
        }
      } catch (_) {}
    }

    _initialized = true;
    notifyListeners();

    // Step 3: Non-blocking SWR background refresh (throttled to 6h).
    unawaited(refresh(force: false));
  }

  /// Fetches the latest curated MCP directory from GitHub and updates the Hive
  /// cache. Fails silently when offline or timed out.
  Future<void> refresh({bool force = true}) async {
    if (_refreshFuture != null) {
      return _refreshFuture!;
    }
    if (!force &&
        _lastFetchedAt != null &&
        DateTime.now().difference(_lastFetchedAt!) < _refreshThrottle) {
      return;
    }
    _refreshFuture = _refreshInternal();
    try {
      await _refreshFuture;
    } finally {
      _refreshFuture = null;
    }
  }

  Future<void> _refreshInternal() async {
    _isRefreshing = true;
    notifyListeners();
    try {
      final response =
          await http.get(Uri.parse(remoteUrl)).timeout(_httpTimeout);
      if (response.statusCode == 200) {
        final body = utf8.decode(response.bodyBytes);
        final parsed = _parseDirectoryJson(body);
        if (parsed.isNotEmpty) {
          _entries = List<McpDirectoryEntry>.unmodifiable(parsed);
          _lastFetchedAt = DateTime.now();
          final Box<dynamic>? box =
              Hive.isBoxOpen(_hiveBoxName) ? Hive.box(_hiveBoxName) : null;
          await box?.put(_cacheKey, body);
          await box?.put(_lastFetchKey, _lastFetchedAt!.millisecondsSinceEpoch);
        }
      }
    } catch (_) {
      // Fail silently when offline, timed out, or malformed.
    } finally {
      _isRefreshing = false;
      notifyListeners();
    }
  }

  /// Parses a directory JSON string (list or `{"servers": [...]}` wrapper), dropping entries without name/URL.
  static List<McpDirectoryEntry> _parseDirectoryJson(String raw) {
    try {
      final decoded = jsonDecode(raw);
      final List<dynamic>? rawList;
      if (decoded is Map && decoded['servers'] is List) {
        rawList = decoded['servers'] as List<dynamic>;
      } else if (decoded is List) {
        rawList = decoded;
      } else {
        return const <McpDirectoryEntry>[];
      }

      final result = <McpDirectoryEntry>[];
      for (final item in rawList) {
        if (item is! Map) continue;
        final entry = McpDirectoryEntry.fromJson(
          Map<String, dynamic>.from(item),
        );
        if (entry.name.isNotEmpty && entry.url.isNotEmpty) {
          result.add(entry);
        }
      }
      return result;
    } catch (_) {
      return const <McpDirectoryEntry>[];
    }
  }
}
