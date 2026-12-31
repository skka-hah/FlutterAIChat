import 'dart:async';
import 'dart:io';

import 'package:ai_chat/models/chat/chat_attachment.dart';
import 'package:ai_chat/models/chat_group.dart';
import 'package:ai_chat/models/chat_message.dart';
import 'package:ai_chat/models/response/message_content_type.dart';
import 'package:ai_chat/pages/application_page.dart';
import 'package:ai_chat/pages/chat_page.dart';
import 'package:ai_chat/providers/chat_providers.dart';
import 'package:ai_chat/providers/conversation_files_provider.dart';
import 'package:ai_chat/repositories/app_settings_repository.dart';
import 'package:ai_chat/services/attachments/chat_attachment_gallery_save_service.dart';
import 'package:ai_chat/services/conversation_files.dart';
import 'package:ai_chat/services/file_tools/file_tool_root_service.dart';
import 'package:ai_chat/storage/web_chat_storage.dart';
import 'package:ai_chat/theme/app_theme.dart';
import 'package:ai_chat/widgets/animations/action_mark.dart';
import 'package:ai_chat/widgets/conversation_files_sheet.dart';
import 'package:ai_chat/widgets/shared/app_bottom_sheet.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:webview_flutter/webview_flutter.dart';

import '../helpers/fake_webview_platform.dart';

class _Gallery extends Fake implements ChatAttachmentGallerySaveService {
  final result = Completer<AttachmentGallerySaveResult>();

  @override
  Future<AttachmentGallerySaveResult> saveToGallery(
          ChatAttachment attachment) =>
      result.future;
}

class _CountingStorage extends WebChatStorage {
  _CountingStorage(super.preferences);
  var fileReads = 0;
  Completer<void>? nextFileRead;

  @override
  Stream<Map<String, dynamic>> historyToolResults(
    int groupId, {
    required Set<String> toolNames,
    Set<String> payloadValues = const {},
    bool includeOpeningMessage = false,
  }) async* {
    if (toolNames.contains('create_visualization') && payloadValues.isEmpty) {
      fileReads++;
      await nextFileRead?.future;
    }
    yield* super.historyToolResults(
      groupId,
      toolNames: toolNames,
      payloadValues: payloadValues,
      includeOpeningMessage: includeOpeningMessage,
    );
  }
}

