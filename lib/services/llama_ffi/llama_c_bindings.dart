import 'dart:convert';
import 'dart:ffi';
import 'dart:isolate';

import 'win32_native_helpers.dart';

// ── Shared C API Contract (paios_llama.dll / .so) ──────────────────────────────

typedef PaiosOnTokenNative = Void Function(
  Pointer<Uint8> piece,
  Int32 tokenCount,
  Pointer<Void> userData,
);
typedef PaiosOnPrefillNative = Void Function(
  Int32 done,
  Int32 total,
  Pointer<Void> userData,
);
typedef PaiosOnDoneNative = Void Function(
  Pointer<Uint8> finishReason,
  Int32 totalTokens,
  Int64 ttftMs,
  Double decodeTps,
  Pointer<Void> userData,
);
typedef PaiosOnErrorNative = Void Function(
  Pointer<Uint8> message,
  Pointer<Void> userData,
);

typedef PaiosFreeStringNative = Void Function(Pointer<Uint8> ptr);
typedef PaiosFreeStringDart = void Function(Pointer<Uint8> ptr);

typedef PaiosInitBackendNative = Pointer<Uint8> Function(
  Pointer<Uint8> kernelDir,
  Pointer<Uint8> packCacheDir,
  Int32 enableG6Npu,
);
typedef PaiosInitBackendDart = Pointer<Uint8> Function(
  Pointer<Uint8> kernelDir,
  Pointer<Uint8> packCacheDir,
  int enableG6Npu,
);

typedef PaiosLoadModelNative = Pointer<Uint8> Function(
  Pointer<Uint8> modelPath,
  Int32 nCtx,
  Int32 nThreads,
  Int32 nThreadsBatch,
  Int32 useNpu,
  Int32 useGpu,
  Int32 kvCacheType,
  Int32 gpuLayerPercent,
  Pointer<Uint8> mmprojPath,
);
typedef PaiosLoadModelDart = Pointer<Uint8> Function(
  Pointer<Uint8> modelPath,
  int nCtx,
  int nThreads,
  int nThreadsBatch,
  int useNpu,
  int useGpu,
  int kvCacheType,
  int gpuLayerPercent,
  Pointer<Uint8> mmprojPath,
);

typedef PaiosUnloadModelNative = Void Function();
typedef PaiosUnloadModelDart = void Function();

typedef PaiosCancelNative = Void Function();
typedef PaiosCancelDart = void Function();

typedef PaiosFormatChatNative = Pointer<Uint8> Function(
  Pointer<Pointer<Uint8>> roles,
  Pointer<Pointer<Uint8>> contents,
  Int32 count,
  Int32 addAssistant,
  Int32 enableThinking,
);
typedef PaiosFormatChatDart = Pointer<Uint8> Function(
  Pointer<Pointer<Uint8>> roles,
  Pointer<Pointer<Uint8>> contents,
  int count,
  int addAssistant,
  int enableThinking,
);

typedef PaiosGenerateStreamNative = Void Function(
  Pointer<Uint8> prompt,
  Int32 maxTokens,
  Float temperature,
  Float topP,
  Int32 topK,
  Pointer<Uint8> stopSequencesJoined,
  Int32 nKeep,
  Int32 seqId,
  Pointer<Uint8> grammar,
  Pointer<Uint8> imagePath,
  Pointer<NativeFunction<PaiosOnTokenNative>> onToken,
  Pointer<NativeFunction<PaiosOnPrefillNative>> onPrefill,
  Pointer<NativeFunction<PaiosOnDoneNative>> onDone,
  Pointer<NativeFunction<PaiosOnErrorNative>> onError,
  Pointer<Void> userData,
);
typedef PaiosGenerateStreamDart = void Function(
  Pointer<Uint8> prompt,
  int maxTokens,
  double temperature,
  double topP,
  int topK,
  Pointer<Uint8> stopSequencesJoined,
  int nKeep,
  int seqId,
  Pointer<Uint8> grammar,
  Pointer<Uint8> imagePath,
  Pointer<NativeFunction<PaiosOnTokenNative>> onToken,
  Pointer<NativeFunction<PaiosOnPrefillNative>> onPrefill,
  Pointer<NativeFunction<PaiosOnDoneNative>> onDone,
  Pointer<NativeFunction<PaiosOnErrorNative>> onError,
  Pointer<Void> userData,
);

