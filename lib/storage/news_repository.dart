import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:hive_flutter/hive_flutter.dart';
import 'package:http/http.dart' as http;

/// Immutable announcement item supporting localized text, scheduling windows, and version/flavor targeting.
class NewsItem {
  final String id;
  final String category;
  final String icon;
  final int priority;
  final String? minAppVersion;
  final String? maxAppVersion;
  final List<String> targetFlavors;
  final DateTime? startsAt;
  final DateTime? expiresAt;
  final String? installedPackageCheck;
  final Map<String, String> titleMap;
  final Map<String, String> bodyMap;
  final Map<String, String> ctaLabelMap;
  final String? ctaUrl;

  const NewsItem({
    required this.id,
    required this.category,
    required this.icon,
    required this.priority,
    this.minAppVersion,
    this.maxAppVersion,
    this.targetFlavors = const <String>['all'],
    this.startsAt,
    this.expiresAt,
    this.installedPackageCheck,
    required this.titleMap,
    required this.bodyMap,
    this.ctaLabelMap = const <String, String>{},
    this.ctaUrl,
  });

  static Map<String, String> _parseLocalizedMap(dynamic raw) {
    if (raw is Map) {
      final out = <String, String>{};
      for (final entry in raw.entries) {
        final key = entry.key?.toString().trim() ?? '';
        final value = entry.value?.toString().trim() ?? '';
        if (key.isNotEmpty && value.isNotEmpty) {
          out[key] = value;
        }
      }
      return out;
    }
    if (raw is String && raw.trim().isNotEmpty) {
      return <String, String>{'en': raw.trim()};
    }
    return const <String, String>{};
  }

  static DateTime? _parseDateTime(dynamic raw) {
    if (raw is String && raw.trim().isNotEmpty) {
      return DateTime.tryParse(raw.trim())?.toUtc();
    }
    return null;
  }

  static String? _parseNullableString(dynamic raw) {
    if (raw == null) return null;
    final s = raw.toString().trim();
    return s.isEmpty ? null : s;
  }

  static List<String> _parseStringList(dynamic raw) {
    if (raw is List) {
      final values = raw
          .map((e) => e?.toString().trim() ?? '')
          .where((e) => e.isNotEmpty)
          .toList();
      if (values.isNotEmpty) return values;
    }
    return const <String>['all'];
  }

  factory NewsItem.fromJson(Map<String, dynamic> json) {
    final dynamic rawPriority = json['priority'];
    final int parsedPriority = rawPriority is int
        ? rawPriority
        : int.tryParse(rawPriority?.toString() ?? '') ?? 0;

    return NewsItem(
      id: (json['id'] ?? '').toString().trim(),
      category: (json['category'] ?? 'general').toString().trim(),
      icon: (json['icon'] ?? 'campaign').toString().trim(),
      priority: parsedPriority,
      minAppVersion: _parseNullableString(json['minAppVersion']),
      maxAppVersion: _parseNullableString(json['maxAppVersion']),
      targetFlavors: _parseStringList(json['targetFlavors']),
      startsAt: _parseDateTime(json['startsAt']),
      expiresAt: _parseDateTime(json['expiresAt']),
      installedPackageCheck: _parseNullableString(
        json['installedPackageCheck'],
      ),
      titleMap: _parseLocalizedMap(json['title']),
      bodyMap: _parseLocalizedMap(json['body']),
      ctaLabelMap: _parseLocalizedMap(json['ctaLabel']),
      ctaUrl: _parseNullableString(json['ctaUrl']),
    );
  }

  static String _pickLocalized(Map<String, String> map, String lang) {
    if (map.isEmpty) return '';
    final normalized = lang.trim();
    if (normalized.isNotEmpty) {
      final exact = map[normalized];
      if (exact != null && exact.isNotEmpty) return exact;
      final base = normalized.split(RegExp(r'[-_]')).first.toLowerCase();
      final baseMatch = map[base];
      if (baseMatch != null && baseMatch.isNotEmpty) return baseMatch;
    }
    final en = map['en'];
    if (en != null && en.isNotEmpty) return en;
    for (final value in map.values) {
      if (value.isNotEmpty) return value;
    }
    return '';
  }

  String localizedTitle(String lang) => _pickLocalized(titleMap, lang);

  String localizedBody(String lang) => _pickLocalized(bodyMap, lang);

  String localizedCtaLabel(String lang) => _pickLocalized(ctaLabelMap, lang);

  /// Returns whether this item has a valid `id` and falls within its `[startsAt, expiresAt)` UTC window.
  bool isActiveAt(DateTime nowUtc) {
    if (id.isEmpty) return false;
    if (startsAt != null && nowUtc.isBefore(startsAt!)) {
      return false;
    }
    if (expiresAt != null && !nowUtc.isBefore(expiresAt!)) {
      return false;
    }
    return true;
  }
}

/// Singleton `ChangeNotifier` repository for PAIOS news announcements with Hive caching,
/// bundled asset fallback, read-state tracking, and 6-hour throttled SWR refresh.
class NewsRepository extends ChangeNotifier {
  static final NewsRepository instance = NewsRepository._();

  NewsRepository._();

  static const Duration _httpTimeout = Duration(seconds: 5);
  static const Duration _refreshThrottle = Duration(hours: 6);
  static const String _boxName = 'paios_storage';
  static const String _cachedNewsKey = 'cached_news_json';
  static const String _readIdsKey = 'read_news_ids';
  static const String _lastFetchKey = 'news_last_fetch_ms';
  static const String _bundledAssetPath = 'assets/data/news.json';

  static String get feedUrl =>
      'https://raw.githubusercontent.com/Puzzaks/PAIOS/${kDebugMode ? 'dev' : 'main'}/assets/data/news.json';

