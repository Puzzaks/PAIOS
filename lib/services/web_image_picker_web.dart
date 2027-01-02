import 'dart:async';
import 'dart:js_interop';
import 'dart:js_interop_unsafe';

import 'web_image_picker.dart';

/// Attaches `window` paste and drag/drop listeners via `dart:js_interop` to capture
/// pasted or dropped image files as `Uint8List` payloads without intercepting text pastes.
WebImageDropHandle registerWebImageDropAndPasteImpl({
  required void Function(PickedWebImage image) onImage,
  void Function(bool isDragging)? onDragStateChanged,
}) {
  final window =
      globalContext.getProperty<JSObject?>('window'.toJS) ?? globalContext;

  bool disposed = false;
  int dragDepth = 0;

  bool isFileDragEvent(JSObject event) {
    final dataTransfer = event.getProperty<JSObject?>('dataTransfer'.toJS);
    if (dataTransfer == null) return false;
    final types = dataTransfer.getProperty<JSObject?>('types'.toJS);
    if (types == null) return true;
    final length = types.getProperty<JSNumber?>('length'.toJS)?.toDartInt ?? 0;
    if (length <= 0) return false;
    for (int i = 0; i < length; i++) {
      final type = types.getProperty<JSString?>(i.toString().toJS)?.toDart;
      if (type == 'Files') return true;
    }
    return false;
  }

  Future<void> readImageFile(
    JSObject file, {
    required String fallbackName,
    String fallbackMimeType = 'image/png',
  }) async {
    try {
      final rawType =
          file.getProperty<JSString?>('type'.toJS)?.toDart.trim() ?? '';
      final mimeType = rawType.isNotEmpty ? rawType : fallbackMimeType;
      final rawName =
          file.getProperty<JSString?>('name'.toJS)?.toDart.trim() ?? '';
      final name = rawName.isNotEmpty ? rawName : fallbackName;

      final bufferPromise =
          file.callMethod<JSPromise<JSArrayBuffer>>('arrayBuffer'.toJS);
      final jsBuffer = await bufferPromise.toDart;
      final bytes = jsBuffer.toDart.asUint8List();
      if (bytes.isEmpty || disposed) return;

      onImage(
        PickedWebImage(
          bytes: bytes,
          name: name,
          mimeType: mimeType,
        ),
      );
    } catch (_) {}
  }

  final JSFunction onPasteJs = ((JSObject? event) {
    if (disposed || event == null) return;
    final clipboardData = event.getProperty<JSObject?>('clipboardData'.toJS);
    if (clipboardData == null) return;

    JSObject? imageFile;
    String imageType = 'image/png';

    final items = clipboardData.getProperty<JSObject?>('items'.toJS);
    final itemsLen =
        items?.getProperty<JSNumber?>('length'.toJS)?.toDartInt ?? 0;
    for (int i = 0; i < itemsLen; i++) {
      final item = items!.getProperty<JSObject?>(i.toString().toJS);
      if (item == null) continue;
      final type = item
              .getProperty<JSString?>('type'.toJS)
              ?.toDart
              .trim()
              .toLowerCase() ??
          '';
      if (type.startsWith('image/')) {
        final file = item.callMethod<JSObject?>('getAsFile'.toJS);
        if (file != null) {
          imageFile = file;
          imageType = type;
          break;
        }
      }
    }

    if (imageFile == null) {
      final files = clipboardData.getProperty<JSObject?>('files'.toJS);
      final filesLen =
          files?.getProperty<JSNumber?>('length'.toJS)?.toDartInt ?? 0;
      for (int i = 0; i < filesLen; i++) {
        final file = files!.callMethod<JSObject?>('item'.toJS, i.toJS) ??
            files.getProperty<JSObject?>(i.toString().toJS);
        if (file == null) continue;
        final type = file
                .getProperty<JSString?>('type'.toJS)
                ?.toDart
                .trim()
                .toLowerCase() ??
            '';
        if (type.startsWith('image/')) {
          imageFile = file;
          imageType = type;
          break;
        }
      }
    }

    if (imageFile == null) {
      // Do not preventDefault() when pasting non-image content (e.g. text).
      return;
    }

    event.callMethod<JSAny?>('preventDefault'.toJS);
    unawaited(
      readImageFile(
        imageFile,
        fallbackName: 'pasted_image.png',
        fallbackMimeType: imageType,
      ),
    );
  }).toJS;

  final JSFunction onDragEnterJs = ((JSObject? event) {
    if (disposed || event == null || !isFileDragEvent(event)) return;
    dragDepth += 1;
    if (dragDepth == 1) {
      onDragStateChanged?.call(true);
    }
  }).toJS;

  final JSFunction onDragOverJs = ((JSObject? event) {
    if (disposed || event == null || !isFileDragEvent(event)) return;
    event.callMethod<JSAny?>('preventDefault'.toJS);
    final dataTransfer = event.getProperty<JSObject?>('dataTransfer'.toJS);
    dataTransfer?.setProperty('dropEffect'.toJS, 'copy'.toJS);
  }).toJS;

  final JSFunction onDragLeaveJs = ((JSObject? event) {
    if (disposed || event == null || dragDepth <= 0) return;
    dragDepth -= 1;
    if (dragDepth <= 0) {
      dragDepth = 0;
      onDragStateChanged?.call(false);
    }
  }).toJS;

  final JSFunction onDropJs = ((JSObject? event) {
    if (disposed || event == null) return;
    if (dragDepth > 0 || isFileDragEvent(event)) {
      event.callMethod<JSAny?>('preventDefault'.toJS);
    }
    dragDepth = 0;
    onDragStateChanged?.call(false);

    final dataTransfer = event.getProperty<JSObject?>('dataTransfer'.toJS);
    final files = dataTransfer?.getProperty<JSObject?>('files'.toJS);
    final filesLen =
        files?.getProperty<JSNumber?>('length'.toJS)?.toDartInt ?? 0;
    if (files == null || filesLen <= 0) return;

    for (int i = 0; i < filesLen; i++) {
      final file = files.callMethod<JSObject?>('item'.toJS, i.toJS) ??
          files.getProperty<JSObject?>(i.toString().toJS);
      if (file == null) continue;
      final type = file
              .getProperty<JSString?>('type'.toJS)
              ?.toDart
              .trim()
              .toLowerCase() ??
          '';
      if (type.startsWith('image/')) {
        unawaited(
          readImageFile(
            file,
            fallbackName: 'dropped_image.png',
            fallbackMimeType: type,
          ),
        );
        return;
      }
    }
  }).toJS;

  window.callMethod<JSAny?>(
    'addEventListener'.toJS,
    'paste'.toJS,
    onPasteJs,
  );
  window.callMethod<JSAny?>(
    'addEventListener'.toJS,
    'dragenter'.toJS,
    onDragEnterJs,
  );
  window.callMethod<JSAny?>(
    'addEventListener'.toJS,
    'dragover'.toJS,
    onDragOverJs,
  );
  window.callMethod<JSAny?>(
    'addEventListener'.toJS,
    'dragleave'.toJS,
    onDragLeaveJs,
  );
  window.callMethod<JSAny?>(
    'addEventListener'.toJS,
    'drop'.toJS,
    onDropJs,
  );

  return WebImageDropHandle(() {
    disposed = true;
    dragDepth = 0;
    void remove(String eventName, JSFunction listener) {
      try {
        window.callMethod<JSAny?>(
          'removeEventListener'.toJS,
          eventName.toJS,
          listener,
        );
      } catch (_) {}
    }

    remove('paste', onPasteJs);
    remove('dragenter', onDragEnterJs);
    remove('dragover', onDragOverJs);
    remove('dragleave', onDragLeaveJs);
    remove('drop', onDropJs);
  });
}
