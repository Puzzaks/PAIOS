import 'web_image_picker.dart';

WebImageDropHandle registerWebImageDropAndPasteImpl({
  required void Function(PickedWebImage image) onImage,
  void Function(bool isDragging)? onDragStateChanged,
}) {
  return WebImageDropHandle();
}