  List<NewsItem> _items = <NewsItem>[];
  Set<String> _readIds = <String>{};
  bool _initialized = false;
  bool _isRefreshing = false;
  Future<void>? _initFuture;
  DateTime? _lastFetchAt;

  List<NewsItem> get items => List<NewsItem>.unmodifiable(_items);

  bool get isRefreshing => _isRefreshing;

  int get unreadCount =>
      _items.where((item) => !_readIds.contains(item.id)).length;

  bool isRead(String id) => _readIds.contains(id);

  Box<dynamic>? _getBox() {
    return Hive.isBoxOpen(_boxName) ? Hive.box<dynamic>(_boxName) : null;
  }

  /// Decodes raw feed JSON, filters to items active at `nowUtc`, and sorts by descending priority.
  static List<NewsItem>? _parseAndFilterFeed(String rawJson, DateTime nowUtc) {
    final dynamic decoded = jsonDecode(rawJson);
    List<dynamic>? rawItems;
    if (decoded is Map && decoded['items'] is List) {
      rawItems = decoded['items'] as List<dynamic>;
    } else if (decoded is List) {
      rawItems = decoded;
    }
    if (rawItems == null) return null;

    final parsed = <NewsItem>[];
    for (final entry in rawItems) {
      if (entry is Map) {
        final item = NewsItem.fromJson(Map<String, dynamic>.from(entry));
        if (item.isActiveAt(nowUtc)) {
          parsed.add(item);
        }
      }
    }
    parsed.sort((a, b) => b.priority.compareTo(a.priority));
    return parsed;
  }

  void _loadReadIdsFromBox(Box<dynamic>? box) {
    final dynamic raw = box?.get(_readIdsKey);
    if (raw is List) {
      _readIds = raw
          .map((e) => e?.toString().trim() ?? '')
          .where((e) => e.isNotEmpty)
          .toSet();
    } else if (raw is String && raw.isNotEmpty) {
      try {
        final decoded = jsonDecode(raw);
        if (decoded is List) {
          _readIds = decoded
              .map((e) => e?.toString().trim() ?? '')
              .where((e) => e.isNotEmpty)
              .toSet();
        }
      } catch (_) {}
    }
  }

  Future<void> _persistReadIds() async {
    final box = _getBox();
    if (box == null) return;
    try {
      await box.put(_readIdsKey, _readIds.toList(growable: false));
    } catch (_) {}
  }

  /// Marks a single news item as read and persists the updated read set to Hive.
  Future<void> markAsRead(String id) async {
    if (id.isEmpty) return;
    if (_readIds.add(id)) {
      notifyListeners();
      await _persistReadIds();
    }
  }

  /// Marks all currently loaded news items as read and persists to Hive.
  Future<void> markAllAsRead() async {
    bool changed = false;
    for (final item in _items) {
      if (_readIds.add(item.id)) {
        changed = true;
      }
    }
    if (changed) {
      notifyListeners();
      await _persistReadIds();
    }
  }

  /// Ensures cached or bundled news items are loaded, then kicks off a throttled background refresh.
  Future<void> ensureInitialized() {
    if (_initialized) {
      unawaited(refresh(force: false));
      return Future<void>.value();
    }
    _initFuture ??= _initialize();
    return _initFuture!;
  }

  Future<void> _initialize() async {
    final DateTime nowUtc = DateTime.now().toUtc();
    final Box<dynamic>? box = _getBox();

    // Step 1: Load read IDs and cached news synchronously from Hive
    _loadReadIdsFromBox(box);

    final dynamic lastFetchMs = box?.get(_lastFetchKey);
    if (lastFetchMs is int && lastFetchMs > 0) {
      _lastFetchAt = DateTime.fromMillisecondsSinceEpoch(lastFetchMs);
    }

    bool loadedFromCache = false;
    final dynamic cached = box?.get(_cachedNewsKey);
    if (cached is String && cached.isNotEmpty) {
      try {
        final parsed = _parseAndFilterFeed(cached, nowUtc);
        if (parsed != null) {
          _items = parsed;
          loadedFromCache = true;
        }
      } catch (_) {}
    }

    // Step 2: Fall back to bundled assets/data/news.json when cache is absent
    if (!loadedFromCache) {
      try {
        final raw = await rootBundle.loadString(_bundledAssetPath);
        final parsed = _parseAndFilterFeed(raw, nowUtc);
        if (parsed != null) {
          _items = parsed;
        }
      } catch (_) {}
    }

    _initialized = true;
    notifyListeners();

    // Step 3: Non-blocking background SWR refresh (throttled to 6h)
    unawaited(refresh(force: false));
  }

  /// Fetches the latest news feed from GitHub and updates the Hive cache (failing silently offline).
  Future<void> refresh({bool force = true}) async {
    if (_isRefreshing) return;
    if (!force &&
        _lastFetchAt != null &&
        DateTime.now().difference(_lastFetchAt!) < _refreshThrottle) {
      return;
    }

    _isRefreshing = true;
    notifyListeners();

    try {
      final response =
          await http.get(Uri.parse(feedUrl)).timeout(_httpTimeout);
      if (response.statusCode == 200) {
        final String body = utf8.decode(response.bodyBytes);
        final parsed = _parseAndFilterFeed(body, DateTime.now().toUtc());
        if (parsed != null) {
          _items = parsed;
          _lastFetchAt = DateTime.now();
          final box = _getBox();
          if (box != null) {
            await box.put(_cachedNewsKey, body);
            await box.put(_lastFetchKey, _lastFetchAt!.millisecondsSinceEpoch);
          }
        }
      }
    } catch (_) {
      // Fail silently when offline or timed out; keep cached/bundled items.
    } finally {
      _isRefreshing = false;
      notifyListeners();
    }
  }
}
