import 'dart:convert';
import 'dart:math' as math;

import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';

class HfModelRepo {
  final String id;
  final String author;
  final int downloads;
  final int likes;
  final String? lastModified;
  final bool gated;
  final int? paramCount;
  final String? architecture;
  final int? contextLength;
  final List<String> tags;
  final String? pipelineTag;
  final bool hasChatTemplate;
  final bool hasMmproj;

  const HfModelRepo({
    required this.id,
    required this.author,
    required this.downloads,
    required this.likes,
    this.lastModified,
    required this.gated,
    this.paramCount,
    this.architecture,
    this.contextLength,
    this.tags = const <String>[],
    this.pipelineTag,
    this.hasChatTemplate = false,
    this.hasMmproj = false,
  });

  bool get isMultimodal =>
      hasMmproj ||
      pipelineTag == 'image-text-to-text' ||
      pipelineTag == 'any-to-any' ||
      tags.any((t) {
        final l = t.toLowerCase();
        return l == 'image-text-to-text' ||
            l == 'vision' ||
            l == 'multimodal' ||
            l == 'vlm';
      });

  static final RegExp _paramIdRegex = RegExp(
    r'(?<![a-z0-9])(\d+(?:\.\d+)?)([bm])(?![a-z0-9])',
    caseSensitive: false,
  );

  static int _asInt(dynamic value) {
    if (value is int) return value;
    if (value is num) return value.toInt();
    if (value is String) return int.tryParse(value.trim()) ?? 0;
    return 0;
  }

  static int? _asPositiveIntOrNull(dynamic value) {
    final parsed = _asInt(value);
    return parsed > 0 ? parsed : null;
  }

  static int? _parseParamCountFromId(String id) {
    final repoName = id.contains('/') ? id.split('/').last : id;
    final match = _paramIdRegex.firstMatch(repoName);
    if (match == null) return null;
    final numVal = double.tryParse(match.group(1) ?? '');
    final unit = match.group(2)?.toLowerCase();
    if (numVal == null || numVal <= 0 || unit == null) return null;
    if (unit == 'b') {
      return (numVal * 1000000000.0).round();
    }
    if (unit == 'm') {
      return (numVal * 1000000.0).round();
    }
    return null;
  }

  String? get formattedParams {
    final count = paramCount;
    if (count == null || count <= 0) return null;
    if (count >= 1000000000) {
      final b = count / 1000000000.0;
      if (b >= 100) return '${b.round()}B';
      final fixed = b.toStringAsFixed(1);
      final cleaned =
          fixed.endsWith('.0') ? fixed.substring(0, fixed.length - 2) : fixed;
      return '${cleaned}B';
    }
    if (count >= 1000000) {
      return '${(count / 1000000.0).round()}M';
    }
    if (count >= 1000) {
      return '${(count / 1000.0).round()}K';
    }
    return count.toString();
  }

