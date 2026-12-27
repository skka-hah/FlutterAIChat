import 'dart:io';

import 'package:ai_chat/models/chat/chat_attachment.dart';
import 'package:ai_chat/theme/app_theme.dart';
import 'package:ai_chat/providers/chat_dependency_providers.dart';
import 'package:ai_chat/services/attachments/chat_attachment_gallery_save_service.dart';
import 'package:ai_chat/services/attachments/chat_attachment_host_file_resolver.dart';
import 'package:ai_chat/services/file_tools/file_tool_root_service.dart';
import 'package:ai_chat/widgets/animations/action_mark.dart';
import 'package:ai_chat/widgets/chat_attachment_image_content.dart';
import 'package:ai_chat/widgets/chat_input_attachment_strip.dart';
import 'package:ai_chat/widgets/chat_message_image_attachments.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

void main() {
  const transparentPngDataUrl =
      'data:image/png;base64,iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJ'
      'AAAADUlEQVR42mP8z8BQDwAFgwJ/lXc1PwAAAABJRU5ErkJggg==';

  testWidgets('user message renders compact right-aligned image attachments',
      (tester) async {
    await tester.pumpWidget(
      ProviderScope(
        child: MaterialApp(
          theme: AppTheme.light(),
          home: Scaffold(
            body: ChatMessageImageAttachments(
              attachments: [
                ChatAttachment.image(
                  localId: 'att-1',
                  fileName: 'demo.png',
                  mimeType: 'image/png',
                  status: ChatAttachmentStatus.ready,
                ),
              ],
            ),
          ),
        ),
      ),
    );

    expect(find.byKey(const ValueKey('chat-message-image-attachments')),
        findsOneWidget);
    expect(find.byKey(const ValueKey('invalid-image-placeholder')),
        findsOneWidget);
    expect(find.text('图片已失效'), findsOneWidget);
    expect(find.byType(ImageLoadingMark), findsNothing);
    expect(find.text('demo.png'), findsNothing);

    final align = tester.widget<Align>(
      find.byKey(const ValueKey('chat-message-image-attachments-align')),
    );
    expect(align.alignment, Alignment.centerRight);
  });

  testWidgets('generated image attachments can render inline data urls',
      (tester) async {
    await tester.pumpWidget(
      ProviderScope(
        child: MaterialApp(
          theme: AppTheme.light(),
          home: Scaffold(
            body: ChatMessageImageAttachments(
              alignment: Alignment.centerLeft,
              attachments: [
                ChatAttachment.generatedImage(
                  localId: 'generated-1',
                  fileName: 'generated.png',
                  mimeType: 'image/png',
                  dataUrl: transparentPngDataUrl,
                ),
              ],
            ),
          ),
        ),
      ),
    );

    final align = tester.widget<Align>(
      find.byKey(const ValueKey('chat-message-image-attachments-align')),
    );
    expect(align.alignment, Alignment.centerLeft);
    expect(find.byType(Image), findsOneWidget);
    expect(find.byType(ImageLoadingMark), findsOneWidget);
    expect(tester.widget<ActionMark>(find.byType(ActionMark)).running, isTrue);
    expect(find.byIcon(Icons.image_outlined), findsNothing);
  });

  for (final reduced in [false, true]) {
    testWidgets(
        'keyboard opens and browses a narrow photo gallery (reduce: $reduced)',
        (tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(320, 680);
      addTearDown(tester.view.reset);
      final photos = List.generate(
          2,
          (index) => ChatAttachment.image(
                localId: 'photo-$index',
                fileName: '$index.png',
                mimeType: 'image/png',
                status: ChatAttachmentStatus.ready,
              ));
      await tester.pumpWidget(ProviderScope(
        child: MaterialApp(
          theme: reduced ? AppTheme.dark() : AppTheme.light(),
          builder: (context, child) => MediaQuery(
              data: MediaQuery.of(context).copyWith(
                  disableAnimations: reduced,
                  textScaler: const TextScaler.linear(2)),
              child: child!),
          home:
              Scaffold(body: ChatMessageImageAttachments(attachments: photos)),
        ),
      ));
      Future<void> key(LogicalKeyboardKey key) async {
        await tester.sendKeyEvent(key);
        await tester.pumpAndSettle();
      }

      await key(LogicalKeyboardKey.tab);
      await key(LogicalKeyboardKey.enter);
      expect(find.text('1 / 2'), findsOneWidget);
      for (final name in ['关闭', '图片操作']) {
        expect(tester.getSize(find.byTooltip(name)).shortestSide,
            greaterThanOrEqualTo(44));
      }
      await key(LogicalKeyboardKey.arrowRight);
      expect(find.text('2 / 2'), findsOneWidget);
      await key(LogicalKeyboardKey.arrowRight);
      expect(find.text('2 / 2'), findsOneWidget);
      await key(LogicalKeyboardKey.arrowLeft);
      expect(find.text('1 / 2'), findsOneWidget);
      await tester.tap(find.byTooltip('图片操作'));
      await tester.pumpAndSettle();
      expect(find.text('保存到相册'), findsOneWidget);
      await key(LogicalKeyboardKey.escape);
      expect(find.text('保存到相册'), findsNothing);
      expect(find.text('1 / 2'), findsOneWidget);
      await key(LogicalKeyboardKey.escape);
      expect(find.byType(PageView), findsNothing);
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('image feedback stops on first frame and respects reduced motion',
      (tester) async {
    final photo = ChatAttachment.generatedImage(
      localId: 'full',
      fileName: 'full.png',
      mimeType: 'image/png',
      dataUrl: transparentPngDataUrl,
    );
    await tester.pumpWidget(ProviderScope(
      child: MaterialApp(
        theme: AppTheme.dark(),
        home:
            ChatAttachmentImageContent(attachment: photo, fit: BoxFit.contain),
      ),
    ));
    final frames = tester.widget<Image>(find.byType(Image)).frameBuilder!;
    // Exercise the actual handoff without depending on native decoder timing.
    Widget scene(int? frame, {bool reduceMotion = false}) => MediaQuery(
          data: MediaQueryData(disableAnimations: reduceMotion),
          child: Directionality(
            textDirection: TextDirection.ltr,
            child: Builder(
              builder: (context) =>
                  frames(context, const SizedBox.expand(), frame, false),
            ),
          ),
        );
    await tester.pumpWidget(scene(null));
    expect(find.byType(ImageLoadingMark), findsOneWidget);
    expect(tester.binding.transientCallbackCount, greaterThan(0));
    await tester.pumpWidget(scene(null, reduceMotion: true));
    await tester.pumpAndSettle();
    expect(find.byType(ImageLoadingMark), findsOneWidget);
    expect(tester.binding.transientCallbackCount, 0);
    await tester.pumpWidget(scene(0));
    expect(find.byType(ImageLoadingMark), findsNothing);

    await tester.pumpWidget(ProviderScope(
      child: MaterialApp(
        theme: AppTheme.light(),
        home: Scaffold(
          body: ChatInputAttachmentStrip(
            attachments: [
              photo.copyWith(status: ChatAttachmentStatus.uploading)
            ],
            onRemove: (_) {},
          ),
        ),
      ),
    ));
    // Upload progress replaces decoder feedback, even after the first frame.
    final transfer = find.byType(ActionMark);
    expect(transfer, findsOneWidget);
    expect(tester.widget<ActionMark>(transfer).glyph, ActionGlyph.process);
    expect(tester.widget<ActionMark>(transfer).running, isTrue);
    expect(find.bySemanticsLabel('正在准备图片'), findsOneWidget);
    await tester.pump(const Duration(milliseconds: 200));
    expect(tester.binding.transientCallbackCount, greaterThan(0));
    expect(find.byType(CircularProgressIndicator), findsNothing);
    expect(find.byType(ImageLoadingMark), findsNothing);
  });

  testWidgets('user message attachments support tap to preview',
      (tester) async {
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
            body: ChatMessageImageAttachments(
              attachments: [
                ChatAttachment.image(
                  localId: 'att-1',
                  fileName: 'demo.png',
                  mimeType: 'image/png',
                  status: ChatAttachmentStatus.ready,
                ),
              ],
            ),
          ),
        ),
      ),
    );

    await tester.tap(
        find.byKey(const ValueKey('chat-message-attachment-preview-att-1')));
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

    final heroFinder = find.byType(Hero);
    expect(heroFinder, findsAtLeastNWidgets(2));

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
