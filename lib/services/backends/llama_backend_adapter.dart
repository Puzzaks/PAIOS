import 'package:geminilocal/parts/gemini.dart';
import 'package:geminilocal/services/backends/inference_backend_adapter.dart';
import 'package:geminilocal/services/inference_backend.dart';
import 'package:geminilocal/services/llama_local_service.dart';

/// Concrete [InferenceBackendAdapter] backed by local GGUF (`llama.cpp`).
class LlamaBackendAdapter implements InferenceBackendAdapter {
  final LlamaLocalService llamaService;

  const LlamaBackendAdapter({required this.llamaService});

  @override
  PaiosBackendId get id => PaiosBackendId.llamaCpp;

  @override
  Future<BackendInitResult> initialize(BackendInitRequest request) async {
    if (!llamaService.isModelLoaded && request.modelPath.isNotEmpty) {
      await llamaService.loadModel(
        request.modelPath,
        nCtx: request.nCtx,
        useNpu: request.useNpu,
        useGpu: request.useGpu,
        kvCacheType: request.kvCacheType,
        gpuLayerPercent: request.gpuLayerPercent,
        nThreads: request.nThreads,
      );
    }
    if (llamaService.isModelLoaded) {
      return const BackendInitResult.ok();
    }
    return BackendInitResult.error(llamaService.lastError);
  }

  @override
  Future<void> cancel() => llamaService.cancelGeneration();

  /// Formats chat history, injects `<__media__>` vision tags and model-specific
  /// thinking delimiters (standard `<think>` or Gemma 4 `<|channel>thought`),
  /// and streams token events from `llamaService`.
  @override
  Stream<AiEvent> generateStream(BackendStreamRequest request) async* {
    if (!llamaService.isModelLoaded && request.llamaModelPath.isNotEmpty) {
      await llamaService.loadModel(
        request.llamaModelPath,
        nCtx: request.llamaContextSize,
        useNpu: request.llamaUseNpu,
        useGpu: request.llamaUseGpu && !request.llamaUseNpu,
        kvCacheType: request.llamaKvCacheType,
        gpuLayerPercent: request.llamaGpuLayerPercent,
        nThreads: request.llamaThreads,
      );
    }
    if (!llamaService.isModelLoaded) {
      yield AiEvent(
        status: AiEventStatus.error,
        error: llamaService.lastError ?? request.missingModelError,
      );
      return;
    }

    final effectiveSystem = request.systemInstructions.trim();
    final String? trimmedImagePath = request.imagePath?.trim();
    final bool attachVisionImage = trimmedImagePath != null &&
        trimmedImagePath.isNotEmpty &&
        llamaService.supportsVision;
    final String userContent = attachVisionImage
        ? (request.prompt.contains('<__media__>')
            ? request.prompt
            : '<__media__>\n${request.prompt}')
        : request.prompt;
    final bool supportsThink = llamaService.supportsThinking;
    final bool shouldThink = supportsThink && request.config.enableThinking;
    final String modelHint =
        '${llamaService.loadedModelPath ?? ''} ${llamaService.deviceInfo?.loadedModelDesc ?? ''}';
    final bool isGemma4Model =
        RegExp(r'gemma[-_ ]?4', caseSensitive: false).hasMatch(modelHint);
    final String effectiveSystemForFormat =
        (isGemma4Model && shouldThink && !effectiveSystem.contains('<|think|>'))
            ? (effectiveSystem.isEmpty
                ? '<|think|>'
                : '<|think|>\n$effectiveSystem')
            : effectiveSystem;
    final messages = <Map<String, String>>[
      if (effectiveSystemForFormat.isNotEmpty)
        {'role': 'system', 'content': effectiveSystemForFormat},
      ...request.chatHistory,
      {'role': 'user', 'content': userContent},
    ];
    String formattedPrompt = await llamaService.formatChat(
      messages,
      enableThinking: shouldThink,
    );
    final String trimmedFormattedPrompt = formattedPrompt.trimRight();
    final bool isRwkvPrompt = trimmedFormattedPrompt.endsWith('Assistant:') ||
        modelHint.toLowerCase().contains('rwkv');
    final bool promptEndsWithStandardThink =
        trimmedFormattedPrompt.endsWith('<think>');
    final bool promptEndsWithGemmaChannelThought =
        trimmedFormattedPrompt.endsWith('<|channel>thought');
    bool promptEndsWithThink =
        promptEndsWithStandardThink || promptEndsWithGemmaChannelThought;
    if (shouldThink && !promptEndsWithThink && !isRwkvPrompt) {
      if (isGemma4Model) {
        formattedPrompt = '$formattedPrompt<|channel>thought\n';
      } else {
        formattedPrompt = '$formattedPrompt<think>\n';
      }
      promptEndsWithThink = true;
    } else if (supportsThink && !shouldThink) {
      if (promptEndsWithGemmaChannelThought) {
        formattedPrompt = '$formattedPrompt<channel|>\n';
      } else if (promptEndsWithStandardThink) {
        formattedPrompt = '$formattedPrompt</think>\n';
      } else if (isGemma4Model) {
        formattedPrompt = '$formattedPrompt<|channel>thought\n<channel|>\n';
      } else if (trimmedFormattedPrompt.endsWith('Assistant:')) {
        formattedPrompt = '$formattedPrompt <think>\n</think>\n';
      } else {
        formattedPrompt = '$formattedPrompt<think>\n</think>\n';
      }
    }
    final int contextDefaultMaxTok =
        (request.llamaContextSize ~/ 2).clamp(1024, 4096);
    final int maxTok = request.config.maxTokens ??
        (request.defaultMaxTokens > contextDefaultMaxTok
            ? request.defaultMaxTokens
            : contextDefaultMaxTok);
    final double temp =
        request.config.temperature ?? request.defaultTemperature;
    final int maxKeep = request.llamaContextSize ~/ 3;
    final int nKeep = effectiveSystem.isNotEmpty
        ? (effectiveSystem.length / 4)
            .round()
            .clamp(64, maxKeep < 64 ? 64 : maxKeep)
        : 0;

    yield* llamaService.generateTextEvents(
      prompt: formattedPrompt,
      maxTokens: maxTok,
      temperature: temp,
      nKeep: nKeep,
      seqId: 0,
      parseThinkingTags: true,
      startsInsideThink: shouldThink && promptEndsWithThink,
      imagePath: attachVisionImage ? trimmedImagePath : null,
    );
  }
}
