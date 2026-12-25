import 'dart:convert';

import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';

class HfModelRepo {
  final String id;
  final String author;
  final int downloads;
  final int likes;
  final String? lastModified;
  final bool gated;

  const HfModelRepo({
    required this.id,
    required this.author,
    required this.downloads,
    required this.likes,
    this.lastModified,
    required this.gated,
  });

  static int _asInt(dynamic value) {
    if (value is int) return value;
    if (value is num) return value.toInt();
    if (value is String) return int.tryParse(value.trim()) ?? 0;
    return 0;
  }

  factory HfModelRepo.fromJson(Map<String, dynamic> json) {
    final id = (json['id'] ?? json['modelId'] ?? '').toString().trim();
    final rawAuthor = (json['author'] ?? '').toString().trim();
    final author = rawAuthor.isNotEmpty
        ? rawAuthor
        : (id.contains('/') ? id.split('/').first : '');
    final dynamic rawGated = json['gated'];
    final bool isGated = rawGated != null && rawGated != false;
    final rawModified = json['lastModified']?.toString().trim();

    return HfModelRepo(
      id: id,
      author: author,
      downloads: _asInt(json['downloads']),
      likes: _asInt(json['likes']),
      lastModified:
          (rawModified != null && rawModified.isNotEmpty) ? rawModified : null,
      gated: isGated,
    );
  }
}

class HfGgufFile {
  final String filename;
  final String path;
  final int sizeBytes;
  final String quantization;
  final String downloadUrl;

  const HfGgufFile({
    required this.filename,
    required this.path,
    required this.sizeBytes,
    required this.quantization,
    required this.downloadUrl,
  });
}

class HfGgufService {
  static const String _tokenPrefsKey = 'hf_gguf_access_token';
  static const Duration _requestTimeout = Duration(seconds: 20);

  static const List<String> quickSearchChips = <String>[
    'rwkv-7',
    'qwen3',
    'lfm2.5',
    'gemma-3',
    'llama-3.2',
  ];

  static const List<String> quantFilters = <String>[
    'ALL',
    'Q4_K_M',
    'Q5_K_M',
    'Q6_K',
    'Q8_0',
    'IQ4_XS',
  ];

  static final RegExp _quantRegex = RegExp(
    r'(IQ[1-4]_[A-Z0-9_]+|Q[2-8]_[0-9A-Z_]+|F16|BF16|F32)',
    caseSensitive: false,
  );

  final http.Client? _client;

  const HfGgufService({http.Client? client}) : _client = client;

  Future<String?> loadToken() async {
    final prefs = await SharedPreferences.getInstance();
    final token = prefs.getString(_tokenPrefsKey)?.trim();
    if (token == null || token.isEmpty) return null;
    return token;
  }

  Future<void> saveToken(String token) async {
    final prefs = await SharedPreferences.getInstance();
    final trimmed = token.trim();
    if (trimmed.isEmpty) {
      await prefs.remove(_tokenPrefsKey);
      return;
    }
    await prefs.setString(_tokenPrefsKey, trimmed);
  }

