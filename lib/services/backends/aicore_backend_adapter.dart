import 'package:geminilocal/parts/gemini.dart';
import 'package:geminilocal/services/backends/inference_backend_adapter.dart';
import 'package:geminilocal/services/inference_backend.dart';

/// Concrete [InferenceBackendAdapter] backed by on-device Gemini Nano / AICore.
class AiCoreBackendAdapter implements InferenceBackendAdapter {
  final GeminiNano gemini;

  const AiCoreBackendAdapter({required this.gemini});

  @override
  PaiosBackendId get id => PaiosBackendId.aicore;

  @override
  Future<BackendInitResult> initialize(BackendInitRequest request) async {
    final initStatus = await gemini.init(
      instructions: request.instructions,
      releaseStage: request.releaseStage,
      preference: request.preference,
    );

    if (request.isContinuation) {
      if (initStatus == null || initStatus.contains('Error')) {
        return BackendInitResult.error(
          initStatus ?? 'null',
          logMessage: 'Continuation init failed: $initStatus',
        );
      }
      return const BackendInitResult.ok(
        logMessage: 'Model initialised for continuation',
      );
    }

    if (initStatus == null) {
      return const BackendInitResult.error(
        'Did not get response from AICore communication attempt',
        logMessage: 'Did not get response from AICore communication attempt',
      );
    }

    if (initStatus.contains('Error')) {
      return BackendInitResult.error(
        initStatus,
        isAiCoreUnavailable:
            initStatus.contains('AICore') && initStatus.contains('Unavailable'),
        logMessage: initStatus,
      );
    }

    return const BackendInitResult.ok(
      logMessage: 'Model initialized successfully',
    );
  }

  @override
  Future<void> cancel() async {
    // AICore stream cancellation is driven by cancelling the EventChannel
    // StreamSubscription in AIEngine.
  }

  @override
  Stream<AiEvent> generateStream(BackendStreamRequest request) {
    return gemini.generateTextEvents(
      prompt: request.prompt,
      config: request.config,
      stream: request.stream,
      imageBytes: request.imageBytes,
      imagePath: request.imagePath,
      imageBase64: request.imageBase64,
      downsample: request.downsample,
      sessionId: request.sessionId,
    );
  }
}
