import 'dart:typed_data';

import 'web_image_picker_stub.dart'
    if (dart.library.js_interop) 'web_image_picker_web.dart' as impl;

/// Raw image payload captured from a browser drag-and-drop or clipboard paste event.
class PickedWebImage {
  final Uint8List bytes;
  final String name;
  final String mimeType;

  const PickedWebImage({
    required this.bytes,
    required this.name,
    this.mimeType = 'image/png',
  });
}

/// Disposable registration handle that detaches browser drag/drop and paste listeners.
class WebImageDropHandle {
  final void Function()? _onDispose;
  bool _disposed = false;

  WebImageDropHandle([this._onDispose]);

  void dispose() {
    if (_disposed) return;
    _disposed = true;
    _onDispose?.call();
  }
}

/// Registers global browser image drop and paste listeners (no-op on non-web targets).
WebImageDropHandle registerWebImageDropAndPaste({
  required void Function(PickedWebImage image) onImage,
  void Function(bool isDragging)? onDragStateChanged,
}) {
  return impl.registerWebImageDropAndPasteImpl(
    onImage: onImage,
    onDragStateChanged: onDragStateChanged,
  );
}
