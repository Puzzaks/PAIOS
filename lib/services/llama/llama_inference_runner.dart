part of '../llama_local_service.dart';

/// Chat templating, streaming token/prefill decoding, and seq-1 internal
/// inference execution for `LlamaLocalService`.
extension _LlamaInferenceRunner on LlamaLocalService {
  void _resetPrefillProgress() {
    if (_prefillProcessed != 0 || _prefillTotal != 0) {
      _prefillProcessed = 0;
      _prefillTotal = 0;
      _safeNotifyListeners();
    }
  }

  Future<void> _cancelGenerationImpl() async {
    if (!LlamaLocalService._supportsLocalLlama) return;
    if (LlamaLocalService._isWindowsPlatform) {
      LlamaFfiBridge.instance.cancelGeneration();
      return;
    }
    try {
      await LlamaLocalService._methodChannel.invokeMethod<dynamic>('cancel');
    } on MissingPluginException {
      return;
    } on UnsupportedError {
      return;
    } catch (e) {
      debugPrint('[LlamaLocalService] cancelGeneration failed: $e');
    }
  }

  /// Formats chat turns using the loaded model's native template, falling back to ChatML.
  Future<String> _formatChatImpl(
    List<Map<String, String>> messages, {
    bool enableThinking = false,
  }) async {
    if (!LlamaLocalService._supportsLocalLlama) {
      return llama_think.fallbackFormatChat(messages);
    }
    final roles = messages.map((m) => m['role'] ?? 'user').toList(growable: false);
    final contents =
        messages.map((m) => m['content'] ?? '').toList(growable: false);
    try {
      final String? formatted = LlamaLocalService._isWindowsPlatform
          ? await LlamaFfiBridge.instance.formatChat(
              roles: roles,
              contents: contents,
              enableThinking: enableThinking,
            )
          : await LlamaLocalService._methodChannel.invokeMethod<String>(
              'formatChat',
              <String, dynamic>{
                'roles': roles,
                'contents': contents,
                'enableThinking': enableThinking,
              },
            );
      if (formatted != null && formatted.isNotEmpty) {
        return formatted;
      }
    } on MissingPluginException {
      // Fallback below.
    } on UnsupportedError {
      // Fallback below.
    } catch (e) {
      // Fallback below.
      debugPrint(
        '[LlamaLocalService] formatChat native call failed, using fallback: $e',
      );
    }
    return llama_think.fallbackFormatChat(messages);
  }

