import 'dart:async';
import 'dart:js_interop';
import 'dart:js_interop_unsafe';

/// Handle to an active streaming HTTP response with UTF-8 text chunks and abort control.
class StreamHttpResponse {
  final int statusCode;
  final Stream<String> textStream;
  final void Function() abort;

  const StreamHttpResponse({
    required this.statusCode,
    required this.textStream,
    required this.abort,
  });
}

/// Opens a streaming HTTP request via the browser `fetch` API and
/// `ReadableStream` + `TextDecoder`, wired to an `AbortController`.
Future<StreamHttpResponse> openStreamingRequest({
  required String method,
  required String url,
  required Map<String, String> headers,
  String? body,
}) async {
  final abortControllerCtor =
      globalContext.getProperty<JSFunction>('AbortController'.toJS);
  final abortController = abortControllerCtor.callAsConstructor<JSObject>();
  final signal = abortController.getProperty<JSAny?>('signal'.toJS);

  final headersObj = JSObject();
  headers.forEach((String key, String value) {
    headersObj.setProperty(key.toJS, value.toJS);
  });

  final init = JSObject();
  init.setProperty('method'.toJS, method.toJS);
  init.setProperty('headers'.toJS, headersObj);
  if (signal != null) {
    init.setProperty('signal'.toJS, signal);
  }
  if (body != null) {
    init.setProperty('body'.toJS, body.toJS);
  }

  final fetchFn = globalContext.getProperty<JSFunction>('fetch'.toJS);
  final responsePromise =
      fetchFn.callAsFunction(null, url.toJS, init) as JSPromise<JSObject>;
  final response = await responsePromise.toDart;

  final statusCode =
      response.getProperty<JSNumber?>('status'.toJS)?.toDartInt ?? 0;
  final responseBody = response.getProperty<JSObject?>('body'.toJS);

  bool aborted = false;
  void doAbort() {
    if (aborted) return;
    aborted = true;
    try {
      abortController.callMethod<JSAny?>('abort'.toJS);
    } catch (_) {}
  }

  if (responseBody == null) {
    return StreamHttpResponse(
      statusCode: statusCode,
      textStream: const Stream<String>.empty(),
      abort: doAbort,
    );
  }

  final reader = responseBody.callMethod<JSObject>('getReader'.toJS);
  final textDecoderCtor =
      globalContext.getProperty<JSFunction>('TextDecoder'.toJS);
  final decoder = textDecoderCtor.callAsConstructor<JSObject>('utf-8'.toJS);
  final decodeOptions = JSObject();
  decodeOptions.setProperty('stream'.toJS, true.toJS);

  void cancelReader() {
    try {
      reader.callMethod<JSAny?>('cancel'.toJS);
    } catch (_) {}
  }

  final controller = StreamController<String>();
  bool pumping = false;

  Future<void> pump() async {
    try {
      while (!aborted && !controller.isClosed) {
        final readPromise =
            reader.callMethod<JSPromise<JSObject>>('read'.toJS);
        final result = await readPromise.toDart;
        if (aborted || controller.isClosed) break;

        final isDone =
            result.getProperty<JSBoolean?>('done'.toJS)?.toDart ?? true;
        if (isDone) {
          try {
            final trailing =
                decoder.callMethod<JSString?>('decode'.toJS)?.toDart ?? '';
            if (trailing.isNotEmpty && !controller.isClosed) {
              controller.add(trailing);
            }
          } catch (_) {}
          break;
        }

        final value = result.getProperty<JSAny?>('value'.toJS);
        if (value != null) {
          final chunk = decoder
                  .callMethod<JSString?>(
                    'decode'.toJS,
                    value,
                    decodeOptions,
                  )
                  ?.toDart ??
              '';
          if (chunk.isNotEmpty && !controller.isClosed) {
            controller.add(chunk);
          }
        }
      }
    } catch (error, stackTrace) {
      if (!aborted && !controller.isClosed) {
        controller.addError(error, stackTrace);
      }
    } finally {
      if (!controller.isClosed) {
        await controller.close();
      }
    }
  }

  controller.onListen = () {
    if (pumping) return;
    pumping = true;
    unawaited(pump());
  };

  controller.onCancel = () {
    doAbort();
    cancelReader();
  };

  return StreamHttpResponse(
    statusCode: statusCode,
    textStream: controller.stream,
    abort: () {
      doAbort();
      cancelReader();
      if (!controller.isClosed) {
        unawaited(controller.close());
      }
    },
  );
}