  String? get formattedContext {
    final ctx = contextLength;
    if (ctx == null || ctx <= 0) return null;
    if (ctx >= 1000000) {
      if (ctx % 1048576 == 0) {
        return '${ctx ~/ 1048576}M';
      }
      final m = ctx / 1000000.0;
      final fixed = m.toStringAsFixed(1);
      final cleaned =
          fixed.endsWith('.0') ? fixed.substring(0, fixed.length - 2) : fixed;
      return '${cleaned}M';
    }
    if (ctx >= 1024) {
      if (ctx % 1024 == 0) {
        return '${ctx ~/ 1024}K';
      }
      return '${(ctx / 1000.0).round()}K';
    }
    return ctx.toString();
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

    final rawPipelineTag =
        json['pipeline_tag']?.toString().trim().toLowerCase();
    final String? pipelineTag =
        (rawPipelineTag != null && rawPipelineTag.isNotEmpty)
            ? rawPipelineTag
            : null;

    int? paramCount;
    String? architecture;
    int? contextLength;
    bool hasChatTemplate = false;
    final dynamic rawGguf = json['gguf'];
    if (rawGguf is Map) {
      paramCount = _asPositiveIntOrNull(rawGguf['total']);
      final rawArch = rawGguf['architecture']?.toString().trim();
      if (rawArch != null && rawArch.isNotEmpty) {
        architecture = rawArch;
      }
      contextLength = _asPositiveIntOrNull(rawGguf['context_length']);
      final rawChatTemplate = rawGguf['chat_template'];
      if (rawChatTemplate is String) {
        hasChatTemplate = rawChatTemplate.trim().isNotEmpty;
      } else if (rawChatTemplate is bool) {
        hasChatTemplate = rawChatTemplate;
      } else if (rawChatTemplate is List) {
        hasChatTemplate = rawChatTemplate.isNotEmpty;
      }
    }
    paramCount ??= _parseParamCountFromId(id);

    bool hasMmproj = false;
    final dynamic rawSiblings = json['siblings'];
    if (rawSiblings is List) {
      for (final sibling in rawSiblings) {
        if (sibling is! Map) continue;
        final rfilename =
            sibling['rfilename']?.toString().trim().toLowerCase();
        if (rfilename != null &&
            rfilename.endsWith('.gguf') &&
            rfilename.contains('mmproj')) {
          hasMmproj = true;
          break;
        }
      }
    }

    final tags = <String>[];
    final dynamic rawTags = json['tags'];
    if (rawTags is List) {
      for (final tag in rawTags) {
        final s = tag?.toString().trim();
        if (s != null && s.isNotEmpty) {
          tags.add(s);
        }
      }
    }

    return HfModelRepo(
      id: id,
      author: author,
      downloads: _asInt(json['downloads']),
      likes: _asInt(json['likes']),
      lastModified:
          (rawModified != null && rawModified.isNotEmpty) ? rawModified : null,
      gated: isGated,
      paramCount: paramCount,
      architecture: architecture,
      contextLength: contextLength,
      tags: List<String>.unmodifiable(tags),
      pipelineTag: pipelineTag,
      hasChatTemplate: hasChatTemplate,
      hasMmproj: hasMmproj,
    );
  }
}

class HfGgufFile {
  final String filename;
  final String path;
  final int sizeBytes;
  final String quantization;
  final String downloadUrl;
  final int shardCount;
  final List<String> shardFilenames;
  final String? mmprojFilename;
  final String? mmprojPath;
  final int mmprojSizeBytes;
  final String? mmprojDownloadUrl;

  bool get isSplit => shardCount > 1;
  bool get hasMmproj =>
      mmprojDownloadUrl != null && mmprojDownloadUrl!.isNotEmpty;

  const HfGgufFile({
    required this.filename,
    required this.path,
    required this.sizeBytes,
    required this.quantization,
    required this.downloadUrl,
    this.shardCount = 1,
    this.shardFilenames = const <String>[],
    this.mmprojFilename,
    this.mmprojPath,
    this.mmprojSizeBytes = 0,
    this.mmprojDownloadUrl,
  });
}

class _MmprojCandidate {
  final String filename;
  final String path;
  final int sizeBytes;
  final String downloadUrl;

  const _MmprojCandidate({
    required this.filename,
    required this.path,
    required this.sizeBytes,
    required this.downloadUrl,
  });
}

class _SplitShardEntry {
  final String filename;
  final String path;
  final int sizeBytes;
  final String quantization;
  final String downloadUrl;
  final int shardIndex;

