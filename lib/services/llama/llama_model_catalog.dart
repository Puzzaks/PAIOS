import 'dart:io';

import 'llama_models.dart';

final RegExp _g4NpuMoeModelRegex = RegExp(
  r'g4npu|moe|a1b|lfm2\.5-8b',
  caseSensitive: false,
);

const List<CuratedGgufPreset> curatedGgufPresets = [
  CuratedGgufPreset(
    id: 'qwen25_1_5b',
    name: 'Qwen2.5 1.5B Instruct (Q4_K_M)',
    filename: 'qwen2.5-1.5b-instruct-q4_k_m.gguf',
    url:
        'https://huggingface.co/Qwen/Qwen2.5-1.5B-Instruct-GGUF/resolve/main/qwen2.5-1.5b-instruct-q4_k_m.gguf',
    sizeLabel: '~1.0 GB',
    descriptionKey: 'gguf_preset_qwen25_desc',
    approxBytes: 1117320512,
  ),
  CuratedGgufPreset(
    id: 'gemma3_1b',
    name: 'Gemma 3 1B Instruct (Q4_K_M)',
    filename: 'google_gemma-3-1b-it-Q4_K_M.gguf',
    url:
        'https://huggingface.co/bartowski/google_gemma-3-1b-it-GGUF/resolve/main/google_gemma-3-1b-it-Q4_K_M.gguf',
    sizeLabel: '~0.8 GB',
    descriptionKey: 'gguf_preset_gemma3_desc',
    approxBytes: 806058240,
  ),
  CuratedGgufPreset(
    id: 'llama32_3b',
    name: 'Llama 3.2 3B Instruct (Q4_K_M)',
    filename: 'Llama-3.2-3B-Instruct-Q4_K_M.gguf',
    url:
        'https://huggingface.co/bartowski/Llama-3.2-3B-Instruct-GGUF/resolve/main/Llama-3.2-3B-Instruct-Q4_K_M.gguf',
    sizeLabel: '~2.0 GB',
    descriptionKey: 'gguf_preset_llama32_desc',
    approxBytes: 2019377696,
  ),
];

final RegExp splitGgufShardRegex = RegExp(
  r'^(.*)-(\d{5})-of-(\d{5})\.gguf$',
  caseSensitive: false,
);

String ggufBasename(String path) {
  final normalized = path.replaceAll('\\', '/');
  return normalized.split('/').last.trim();
}

String ggufDirname(String path) {
  final normalized = path.replaceAll('\\', '/');
  final idx = normalized.lastIndexOf('/');
  return idx >= 0 ? normalized.substring(0, idx) : '';
}

/// Strips split-shard suffixes (`-00001-of-0000N.gguf`) and `.gguf` to build a clean display name.
String cleanGgufModelDisplayName(String filename) {
  final base = ggufBasename(filename);
  final shardMatch = splitGgufShardRegex.firstMatch(base);
  if (shardMatch != null) {
    final clean = shardMatch.group(1)?.trim() ?? '';
    if (clean.isNotEmpty) return clean;
  }
  if (base.toLowerCase().endsWith('.gguf')) {
    final stripped = base.substring(0, base.length - 5).trim();
    if (stripped.isNotEmpty) return stripped;
  }
  return base;
}

final RegExp _mmprojQuantTokenRegex = RegExp(
  r'^(?:iq[1-4](?:_[a-z0-9]+)?|q[2-8](?:_[0-9a-z]+)?|f16|bf16|f32|fp16|fp32|int4|int8)$',
  caseSensitive: false,
);

final RegExp _paramTokenRegex = RegExp(
  r'^\d+(?:\.\d+)?[bm]$',
  caseSensitive: false,
);

