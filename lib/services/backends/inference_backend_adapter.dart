import 'dart:typed_data';

import 'package:geminilocal/parts/gemini.dart';
import 'package:geminilocal/services/inference_backend.dart';

/// Backend-agnostic initialization parameters passed to an
/// [InferenceBackendAdapter].
class BackendInitRequest {
  final String instructions;
  final String releaseStage;
  final String preference;
  final String modelPath;
  final int nCtx;
  final bool useNpu;
  final bool useGpu;
  final String kvCacheType;
  final int gpuLayerPercent;
  final int nThreads;
  final bool isContinuation;

  const BackendInitRequest({
    required this.instructions,
    this.releaseStage = 'stable',
    this.preference = 'full',
    this.modelPath = '',
    this.nCtx = 4096,
    this.useNpu = false,
    this.useGpu = false,
    this.kvCacheType = 'f16',
    this.gpuLayerPercent = 100,
    this.nThreads = 0,
    this.isContinuation = false,
  });
}

/// Outcome returned by [InferenceBackendAdapter.initialize].
class BackendInitResult {
  final bool success;
  final String? errorMessage;
  final bool isAiCoreUnavailable;
  final String? logMessage;

  const BackendInitResult.ok({this.logMessage})
      : success = true,
        errorMessage = null,
        isAiCoreUnavailable = false;

  const BackendInitResult.error(
    this.errorMessage, {
    this.isAiCoreUnavailable = false,
    this.logMessage,
  }) : success = false;
}

/// Backend-agnostic streaming generation parameters passed to an
/// [InferenceBackendAdapter].
class BackendStreamRequest {
  final String prompt;
  final GenerationConfig config;
  final bool stream;
  final Uint8List? imageBytes;
  final String? imagePath;
  final String? imageBase64;
  final bool downsample;
  final String? sessionId;
  final String systemInstructions;
  final List<Map<String, String>> chatHistory;
  final int defaultMaxTokens;
  final double defaultTemperature;
  final int llamaContextSize;
  final String llamaModelPath;
  final bool llamaUseNpu;
  final bool llamaUseGpu;
  final String llamaKvCacheType;
  final int llamaGpuLayerPercent;
  final int llamaThreads;
  final String missingModelError;

  const BackendStreamRequest({
    required this.prompt,
    required this.config,
    this.stream = true,
    this.imageBytes,
    this.imagePath,
    this.imageBase64,
    this.downsample = true,
    this.sessionId,
    this.systemInstructions = '',
    this.chatHistory = const <Map<String, String>>[],
    this.defaultMaxTokens = 2048,
    this.defaultTemperature = 0.7,
    this.llamaContextSize = 4096,
    this.llamaModelPath = '',
    this.llamaUseNpu = false,
    this.llamaUseGpu = false,
    this.llamaKvCacheType = 'f16',
    this.llamaGpuLayerPercent = 100,
    this.llamaThreads = 0,
    this.missingModelError = 'No GGUF model loaded.',
  });
}

/// Unified contract for PAIOS inference backends (AICore / Gemini Nano,
/// local GGUF via `llama.cpp`, and Remote OpenAI-compatible BYOK APIs).
abstract class InferenceBackendAdapter {
  /// Stable identifier for this backend.
  PaiosBackendId get id;

  /// Initializes or prepares the backend session for a turn or continuation.
  Future<BackendInitResult> initialize(BackendInitRequest request);

  /// Cancels any active generation on this backend.
  Future<void> cancel();

  /// Streams [AiEvent] tokens/status updates for a generation turn.
  Stream<AiEvent> generateStream(BackendStreamRequest request);
}
