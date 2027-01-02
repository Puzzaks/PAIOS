import 'web_image_picker.dart';

/// Non-web no-op implementation of `registerWebImageDropAndPaste`.
WebImageDropHandle registerWebImageDropAndPasteImpl({
  required void Function(PickedWebImage image) onImage,
  void Function(bool isDragging)? onDragStateChanged,
}) {
  return WebImageDropHandle();
}