const Set<String> _mmprojNoiseTokens = <String>{
  'gguf',
  'mmproj',
  'model',
  'models',
  'instruct',
  'chat',
  'it',
  'hf',
  'qat',
  'vision',
  'projector',
  'clip',
  'bartowski',
  'unsloth',
  'lmstudio',
  'community',
  'quantized',
  'ggml',
  'org',
  'k',
  'm',
  's',
  'l',
  'xl',
  'xs',
  'xxs',
};

/// Returns `true` when `filename` is a multimodal vision projector (`*mmproj*.gguf`).
bool isMmprojFilename(String filename) {
  final lower = ggufBasename(filename).toLowerCase();
  return lower.endsWith('.gguf') && lower.contains('mmproj');
}

/// Converts a Hugging Face `owner/repo` ID into a filesystem-safe filename prefix.
String ggufRepoSlug(String repoId) {
  final trimmed = repoId.trim();
  if (trimmed.isEmpty) return '';
  return trimmed
      .replaceAll(RegExp(r'[^a-zA-Z0-9._-]+'), '_')
      .replaceAll(RegExp(r'_+'), '_')
      .replaceAll(RegExp(r'^_+|_+$'), '');
}

Set<String> _extractModelTokens(String raw) {
  final cleaned = raw.toLowerCase().endsWith('.gguf')
      ? raw.substring(0, raw.length - 5).toLowerCase()
      : raw.toLowerCase();
  final parts = cleaned.split(RegExp(r'[^a-z0-9.]+'));
  final tokens = <String>{};
  for (final rawPart in parts) {
    final part = rawPart.replaceAll(RegExp(r'^\.+|\.+$'), '');
    if (part.isEmpty) continue;
    if (_mmprojNoiseTokens.contains(part)) continue;
    if (_mmprojQuantTokenRegex.hasMatch(part)) continue;
    tokens.add(part);
  }
  return tokens;
}

int _mmprojPrecisionRank(String filename) {
  final lower = ggufBasename(filename).toLowerCase();
  if (lower.contains('bf16')) return 1;
  if (lower.contains('f16')) return 0;
  if (lower.contains('q8_0')) return 2;
  if (lower.contains('f32')) return 3;
  return 4;
}

