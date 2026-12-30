import 'dart:async';

import 'package:ai_chat/models/chat/assistant_turn_block.dart';
import 'package:ai_chat/models/chat_group.dart';
import 'package:ai_chat/models/chat_message.dart';
import 'package:ai_chat/models/response/message_content_type.dart';
import 'package:ai_chat/pages/application_page.dart';
import 'package:ai_chat/providers/chat_providers.dart';
import 'package:ai_chat/providers/conversation_files_provider.dart';
import 'package:ai_chat/services/application/application_lifecycle.dart';
import 'package:ai_chat/services/chat_block_builder.dart';
import 'package:ai_chat/theme/app_theme.dart';
import 'package:ai_chat/widgets/chat_blocks/final_response_block.dart';
import 'package:ai_chat/widgets/chat_timeline/chat_timeline_item.dart';
import 'package:ai_chat/widgets/chat_timeline/chat_timeline_row.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

const _groupId = 7;
const _turnId = 31;
const _source = '/workspaces/.default/artifacts/utility-splitter.Abc123.html';
const _instance = '11111111111111111111111111111111';
const _applicationLink = 'sandbox:$_source';
const _externalLink = 'https://example.org/article';
const _unavailable = '此链接无法打开。请使用对应的应用卡片或对话文件。';
final _timestamp = DateTime(2026, 12, 30);

ChatMessage _receipt({
  int id = 2,
  int turnId = _turnId,
  String source = _source,
  String instance = _instance,
  String status = 'success',
  String? replaces,
}) =>
    ChatMessage(
      id: id,
      role: MessageRole.assistant,
      text: '',
      timestamp: _timestamp,
      status: MessageStatus.completed,
      contentType: MessageContentType.toolResult,
      payloadJson: {
        'agentTurnId': turnId,
        'toolName': 'create_application',
        'status': status,
        'data': {
          'artifactId': 'utility-splitter',
          'title': '水电分摊',
          'sourcePath': source,
          'instanceId': instance,
          'type': 'html',
          if (replaces != null) 'replacesInstanceId': replaces,
        },
      },
    );

ChatMessage _mutation(String tool, int id) => ChatMessage(
      id: id,
      role: MessageRole.assistant,
      text: '',
      timestamp: _timestamp,
      status: MessageStatus.completed,
      contentType: MessageContentType.toolResult,
      payloadJson: {
        'agentTurnId': _turnId,
        'toolName': tool,
        'status': 'success',
        'data': {'filePath': _source},
      },
    );

Future<ProviderContainer> _mountAnswer(
  WidgetTester tester, {
  required List<ChatMessage> receipts,
  List<ChatMessage>? history,
  ChatGroup? owner,
  Future<ApplicationLifecycle>? pendingLifecycle,
  String destination = _applicationLink,
  bool terminal = true,
}) async {
  final answer = ChatMessage(
    id: 8,
    role: MessageRole.assistant,
    text: '[打开应用]($destination)\n\n[网页来源]($_externalLink)',
    timestamp: _timestamp,
    status: MessageStatus.completed,
    payloadJson: {'agentTurnId': _turnId, 'isFinalAnswer': terminal},
  );
  final container = ProviderContainer(overrides: [
    currentGroupProvider.overrideWith(
      (_) => owner ?? ChatGroup(id: _groupId, title: '账单'),
    ),
    applicationLifecycleProvider(_groupId).overrideWith((_) async {
      if (pendingLifecycle != null) return pendingLifecycle;
      return ApplicationLifecycle.resolve(history ?? receipts, _groupId);
    }),
    fileToolRootServiceProvider.overrideWithValue(null),
  ]);
  addTearDown(container.dispose);
  await tester.pumpWidget(UncontrolledProviderScope(
    container: container,
    child: MaterialApp(
      theme: AppTheme.light(),
      home: Scaffold(
        body: ChatTimelineRow(
          currentGroupId: _groupId,
          blockBuilder: ChatBlockBuilder(),
          onLongPressMessage: (_, __) {},
          item: ChatTimelineItem(
            stableKey: 'final',
            type: ChatTimelineItemType.assistantBlock,
            sourceMessage: answer,
            sourceMessages: [answer],
            turnResults: receipts,
            block: AssistantTurnBlock(
              id: 'final',
              turnId: '7_1',
              type: AssistantTurnBlockType.finalResponse,
              sequence: 1,
              createdAt: _timestamp,
              updatedAt: _timestamp,
              text: answer.text,
              payload: answer.payloadJson,
            ),
          ),
        ),
      ),
    ),
  ));
  await tester.pumpAndSettle();
  return container;
}

List<String> _recordExternalLaunches(WidgetTester tester) {
  const channel = MethodChannel('plugins.flutter.io/url_launcher');
  final messenger = tester.binding.defaultBinaryMessenger;
  final urls = <String>[];
  messenger.setMockMethodCallHandler(channel, (call) async {
    urls.add(call.arguments['url'] as String);
    return true;
  });
  addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
  return urls;
}

