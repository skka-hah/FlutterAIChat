import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:photo_manager/photo_manager.dart';

import '../../models/chat/chat_attachment.dart';
import '../conversation_file_save.dart';
import '../default_tool_adapters.dart';
import 'chat_attachment_host_file_resolver.dart';
import 'chat_attachment_image_source.dart';

const MethodChannel _hostToolsChannel = MethodChannel('ai_chat/host_tools');

typedef AttachmentHostIntentLauncher = Future<HostIntentResult> Function(
  HostIntentRequest request,
);

class AttachmentGallerySaveResult {
  const AttachmentGallerySaveResult({
    required this.isSuccess,
    required this.message,
    this.errorCode,
  });

  final bool isSuccess;
  final String message;
  final String? errorCode;
}

/// Writes one user-selected image without requesting photo-library read access.
class ChatAttachmentGallerySaveService {
  ChatAttachmentGallerySaveService({
    required ChatAttachmentHostFileResolver hostFileResolver,
    AttachmentHostIntentLauncher? launchIntent,
    TargetPlatform? platformOverride,
  })  : _hostFileResolver = hostFileResolver,
        _launchIntent = launchIntent ?? _defaultGalleryHostIntentLauncher,
        _platformOverride = platformOverride;

  final ChatAttachmentHostFileResolver _hostFileResolver;
  final AttachmentHostIntentLauncher _launchIntent;
  final TargetPlatform? _platformOverride;

  Future<AttachmentGallerySaveResult> saveToGallery(
    ChatAttachment attachment,
  ) async {
    final platform = _platformOverride ?? defaultTargetPlatform;
    if (kIsWeb ||
        (platform != TargetPlatform.android &&
            platform != TargetPlatform.iOS)) {
      return const AttachmentGallerySaveResult(
        isSuccess: false,
        message: '当前平台暂不支持保存到系统相册',
        errorCode: 'unsupported_platform',
      );
    }

    final source = ChatAttachmentImageSource(attachment, _hostFileResolver);
    final sourceFile = source.file;
    final imageBytes = source.bytes;
    if (imageBytes == null &&
        (sourceFile == null || !await sourceFile.exists())) {
      return const AttachmentGallerySaveResult(
        isSuccess: false,
        message: '图片文件不存在，无法保存到系统相册',
        errorCode: 'missing_file',
      );
    }
    if (platform == TargetPlatform.iOS) {
      try {
        final bytes = imageBytes ?? await sourceFile!.readAsBytes();
        await PhotoManager.editor
            .saveImage(bytes, filename: attachment.fileName);
        return const AttachmentGallerySaveResult(
            isSuccess: true, message: '已保存到系统相册');
      } on Exception {
        return const AttachmentGallerySaveResult(
            isSuccess: false,
            message: '保存失败，请检查照片权限',
            errorCode: 'gallery_save_failed');
      }
    }
    // Android inserts directly into MediaStore without fetching an album or
    // reading back an asset. Exactly one source is sent to the native writer.
    final result = await _launchIntent(
      HostIntentRequest(
        action: 'save_image_to_gallery',
        arguments: {
          if (imageBytes != null)
            'imageBytes': imageBytes
          else
            'sourcePath': sourceFile!.path,
          'fileName': attachment.fileName,
          'mimeType': attachment.mimeType,
        },
      ),
    );

    if (result.status == HostIntentStatus.launched) {
      return const AttachmentGallerySaveResult(
        isSuccess: true,
        message: '已保存到系统相册',
      );
    }

    if (result.status == HostIntentStatus.unavailable) {
      if (result.message == 'pick_destination') {
        try {
          final saved = await saveConversationFile(
            name: attachment.fileName,
            mimeType: attachment.mimeType,
            bytes: imageBytes ?? await sourceFile!.readAsBytes(),
          );
          return AttachmentGallerySaveResult(
            isSuccess: saved,
            message: saved ? '已保存到所选位置' : '已取消保存',
            errorCode: saved ? null : 'cancelled',
          );
        } on Exception {
          return const AttachmentGallerySaveResult(
            isSuccess: false,
            message: '无法保存图片，请重新选择位置',
            errorCode: 'document_save_failed',
          );
        }
      }
      return AttachmentGallerySaveResult(
        isSuccess: false,
        message: '系统相册不可用，保存失败',
        errorCode: result.message ?? 'gallery_unavailable',
      );
    }

    return AttachmentGallerySaveResult(
      isSuccess: false,
      message: '保存到系统相册失败',
      errorCode: result.message ?? 'gallery_save_failed',
    );
  }
}

Future<HostIntentResult> _defaultGalleryHostIntentLauncher(
  HostIntentRequest request,
) async {
  try {
    final response = await _hostToolsChannel.invokeMapMethod<String, dynamic>(
      'launchHostIntent',
      {
        'action': request.action,
        'arguments': request.arguments,
      },
    );
    final rawStatus = response?['status'] as String?;
    final status = HostIntentStatus.values.firstWhere(
      (value) => value.name == rawStatus,
      orElse: () => HostIntentStatus.failed,
    );
    return HostIntentResult(
      status: status,
      message: response?['message'] as String?,
    );
  } catch (_) {
    return const HostIntentResult(
      status: HostIntentStatus.failed,
      message: 'intent_failed',
    );
  }
}