typedef PaiosSaveSessionStateNative = Pointer<Uint8> Function(
  Pointer<Uint8> statePath,
  Int32 seqId,
);
typedef PaiosSaveSessionStateDart = Pointer<Uint8> Function(
  Pointer<Uint8> statePath,
  int seqId,
);

typedef PaiosLoadSessionStateNative = Pointer<Uint8> Function(
  Pointer<Uint8> statePath,
  Int32 seqId,
);
typedef PaiosLoadSessionStateDart = Pointer<Uint8> Function(
  Pointer<Uint8> statePath,
  int seqId,
);

/// Resolved C FFI function table for `paios_llama.dll` / `.so`.
class PaiosLlamaBindings {
  final DynamicLibrary library;
  final PaiosFreeStringDart freeString;
  final PaiosInitBackendDart initBackend;
  final PaiosLoadModelDart loadModel;
  final PaiosUnloadModelDart unloadModel;
  final PaiosCancelDart cancel;
  final PaiosFormatChatDart formatChat;
  final PaiosGenerateStreamDart generateStream;
  final PaiosSaveSessionStateDart saveSessionState;
  final PaiosLoadSessionStateDart loadSessionState;

  PaiosLlamaBindings._(
    this.library,
    this.freeString,
    this.initBackend,
    this.loadModel,
    this.unloadModel,
    this.cancel,
    this.formatChat,
    this.generateStream,
    this.saveSessionState,
    this.loadSessionState,
  );

  factory PaiosLlamaBindings.fromLibrary(DynamicLibrary lib) {
    return PaiosLlamaBindings._(
      lib,
      lib.lookupFunction<PaiosFreeStringNative, PaiosFreeStringDart>(
        'paios_free_string',
      ),
      lib.lookupFunction<PaiosInitBackendNative, PaiosInitBackendDart>(
        'paios_init_backend',
      ),
      lib.lookupFunction<PaiosLoadModelNative, PaiosLoadModelDart>(
        'paios_load_model',
      ),
      lib.lookupFunction<PaiosUnloadModelNative, PaiosUnloadModelDart>(
        'paios_unload_model',
      ),
      lib.lookupFunction<PaiosCancelNative, PaiosCancelDart>(
        'paios_cancel',
      ),
      lib.lookupFunction<PaiosFormatChatNative, PaiosFormatChatDart>(
        'paios_format_chat',
      ),
      lib.lookupFunction<PaiosGenerateStreamNative, PaiosGenerateStreamDart>(
        'paios_generate_stream',
      ),
      lib.lookupFunction<PaiosSaveSessionStateNative,
          PaiosSaveSessionStateDart>('paios_save_session_state'),
      lib.lookupFunction<PaiosLoadSessionStateNative,
          PaiosLoadSessionStateDart>('paios_load_session_state'),
    );
  }

  /// Decodes a C-allocated UTF-8 string and unconditionally releases it via `paios_free_string`.
  String consumeString(Pointer<Uint8> ptr) {
    if (ptr.address == 0) return '';
    try {
      return Win32Heap.fromNativeUtf8(ptr);
    } finally {
      freeString(ptr);
    }
  }
}

/// Safely looks up `paios_cancel` on the given library for main-isolate abort.
PaiosCancelDart? tryLookupCancelFunction(DynamicLibrary lib) {
  try {
    return lib.lookupFunction<PaiosCancelNative, PaiosCancelDart>(
      'paios_cancel',
    );
  } catch (_) {
    return null;
  }
}

