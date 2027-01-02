import 'package:geminilocal/parts/gemini.dart';
import 'package:geminilocal/services/backends/inference_backend_adapter.dart';
import 'package:geminilocal/services/inference_backend.dart';
import 'package:geminilocal/services/remote_openai_service.dart';

/// Concrete [InferenceBackendAdapter] backed by a Remote OpenAI-compatible
/// BYOK provider profile.
class RemoteApiBackendAdapter implements InferenceBackendAdapter {
  final RemoteOpenAiService remoteApiService;
  final RemoteApiProviderProfile? Function() activeProfileProvider;
  final String Function() activeModelIdProvider;

  const RemoteApiBackendAdapter({
    required this.remoteApiService,
    required this.activeProfileProvider,
    required this.activeModelIdProvider,
  });

  @override
  PaiosBackendId get id => PaiosBackendId.remoteApi;

  @override
  Future<BackendInitResult> initialize(BackendInitRequest request) async {
    final profile = activeProfileProvider();
    final modelId = activeModelIdProvider().trim();
    if (profile != null && modelId.isNotEmpty) {
      return const BackendInitResult.ok();
    }
    return const BackendInitResult.error(
      'No Remote API profile or model selected.',
    );
  }

  @override
  Future<void> cancel() async {
    remoteApiService.cancelGeneration();
  }

  String _cleanRemoteUserPrompt(String rawPrompt) {
    String cleaned = rawPrompt;
    const imagePrefix = '[Image attached to this message]\n';
    if (cleaned.startsWith(imagePrefix)) {
      cleaned = cleaned.substring(imagePrefix.length);
    }
    const requestPrefix = "User's request: ";
    if (cleaned.startsWith(requestPrefix)) {
      cleaned = cleaned.substring(requestPrefix.length);
    }
    return cleaned.trim();
  }

  @override
  Stream<AiEvent> generateStream(BackendStreamRequest request) async* {
    final profile = activeProfileProvider();
    final modelId = activeModelIdProvider().trim();
    if (profile == null || modelId.isEmpty) {
      yield AiEvent(
        status: AiEventStatus.error,
        error: 'No Remote API profile or model selected.',
      );
      return;
    }

    final effectiveSystem = request.systemInstructions.trim();
    final messages = <Map<String, dynamic>>[
      if (effectiveSystem.isNotEmpty)
        <String, dynamic>{'role': 'system', 'content': effectiveSystem},
      for (final msg in request.chatHistory)
        <String, dynamic>{
          'role': msg['role'] ?? 'user',
          'content': msg['content'] ?? '',
        },
      <String, dynamic>{
        'role': 'user',
        'content': _cleanRemoteUserPrompt(request.prompt),
      },
    ];
    final int maxTok = request.config.maxTokens ??
        (request.defaultMaxTokens > 2048 ? request.defaultMaxTokens : 2048);
    final double temp =
        request.config.temperature ?? request.defaultTemperature;

    yield* remoteApiService.generateTextEvents(
      profile: profile,
      modelId: modelId,
      messages: messages,
      temperature: temp,
      maxTokens: maxTok,
      imagePath: request.imagePath,
      enableThinking: request.config.enableThinking,
    );
  }
}
