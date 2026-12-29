import 'dart:io';
import 'package:flutter/foundation.dart';
import '../../models/chat/chat_attachment.dart';
import 'chat_attachment_host_file_resolver.dart';

/// Resolves persisted workspace images and in-memory provider output consistently.
class ChatAttachmentImageSource {
  ChatAttachmentImageSource(
      ChatAttachment attachment, ChatAttachmentHostFileResolver? resolver) {
    final url = attachment.providerFileRefJson?['data_url'];
    if (url is String && url.startsWith('data:image/')) {
      try {
        final data = UriData.parse(url);
        if (data.isBase64) bytes = data.contentAsBytes();
      } on FormatException {
        // A persisted copy can still be available.
      }
    }
    final path = attachment.localPath;
    if (bytes != null ||
        kIsWeb ||
        path == null ||
        path.isEmpty ||
        path.startsWith('/attachments/')) {
      return;
    }
    try {
      file = resolver?.resolve(path) ??
          (path.startsWith('/workspaces/') ? null : File(path));
    } on ArgumentError {
      return;
    } on Exception {
      // Invalid or deleted workspace attachments use the same placeholder.
    }
  }

  /// Decoded image when no host path is needed.
  Uint8List? bytes;

  /// Native file path, never rendered in a message or sent to the model.
  File? file;
}