  /// Adapts Windows `LlamaFfiBridge.generateStream` maps into the unified Android EventChannel schema.
  Stream<Map<String, dynamic>> _windowsGenerateRawEvents({
    required String prompt,
    required int maxTokens,
    required double temperature,
    double topP = 0.90,
    required int topK,
    required int nKeep,
    required int seqId,
    required String grammar,
    String? imagePath,
  }) async* {
    yield const <String, dynamic>{'status': 'Loading'};
    final stopwatch = Stopwatch()..start();
    final sb = StringBuffer();
    int streamedTokenCount = 0;

    await for (final ev in LlamaFfiBridge.instance.generateStream(
      prompt: prompt,
      maxTokens: maxTokens,
      temperature: temperature,
      topP: topP,
      topK: topK,
      nKeep: nKeep,
      seqId: seqId,
      grammar: grammar,
      imagePath: imagePath?.trim() ?? '',
    )) {
      final type = ev['type']?.toString() ?? '';
      if (type == 'prefill') {
        yield <String, dynamic>{
          'status': 'Loading',
          'prefillProcessed': (ev['done'] as num?)?.toInt() ?? 0,
          'prefillTotal': (ev['total'] as num?)?.toInt() ?? 0,
        };
      } else if (type == 'token') {
        final piece = (ev['piece'] ?? '').toString();
        final reportedCount = (ev['tokenCount'] as num?)?.toInt() ?? 0;
        streamedTokenCount =
            reportedCount > streamedTokenCount ? reportedCount : (streamedTokenCount + 1);
        sb.write(piece);
        final elapsedMs =
            stopwatch.elapsedMilliseconds > 0 ? stopwatch.elapsedMilliseconds : 1;
        yield <String, dynamic>{
          'status': 'Streaming',
          'response': <String, dynamic>{
            'chunk': piece,
            'text': sb.toString(),
            'tokenCount': streamedTokenCount,
            'generationTimeMs': elapsedMs,
          },
        };
      } else if (type == 'done') {
        final totalTokens = (ev['totalTokens'] as num?)?.toInt() ?? 0;
        final finalTokenCount =
            totalTokens > 0 ? totalTokens : streamedTokenCount;
        final ttftMs = (ev['ttftMs'] as num?)?.toInt() ?? 0;
        final decodeTps = (ev['decodeTps'] as num?)?.toDouble() ?? 0.0;
        final finishReason = (ev['finishReason'] ?? '').toString().trim();
        final elapsedMs =
            stopwatch.elapsedMilliseconds > 0 ? stopwatch.elapsedMilliseconds : 1;
        yield <String, dynamic>{
          'status': 'Done',
          'response': <String, dynamic>{
            'text': sb.toString(),
            'tokenCount': finalTokenCount,
            'generationTimeMs': elapsedMs,
            'ttftMs': ttftMs,
            'tps': decodeTps,
            'reason': finishReason.isNotEmpty ? finishReason : 'stop',
          },
        };
      } else if (type == 'error') {
        final msg = (ev['message'] ?? 'Unknown native error').toString();
        yield <String, dynamic>{
          'status': 'Error',
          'error': msg,
        };
      }
    }
  }

