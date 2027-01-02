/// Snapshot of native llama.cpp host capabilities, RAM/VRAM/storage telemetry,
/// NPU kernel readiness, and currently loaded GGUF model metadata.
class LlamaDeviceInfo {
  final String abi;
  final String socModel;
  final String deviceModel;
  final String board;
  final String kernelsDir;
  final String modelsDir;
  final String backends;
  final bool isTensorG6;
  final bool isTensorG4;
  final bool hasEdgeTpuLib;
  final bool kernelsInstalled;
  final bool g4KernelsInstalled;
  final String? g4KernelsDir;
  final bool libraryLoaded;
  final bool npuActive;
  final String? loadedModelPath;
  final String? loadedModelDesc;
  final String? loadError;
  final int totalRamBytes;
  final int availRamBytes;
  final bool lowMemory;
  final int freeStorageBytes;
  final int totalStorageBytes;
  final int thermalStatus;
  final bool gpuActive;
  final bool vulkanAvailable;
  final int cpuCores;
  final int nCtxTrain;
  final bool supportsThinking;
  final bool supportsVision;
  final String? loadedMmprojPath;
  final int appPssBytes;
  final int appNativePssBytes;
  final int ramThresholdBytes;
  final int swapFreeBytes;
  final int vramFreeBytes;
  final int vramTotalBytes;

  bool get g6NpuSupported => isTensorG6 && kernelsInstalled;
  bool get g4NpuSupported => isTensorG4 && g4KernelsInstalled;
  bool get anyNpuSupported => g6NpuSupported || g4NpuSupported;

  const LlamaDeviceInfo({
    required this.abi,
    required this.socModel,
    required this.deviceModel,
    required this.board,
    required this.kernelsDir,
    required this.modelsDir,
    required this.backends,
    required this.isTensorG6,
    this.isTensorG4 = false,
    required this.hasEdgeTpuLib,
    required this.kernelsInstalled,
    this.g4KernelsInstalled = false,
    this.g4KernelsDir,
    required this.libraryLoaded,
    required this.npuActive,
    this.loadedModelPath,
    this.loadedModelDesc,
    this.loadError,
    this.totalRamBytes = 0,
    this.availRamBytes = 0,
    this.lowMemory = false,
    this.freeStorageBytes = 0,
    this.totalStorageBytes = 0,
    this.thermalStatus = 0,
    this.gpuActive = false,
    this.vulkanAvailable = false,
    this.cpuCores = 8,
    this.nCtxTrain = 0,
    this.supportsThinking = false,
    this.supportsVision = false,
    this.loadedMmprojPath,
    this.appPssBytes = 0,
    this.appNativePssBytes = 0,
    this.ramThresholdBytes = 0,
    this.swapFreeBytes = 0,
    this.vramFreeBytes = 0,
    this.vramTotalBytes = 0,
  });

  static String? _nonEmptyString(dynamic value) {
    if (value == null) return null;
    final s = value.toString().trim();
    if (s.isEmpty || s == 'null') return null;
    return s;
  }

  static bool _asBool(dynamic value) {
    if (value is bool) return value;
    if (value is num) return value != 0;
    if (value is String) {
      final lower = value.trim().toLowerCase();
      return lower == 'true' || lower == '1';
    }
    return false;
  }

  static int parseInt(dynamic value) {
    if (value is int) return value;
    if (value is num) return value.toInt();
    if (value is String) return int.tryParse(value.trim()) ?? 0;
    return 0;
  }

