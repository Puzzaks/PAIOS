import 'dart:typed_data';

import 'web_image_picker_stub.dart'
    if (dart.library.js_interop) 'web_image_picker_web.dart' as impl;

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

WebImageDropHandle registerWebImageDropAndPaste({
  required void Function(PickedWebImage image) onImage,
  void Function(bool isDragging)? onDragStateChanged,
}) {
  return impl.registerWebImageDropAndPasteImpl(
    onImage: onImage,
    onDragStateChanged: onDragStateChanged,
  );
}
