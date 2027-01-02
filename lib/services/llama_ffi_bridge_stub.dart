/// Web / non-FFI stub for [LlamaFfiBridge].
///
/// Mirrors the public API of `llama_ffi_bridge.dart` without importing
/// `dart:ffi` or `dart:io`, returning safe unsupported defaults on platforms
/// where `dart.library.ffi` is unavailable.
class LlamaFfiBridge {
  LlamaFfiBridge._();

  static final LlamaFfiBridge instance = LlamaFfiBridge._();

  bool get isSupportedPlatform => false;

  void cancelGeneration() {}

  Future<String> getModelsDirectory() async => '';

  Future<Map<String, dynamic>> getDeviceInfo() async => <String, dynamic>{};

  Future<Map<String, dynamic>> initBackend({bool enableG6Npu = false}) async =>
      <String, dynamic>{
        'ok': false,
        'error': 'FFI bridge is not supported on this platform.',
      };

  Future<Map<String, dynamic>> loadModel({
    required String modelPath,
    int nCtx = 4096,
    int nThreads = 0,
    int nThreadsBatch = 0,
    bool useNpu = false,
    bool useGpu = false,
    int kvCacheType = 0,
    int gpuLayerPercent = 100,
    String mmprojPath = '',
  }) async =>
      <String, dynamic>{
        'ok': false,
        'error': 'FFI bridge is not supported on this platform.',
      };

  Future<void> unloadModel() async {}

  Future<String> formatChat({
    required List<String> roles,
    required List<String> contents,
    bool addAssistant = true,
    bool enableThinking = false,
  }) async =>
      '';

  Stream<Map<String, dynamic>> generateStream({
    required String prompt,
    int maxTokens = 1024,
    double temperature = 0.7,
    double topP = 0.90,
    int topK = 40,
    String stopSequencesJoined = '',
    int nKeep = 0,
    int seqId = 0,
    String grammar = '',
    String imagePath = '',
  }) =>
      const Stream<Map<String, dynamic>>.empty();

  Future<bool> saveSessionState(String chatId, {int seqId = 0}) async => false;

  Future<bool> loadSessionState(String chatId, {int seqId = 0}) async => false;

  Future<List<Map<String, dynamic>>> listLocalModels() async =>
      <Map<String, dynamic>>[];

  Future<bool> deleteLocalModel(String path) async => false;

  Future<Map<String, dynamic>> getStorageBreakdown() async =>
      <String, dynamic>{};

  Future<String?> pickGgufFile() async => null;

  Future<Map<String, dynamic>?> pickImageFile() async => null;

  Future<Map<String, dynamic>?> readClipboardImage() async => null;
}