  Future<void> clearToken() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.remove(_tokenPrefsKey);
  }

  static Map<String, String> _buildHeaders(String? hfToken) {
    final headers = <String, String>{
      'Accept': 'application/json',
    };
    final trimmed = hfToken?.trim();
    if (trimmed != null && trimmed.isNotEmpty) {
      headers['Authorization'] = 'Bearer $trimmed';
    }
    return headers;
  }

  static int _asInt(dynamic value) {
    if (value is int) return value;
    if (value is num) return value.toInt();
    if (value is String) return int.tryParse(value.trim()) ?? 0;
    return 0;
  }

  static String extractQuantization(String filename) {
    final base = filename.toLowerCase().endsWith('.gguf')
        ? filename.substring(0, filename.length - 5)
        : filename;
    final match = _quantRegex.firstMatch(base);
    if (match != null) {
      final tag = match.group(1)?.toUpperCase();
      if (tag != null && tag.isNotEmpty) return tag;
    }
    return 'GGUF';
  }

  Future<List<HfModelRepo>> searchModels({
    required String query,
    String sort = 'downloads',
    bool includeGated = false,
    int limit = 20,
    String? hfToken,
  }) async {
    const allowedSorts = <String>{'downloads', 'likes', 'lastModified'};
    final effectiveSort = allowedSorts.contains(sort) ? sort : 'downloads';
    final effectiveLimit = limit.clamp(1, 100);
    final trimmedQuery = query.trim();

    final queryParams = <String, String>{
      if (trimmedQuery.isNotEmpty) 'search': trimmedQuery,
      'filter': 'gguf',
      'sort': effectiveSort,
      'direction': '-1',
      'limit': effectiveLimit.toString(),
    };

    final uri = Uri.https('huggingface.co', '/api/models', queryParams);
    final client = _client ?? http.Client();
    final ownsClient = _client == null;
    try {
      final response = await client
          .get(uri, headers: _buildHeaders(hfToken))
          .timeout(_requestTimeout);
      if (response.statusCode != 200) {
        throw Exception(
          'Hugging Face search failed (HTTP ${response.statusCode}).',
        );
      }
      final decoded = jsonDecode(response.body);
      if (decoded is! List) {
        return const <HfModelRepo>[];
      }
      final results = <HfModelRepo>[];
      for (final item in decoded) {
        if (item is! Map) continue;
        final repo = HfModelRepo.fromJson(Map<String, dynamic>.from(item));
        if (repo.id.isEmpty) continue;
        if (repo.gated && !includeGated) continue;
        results.add(repo);
      }
      return results;
    } finally {
      if (ownsClient) {
        client.close();
      }
    }
  }

  Future<List<HfGgufFile>> listGgufFiles(
    String repoId, {
    String quantFilter = 'ALL',
    String? hfToken,
  }) async {
    final trimmedRepo = repoId.trim();
    if (trimmedRepo.isEmpty) return const <HfGgufFile>[];

    final uri = Uri.parse(
      'https://huggingface.co/api/models/$trimmedRepo/tree/main?recursive=true',
    );
    final client = _client ?? http.Client();
    final ownsClient = _client == null;
    try {
      final response = await client
          .get(uri, headers: _buildHeaders(hfToken))
          .timeout(_requestTimeout);
      if (response.statusCode != 200) {
        throw Exception(
          'Failed to list GGUF files for $trimmedRepo (HTTP ${response.statusCode}).',
        );
      }
      final decoded = jsonDecode(response.body);
      if (decoded is! List) {
        return const <HfGgufFile>[];
      }

      final normalizedFilter = quantFilter.trim().toUpperCase();
      final applyFilter =
          normalizedFilter.isNotEmpty && normalizedFilter != 'ALL';

      final files = <HfGgufFile>[];
      for (final item in decoded) {
        if (item is! Map) continue;
        if (item['type']?.toString() != 'file') continue;
        final path = (item['path'] ?? '').toString().trim();
        if (path.isEmpty) continue;
        final lowerPath = path.toLowerCase();
        if (!lowerPath.endsWith('.gguf')) continue;
        if (lowerPath.contains('mmproj')) continue;

        final filename = path.split('/').last;
        final quant = extractQuantization(filename);
        if (applyFilter && quant.toUpperCase() != normalizedFilter) {
          continue;
        }

        int sizeBytes = _asInt(item['size']);
        if (sizeBytes <= 0 && item['lfs'] is Map) {
          sizeBytes = _asInt((item['lfs'] as Map)['size']);
        }

        final downloadUrl =
            'https://huggingface.co/$trimmedRepo/resolve/main/${Uri.encodeFull(path)}';

        files.add(
          HfGgufFile(
            filename: filename,
            path: path,
            sizeBytes: sizeBytes,
            quantization: quant,
            downloadUrl: downloadUrl,
          ),
        );
      }

      files.sort((a, b) => a.sizeBytes.compareTo(b.sizeBytes));
      return files;
    } finally {
      if (ownsClient) {
        client.close();
      }
    }
  }
}