  /// Streams normalized `AiEvent` updates with prefill progress, TTFT/TPS stats, and think-tag splitting.
  Stream<AiEvent> _generateTextEventsImpl({
    required String prompt,
    int maxTokens = 1024,
    double temperature = 0.7,
    int topK = 40,
    int nKeep = 0,
    int seqId = 0,
    String grammar = '',
    String? imagePath,
    bool parseThinkingTags = true,
    bool startsInsideThink = false,
  }) async* {
    if (!LlamaLocalService._supportsLocalLlama) {
      const err = 'Local GGUF inference is only available on Android and Windows.';
      _log('error', 'GGUF: Generation error: $err');
      yield AiEvent(
        status: AiEventStatus.error,
        error: err,
      );
      return;
    }
    if (seqId == 0) {
      _resetPrefillProgress();
      _lastDoneTtftMs = null;
      _lastDoneTps = null;
      _lastDoneGenTimeMs = null;
      _lastDoneTokenCount = null;
    }
    final String effectiveImagePath = imagePath?.trim() ?? '';
    final Stream<dynamic> rawStream = LlamaLocalService._isWindowsPlatform
        ? _windowsGenerateRawEvents(
            prompt: prompt,
            maxTokens: maxTokens,
            temperature: temperature,
            topK: topK,
            nKeep: nKeep,
            seqId: seqId,
            grammar: grammar,
            imagePath: effectiveImagePath,
          )
        : LlamaLocalService._eventChannel.receiveBroadcastStream(<String, dynamic>{
            'prompt': prompt,
            'maxTokens': maxTokens,
            'temperature': temperature,
            'topK': topK,
            'nKeep': nKeep,
            'seqId': seqId,
            'grammar': grammar,
            'imagePath': effectiveImagePath,
          });
    String lastEmittedText = '';
    try {
      await for (final dynamic event in rawStream) {
        if (event is Map) {
          final aiEvent = AiEvent.fromMap(Map<dynamic, dynamic>.from(event));
          int? doneTtftMs;
          double? doneTps;
          if (event['status'] == 'Loading' && event['prefillTotal'] != null) {
            _prefillProcessed =
                LlamaDeviceInfo.parseInt(event['prefillProcessed']);
            _prefillTotal = LlamaDeviceInfo.parseInt(event['prefillTotal']);
            _safeNotifyListeners();
          } else if (aiEvent.status == AiEventStatus.streaming) {
            _resetPrefillProgress();
          } else if (aiEvent.status == AiEventStatus.done) {
            _resetPrefillProgress();
            final resp = aiEvent.response;
            final rawResp = event['response'];
            final respMap = rawResp is Map ? rawResp : null;
            final tokenCount = resp?.tokenCount ?? 0;
            final genTimeMs = resp?.generationTimeMs ?? 0;
            final rawTtft = respMap?['ttftMs'] ?? resp?.ttftMs;
            final int? parsedTtftMs = rawTtft is num
                ? rawTtft.toInt()
                : (rawTtft is String ? int.tryParse(rawTtft) : null);
            doneTtftMs =
                (parsedTtftMs != null && parsedTtftMs >= 0) ? parsedTtftMs : null;
            final int ttftMsForCalc = doneTtftMs ?? 0;
            final rawTps =
                respMap?['tps'] ?? respMap?['tokPerSec'] ?? resp?.tokPerSec;
            final double? nativeTps = rawTps is num && rawTps.toDouble() > 0
                ? rawTps.toDouble()
                : null;
            final int decodeMs = (ttftMsForCalc > 0 && genTimeMs > ttftMsForCalc)
                ? (genTimeMs - ttftMsForCalc)
                : genTimeMs;
            final double tpsVal = nativeTps ??
                (decodeMs > 0 && tokenCount > 0
                    ? (tokenCount * 1000.0 / decodeMs)
                    : 0.0);
            doneTps = tpsVal > 0 ? tpsVal : null;
            if (seqId == 0) {
              _lastDoneTtftMs = doneTtftMs;
              _lastDoneTps = doneTps;
              _lastDoneGenTimeMs = genTimeMs > 0 ? genTimeMs : null;
              _lastDoneTokenCount = tokenCount > 0 ? tokenCount : null;
            }
            final tps = tpsVal.toStringAsFixed(1);
            _log(
              'info',
              'GGUF: Generation completed: ${tokenCount}t in ${genTimeMs}ms ($tps t/s, ttft=${doneTtftMs ?? 0}ms)',
            );
          } else if (aiEvent.status == AiEventStatus.error) {
            _resetPrefillProgress();
            final err = aiEvent.error ?? 'Unknown error';
            _log('error', 'GGUF: Generation error: $err');
          }

          if (parseThinkingTags &&
              (aiEvent.status == AiEventStatus.streaming ||
                  aiEvent.status == AiEventStatus.done) &&
              aiEvent.response != null) {
            final origResp = aiEvent.response!;
            final bool isDone = aiEvent.status == AiEventStatus.done;
            final parsed = LlamaLocalService.splitThinkTags(
              origResp.text,
              isFinal: isDone,
              startsInsideThink: startsInsideThink,
            );
            final String adjustedChunk;
            if (parsed.text.startsWith(lastEmittedText)) {
              adjustedChunk = parsed.text.substring(lastEmittedText.length);
            } else {
              adjustedChunk = parsed.text;
            }
            lastEmittedText = parsed.text;
            yield AiEvent(
              status: aiEvent.status,
              response: AiResponse(
                text: parsed.text,
                chunk: adjustedChunk,
                tokenCount: origResp.tokenCount,
                generationTimeMs: origResp.generationTimeMs,
                finishReason: origResp.finishReason,
                ttftMs: doneTtftMs ?? origResp.ttftMs,
                tokPerSec: doneTps ?? origResp.tokPerSec,
              ),
              error: aiEvent.error,
              reason: aiEvent.reason,
              thought: parsed.thought.isNotEmpty
                  ? parsed.thought
                  : aiEvent.thought,
            );
          } else if (aiEvent.status == AiEventStatus.done &&
              aiEvent.response != null) {
            final origResp = aiEvent.response!;
            yield AiEvent(
              status: aiEvent.status,
              response: AiResponse(
                text: origResp.text,
                chunk: origResp.chunk,
                tokenCount: origResp.tokenCount,
                generationTimeMs: origResp.generationTimeMs,
                finishReason: origResp.finishReason,
                ttftMs: doneTtftMs ?? origResp.ttftMs,
                tokPerSec: doneTps ?? origResp.tokPerSec,
              ),
              error: aiEvent.error,
              reason: aiEvent.reason,
              thought: aiEvent.thought,
            );
          } else {
            yield aiEvent;
          }
        } else {
          _resetPrefillProgress();
          const err = 'Malformed llama event payload';
          _log('error', 'GGUF: Generation error: $err');
          yield AiEvent(
            status: AiEventStatus.error,
            error: err,
          );
        }
      }
    } finally {
      _resetPrefillProgress();
    }
  }