  const _SplitShardEntry({
    required this.filename,
    required this.path,
    required this.sizeBytes,
    required this.quantization,
    required this.downloadUrl,
    required this.shardIndex,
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
    'Q4_K_S',
    'Q5_K_M',
    'Q6_K',
    'Q8_0',
    'IQ4_XS',
  ];

  static const List<String> paramSizeFilters = <String>[
    'ALL',
    '<=2B',
    '2B-4B',
    '4B-9B',
    '9B+',
  ];

  static const Set<String> _blockedPipelineTags = <String>{
    'automatic-speech-recognition',
    'text-to-speech',
    'text-to-audio',
    'audio-to-audio',
    'audio-classification',
    'feature-extraction',
    'sentence-similarity',
    'text-ranking',
    'text-classification',
    'token-classification',
    'fill-mask',
    'text-to-image',
    'image-to-image',
    'text-to-video',
    'image-classification',
    'object-detection',
    'image-segmentation',
    'depth-estimation',
    'zero-shot-classification',
  };

  static const Set<String> _allowedPipelineTags = <String>{
    'text-generation',
    'image-text-to-text',
    'any-to-any',
    'conversational',
  };

  static const Set<String> _blockedArchitectures = <String>{
    'whisper',
    'parakeet',
    'audiocpp',
    'bert',
    'nomic-bert',
    'nomic-bert-moe',
    'jina-bert-v2',
    'bge',
    'flux',
    'sd',
    'sdxl',
    'clip',
    't5encoder',
  };

  static const List<String> _blockedIdKeywords = <String>[
    'embed',
    'rerank',
    'whisper',
    'parakeet',
    '-tts',
    '_tts',
    '-asr',
    '_asr',
    'flux',
    'stable-diffusion',
    'controlnet',
    'lora',
    'clip',
  ];

  static bool isChatCompatible(HfModelRepo repo) {
    final pipeline = repo.pipelineTag?.trim().toLowerCase();
    if (pipeline != null && pipeline.isNotEmpty) {
      if (_blockedPipelineTags.contains(pipeline)) return false;
      return _allowedPipelineTags.contains(pipeline);
    }

    final arch = repo.architecture?.trim().toLowerCase();
    if (arch != null &&
        arch.isNotEmpty &&
        _blockedArchitectures.contains(arch)) {
      return false;
    }

    final lowerId = repo.id.toLowerCase();
    for (final keyword in _blockedIdKeywords) {
      if (lowerId.contains(keyword)) return false;
    }

    return true;
  }

  static bool matchesParamFilter(HfModelRepo repo, String filter) {
    final normalized = filter.trim().toUpperCase();
    if (normalized.isEmpty || normalized == 'ALL') return true;
    final count = repo.paramCount;
    if (count == null || count <= 0) return false;
    switch (normalized) {
      case '<=2B':
        return count <= 2300000000;
      case '2B-4B':
        return count > 2000000000 && count <= 4500000000;
      case '4B-9B':
        return count > 4000000000 && count <= 9500000000;
      case '9B+':
        return count > 9000000000;
      default:
        return true;
    }
  }

  static final RegExp _quantRegex = RegExp(
    r'(IQ[1-4]_[A-Z0-9_]+|Q[2-8]_[0-9A-Z_]+|F16|BF16|F32)',
    caseSensitive: false,
  );

  static final RegExp _splitShardRegex = RegExp(
    r'^(.*)-(\d{5})-of-(\d{5})\.gguf$',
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
    String paramSizeFilter = 'ALL',
    String? hfToken,
  }) async {
    const allowedSorts = <String>{'downloads', 'likes', 'lastModified'};
    final effectiveSort = allowedSorts.contains(sort) ? sort : 'downloads';
    final effectiveLimit = limit.clamp(1, 100);
    final trimmedQuery = query.trim();
    final normalizedParamFilter = paramSizeFilter.trim().toUpperCase();
    final hasParamFilter =
        normalizedParamFilter.isNotEmpty && normalizedParamFilter != 'ALL';
    final requestLimit = math.max(60, effectiveLimit * 3);

    final queryParts = <String>[
      if (trimmedQuery.isNotEmpty)
        'search=${Uri.encodeQueryComponent(trimmedQuery)}',
      'filter=gguf',
      'sort=${Uri.encodeQueryComponent(effectiveSort)}',
      'direction=-1',
      'limit=$requestLimit',
      'expand[]=gguf',
      'expand[]=tags',
      'expand[]=downloads',
      'expand[]=likes',
      'expand[]=lastModified',
      'expand[]=gated',
      'expand[]=pipeline_tag',
      'expand[]=siblings',
    ];

    final uri = Uri.parse(
      'https://huggingface.co/api/models?${queryParts.join('&')}',
    );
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
        if (!isChatCompatible(repo)) continue;
        if (hasParamFilter &&
            !matchesParamFilter(repo, normalizedParamFilter)) {
          continue;
        }
        results.add(repo);
        if (results.length >= effectiveLimit) break;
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

      final mmprojCandidates = <_MmprojCandidate>[];
      final rawSingleFiles = <HfGgufFile>[];
      final splitGroups = <String, List<_SplitShardEntry>>{};
      for (final item in decoded) {
        if (item is! Map) continue;
        if (item['type']?.toString() != 'file') continue;
        final path = (item['path'] ?? '').toString().trim();
        if (path.isEmpty) continue;
        final lowerPath = path.toLowerCase();
        if (!lowerPath.endsWith('.gguf')) continue;

        final filename = path.split('/').last;
        int sizeBytes = _asInt(item['size']);
        if (sizeBytes <= 0 && item['lfs'] is Map) {
          sizeBytes = _asInt((item['lfs'] as Map)['size']);
        }
        final downloadUrl =
            'https://huggingface.co/$trimmedRepo/resolve/main/${Uri.encodeFull(path)}';

        if (lowerPath.contains('mmproj')) {
          mmprojCandidates.add(
            _MmprojCandidate(
              filename: filename,
              path: path,
              sizeBytes: sizeBytes,
              downloadUrl: downloadUrl,
            ),
          );
          continue;
        }

        final quant = extractQuantization(filename);
        if (applyFilter && quant.toUpperCase() != normalizedFilter) {
          continue;
        }

        final shardMatch = _splitShardRegex.firstMatch(path);
        if (shardMatch != null) {
          final basePath = shardMatch.group(1)!.toLowerCase();
          final shardIndex = int.tryParse(shardMatch.group(2)!) ?? 0;
          final expectedTotal = int.tryParse(shardMatch.group(3)!) ?? 0;
          if (expectedTotal > 1 && shardIndex >= 1) {
            final groupKey = '$basePath|$expectedTotal';
            splitGroups.putIfAbsent(groupKey, () => <_SplitShardEntry>[]).add(
                  _SplitShardEntry(
                    filename: filename,
                    path: path,
                    sizeBytes: sizeBytes,
                    quantization: quant,
                    downloadUrl: downloadUrl,
                    shardIndex: shardIndex,
                  ),
                );
            continue;
          }
        }

        rawSingleFiles.add(
          HfGgufFile(
            filename: filename,
            path: path,
            sizeBytes: sizeBytes,
            quantization: quant,
            downloadUrl: downloadUrl,
            shardCount: 1,
            shardFilenames: List<String>.unmodifiable(<String>[path]),
          ),
        );
      }

      _MmprojCandidate? bestMmproj;
      if (mmprojCandidates.isNotEmpty) {
        int mmprojRank(_MmprojCandidate c) {
          final lower = c.filename.toLowerCase();
          if (lower.contains('bf16')) return 1;
          if (lower.contains('f16')) return 0;
          if (lower.contains('q8_0')) return 2;
          if (lower.contains('f32')) return 3;
          return 4;
        }

        mmprojCandidates.sort((a, b) {
          final cmp = mmprojRank(a).compareTo(mmprojRank(b));
          if (cmp != 0) return cmp;
          return a.filename.toLowerCase().compareTo(b.filename.toLowerCase());
        });
        bestMmproj = mmprojCandidates.first;
      }

      final files = <HfGgufFile>[
        for (final f in rawSingleFiles)
          HfGgufFile(
            filename: f.filename,
            path: f.path,
            sizeBytes: f.sizeBytes,
            quantization: f.quantization,
            downloadUrl: f.downloadUrl,
            shardCount: f.shardCount,
            shardFilenames: f.shardFilenames,
            mmprojFilename: bestMmproj?.filename,
            mmprojPath: bestMmproj?.path,
            mmprojSizeBytes: bestMmproj?.sizeBytes ?? 0,
            mmprojDownloadUrl: bestMmproj?.downloadUrl,
          ),
      ];

      for (final group in splitGroups.values) {
        if (group.isEmpty) continue;
        group.sort((a, b) {
          final cmp = a.shardIndex.compareTo(b.shardIndex);
          if (cmp != 0) return cmp;
          return a.path.compareTo(b.path);
        });
        final first = group.first;
        final totalSizeBytes =
            group.fold<int>(0, (sum, shard) => sum + shard.sizeBytes);
        files.add(
          HfGgufFile(
            filename: first.filename,
            path: first.path,
            sizeBytes: totalSizeBytes,
            quantization: first.quantization,
            downloadUrl: first.downloadUrl,
            shardCount: group.length,
            shardFilenames: List<String>.unmodifiable(
              group.map((shard) => shard.path),
            ),
            mmprojFilename: bestMmproj?.filename,
            mmprojPath: bestMmproj?.path,
            mmprojSizeBytes: bestMmproj?.sizeBytes ?? 0,
            mmprojDownloadUrl: bestMmproj?.downloadUrl,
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
