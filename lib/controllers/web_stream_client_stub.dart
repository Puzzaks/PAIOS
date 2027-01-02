import 'dart:async';
import 'dart:convert';

import 'package:http/http.dart' as http;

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

/// Opens a streaming HTTP request using `package:http` (VM/IO fallback).
Future<StreamHttpResponse> openStreamingRequest({
  required String method,
  required String url,
  required Map<String, String> headers,
  String? body,
}) async {
  final client = http.Client();
  try {
    final request = http.Request(method, Uri.parse(url));
    request.headers.addAll(headers);
    if (body != null) {
      request.body = body;
    }

    final response = await client.send(request);
    bool closed = false;
    void closeClient() {
      if (closed) return;
      closed = true;
      try {
        client.close();
      } catch (_) {}
    }

    final controller = StreamController<String>();
    final sub = utf8.decoder.bind(response.stream).listen(
      controller.add,
      onError: (Object error, StackTrace stackTrace) {
        if (!controller.isClosed) {
          controller.addError(error, stackTrace);
        }
      },
      onDone: () {
        closeClient();
        if (!controller.isClosed) {
          controller.close();
        }
      },
      cancelOnError: false,
    );

    controller.onCancel = () async {
      await sub.cancel();
      closeClient();
    };

    return StreamHttpResponse(
      statusCode: response.statusCode,
      textStream: controller.stream,
      abort: () {
        closeClient();
        if (!controller.isClosed) {
          unawaited(controller.close());
        }
      },
    );
  } catch (_) {
    client.close();
    rethrow;
  }
}
