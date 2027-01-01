import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:image_picker/image_picker.dart';

import '../../models/chat/chat_attachment.dart';
import 'document_input.dart';
import 'image_picker_chat_attachment_picker_service.dart';

/// Structured payload read from [MobileInput.readWithDraft].
class MobileInputReadResult {
  const MobileInputReadResult({
    this.attachments = const <ChatAttachment>[],
    this.draftTexts = const <String>[],
    this.draftTextTruncated = false,
  });

  final List<ChatAttachment> attachments;
  final List<String> draftTexts;
  final bool draftTextTruncated;

  bool get isEmpty => attachments.isEmpty && draftTexts.isEmpty;
}

/// Local pick, paste and share-in. Only the composer can accept a draft.
/// Incoming data never starts a conversation or sends anything automatically.
class MobileInput {
  static const _channel = MethodChannel('ai_chat/mobile_input');
  static final _documentReadCallbacks = <String, VoidCallback>{};
  static int _documentReadSequence = 0;
  static bool get supported =>
      !kIsWeb &&
      (defaultTargetPlatform == TargetPlatform.iOS ||
          defaultTargetPlatform == TargetPlatform.android);

  /// The Android bridge emits a request-scoped document read start event.
  static bool get reportsDocumentReads =>
      !kIsWeb && defaultTargetPlatform == TargetPlatform.android;

  static void listen(Future<void> Function()? onShare) {
    if (!supported) return;
    _channel.setMethodCallHandler(onShare == null
        ? null
        : (call) async {
            if (call.method == 'incoming') {
              await onShare();
            } else if (call.method == 'documentReadStarted' &&
                call.arguments is String) {
              _documentReadCallbacks.remove(call.arguments)?.call();
            }
          });
  }

  /// Paths issued by our own bridge, never ordinary photo-library paths.
  static final _temporaryImages = <String>{};

  static Future<void> releaseTemporaryImage(ChatAttachment item) async {
    final path = item.localPath;
    if (path == null || !_temporaryImages.remove(path)) return;
    try {
      await File(path).delete();
    } on FileSystemException {
      // OS-owned cache is also reclaimed by the host.
    }
  }

  static Future<bool> get hasShared async =>
      await _channel.invokeMethod<bool>('hasShared') == true;

  /// Reads a selected, pasted or shared item. Android signals when a request
  /// starts handling a document, including after a successful chooser result.
  static Future<List<ChatAttachment>> read(
    String method, {
    ValueChanged<int>? onSkipped,
    VoidCallback? onDocumentReadStarted,
  }) async {
    final result = await readWithDraft(
      method,
      onSkipped: onSkipped,
      onDocumentReadStarted: onDocumentReadStarted,
    );
    return result.attachments;
  }

  /// Reads attachments and optional plain-text draft inflows (for example
  /// Android `ACTION_PROCESS_TEXT` selections) without auto-sending.
  static Future<MobileInputReadResult> readWithDraft(
    String method, {
    ValueChanged<int>? onSkipped,
    VoidCallback? onDocumentReadStarted,
  }) async {
    final String? requestId;
    if (reportsDocumentReads && onDocumentReadStarted != null) {
      requestId = '${++_documentReadSequence}';
      _documentReadCallbacks[requestId] = onDocumentReadStarted;
    } else {
      requestId = null;
    }
    final List<Object?>? items;
    try {
      items = await _channel.invokeListMethod<Object?>(
          method, requestId == null ? null : {'requestId': requestId});
    } finally {
      if (requestId != null) _documentReadCallbacks.remove(requestId);
    }
    if (items == null || items.isEmpty) {
      if (method == 'paste') throw const FormatException('剪贴板中没有可添加的图片或文档');
      return const MobileInputReadResult();
    }
    final selected = <ChatAttachment>[];
    final draftTexts = <String>[];
    var draftTextTruncated = false;
    var skipped = 0;
    for (final value in items) {
      final item = value as Map;
      if (item['skipped'] case final int count) {
        skipped += count;
        continue;
      }
      if (item['draftText'] case final String rawDraft) {
        final normalized = rawDraft.trim();
        if (normalized.isNotEmpty) {
          draftTexts.add(normalized);
          if (item['truncated'] == true) {
            draftTextTruncated = true;
          }
        }
        continue;
      }
      try {
        if (item['imagePath'] case final String path) {
          final images = await ImagePickerChatAttachmentPickerService.fromFiles(
              [XFile(path)]);
          _temporaryImages.add(path);
          selected.addAll(images);
        } else {
          selected.add(await compute(
              DocumentInput.decode, Map<Object?, Object?>.from(item)));
        }
      } on Exception {
        if (items.length == 1) rethrow;
        skipped++;
      }
    }
    if (skipped != 0) {
      if (selected.isEmpty && draftTexts.isEmpty) {
        throw const FormatException('无法读取文件，请检查格式、大小或访问权限');
      }
      onSkipped?.call(skipped);
    }
    return MobileInputReadResult(
      attachments: selected,
      draftTexts: draftTexts,
      draftTextTruncated: draftTextTruncated,
    );
  }
}
