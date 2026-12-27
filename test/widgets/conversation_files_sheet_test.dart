import 'dart:async';
import 'dart:io';

import 'package:ai_chat/models/chat/chat_attachment.dart';
import 'package:ai_chat/models/chat_group.dart';
import 'package:ai_chat/models/chat_message.dart';
import 'package:ai_chat/models/response/message_content_type.dart';
import 'package:ai_chat/pages/application_page.dart';
import 'package:ai_chat/providers/chat_providers.dart';
import 'package:ai_chat/providers/conversation_files_provider.dart';
import 'package:ai_chat/repositories/app_settings_repository.dart';
import 'package:ai_chat/services/conversation_files.dart';
import 'package:ai_chat/services/file_tools/file_tool_root_service.dart';
import 'package:ai_chat/storage/web_chat_storage.dart';
import 'package:ai_chat/theme/app_theme.dart';
import 'package:ai_chat/widgets/animations/action_mark.dart';
import 'package:ai_chat/widgets/chat_drawer.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:webview_flutter/webview_flutter.dart';

import '../helpers/fake_webview_platform.dart';

void main() {
  const internal = 'ws_20330223_123def';
  late WebChatStorage storage;
  late ChatGroup group;
  late ProviderContainer container;
  final drawer = GlobalKey<ScaffoldState>();

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    storage = WebChatStorage(await SharedPreferences.getInstance());
    final id = await storage
        .insertGroup(ChatGroup(title: '笔记', workspaceId: internal));
    group = (await storage.getGroupById(id))!;
  });

  Future<void> openDrawer(
    WidgetTester tester, {
    bool dark = false,
    bool reduce = false,
    ChatGroup? selected,
    List<Override> overrides = const [],
  }) async {
    tester.view.physicalSize = const Size(320, 680);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    container = ProviderContainer(overrides: [
      databaseProvider.overrideWithValue(storage),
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
          data: MediaQuery.of(context).copyWith(disableAnimations: reduce),
          child: child!,
        ),
        home: Scaffold(
            key: drawer, drawer: const ChatDrawer(), body: const Text('正文')),
      ),
    ));
    drawer.currentState!.openDrawer();
    await tester.pumpAndSettle();
    expect(find.textContaining(internal), findsNothing);
  }

  testWidgets('opening files keeps the local chat and closes its drawer',
      (tester) async {
    await openDrawer(tester);
    expect(container.exists(conversationFilesProvider(group.id!)), isFalse);
    await tester.tap(find.byTooltip('对话文件'));
    await tester.pumpAndSettle();
    expect(drawer.currentState!.isDrawerOpen, isFalse);
    expect(find.text('这段对话里还没有文件'), findsOneWidget);
    expect(find.textContaining(internal), findsNothing);
    expect(container.read(currentGroupProvider)?.id, group.id);
    expect(container.read(currentGroupProvider)?.workspaceId, internal);
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(find.text('正文'), findsOneWidget);
    expect(container.exists(conversationFilesProvider(group.id!)), isFalse);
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
    await openDrawer(tester, overrides: [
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
    expect(find.text('正文'), findsOneWidget);
    expect(find.text('计时器.html'), findsNothing);
  });

  testWidgets('a draft and an external conversation have no local file menu',
      (tester) async {
    await openDrawer(tester, selected: ChatGroup(title: '草稿'));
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
    await openDrawer(tester, overrides: [
      conversationFilesProvider(group.id!).overrideWith((_) => wait.future),
    ]);
    await tester.tap(find.byTooltip('对话文件'));
    await tester.pump();
    await tester.pump(const Duration(seconds: 2));
    expect(find.text('正在整理文件'), findsOneWidget);
    expect(tester.widget<ActionMark>(find.byType(ActionMark)).running, isTrue);
    wait.complete([]);
    await tester.pumpAndSettle();
    expect(find.byType(ActionMark), findsNothing);
    expect(find.text('这段对话里还没有文件'), findsOneWidget);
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
    await openDrawer(tester, dark: true, reduce: true);
    await tester.tap(find.byTooltip('对话文件'));
    await tester.pumpAndSettle();
    expect(find.textContaining('文字节选'), findsOneWidget);
    expect(find.byTooltip('文件操作'), findsNothing);
    await tester.tap(find.text('参会资料.pdf'));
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
    expect(find.text('会议摘要.md'), findsOneWidget);
    await tester.tap(find.text('会议摘要.md'));
    await tester.pumpAndSettle();
    expect(find.textContaining('无法打开文件'), findsOneWidget);
    expect(find.textContaining(internal), findsNothing);
    expect(find.byType(ActionMark), findsNothing);
    expect(tester.takeException(), isNull);
  });
}