/// Matches the highest-priority companion `mmproj` projector in the same directory
/// across 4 tiers (exact stem, repo-slug prefix, shared model tokens, or sole model).
LocalGgufModel? findCompanionMmproj(
  LocalGgufModel model,
  List<LocalGgufModel> dirMmprojs, {
  required int chatModelsInDir,
}) {
  if (dirMmprojs.isEmpty) return null;
  final modelFile = ggufBasename(model.path.isNotEmpty ? model.path : model.name);
  final modelStem = cleanGgufModelDisplayName(modelFile).toLowerCase();
  final modelTokens = _extractModelTokens(modelStem);
  final modelParamTokens =
      modelTokens.where(_paramTokenRegex.hasMatch).toSet();

  LocalGgufModel? bestMatch;
  int bestTier = 999;
  double bestScore = -1.0;
  int bestRank = 999;

  for (final mm in dirMmprojs) {
    final mmFile = ggufBasename(mm.path.isNotEmpty ? mm.path : mm.name);
    final mmLower = mmFile.toLowerCase();
    final mmStem = cleanGgufModelDisplayName(mmFile).toLowerCase();
    final rank = _mmprojPrecisionRank(mmFile);

    int? tier;
    double score = 0.0;

    // Tier 1: Direct <model-stem>.mmproj.gguf / <model-stem>-mmproj*.gguf
    if (mmLower == '$modelStem.mmproj.gguf' ||
        mmLower == '$modelStem-mmproj.gguf' ||
        mmLower == '${modelStem}_mmproj.gguf' ||
        mmStem.startsWith('$modelStem.mmproj') ||
        mmStem.startsWith('$modelStem-mmproj') ||
        mmStem.startsWith('${modelStem}_mmproj')) {
      tier = 1;
      score = 100.0;
    }

    // Tier 2: <repo-slug>__mmproj-...gguf collision-free naming
    if (tier == null && mmFile.contains('__')) {
      final slugPrefix = mmFile.split('__').first.trim();
      final slugLower = slugPrefix.toLowerCase();
      if (slugLower.isNotEmpty &&
          modelFile.toLowerCase().startsWith('${slugLower}__')) {
        tier = 2;
        score = 95.0;
      } else {
        final slugTokens = _extractModelTokens(slugPrefix);
        final slugParamTokens =
            slugTokens.where(_paramTokenRegex.hasMatch).toSet();
        final paramConflict = modelParamTokens.isNotEmpty &&
            slugParamTokens.isNotEmpty &&
            modelParamTokens.intersection(slugParamTokens).isEmpty;
        if (!paramConflict &&
            slugTokens.isNotEmpty &&
            modelTokens.isNotEmpty) {
          final shared = modelTokens.intersection(slugTokens);
          final denom = modelTokens.length < slugTokens.length
              ? modelTokens.length
              : slugTokens.length;
          final ratio = denom > 0 ? shared.length / denom : 0.0;
          if ((shared.length >= 2 && ratio >= 0.5) ||
              (shared.length == 1 && denom == 1 && shared.first.length >= 3)) {
            tier = 2;
            score = shared.length * 10.0 + ratio;
          }
        }
      }
    }

    // Tier 3: Shared normalized model tokens in filename
    if (tier == null && !mmFile.contains('__')) {
      final mmTokens = _extractModelTokens(mmStem);
      final mmParamTokens = mmTokens.where(_paramTokenRegex.hasMatch).toSet();
      final paramConflict = modelParamTokens.isNotEmpty &&
          mmParamTokens.isNotEmpty &&
          modelParamTokens.intersection(mmParamTokens).isEmpty;
      if (!paramConflict && mmTokens.isNotEmpty && modelTokens.isNotEmpty) {
        final shared = modelTokens.intersection(mmTokens);
        final denom = modelTokens.length < mmTokens.length
            ? modelTokens.length
            : mmTokens.length;
        final ratio = denom > 0 ? shared.length / denom : 0.0;
        if ((shared.length >= 2 && ratio >= 0.5) ||
            (shared.length == 1 && denom == 1 && shared.first.length >= 3)) {
          tier = 3;
          score = shared.length * 10.0 + ratio;
        }
      } else if (mmTokens.isEmpty && chatModelsInDir == 1) {
        // Generic mmproj-F16.gguf when it's the sole model in the directory.
        tier = 4;
        score = 1.0;
      }
    }

    if (tier != null) {
      final bool isBetter = tier < bestTier ||
          (tier == bestTier && score > bestScore) ||
          (tier == bestTier && score == bestScore && rank < bestRank);
      if (isBetter) {
        bestMatch = mm;
        bestTier = tier;
        bestScore = score;
        bestRank = rank;
      }
    }
  }

  return bestMatch;
}