  factory LlamaDeviceInfo.fromMap(Map<dynamic, dynamic> map) {
    return LlamaDeviceInfo(
      abi: (map['abi'] ?? '').toString(),
      socModel: (map['socModel'] ?? '').toString(),
      deviceModel: (map['deviceModel'] ?? '').toString(),
      board: (map['board'] ?? '').toString(),
      kernelsDir: (map['kernelsDir'] ?? '').toString(),
      modelsDir: (map['modelsDir'] ?? '').toString(),
      backends: (map['backends'] ?? '').toString(),
      isTensorG6: _asBool(map['isTensorG6']),
      isTensorG4: _asBool(map['isTensorG4']),
      hasEdgeTpuLib: _asBool(map['hasEdgeTpuLib']),
      kernelsInstalled: _asBool(map['kernelsInstalled']),
      g4KernelsInstalled: _asBool(map['g4KernelsInstalled']),
      g4KernelsDir: _nonEmptyString(map['g4KernelsDir']),
      libraryLoaded: _asBool(map['libraryLoaded']),
      npuActive: _asBool(map['npuActive']),
      loadedModelPath: _nonEmptyString(map['loadedModelPath']),
      loadedModelDesc: _nonEmptyString(map['loadedModelDesc']),
      loadError: _nonEmptyString(map['loadError']),
      totalRamBytes: parseInt(map['totalRamBytes']),
      availRamBytes: parseInt(map['availRamBytes']),
      lowMemory: _asBool(map['lowMemory']),
      freeStorageBytes: parseInt(map['freeStorageBytes']),
      totalStorageBytes: parseInt(map['totalStorageBytes']),
      thermalStatus: parseInt(map['thermalStatus']),
      gpuActive: _asBool(map['gpuActive']),
      vulkanAvailable: _asBool(map['vulkanAvailable']),
      cpuCores: parseInt(map['cpuCores']) > 0 ? parseInt(map['cpuCores']) : 8,
      nCtxTrain: parseInt(map['nCtxTrain']),
      supportsThinking: _asBool(map['supportsThinking']),
      supportsVision: _asBool(map['supportsVision'] ?? map['supports_vision']),
      loadedMmprojPath:
          _nonEmptyString(map['loadedMmprojPath'] ?? map['mmproj_path']),
      appPssBytes: parseInt(map['appPssBytes']),
      appNativePssBytes: parseInt(map['appNativePssBytes']),
      ramThresholdBytes: parseInt(map['ramThresholdBytes']),
      swapFreeBytes: parseInt(map['swapFreeBytes']),
      vramFreeBytes: parseInt(map['vramFreeBytes']),
      vramTotalBytes: parseInt(map['vramTotalBytes']),
    );
  }
}

/// Result of splitting reasoning tags from visible assistant text during or after streaming.
class ParsedThinkResult {
  final String thought;
  final String text;
  final bool isInsideThink;

  const ParsedThinkResult({
    required this.thought,
    required this.text,
    required this.isInsideThink,
  });
}

/// Advisory memory-fit classification for loading a GGUF model on the current device.
enum RamFitLevel { fits, tight, mayOom, unknown }

/// Byte-level breakdown of PAIOS local storage (GGUF models, NPU caches, images, Hive) and RAM.
class LlamaStorageBreakdown {
  final int ggufModelsBytes;
  final int ggufModelsCount;
  final int npuKernelsBytes;
  final int npuPackCacheBytes;
  final int chatImagesBytes;
  final int chatImagesCount;
  final int hiveDbBytes;
  final int freeStorageBytes;
  final int totalStorageBytes;
  final int totalRamBytes;
  final int availRamBytes;

  const LlamaStorageBreakdown({
    this.ggufModelsBytes = 0,
    this.ggufModelsCount = 0,
    this.npuKernelsBytes = 0,
    this.npuPackCacheBytes = 0,
    this.chatImagesBytes = 0,
    this.chatImagesCount = 0,
    this.hiveDbBytes = 0,
    this.freeStorageBytes = 0,
    this.totalStorageBytes = 0,
    this.totalRamBytes = 0,
    this.availRamBytes = 0,
  });

  int get totalPaiosBytes =>
      ggufModelsBytes +
      npuKernelsBytes +
      npuPackCacheBytes +
      chatImagesBytes +
      hiveDbBytes;

