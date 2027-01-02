import 'dart:async';
import 'dart:js_interop';
import 'dart:js_interop_unsafe';
import 'dart:typed_data';

/// Opens a hidden `<input type="file" accept="image/*">` dialog in the browser
/// and resolves with the selected image bytes and filename, or `null` if cancelled.
Future<({Uint8List bytes, String name})?> pickWebImage() {
  final document = globalContext.getProperty<JSObject?>('document'.toJS);
  if (document == null) {
    return Future<({Uint8List bytes, String name})?>.value(null);
  }

  final window =
      globalContext.getProperty<JSObject?>('window'.toJS) ?? globalContext;
  final input =
      document.callMethod<JSObject>('createElement'.toJS, 'input'.toJS);
  input.setProperty('type'.toJS, 'file'.toJS);
  input.setProperty('accept'.toJS, 'image/*'.toJS);

  final style = input.getProperty<JSObject?>('style'.toJS);
  style?.setProperty('display'.toJS, 'none'.toJS);

  final body = document.getProperty<JSObject?>('body'.toJS);
  body?.callMethod<JSAny?>('appendChild'.toJS, input);

  final completer = Completer<({Uint8List bytes, String name})?>();
  bool settled = false;
  Timer? focusTimer;

  late final JSFunction onChangeJs;
  late final JSFunction onCancelJs;
  late final JSFunction onFocusJs;

  void cleanup() {
    focusTimer?.cancel();
    focusTimer = null;
    try {
      input.callMethod<JSAny?>(
        'removeEventListener'.toJS,
        'change'.toJS,
        onChangeJs,
      );
    } catch (_) {}
    try {
      input.callMethod<JSAny?>(
        'removeEventListener'.toJS,
        'cancel'.toJS,
        onCancelJs,
      );
    } catch (_) {}
    try {
      window.callMethod<JSAny?>(
        'removeEventListener'.toJS,
        'focus'.toJS,
        onFocusJs,
      );
    } catch (_) {}
    try {
      input.callMethod<JSAny?>('remove'.toJS);
    } catch (_) {}
  }

  void completeNull() {
    if (settled) return;
    settled = true;
    cleanup();
    if (!completer.isCompleted) {
      completer.complete(null);
    }
  }

  Future<void> readSelectedFile() async {
    try {
      final files = input.getProperty<JSObject?>('files'.toJS);
      final length =
          files?.getProperty<JSNumber?>('length'.toJS)?.toDartInt ?? 0;
      if (files == null || length <= 0) {
        if (!completer.isCompleted) {
          completer.complete(null);
        }
        return;
      }

      final file = files.callMethod<JSObject?>('item'.toJS, 0.toJS) ??
          files.getProperty<JSObject?>('0'.toJS);
      if (file == null) {
        if (!completer.isCompleted) {
          completer.complete(null);
        }
        return;
      }

      final rawName = file.getProperty<JSString?>('name'.toJS)?.toDart ?? '';
      final fileName = rawName.trim().isNotEmpty ? rawName.trim() : 'image.jpg';

      final bufferPromise =
          file.callMethod<JSPromise<JSArrayBuffer>>('arrayBuffer'.toJS);
      final jsBuffer = await bufferPromise.toDart;
      final bytes = jsBuffer.toDart.asUint8List();

      if (!completer.isCompleted) {
        completer.complete(
          bytes.isEmpty ? null : (bytes: bytes, name: fileName),
        );
      }
    } catch (_) {
      if (!completer.isCompleted) {
        completer.complete(null);
      }
    }
  }

  onChangeJs = ((JSAny? _) {
    if (settled) return;
    settled = true;
    cleanup();
    unawaited(readSelectedFile());
  }).toJS;

  onCancelJs = ((JSAny? _) {
    completeNull();
  }).toJS;

  onFocusJs = ((JSAny? _) {
    if (settled) return;
    focusTimer?.cancel();
    focusTimer = Timer(const Duration(milliseconds: 500), () {
      if (settled) return;
      final files = input.getProperty<JSObject?>('files'.toJS);
      final length =
          files?.getProperty<JSNumber?>('length'.toJS)?.toDartInt ?? 0;
      if (length > 0) {
        settled = true;
        cleanup();
        unawaited(readSelectedFile());
      } else {
        completeNull();
      }
    });
  }).toJS;

  input.callMethod<JSAny?>(
    'addEventListener'.toJS,
    'change'.toJS,
    onChangeJs,
  );
  input.callMethod<JSAny?>(
    'addEventListener'.toJS,
    'cancel'.toJS,
    onCancelJs,
  );
  window.callMethod<JSAny?>(
    'addEventListener'.toJS,
    'focus'.toJS,
    onFocusJs,
  );

  try {
    input.callMethod<JSAny?>('click'.toJS);
  } catch (_) {
    completeNull();
  }

  return completer.future;
}