Future<void> _tapMarkdownLink(WidgetTester tester, String label) async {
  final link = find.textContaining(label, findRichText: true);
  await tester.tapAt(tester.getTopLeft(link) + const Offset(6, 8));
  await tester.pumpAndSettle();
}

void main() {
  testWidgets('Markdown opens the saved application identity after an edit',
      (tester) async {
    final urls = _recordExternalLaunches(tester);
    final saved = _receipt();
    await _mountAnswer(tester,
        receipts: [saved], history: [saved, _mutation('Edit', 3)]);
    expect(find.byType(ApplicationPage), findsNothing);
    final text =
        tester.widget<FinalResponseBlock>(find.byType(FinalResponseBlock)).text;
    expect(text, contains('[打开应用]($_applicationLink)'));

    await _tapMarkdownLink(tester, '打开应用');
    final app = tester.widget<ApplicationPage>(find.byType(ApplicationPage));
    expect(app.projection.groupId, _groupId);
    expect(app.projection.instanceId, _instance);
    expect(app.projection.sourcePath, _source);
    expect(app.projection.sourceMessageId, 3);
    expect(urls, isEmpty);

    Navigator.of(tester.element(find.byType(ApplicationPage))).pop();
    await tester.pumpAndSettle();
    await _tapMarkdownLink(tester, '网页来源');
    expect(urls, [_externalLink]);
  });

  void unavailableLink(
    String name, {
    required List<ChatMessage> receipts,
    List<ChatMessage>? history,
    ChatGroup? owner,
    String destination = _applicationLink,
    bool terminal = true,
  }) {
    testWidgets(name, (tester) async {
      final urls = _recordExternalLaunches(tester);
      await _mountAnswer(
        tester,
        receipts: receipts,
        history: history,
        owner: owner,
        destination: destination,
        terminal: terminal,
      );
      await _tapMarkdownLink(tester, '打开应用');
      expect(find.byType(ApplicationPage), findsNothing);
      expect(find.text(_unavailable), findsOneWidget);
      expect(urls, isEmpty);
    });
  }

  unavailableLink('History without the receipt does not open a known path',
      receipts: [], history: [_receipt()]);
  unavailableLink('A receipt from another turn cannot authorize the link',
      receipts: [_receipt(turnId: _turnId + 1)]);
  unavailableLink('A receipt later than the answer does not qualify',
      receipts: [_receipt(id: 9)]);
  unavailableLink('A failed receipt does not qualify',
      receipts: [_receipt(status: 'failure')]);
  unavailableLink('Two eligible receipts for the path are ambiguous',
      receipts: [_receipt(), _receipt(id: 3)]);
  unavailableLink('A noncanonical destination does not resolve as the source',
      receipts: [_receipt()],
      destination: 'sandbox:/workspaces/.default/artifacts/other/../'
          'utility-splitter.Abc123.html');
  unavailableLink('An external session cannot use local application receipts',
      receipts: [_receipt()],
      owner: ChatGroup(
        id: _groupId,
        title: '外部会话',
        backendId: 'dsh',
        backendSessionId: 'session',
      ));
  unavailableLink('An intermediate assistant message cannot open an app',
      receipts: [_receipt()], terminal: false);
  unavailableLink('A deleted application is not reopened from Markdown',
      receipts: [_receipt()], history: [_receipt(), _mutation('Delete', 3)]);
  unavailableLink('An old path does not silently open its replacement',
      receipts: [
        _receipt()
      ],
      history: [
        _receipt(),
        _receipt(
          id: 3,
          source: '/workspaces/.default/artifacts/replacement.Abc124.html',
          instance: '22222222222222222222222222222222',
          replaces: _instance,
        ),
      ]);

  testWidgets('checking the application never queues navigation',
      (tester) async {
    final saved = _receipt();
    final lifecycle = Completer<ApplicationLifecycle>();
    await _mountAnswer(tester,
        receipts: [saved], pendingLifecycle: lifecycle.future);
    await _tapMarkdownLink(tester, '打开应用');
    expect(find.text('正在检查应用状态，请稍后再点一次。'), findsOneWidget);

    lifecycle.complete(ApplicationLifecycle.resolve([saved], _groupId));
    await tester.pumpAndSettle();
    expect(find.byType(ApplicationPage), findsNothing);
    await _tapMarkdownLink(tester, '打开应用');
    expect(find.byType(ApplicationPage), findsOneWidget);
  });

  testWidgets('a link from the previous owner cannot navigate after switching',
      (tester) async {
    final urls = _recordExternalLaunches(tester);
    final container = await _mountAnswer(tester, receipts: [_receipt()]);
    container.read(currentGroupProvider.notifier).state =
        ChatGroup(id: _groupId + 1, title: '新对话');
    await _tapMarkdownLink(tester, '打开应用');
    expect(find.byType(ApplicationPage), findsNothing);
    expect(urls, isEmpty);
  });
}