Map<String, dynamic> _parseJsonMap(String raw) {
  final trimmed = raw.trim();
  if (trimmed.isEmpty) return <String, dynamic>{};
  try {
    final decoded = jsonDecode(trimmed);
    if (decoded is Map) {
      return Map<String, dynamic>.from(decoded);
    }
  } catch (_) {}
  return <String, dynamic>{};
}

// ── Background Worker Isolate ──────────────────────────────────────────────────

/// Isolate entry point that owns the `paios_llama` FFI calls and streams
/// callback events back to the main isolate.
void llamaWorkerEntry(SendPort mainSendPort) {
  final workerPort = ReceivePort();
  mainSendPort.send(workerPort.sendPort);

  PaiosLlamaBindings? bindings;
  String? loadError;

  PaiosLlamaBindings? ensureBindings() {
    if (bindings != null) return bindings;
    final opened = openPaiosLlamaDll();
    if (opened.library == null) {
      loadError = opened.error ?? 'paios_llama.dll not found next to executable';
      return null;
    }
    try {
      bindings = PaiosLlamaBindings.fromLibrary(opened.library!);
      loadError = null;
      return bindings;
    } catch (e) {
      loadError = 'Failed to bind paios_llama.dll symbols: $e';
      return null;
    }
  }

  workerPort.listen((dynamic message) {
    if (message is! Map) return;
    final cmd = message['cmd']?.toString() ?? '';
    final replyPort = message['replyPort'] as SendPort?;
    final args = message['args'] is Map
        ? Map<String, dynamic>.from(message['args'] as Map)
        : const <String, dynamic>{};

    if (cmd == 'shutdown') {
      workerPort.close();
      return;
    }

    if (replyPort == null) return;

    final b = ensureBindings();
    if (b == null) {
      final err = loadError ?? 'paios_llama.dll not found next to executable';
      if (cmd == 'generateStream') {
        replyPort.send(<String, dynamic>{'type': 'error', 'message': err});
        replyPort.send(<String, dynamic>{'type': 'end'});
      } else {
        replyPort.send(<String, dynamic>{
          'ok': false,
          'libraryLoaded': false,
          'error': err,
        });
      }
      return;
    }

    try {
      switch (cmd) {
        case 'initBackend':
          final kernelDir = (args['kernelDir'] ?? '').toString();
          final packCacheDir = (args['packCacheDir'] ?? '').toString();
          final enableG6Npu = args['enableG6Npu'] == true ? 1 : 0;
          final kernelPtr = Win32Heap.toNativeUtf8(kernelDir);
          final packPtr = Win32Heap.toNativeUtf8(packCacheDir);
          try {
            final raw = b.consumeString(
              b.initBackend(kernelPtr, packPtr, enableG6Npu),
            );
            final parsed = _parseJsonMap(raw);
            parsed['libraryLoaded'] = true;
            parsed.putIfAbsent('ok', () => true);
            replyPort.send(parsed);
          } finally {
            Win32Heap.free(kernelPtr);
            Win32Heap.free(packPtr);
          }
          break;

        case 'loadModel':
          final modelPath = (args['modelPath'] ?? '').toString();
          final nCtx = (args['nCtx'] as int?) ?? 4096;
          final nThreads = (args['nThreads'] as int?) ?? 0;
          final nThreadsBatch = (args['nThreadsBatch'] as int?) ?? 0;
          final useNpu = args['useNpu'] == true ? 1 : 0;
          final useGpu = args['useGpu'] == true ? 1 : 0;
          final kvCacheType = (args['kvCacheType'] as int?) ?? 0;
          final gpuLayerPercent = (args['gpuLayerPercent'] as int?) ?? 100;
          final mmprojPath = (args['mmprojPath'] ?? '').toString().trim();
          final pathPtr = Win32Heap.toNativeUtf8(modelPath);
          final mmprojPtr = mmprojPath.isNotEmpty
              ? Win32Heap.toNativeUtf8(mmprojPath)
              : Pointer<Uint8>.fromAddress(0);
          try {
            final raw = b.consumeString(
              b.loadModel(
                pathPtr,
                nCtx,
                nThreads,
                nThreadsBatch,
                useNpu,
                useGpu,
                kvCacheType,
                gpuLayerPercent,
                mmprojPtr,
              ),
            );
            final parsed = _parseJsonMap(raw);
            parsed['libraryLoaded'] = true;
            replyPort.send(parsed);
          } finally {
            Win32Heap.free(pathPtr);
            Win32Heap.free(mmprojPtr);
          }
          break;

        case 'unloadModel':
          b.unloadModel();
          replyPort.send(<String, dynamic>{'ok': true, 'libraryLoaded': true});
          break;

        case 'formatChat':
          final roles = (args['roles'] as List?)
                  ?.map((e) => e.toString())
                  .toList(growable: false) ??
              const <String>[];
          final contents = (args['contents'] as List?)
                  ?.map((e) => e.toString())
                  .toList(growable: false) ??
              const <String>[];
          final addAssistant = args['addAssistant'] == false ? 0 : 1;
          final enableThinking = args['enableThinking'] == true ? 1 : 0;
          final count =
              roles.length < contents.length ? roles.length : contents.length;
          if (count <= 0) {
            replyPort.send(<String, dynamic>{'ok': true, 'formatted': ''});
            break;
          }
          final rolePtrs = <Pointer<Uint8>>[];
          final contentPtrs = <Pointer<Uint8>>[];
          final rolesArr = Win32Heap.allocZeroed(count * sizeOf<Pointer<Uint8>>())
              .cast<Pointer<Uint8>>();
          final contentsArr =
              Win32Heap.allocZeroed(count * sizeOf<Pointer<Uint8>>())
                  .cast<Pointer<Uint8>>();
          try {
            for (int i = 0; i < count; i++) {
              final rPtr = Win32Heap.toNativeUtf8(roles[i]);
              final cPtr = Win32Heap.toNativeUtf8(contents[i]);
              rolePtrs.add(rPtr);
              contentPtrs.add(cPtr);
              rolesArr[i] = rPtr;
              contentsArr[i] = cPtr;
            }
            final raw = b.consumeString(
              b.formatChat(
                rolesArr,
                contentsArr,
                count,
                addAssistant,
                enableThinking,
              ),
            );
            replyPort.send(<String, dynamic>{
              'ok': true,
              'formatted': raw,
              'libraryLoaded': true,
            });
          } finally {
            for (final p in rolePtrs) {
              Win32Heap.free(p);
            }
            for (final p in contentPtrs) {
              Win32Heap.free(p);
            }
            Win32Heap.free(rolesArr);
            Win32Heap.free(contentsArr);
          }
          break;

        case 'saveSessionState':
          final statePath = (args['statePath'] ?? '').toString();
          final seqId = (args['seqId'] as int?) ?? 0;
          final pathPtr = Win32Heap.toNativeUtf8(statePath);
          try {
            final raw = b.consumeString(b.saveSessionState(pathPtr, seqId));
            final parsed = _parseJsonMap(raw);
            parsed['libraryLoaded'] = true;
            replyPort.send(parsed);
          } finally {
            Win32Heap.free(pathPtr);
          }
          break;

        case 'loadSessionState':
          final statePath = (args['statePath'] ?? '').toString();
          final seqId = (args['seqId'] as int?) ?? 0;
          final pathPtr = Win32Heap.toNativeUtf8(statePath);
          try {
            final raw = b.consumeString(b.loadSessionState(pathPtr, seqId));
            final parsed = _parseJsonMap(raw);
            parsed['libraryLoaded'] = true;
            replyPort.send(parsed);
          } finally {
            Win32Heap.free(pathPtr);
          }
          break;

        case 'generateStream':
          final prompt = (args['prompt'] ?? '').toString();
          final maxTokens = (args['maxTokens'] as int?) ?? 1024;
          final temperature = (args['temperature'] as num?)?.toDouble() ?? 0.7;
          final topP = (args['topP'] as num?)?.toDouble() ?? 0.90;
          final topK = (args['topK'] as int?) ?? 40;
          final stopJoined = (args['stopSequencesJoined'] ?? '').toString();
          final nKeep = (args['nKeep'] as int?) ?? 0;
          final seqId = (args['seqId'] as int?) ?? 0;
          final grammar = (args['grammar'] ?? '').toString();
          final imagePath = (args['imagePath'] ?? '').toString().trim();

          final promptPtr = Win32Heap.toNativeUtf8(prompt);
          final stopPtr = Win32Heap.toNativeUtf8(stopJoined);
          final grammarPtr = Win32Heap.toNativeUtf8(grammar);
          final imagePathPtr = imagePath.isNotEmpty
              ? Win32Heap.toNativeUtf8(imagePath)
              : Pointer<Uint8>.fromAddress(0);

          final onTokenCb = NativeCallable<PaiosOnTokenNative>.isolateLocal(
            (Pointer<Uint8> piece, int tokenCount, Pointer<Void> _) {
              replyPort.send(<String, dynamic>{
                'type': 'token',
                'piece': Win32Heap.fromNativeUtf8(piece),
                'tokenCount': tokenCount,
              });
            },
          );
          final onPrefillCb = NativeCallable<PaiosOnPrefillNative>.isolateLocal(
            (int done, int total, Pointer<Void> _) {
              replyPort.send(<String, dynamic>{
                'type': 'prefill',
                'done': done,
                'total': total,
              });
            },
          );
          final onDoneCb = NativeCallable<PaiosOnDoneNative>.isolateLocal(
            (
              Pointer<Uint8> finishReason,
              int totalTokens,
              int ttftMs,
              double decodeTps,
              Pointer<Void> _,
            ) {
              replyPort.send(<String, dynamic>{
                'type': 'done',
                'finishReason': Win32Heap.fromNativeUtf8(finishReason),
                'totalTokens': totalTokens,
                'ttftMs': ttftMs,
                'decodeTps': decodeTps,
              });
            },
          );
          final onErrorCb = NativeCallable<PaiosOnErrorNative>.isolateLocal(
            (Pointer<Uint8> errMsg, Pointer<Void> _) {
              replyPort.send(<String, dynamic>{
                'type': 'error',
                'message': Win32Heap.fromNativeUtf8(errMsg),
              });
            },
          );

          try {
            b.generateStream(
              promptPtr,
              maxTokens,
              temperature,
              topP,
              topK,
              stopPtr,
              nKeep,
              seqId,
              grammarPtr,
              imagePathPtr,
              onTokenCb.nativeFunction,
              onPrefillCb.nativeFunction,
              onDoneCb.nativeFunction,
              onErrorCb.nativeFunction,
              Pointer<Void>.fromAddress(0),
            );
          } finally {
            onTokenCb.close();
            onPrefillCb.close();
            onDoneCb.close();
            onErrorCb.close();
            Win32Heap.free(promptPtr);
            Win32Heap.free(stopPtr);
            Win32Heap.free(grammarPtr);
            Win32Heap.free(imagePathPtr);
            replyPort.send(<String, dynamic>{'type': 'end'});
          }
          break;

        default:
          replyPort.send(<String, dynamic>{
            'ok': false,
            'error': 'Unknown worker command: $cmd',
          });
      }
    } catch (e) {
      if (cmd == 'generateStream') {
        replyPort.send(<String, dynamic>{
          'type': 'error',
          'message': e.toString(),
        });
        replyPort.send(<String, dynamic>{'type': 'end'});
      } else {
        replyPort.send(<String, dynamic>{
          'ok': false,
          'error': e.toString(),
        });
      }
    }
  });
}
