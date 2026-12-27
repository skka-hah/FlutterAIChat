import 'dart:io';

import 'package:ai_chat/models/chat_group.dart';
import 'package:ai_chat/models/chat_message.dart';
import 'package:ai_chat/models/response/message_content_type.dart';
import 'package:ai_chat/pages/application_page.dart';
import 'package:ai_chat/providers/chat_providers.dart';
import 'package:ai_chat/repositories/app_settings_repository.dart';
import 'package:ai_chat/services/conversation_files.dart';
import 'package:ai_chat/services/file_tools/file_tool_root_service.dart';
import 'package:ai_chat/storage/web_chat_storage.dart';
import 'package:ai_chat/theme/app_theme.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:webview_flutter/webview_flutter.dart';

/// Runs in the actual mobile WebView with synthetic conversation and file data.
void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  testWidgets(
      'sandbox, SDK round trip, reopening, cancellation and draft return',
      (tester) async {
    final temp = await Directory.systemTemp.createTemp('application-runtime-');
    addTearDown(() => temp.delete(recursive: true));
    final root =
        FileToolRootService(rootDirectory: Directory('${temp.path}/agent'));
    const path = '/workspaces/shared/artifacts/notes.html';
    final file = root.resolveFile(path.substring(1));
    await file.parent.create(recursive: true);
    await file.writeAsString(r'''
      <button>带回对话</button><script>
      const ready = (async () => {
        if (!artifact.has('chat')) throw Error('missing draft access');
        for (const name of ['share', 'device', 'shell', 'host', 'dsh']) {
          if (artifact.has(name) || artifact[name]) throw Error('unexpected module');
        }
        let blocked = false;
        try { localStorage.setItem('test','forbidden'); } catch (_) { blocked = true; }
        if (!blocked) throw Error('shared origin');
        const count = (await artifact.storage.get('count') || 0) + 1;
        await artifact.storage.set('count',count);
        return '第' + await artifact.storage.get('count') + '次打开';
      })();
      addEventListener('message', async e => {
        if (e.data === 'submit') await artifact.chat.attach({text:await ready});
      });
      </script>
    ''');
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    final storage = WebChatStorage(prefs);
    final id = await storage
        .insertGroup(ChatGroup(title: '测试', workspaceId: 'shared'));
    await storage.insertMessage(
        ChatMessage(
          text: '',
          role: MessageRole.assistant,
          status: MessageStatus.completed,
          contentType: MessageContentType.toolResult,
          payloadJson: const {
            'toolName': 'create_application',
            'status': 'success',
            'data': {
              'artifactId': 'notes',
              'type': 'html',
              'title': '笔记',
              'sourcePath': path,
              'instanceId': '0123456789abcdef0123456789abcdef',
              // Unsupported declarations in a saved result grant no host access.
              'uses': ['chat', 'device', 'shell', 'host', 'dsh'],
            },
          },
        ),
        id);
    final projection =
        (await loadConversationFiles(storage, id)).single.application!;
    expect(projection.uses, ['chat']);
    final container = ProviderContainer(overrides: [
      databaseProvider.overrideWithValue(storage),
      fileToolRootServiceProvider.overrideWithValue(root),
      appSettingsRepositoryProvider
          .overrideWithValue(AppSettingsRepository(prefs)),
    ]);
    addTearDown(container.dispose);
    container.read(currentGroupProvider.notifier).state =
        await storage.getGroupById(id);
    final draft = container.read(activeComposerDraftProvider);
    draft.text.text = '原草稿';
    draft.document.setPlainText(draft.text.text);
    draft.document.insertCommand('/demo');
    await tester.pumpWidget(UncontrolledProviderScope(
      container: container,
      child: MaterialApp(
          theme: AppTheme.light(),
          home: Scaffold(
              body: Center(
                  child: Builder(
                      builder: (context) => TextButton(
                          onPressed: () => Navigator.push(
                              context,
                              MaterialPageRoute<void>(
                                  builder: (_) =>
                                      ApplicationPage(projection: projection))),
                          child: const Text('打开应用')))))),
    ));
    await tester.pumpAndSettle();
    Future<void> waitFor(Finder finder) async {
      for (int n = 0; n < 130 && finder.evaluate().isEmpty; n++) {
        await tester.pump(const Duration(milliseconds: 100));
        if (find.text('重试').evaluate().isNotEmpty) break;
      }
      expect(finder, findsOneWidget);
      await tester.pumpAndSettle();
    }

    for (int count = 1; count <= 2; count++) {
      expect(WidgetsBinding.instance.lifecycleState, AppLifecycleState.resumed,
          reason: 'The test requires a foreground, unlocked emulator.');
      await tester.tap(find.text('打开应用'));
      await waitFor(find.byTooltip('查看源码'));
      final view = find.byType(WebViewWidget);
      expect(view, findsOneWidget,
          reason: tester
              .widgetList<Text>(find.byType(Text))
              .map((text) => text.data)
              .join(' '));
      await tester.tap(view, warnIfMissed: false);
      final platform = tester.widget<WebViewWidget>(view).platform;
      await platform.params.controller.runJavaScript(
          "document.querySelector('iframe').contentWindow.postMessage('submit','*');");
      await waitFor(find.text('加入草稿'));
      expect(find.text('第$count次打开'), findsOneWidget);
      expect(draft.text.text, '原草稿');
      await tester.tap(find.text(count == 1 ? '取消' : '加入草稿'));
      await tester.pumpAndSettle();
      if (count == 1) {
        expect(draft.text.text, '原草稿');
        await tester.pageBack();
        await tester.pumpAndSettle();
      }
    }
    expect(find.text('打开应用'), findsOneWidget);
    expect(draft.text.text, '原草稿\n第2次打开');
    expect(draft.document.nodes, isNotEmpty);
    expect((await loadConversationFiles(storage, id)), hasLength(1));
  });
}