  /// Runs a short helper prompt on KV sequence `1` with pre-closed empty think blocks
  /// so reasoning models return concise answers without polluting the main chat sequence.
  Future<String> _generateInternalInferenceImpl({
    required String instructions,
    required String prompt,
    int maxTokens = 256,
    double temperature = 0.3,
  }) async {
    if (!LlamaLocalService._supportsLocalLlama || !isModelLoaded) return '';
    final messages = <Map<String, String>>[
      if (instructions.trim().isNotEmpty)
        {'role': 'system', 'content': instructions},
      {'role': 'user', 'content': prompt},
    ];
    String formattedPrompt = await formatChat(messages);
    if (supportsThinking) {
      final trimmedRight = formattedPrompt.trimRight();
      final isGemma4Model = RegExp(
        r'gemma[-_ ]?4',
        caseSensitive: false,
      ).hasMatch(
        '${loadedModelPath ?? ''} ${_deviceInfo?.loadedModelDesc ?? ''}',
      );
      if (trimmedRight.endsWith('<|channel>thought')) {
        formattedPrompt = '$formattedPrompt<channel|>\n';
      } else if (trimmedRight.endsWith('<think>')) {
        formattedPrompt = '$formattedPrompt</think>\n';
      } else if (isGemma4Model) {
        formattedPrompt = '$formattedPrompt<|channel>thought\n<channel|>\n';
      } else if (trimmedRight.endsWith('Assistant:')) {
        formattedPrompt = '$formattedPrompt <think>\n</think>\n';
      } else {
        formattedPrompt = '$formattedPrompt<think>\n</think>\n';
      }
    }
    final completer = Completer<String>();
    final buffer = StringBuffer();
    String latestText = '';
    final sub = generateTextEvents(
      prompt: formattedPrompt,
      maxTokens: maxTokens,
      temperature: temperature,
      seqId: 1,
      parseThinkingTags: true,
    ).listen(
      (AiEvent event) {
        if (event.status == AiEventStatus.streaming) {
          final fullText = event.response?.text ?? '';
          final chunk = event.response?.chunk ?? '';
          if (fullText.isNotEmpty) {
            latestText = fullText;
          } else if (chunk.isNotEmpty) {
            buffer.write(chunk);
          }
        } else if (event.status == AiEventStatus.done) {
          final doneText = event.response?.text ?? '';
          if (doneText.isNotEmpty) {
            latestText = doneText;
          }
          if (!completer.isCompleted) {
            final result = latestText.isNotEmpty ? latestText : buffer.toString();
            completer.complete(llama_think.stripResidualThinkTags(result));
          }
        } else if (event.status == AiEventStatus.error) {
          if (!completer.isCompleted) {
            completer.complete('');
          }
        }
      },
      onError: (_) {
        if (!completer.isCompleted) {
          completer.complete('');
        }
      },
      onDone: () {
        if (!completer.isCompleted) {
          final result = latestText.isNotEmpty ? latestText : buffer.toString();
          completer.complete(llama_think.stripResidualThinkTags(result));
        }
      },
    );
    try {
      return await completer.future.timeout(
        const Duration(seconds: 60),
        onTimeout: () {
          unawaited(cancelGeneration());
          final result = latestText.isNotEmpty ? latestText : buffer.toString();
          return llama_think.stripResidualThinkTags(result);
        },
      );
    } finally {
      await sub.cancel();
    }
  }
}