void main() {
  const internal = 'ws_20330223_123def';
  late _CountingStorage storage;
  late ChatGroup group;
  late ProviderContainer container;

  Finder inFiles(Finder matching) => find.descendant(
      of: find.byType(AppBottomSheetScaffold), matching: matching);

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    storage = _CountingStorage(await SharedPreferences.getInstance());
    final id = await storage
        .insertGroup(ChatGroup(title: '笔记', workspaceId: internal));
    group = (await storage.getGroupById(id))!;
  });

  Future<void> openChat(
    WidgetTester tester, {
    bool dark = false,
    bool reduce = false,
    double scale = 1,
    ChatGroup? selected,
    List<Override> overrides = const [],
  }) async {
    tester.view.physicalSize = const Size(320, 680);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    container = ProviderContainer(overrides: [
      databaseProvider.overrideWithValue(storage),
      sharedPreferencesProvider
          .overrideWithValue(await SharedPreferences.getInstance()),
      ...overrides,
    ]);
    addTearDown(container.dispose);
    container.read(groupsProvider.notifier).setGroups([group]);
    container.read(currentGroupProvider.notifier).state = selected ?? group;
    await tester.pumpWidget(UncontrolledProviderScope(
      container: container,
      child: MaterialApp(
        theme: dark ? AppTheme.dark() : AppTheme.light(),
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(context).copyWith(
              disableAnimations: reduce, textScaler: TextScaler.linear(scale)),
          child: child!,
        ),
        home: const ChatPage(title: 'AI Chat'),
      ),
    ));
    await tester.pumpAndSettle();
    if (selected != null) {
      container.read(currentGroupProvider.notifier).state = selected;
      await tester.pumpAndSettle();
    }
    expect(find.textContaining(internal), findsNothing);
  }

  testWidgets(
      'navigation follows the current conversation files and keeps the drawer closed',
      (tester) async {
    await openChat(tester);
    final files = find.byKey(const ValueKey('header-conversation-files'));
    final newChat = find.byKey(const ValueKey('header-new-chat-button'));
    final model = find.byKey(const ValueKey('chat-top-model-chip'));
    expect(files, findsNothing);
    expect(newChat, findsOneWidget);
    expect(tester.getCenter(model).dx, 160);

    Future<void> persistFileResult(String tool) async {
      final result = ChatMessage(
        text: '',
        role: MessageRole.assistant,
        status: MessageStatus.completed,
        contentType: MessageContentType.toolResult,
        payloadJson: {
          'toolName': tool,
          'status': 'success',
          'data': {'filePath': '/workspaces/$internal/first.md'},
        },
      );
      result.id =
          await tester.runAsync(() => storage.insertMessage(result, group.id!));
      container
          .read(messagesForGroupProvider(group.id).notifier)
          .addMessage(result);
      await tester.pumpAndSettle();
    }

    await persistFileResult('Write');
    expect(tester.getSize(files).shortestSide, greaterThanOrEqualTo(44));
    expect(tester.getCenter(model).dx, 160);
    await tester.tap(files);
    await tester.pumpAndSettle();
    expect(
        tester.state<ScaffoldState>(find.byType(Scaffold).first).isDrawerOpen,
        isFalse);
    expect(inFiles(find.text('first.md')), findsOneWidget);
    expect(find.textContaining(internal), findsNothing);
    expect(container.read(currentGroupProvider)?.id, group.id);
    expect(container.read(currentGroupProvider)?.workspaceId, internal);
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(files, findsOneWidget);
    final emptyId = await tester
        .runAsync(() => storage.insertGroup(ChatGroup(title: '空对话')));
    container.read(currentGroupProvider.notifier).state =
        ChatGroup(id: emptyId, title: '空对话');
    await tester.pumpAndSettle();
    expect(files, findsNothing);
    container.read(currentGroupProvider.notifier).state = group;
    await tester.pumpAndSettle();
    expect(files, findsOneWidget);
    await persistFileResult('Delete');
    expect(files, findsNothing);
  });

  testWidgets(
      'an edited application opens from files with its original identity',
      (tester) async {
    const path = '/workspaces/$internal/artifacts/timer.html';
    const instance = '0123456789abcdef0123456789abcdef';
    for (final payload in [
      {
        'toolName': 'create_application',
        'status': 'success',
        'data': {
          'artifactId': 'timer',
          'title': '计时器',
          'type': 'html',
          'sourcePath': path,
          'instanceId': instance,
          'uses': ['chat'],
        },
      },
      {
        'toolName': 'Edit',
        'status': 'success',
        'data': {'filePath': path},
      },
    ]) {
      await tester.runAsync(() => storage.insertMessage(
            ChatMessage(
              text: '',
              role: MessageRole.assistant,
              status: MessageStatus.completed,
              contentType: MessageContentType.toolResult,
              payloadJson: payload,
            ),
            group.id!,
          ));
    }
    final directory = Directory.systemTemp.createTempSync('app-files-');
    addTearDown(() => directory.deleteSync(recursive: true));
    final root = FileToolRootService(rootDirectory: directory);
    final source = root.resolveFile(path.substring(1));
    source.parent.createSync(recursive: true);
    source.writeAsStringSync('<p>Initial</p>');
    final platform = FakeWebViewPlatform();
    WebViewPlatform.instance = platform;
    final settings =
        AppSettingsRepository(await SharedPreferences.getInstance());
    await openChat(tester, overrides: [
      fileToolRootServiceProvider.overrideWithValue(root),
      appSettingsRepositoryProvider.overrideWithValue(settings),
    ]);
    await tester.tap(find.byTooltip('对话文件'));
    await tester.pumpAndSettle();
    expect(find.textContaining('应用  ·'), findsOneWidget);
    expect(platform.controllers, isEmpty);
    source.writeAsStringSync('<p>Updated timer</p>');
    expect(find.byType(ApplicationPage), findsNothing);
    await tester.tap(find.text('计时器.html'));
    await tester.pump();
    await tester.pump(const Duration(seconds: 1));
    final projection =
        tester.widget<ApplicationPage>(find.byType(ApplicationPage)).projection;
    expect(projection.instanceId, instance);
    expect(projection.groupId, group.id);
    expect(projection.uses, ['chat']);
    expect(projection.source, isNull);
    expect(projection.sourcePath, path);
    // Let real file reads finish between fake UI frames.
    for (var i = 0; i < 100 && platform.controllers.isEmpty; i++) {
      await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 5)));
      await tester.pump();
    }
    final controller = platform.controllers.single;
    expect(controller.onPermissionRequest, isNotNull);
    expect(controller.loadedHtmlStrings.single, contains('Updated timer'));
    expect(controller.loadedHtmlStrings.single, isNot(contains('Initial')));
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(find.byTooltip('对话文件'), findsOneWidget);
    expect(find.text('计时器.html'), findsNothing);
  });

  testWidgets('a draft and an external conversation have no local file menu',
      (tester) async {
    await openChat(tester, selected: ChatGroup(title: '草稿'));
    expect(find.byTooltip('对话文件'), findsNothing);
    container.read(currentGroupProvider.notifier).state =
        ChatGroup(id: 123, title: '远程对话', backendId: 'remote');
    await tester.pumpAndSettle();
    expect(find.byTooltip('对话文件'), findsNothing);
  });

  testWidgets(
      'delayed file discovery has active feedback only until it completes',
      (tester) async {
    final wait = Completer<List<ConversationFile>>();
    await openChat(tester, overrides: [
      conversationFilesProvider(group.id!).overrideWith((_) => wait.future),
    ]);
    expect(find.byTooltip('对话文件'), findsNothing);
    unawaited(showConversationFiles(
        tester.element(find.byType(ChatPage)), group.id!));
    await tester.pump();
    await tester.pump(const Duration(seconds: 2));
    expect(find.text('正在整理文件'), findsOneWidget);
    expect(tester.widget<ActionMark>(find.byType(ActionMark)).running, isTrue);
    wait.complete([]);
    await tester.pumpAndSettle();
    expect(find.byType(ActionMark), findsNothing);
    expect(find.text('这段对话里还没有文件'), findsOneWidget);
    expect(find.byTooltip('对话文件'), findsNothing);
  });

  testWidgets('retry replaces the file error with one live progress mark',
      (tester) async {
    final retry = Completer<List<ConversationFile>>();
    var calls = 0;
    await openChat(tester, overrides: [
      conversationFilesProvider(group.id!).overrideWith((_) async {
        if (++calls == 1) throw StateError('missing');
        return retry.future;
      }),
    ]);
    expect(find.byTooltip('对话文件'), findsNothing);
    unawaited(showConversationFiles(
        tester.element(find.byType(ChatPage)), group.id!));
    await tester.pumpAndSettle();
    await tester.tap(find.text('重试'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 200));
    expect(find.text('重试'), findsNothing);
    expect(find.text('正在整理文件'), findsOneWidget);
    expect(tester.widget<ActionMark>(find.byType(ActionMark)).running, isTrue);
    retry.complete([]);
    await tester.pumpAndSettle();
    expect(find.byType(ActionMark), findsNothing);
    expect(find.text('这段对话里还没有文件'), findsOneWidget);
    expect(calls, 2);
  });

  testWidgets('read-only results leave the sheet alone and reload keeps rows',
      (tester) async {
    Future<void> append(String tool, String file,
        {String status = 'success', bool publish = true}) async {
      final message = ChatMessage(
        role: MessageRole.assistant,
        text: tool,
        status: MessageStatus.completed,
        contentType: MessageContentType.toolResult,
        payloadJson: {
          'toolName': tool,
          'status': status,
          'data': {'filePath': '/workspaces/$internal/$file'},
        },
      );
      await tester.runAsync(() async {
        message.id = await storage.insertMessage(message, group.id!);
      });
      if (publish) {
        container
            .read(messagesForGroupProvider(group.id).notifier)
            .addMessage(message);
      }
    }

    await append('Write', 'first.md', publish: false);
    await openChat(tester);
    await tester.tap(find.byTooltip('对话文件'));
    await tester.pumpAndSettle();
    expect(inFiles(find.text('first.md')), findsOneWidget);
    expect(storage.fileReads, 1);

    await append('Read', 'first.md');
    await append('Write', 'not-written.md', status: 'failure');
    await tester.pumpAndSettle();
    expect(storage.fileReads, 1);

    storage.nextFileRead = Completer<void>();
    await append('Write', 'second.md');
    await tester.pump();
    expect(storage.fileReads, 2);
    expect(inFiles(find.text('first.md')), findsOneWidget);
    expect(find.text('正在整理文件'), findsNothing);
    storage.nextFileRead!.complete();
    await tester.pumpAndSettle();
    expect(inFiles(find.text('second.md')), findsOneWidget);
    expect(inFiles(find.text('not-written.md')), findsNothing);
  });

  testWidgets(
      'missing thumbnails fit and saving reports progress and outcome in the sheet',
      (tester) async {
    final gallery = _Gallery();
    await tester.runAsync(() async {
      final id = await storage.insertMessage(
          ChatMessage(role: MessageRole.user, text: '旧照片'), group.id!);
      await storage.insertMessageAttachments(id, [
        ChatAttachment.image(
            localId: 'missing',
            status: ChatAttachmentStatus.ready,
            fileName: '一张很久以前拍的照片.png',
            mimeType: 'image/png'),
      ]);
    });
    await openChat(tester, scale: 2, dark: true, overrides: [
      chatAttachmentGallerySaveServiceProvider.overrideWithValue(gallery),
    ]);
    await tester.tap(find.byTooltip('对话文件'));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    expect(inFiles(find.byIcon(LucideIcons.imageOff)), findsOneWidget);
    expect(find.bySemanticsLabel(RegExp('图片已失效')), findsWidgets);
    final menu = find.byTooltip('图片操作');
    expect(tester.getSize(menu).shortestSide, greaterThanOrEqualTo(44));
    await tester.tap(menu);
    await tester.pumpAndSettle();
    await tester.tap(find.text('保存到相册'));
    await tester.pump();
    await tester.pump(const Duration(seconds: 1));
    // The popup route's overlay is removed at the end of the transition.
    await tester.pump();
    expect(find.bySemanticsLabel('正在保存图片'), findsOneWidget);
    expect(tester.widget<ActionMark>(find.byType(ActionMark)).running, isTrue);
    expect(find.byType(PageView), findsNothing);
    gallery.result.complete(const AttachmentGallerySaveResult(
        isSuccess: false, message: '图片文件不存在，无法保存到系统相册'));
    await tester.pumpAndSettle();
    expect(find.byType(ActionMark), findsNothing);
    expect(find.byType(SnackBar), findsNothing);
    expect(find.text('图片文件不存在，无法保存到系统相册'), findsOneWidget);
    expect(menu, findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
      'displays only the retained text and safely handles missing output',
      (tester) async {
    await tester.runAsync(() async {
      final id = await storage.insertMessage(
          ChatMessage(role: MessageRole.user, text: '总结'), group.id!);
      await storage.insertMessageAttachments(id, [
        ChatAttachment(
            localId: 'doc',
            kind: ChatAttachmentKind.document,
            source: ChatAttachmentSource.localFile,
            status: ChatAttachmentStatus.ready,
            fileName: '参会资料.pdf',
            mimeType: 'application/pdf',
            providerFileRefJson: const {'text': '第一页内容', 'truncated': true}),
      ]);
    });
    await openChat(tester, dark: true, reduce: true);
    await tester.tap(find.byTooltip('对话文件'));
    await tester.pumpAndSettle();
    expect(find.textContaining('文字节选'), findsOneWidget);
    expect(find.byTooltip('文件操作'), findsNothing);
    await tester.tap(inFiles(find.text('参会资料.pdf')));
    await tester.pumpAndSettle();
    expect(find.text('第一页内容'), findsOneWidget);
    expect(find.text('仅保留发送的文字节选'), findsOneWidget);
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();

    final output = ChatMessage(
        text: '',
        role: MessageRole.assistant,
        status: MessageStatus.completed,
        contentType: MessageContentType.toolResult,
        payloadJson: const {
          'toolName': 'Write',
          'status': 'success',
          'data': {'filePath': '/workspaces/$internal/notes/会议摘要.md'},
        });
    output.id =
        await tester.runAsync(() => storage.insertMessage(output, group.id!));
    container
        .read(messagesForGroupProvider(group.id).notifier)
        .addMessage(output);
    await tester.pumpAndSettle();
    final outputTitle = inFiles(find.text('会议摘要.md'));
    expect(outputTitle, findsOneWidget);
    await tester.tap(outputTitle);
    await tester.pumpAndSettle();
    expect(find.textContaining('无法打开文件'), findsOneWidget);
    expect(find.textContaining(internal), findsNothing);
    expect(inFiles(find.byType(ActionMark)), findsNothing);
    expect(tester.takeException(), isNull);
  });
}
