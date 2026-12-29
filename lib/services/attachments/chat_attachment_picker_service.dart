import '../../models/chat/chat_attachment.dart';

/// Abstraction over platform image picking so widgets stay testable.
abstract class ChatAttachmentPickerService {
  Future<List<ChatAttachment>> pickImages();
}

/// Additional sources supported by native photo pickers.
abstract interface class CameraAttachmentPicker
    implements ChatAttachmentPickerService {
  /// Returns an empty list when the camera was dismissed.
  Future<List<ChatAttachment>> takePhoto();
}
