import 'dart:io';

import 'package:ai_chat/models/chat/chat_attachment.dart';
import 'package:ai_chat/theme/app_theme.dart';
import 'package:ai_chat/providers/chat_dependency_providers.dart';
import 'package:ai_chat/services/attachments/chat_attachment_gallery_save_service.dart';
import 'package:ai_chat/services/attachments/chat_attachment_host_file_resolver.dart';
import 'package:ai_chat/services/file_tools/file_tool_root_service.dart';
import 'package:ai_chat/widgets/chat_input_attachment_strip.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart' show RenderParagraph;
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

void main() {
  testWidgets('attachment strip shows compact selected image previews',
      (tester) async {
    await tester.pumpWidget(
      ProviderScope(
        child: MaterialApp(
          theme: AppTheme.light(),
          home: Scaffold(
            body: ChatInputAttachmentStrip(
              attachments: [
                ChatAttachment.image(
                  localId: 'att-1',
                  fileName: 'demo.png',
                  mimeType: 'image/png',
                  byteSize: 128,
                  status: ChatAttachmentStatus.selected,
                ),
              ],
              onRemove: (_) {},
            ),
          ),
        ),
      ),
    );

    expect(find.byKey(const ValueKey('chat-input-attachment-strip')),
        findsOneWidget);
    expect(find.text('demo.png'), findsNothing);
    expect(find.byKey(const ValueKey('invalid-image-placeholder')),
        findsOneWidget);
    expect(find.text('图片已失效'), findsOneWidget);
  });

  testWidgets('document warning and remove action fit at double text size',
      (tester) async {
    final document = ChatAttachment(
      localId: 'document',
      kind: ChatAttachmentKind.document,
      source: ChatAttachmentSource.localFile,
      fileName: '旅行计划.md',
      mimeType: 'text/markdown',
      status: ChatAttachmentStatus.ready,
      providerFileRefJson: const {'text': '路线', 'truncated': true},
    );
    ChatAttachment? removed;
    await tester.pumpWidget(MaterialApp(
      theme: AppTheme.dark(),
      home: MediaQuery(
        data: const MediaQueryData(textScaler: TextScaler.linear(2)),
        child: Scaffold(
          body: SizedBox(
            width: 280,
            child: ChatInputAttachmentStrip(
              attachments: [document],
              onRemove: (item) => removed = item,
            ),
          ),
        ),
      ),
    ));
    expect(tester.takeException(), isNull);
    final warning = find.text('仅发送节选');
    expect(tester.renderObject<RenderParagraph>(warning).didExceedMaxLines,
        isFalse);
    final remove = find.byTooltip('移除文档 旅行计划.md');
    expect(tester.getSize(remove).shortestSide, greaterThanOrEqualTo(44));
    expect(tester.getRect(warning).right,
        lessThanOrEqualTo(tester.getRect(remove).left));
    await tester.tap(remove);
    expect(removed, same(document));
  });

  testWidgets('failed photo retry and removal stay distinct beside a document',
      (tester) async {
    final document = ChatAttachment(
      localId: 'doc',
      kind: ChatAttachmentKind.document,
      source: ChatAttachmentSource.localFile,
      fileName: '旅行计划.md',
      mimeType: 'text/markdown',
      status: ChatAttachmentStatus.ready,
    );
    final failed = ChatAttachment.image(
        localId: 'photo',
        fileName: 'photo.png',
        mimeType: 'image/png',
        status: ChatAttachmentStatus.failed);
    ChatAttachment? retried;
    ChatAttachment? removed;
    Future<void> render({required bool retry}) => tester.pumpWidget(MaterialApp(
          theme: AppTheme.dark(),
          home: MediaQuery(
            data: const MediaQueryData(textScaler: TextScaler.linear(2)),
            child: Scaffold(
              body: ChatInputAttachmentStrip(
                attachments: [document, failed],
                onRetry: retry ? (item) => retried = item : null,
                onRemove: (item) => removed = item,
              ),
            ),
          ),
        ));
    await render(retry: true);
    final retry = find.byTooltip('重试第 1 张图片');
    final remove = find.byTooltip('移除第 1 张图片');
    expect(tester.getRect(retry).overlaps(tester.getRect(remove)), isFalse);
    expect(tester.getSize(retry).shortestSide, greaterThanOrEqualTo(44));
    expect(tester.getSize(remove).shortestSide, greaterThanOrEqualTo(44));
    await tester.tap(retry);
    expect(retried, same(failed));
    expect(removed, isNull);
    await render(retry: false);
    expect(retry, findsNothing);
    expect(find.bySemanticsLabel('第 1 张图片处理失败'), findsOneWidget);
    await tester.tap(remove);
    expect(removed, same(failed));
    expect(tester.takeException(), isNull);
  });

  testWidgets('attachment strip supports tap to preview', (tester) async {
    var saveInvoked = false;
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          chatAttachmentGallerySaveServiceProvider.overrideWithValue(
            _FakeGallerySaveService(
              onSave: () {
                saveInvoked = true;
              },
            ),
          ),
        ],
        child: MaterialApp(
          theme: AppTheme.light(),
          home: Scaffold(
            body: ChatInputAttachmentStrip(
              attachments: [
                ChatAttachment.image(
                  localId: 'att-1',
                  fileName: 'demo.png',
                  mimeType: 'image/png',
                  byteSize: 128,
                  status: ChatAttachmentStatus.selected,
                ),
              ],
              onRemove: (_) {},
            ),
          ),
        ),
      ),
    );

    await tester
        .tap(find.byKey(const ValueKey('chat-input-attachment-preview-att-1')));
    await tester.pumpAndSettle();

    expect(find.byKey(const ValueKey('chat-attachment-preview-fallback')),
        findsOneWidget);
    expect(find.text('图片已失效'), findsAtLeastNWidgets(1));
    expect(find.byKey(const ValueKey('chat-attachment-preview-close')),
        findsOneWidget);
    expect(find.text('保存到相册'), findsNothing);
    expect(find.text('分享'), findsNothing);
    await tester.tap(find.byTooltip('图片操作'));
    await tester.pumpAndSettle();
    expect(find.text('分享'), findsOneWidget);
    expect(find.text('生成详情'), findsNothing);

    await tester.tap(find.text('保存到相册'));
    await tester.pumpAndSettle();

    expect(saveInvoked, isTrue);
    expect(find.text('已保存到系统相册'), findsOneWidget);
  });
}

class _FakeGallerySaveService extends ChatAttachmentGallerySaveService {
  _FakeGallerySaveService({
    required VoidCallback onSave,
  })  : _onSave = onSave,
        super(
          hostFileResolver: ChatAttachmentHostFileResolver(
            rootService: FileToolRootService(
              rootDirectory: Directory.systemTemp,
            ),
          ),
        );

  final VoidCallback _onSave;

  @override
  Future<AttachmentGallerySaveResult> saveToGallery(
    ChatAttachment attachment,
  ) async {
    _onSave();
    return const AttachmentGallerySaveResult(
      isSuccess: true,
      message: '已保存到系统相册',
    );
  }
}