/// Collapses split GGUF shards into single `LocalGgufModel` entries and pairs
/// each vision-capable model with its best companion `mmproj` file.
List<LocalGgufModel> groupLocalModels(List<LocalGgufModel> rawModels) {
  if (rawModels.isEmpty) return const <LocalGgufModel>[];
  final List<LocalGgufModel> singles = <LocalGgufModel>[];
  final Map<String, List<LocalGgufModel>> mmprojByDir =
      <String, List<LocalGgufModel>>{};
  final Map<
          String,
          ({
            String baseName,
            int expectedCount,
            List<({int index, LocalGgufModel model})> shards,
          })>
      splitGroups = {};

  for (final model in rawModels) {
    final filename = ggufBasename(model.path.isNotEmpty ? model.path : model.name);
    if (isMmprojFilename(filename)) {
      final dirKey = ggufDirname(model.path).toLowerCase();
      mmprojByDir.putIfAbsent(dirKey, () => <LocalGgufModel>[]).add(model);
      continue;
    }

    final match = splitGgufShardRegex.firstMatch(filename);
    if (match == null) {
      singles.add(
        LocalGgufModel(
          name: model.name,
          path: model.path,
          sizeBytes: model.sizeBytes,
          shardPaths: model.shardPaths.isNotEmpty
              ? model.shardPaths
              : (model.path.isNotEmpty ? <String>[model.path] : const <String>[]),
          shardCount: 1,
          expectedShardCount: 1,
          mmprojPath: model.mmprojPath,
          mmprojSizeBytes: model.mmprojSizeBytes,
        ),
      );
      continue;
    }

    final baseName = match.group(1)!.trim();
    final shardIndex = int.tryParse(match.group(2)!) ?? 1;
    final expectedCount = int.tryParse(match.group(3)!) ?? 1;
    if (expectedCount <= 1) {
      singles.add(
        LocalGgufModel(
          name: model.name,
          path: model.path,
          sizeBytes: model.sizeBytes,
          shardPaths:
              model.path.isNotEmpty ? <String>[model.path] : const <String>[],
          shardCount: 1,
          expectedShardCount: 1,
          mmprojPath: model.mmprojPath,
          mmprojSizeBytes: model.mmprojSizeBytes,
        ),
      );
      continue;
    }

    final dirKey = ggufDirname(model.path).toLowerCase();
    final groupKey = '$dirKey|${baseName.toLowerCase()}|$expectedCount';
    final group = splitGroups.putIfAbsent(
      groupKey,
      () => (
        baseName: baseName,
        expectedCount: expectedCount,
        shards: <({int index, LocalGgufModel model})>[],
      ),
    );
    group.shards.add((index: shardIndex, model: model));
  }

  final List<LocalGgufModel> grouped = <LocalGgufModel>[...singles];
  for (final group in splitGroups.values) {
    group.shards.sort((a, b) => a.index.compareTo(b.index));
    final primary = group.shards.first.model;
    final totalBytes = group.shards.fold<int>(
      0,
      (sum, entry) => sum + entry.model.sizeBytes,
    );
    final paths = List<String>.unmodifiable(
      group.shards.map((entry) => entry.model.path),
    );
    grouped.add(
      LocalGgufModel(
        name: group.baseName.isNotEmpty ? group.baseName : primary.name,
        path: primary.path,
        sizeBytes: totalBytes,
        shardPaths: paths,
        shardCount: paths.length,
        expectedShardCount: group.expectedCount,
        mmprojPath: primary.mmprojPath,
        mmprojSizeBytes: primary.mmprojSizeBytes,
      ),
    );
  }

  if (mmprojByDir.isEmpty) {
    return List<LocalGgufModel>.unmodifiable(grouped);
  }

  final Map<String, int> dirModelCounts = <String, int>{};
  for (final m in grouped) {
    final dirKey = ggufDirname(m.path).toLowerCase();
    dirModelCounts[dirKey] = (dirModelCounts[dirKey] ?? 0) + 1;
  }

  final List<LocalGgufModel> paired = <LocalGgufModel>[];
  for (final m in grouped) {
    if (m.hasVision) {
      paired.add(m);
      continue;
    }
    final dirKey = ggufDirname(m.path).toLowerCase();
    final dirMmprojs = mmprojByDir[dirKey] ?? const <LocalGgufModel>[];
    final matched = findCompanionMmproj(
      m,
      dirMmprojs,
      chatModelsInDir: dirModelCounts[dirKey] ?? 1,
    );
    if (matched != null) {
      paired.add(
        LocalGgufModel(
          name: m.name,
          path: m.path,
          sizeBytes: m.sizeBytes,
          shardPaths: m.shardPaths,
          shardCount: m.shardCount,
          expectedShardCount: m.expectedShardCount,
          mmprojPath: matched.path,
          mmprojSizeBytes: matched.sizeBytes,
        ),
      );
    } else {
      paired.add(m);
    }
  }

  return List<LocalGgufModel>.unmodifiable(paired);
}