  factory LlamaStorageBreakdown.fromMap(Map<dynamic, dynamic> map) {
    return LlamaStorageBreakdown(
      ggufModelsBytes: LlamaDeviceInfo.parseInt(map['ggufModelsBytes']),
      ggufModelsCount: LlamaDeviceInfo.parseInt(map['ggufModelsCount']),
      npuKernelsBytes: LlamaDeviceInfo.parseInt(map['npuKernelsBytes']),
      npuPackCacheBytes: LlamaDeviceInfo.parseInt(map['npuPackCacheBytes']),
      chatImagesBytes: LlamaDeviceInfo.parseInt(map['chatImagesBytes']),
      chatImagesCount: LlamaDeviceInfo.parseInt(map['chatImagesCount']),
      hiveDbBytes: LlamaDeviceInfo.parseInt(map['hiveDbBytes']),
      freeStorageBytes: LlamaDeviceInfo.parseInt(map['freeStorageBytes']),
      totalStorageBytes: LlamaDeviceInfo.parseInt(map['totalStorageBytes']),
      totalRamBytes: LlamaDeviceInfo.parseInt(map['totalRamBytes']),
      availRamBytes: LlamaDeviceInfo.parseInt(map['availRamBytes']),
    );
  }
}

/// Represents an installed local GGUF model (single file or grouped split shards)
/// with optional paired `mmproj` vision projector metadata.
class LocalGgufModel {
  final String name;
  final String path;
  final int sizeBytes;
  final List<String> shardPaths;
  final int shardCount;
  final int expectedShardCount;
  final String? mmprojPath;
  final int mmprojSizeBytes;

  const LocalGgufModel({
    required this.name,
    required this.path,
    required this.sizeBytes,
    this.shardPaths = const <String>[],
    this.shardCount = 1,
    this.expectedShardCount = 1,
    this.mmprojPath,
    this.mmprojSizeBytes = 0,
  });

  bool get isSplit => expectedShardCount > 1;
  bool get isComplete => shardCount >= expectedShardCount;
  bool get hasVision => mmprojPath != null && mmprojPath!.isNotEmpty;

  factory LocalGgufModel.fromMap(Map<dynamic, dynamic> map) {
    final rawSize = map['sizeBytes'];
    final int parsedSize = rawSize is int
        ? rawSize
        : (rawSize is num
            ? rawSize.toInt()
            : int.tryParse(rawSize?.toString() ?? '') ?? 0);
    final rawMmprojSize = map['mmprojSizeBytes'];
    final int parsedMmprojSize = rawMmprojSize is int
        ? rawMmprojSize
        : (rawMmprojSize is num
            ? rawMmprojSize.toInt()
            : int.tryParse(rawMmprojSize?.toString() ?? '') ?? 0);
    final path = (map['path'] ?? '').toString();
    final rawMmproj = map['mmprojPath']?.toString().trim();
    return LocalGgufModel(
      name: (map['name'] ?? '').toString(),
      path: path,
      sizeBytes: parsedSize,
      shardPaths: path.isNotEmpty ? <String>[path] : const <String>[],
      mmprojPath:
          (rawMmproj != null && rawMmproj.isNotEmpty && rawMmproj != 'null')
              ? rawMmproj
              : null,
      mmprojSizeBytes: parsedMmprojSize,
    );
  }
}

/// A single GGUF file or split shard waiting in `LlamaLocalService`'s download queue.
class QueuedGgufDownload {
  final String id;
  final String repoId;
  final String filename;
  final String displayName;
  final int expectedBytes;
  final int shardIndex;
  final int shardTotal;
  final String url;
  final String? hfToken;

  const QueuedGgufDownload({
    required this.id,
    required this.repoId,
    required this.filename,
    required this.displayName,
    this.expectedBytes = 0,
    this.shardIndex = 1,
    this.shardTotal = 1,
    required this.url,
    this.hfToken,
  });

  bool get isSplitShard => shardTotal > 1;
  String get shardLabel => isSplitShard ? '$shardIndex/$shardTotal' : '';
}

/// Built-in curated GGUF model preset offered for one-tap onboarding downloads.
class CuratedGgufPreset {
  final String id;
  final String name;
  final String filename;
  final String url;
  final String sizeLabel;
  final String descriptionKey;
  final int approxBytes;

  const CuratedGgufPreset({
    required this.id,
    required this.name,
    required this.filename,
    required this.url,
    required this.sizeLabel,
    required this.descriptionKey,
    required this.approxBytes,
  });
}
