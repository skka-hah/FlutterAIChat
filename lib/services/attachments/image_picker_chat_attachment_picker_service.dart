import 'package:image_picker/image_picker.dart';

import '../../models/chat/chat_attachment.dart';

import 'chat_attachment_classifier.dart';
import 'chat_attachment_picker_service.dart';

/// `image_picker` backed implementation for selecting local image files.
class ImagePickerChatAttachmentPickerService implements CameraAttachmentPicker {
  ImagePickerChatAttachmentPickerService({
    ImagePicker? picker,
  }) : _picker = picker ?? ImagePicker();

  final ImagePicker _picker;

  @override
  Future<List<ChatAttachment>> pickImages() async {
    return fromFiles(await _picker.pickMultiImage(requestFullMetadata: false));
  }

  @override
  Future<List<ChatAttachment>> takePhoto() async {
    final photo = await _picker.pickImage(
        source: ImageSource.camera, requestFullMetadata: false);
    if (photo == null) return [];
    return fromFiles([photo]);
  }

  /// Preserve selection order across the system picker and recent photos.
  static Future<List<ChatAttachment>> fromFiles(List<XFile> files) async {
    final attachments = <ChatAttachment>[];
    for (final file in files) {
      final mimeType = _resolveMimeType(file);
      if (!ChatAttachmentClassifier.isSupportedImageMimeType(mimeType)) {
        throw const FormatException('请选择 JPG、PNG 或 WebP 图片');
      }
      attachments.add(ChatAttachment.image(
        localId: _buildLocalId(file),
        fileName: file.name,
        mimeType: mimeType,
        byteSize: await file.length(),
        localPath: file.path,
        status: ChatAttachmentStatus.selected,
      ));
    }
    return attachments;
  }

  static String _buildLocalId(XFile file) {
    return '${DateTime.now().microsecondsSinceEpoch}_${file.name}';
  }

  static String _resolveMimeType(XFile file) {
    final lower = file.name.toLowerCase();
    if (lower.endsWith('.png')) {
      return 'image/png';
    }
    if (lower.endsWith('.webp')) {
      return 'image/webp';
    }
    if (lower.endsWith('.jpg') || lower.endsWith('.jpeg')) {
      return 'image/jpeg';
    }
    return 'application/octet-stream';
  }
}