/// Estimates runtime RAM footprint from model size, KV-cache quantization, and
/// NPU/Tensor G4 MoE overhead multipliers.
int estimateRamFootprintBytes(
  int modelBytes, {
  int nCtx = 4096,
  String kvCacheType = 'f16',
  bool npuMode = false,
  bool isG4Npu = false,
  String? modelName,
}) {
  if (modelBytes <= 0) return 0;
  final String normalizedKv = kvCacheType.trim().toLowerCase();
  final double kvMult = normalizedKv == 'q4_0'
      ? 0.30
      : (normalizedKv == 'q8_0' ? 0.55 : 1.0);
  final int kvBytes = (nCtx * 64 * 1024 * kvMult).round();
  final bool isG4MoeOrLarge = npuMode &&
      isG4Npu &&
      ((modelName != null && _g4NpuMoeModelRegex.hasMatch(modelName)) ||
          modelBytes >= 3500 * 1024 * 1024);
  if (isG4MoeOrLarge) {
    const int g4MoeOverheadBytes = 1024 * 1024 * 1024;
    return (modelBytes * 2.0).round() + kvBytes + g4MoeOverheadBytes;
  }
  final double modelMult = npuMode ? 1.8 : 1.15;
  return (modelBytes * modelMult).round() + kvBytes;
}

/// Classifies whether `modelBytes` fits in device RAM given usable-RAM caps and `ramReserveMb`.
RamFitLevel evaluateRamFitForDevice(
  LlamaDeviceInfo? deviceInfo,
  int modelBytes, {
  int nCtx = 4096,
  String kvCacheType = 'f16',
  int ramReserveMb = 1536,
  bool npuMode = false,
  bool isG4Npu = false,
  String? modelName,
}) {
  if (deviceInfo == null || deviceInfo.totalRamBytes <= 0 || modelBytes <= 0) {
    return RamFitLevel.unknown;
  }
  if (deviceInfo.lowMemory) {
    return RamFitLevel.mayOom;
  }
  final int footprint = estimateRamFootprintBytes(
    modelBytes,
    nCtx: nCtx,
    kvCacheType: kvCacheType,
    npuMode: npuMode,
    isG4Npu: isG4Npu,
    modelName: modelName,
  );
  final int totalUsable = (deviceInfo.totalRamBytes * 0.55).round();
  final int availRam = deviceInfo.availRamBytes;
  final int availUsable = availRam > 0 ? (availRam * 0.85).round() : totalUsable;
  final int usable = totalUsable < availUsable ? totalUsable : availUsable;
  RamFitLevel level;
  if (footprint <= usable * 0.75) {
    level = RamFitLevel.fits;
  } else if (footprint <= usable) {
    level = RamFitLevel.tight;
  } else {
    level = RamFitLevel.mayOom;
  }
  final int reserveBytes = ramReserveMb.clamp(0, 4096) * 1024 * 1024;
  if (availRam > 0 && reserveBytes > 0) {
    final int headroom = availRam - footprint;
    if (headroom < 0 || headroom < (reserveBytes * 0.5).round()) {
      return RamFitLevel.mayOom;
    }
    if (headroom < reserveBytes && level == RamFitLevel.fits) {
      level = RamFitLevel.tight;
    }
  }
  return level;
}

/// Verifies the 4-byte `GGUF` magic header (`0x47 0x47 0x55 0x46`) of `file`.
Future<bool> hasValidGgufMagic(File file) async {
  RandomAccessFile? raf;
  try {
    raf = await file.open();
    final header = await raf.read(4);
    return header.length == 4 &&
        header[0] == 0x47 && // 'G'
        header[1] == 0x47 && // 'G'
        header[2] == 0x55 && // 'U'
        header[3] == 0x46; // 'F'
  } catch (_) {
    return false;
  } finally {
    await raf?.close();
  }
}
