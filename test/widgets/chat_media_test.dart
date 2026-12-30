import 'dart:io';

import 'package:ai_chat/models/chat/chat_attachment.dart';
import 'package:ai_chat/models/chat_group.dart';
import 'package:ai_chat/models/context/planner_context_carrier.dart';
import 'package:ai_chat/providers/chat_providers.dart';
import 'package:ai_chat/services/attachments/chat_attachment_host_file_resolver.dart';
import 'package:ai_chat/services/attachments/chat_attachment_storage_service.dart';
import 'package:ai_chat/services/file_tools/file_tool_root_service.dart';
import 'package:ai_chat/theme/app_theme.dart';
import 'package:ai_chat/widgets/chat_attachment_image_preview_dialog.dart';
import 'package:ai_chat/widgets/chat_message_image_attachments.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

ChatAttachment _photo(int i) => ChatAttachment.image(
    localId: 'item-$i',
    fileName: '$i.png',
    mimeType: 'image/png',
    status: ChatAttachmentStatus.ready);

void main() {
  test('switching conversations clears the photo draft', () {
    final scope = ProviderContainer();
    addTearDown(scope.dispose);
    scope.read(composerAttachmentsProvider.notifier).state = [_photo(1)];
    scope.read(currentGroupProvider.notifier).state =
        ChatGroup(id: 1, title: 'Another chat');
    expect(scope.read(composerAttachmentsProvider), isEmpty);
  });
  test(
      'workspace images are materialized in order only for the planner request',
      () async {
    final root = await Directory.systemTemp.createTemp('media-test-');
    addTearDown(() => root.delete(recursive: true));
    final resolver = ChatAttachmentHostFileResolver(
        rootService: FileToolRootService(rootDirectory: root));
    final storage =
        ChatAttachmentStorageService(resolveRootDirectory: () async => root)
            .forWorkspace(() async => 'photobook');
    final items = <ChatAttachment>[];
    for (final index in [2, 1]) {
      final file = await File('${root.path}/$index.png').writeAsBytes([index]);
      items.add(await storage.persistSelectedImage(
          attachment: _photo(index).copyWith(localPath: file.path)));
    }
    final carrier = SyntheticCarrier.user('', attachments: items);
    final request = await resolver.forRequest([carrier]);
    final images = (request.single as SyntheticCarrier).attachments;
    expect(images.map((p) => p.providerFileRefJson?['data_url']),
        ['data:image/png;base64,Ag==', 'data:image/png;base64,AQ==']);
    expect(items.first.localPath, startsWith('/workspaces/photobook/'));
    expect(items.first.providerFileRefJson, isNot(contains('data_url')));
    final nonMedia =
        items.first.copyWith(localPath: '/workspaces/photobook/private.txt');
    final rejected = await resolver.forRequest([
      SyntheticCarrier.user('test', attachments: [nonMedia])
    ]);
    expect((rejected.single as SyntheticCarrier).attachments.single,
        same(nonMedia));
  });
  for (final count in [1, 2, 3, 4, 7]) {
    testWidgets('bounded layout for $count photos at 320dp', (tester) async {
      await tester.pumpWidget(ProviderScope(
          child: MaterialApp(
              theme: AppTheme.dark(),
              home: Scaffold(
                  body: SizedBox(
                      width: 320,
                      child: ChatMessageImageAttachments(
                          attachments: List.generate(count, _photo)))))));
      final tiles = find.byKey(const ValueKey('invalid-image-placeholder'));
      expect(tiles, findsNWidgets(count > 4 ? 4 : count));
      if (count > 4) expect(find.text('+${count - 4}'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  }
  testWidgets('zooming a photo holds both key navigation and swipe dismissal',
      (tester) async {
    await tester.pumpWidget(ProviderScope(
        child: MaterialApp(
            theme: AppTheme.light(),
            home: Scaffold(
                body: ChatMessageImageAttachments(
                    attachments: List.generate(2, _photo))))));
    await tester.tap(
        find.byKey(const ValueKey('chat-message-attachment-preview-item-0')));
    await tester.pumpAndSettle();
    final image = find.byType(InteractiveViewer);
    Future<void> doubleTap() async {
      await tester.tap(image);
      await tester.pump(const Duration(milliseconds: 60));
      await tester.tap(image);
      await tester.pumpAndSettle();
    }

    await doubleTap();
    expect(
        tester
            .widget<InteractiveViewer>(image)
            .transformationController!
            .value
            .getMaxScaleOnAxis(),
        greaterThan(1));
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
    await tester.drag(image, const Offset(0, 160));
    await tester.pumpAndSettle();
    expect(find.text('1 / 2'), findsOneWidget);
    await doubleTap();
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
    await tester.pumpAndSettle();
    expect(find.text('2 / 2'), findsOneWidget);
  });

  testWidgets('fourth tile opens its original, can page to last and swipe down',
      (tester) async {
    await tester.pumpWidget(ProviderScope(
        child: MaterialApp(
            theme: AppTheme.light(),
            home: Scaffold(
                body: ChatMessageImageAttachments(
                    attachments: List.generate(5, _photo))))));
    await tester.tap(find.text('+1'));
    await tester.pumpAndSettle();
    expect(find.text('4 / 5'), findsOneWidget);
    await tester.fling(find.byType(PageView), const Offset(-600, 0), 1000);
    await tester.pumpAndSettle();
    expect(find.text('5 / 5'), findsOneWidget);
    expect(tester.widget<PhotoActions>(find.byType(PhotoActions)).photo.localId,
        'item-4');
    await tester.drag(find.byType(PageView), const Offset(0, 190));
    await tester.pumpAndSettle();
    expect(find.byType(PageView), findsNothing);
    expect(find.text('+1'), findsOneWidget);
  });
}
