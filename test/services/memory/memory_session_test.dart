import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:ai_chat/models/chat_event.dart';
import 'package:ai_chat/repositories/app_settings_repository.dart';
import 'package:ai_chat/services/file_tools/file_tool_budget_service.dart';
import 'package:ai_chat/services/file_tools/file_tool_discovery_service.dart';
import 'package:ai_chat/services/file_tools/file_tool_host_adapters.dart';
import 'package:ai_chat/services/file_tools/file_tool_path_policy.dart';
import 'package:ai_chat/services/file_tools/file_tool_read_formatter.dart';
import 'package:ai_chat/services/file_tools/file_tool_root_service.dart';
import 'package:ai_chat/services/file_tools/file_tool_session_guard.dart';
import 'package:ai_chat/services/file_tools/file_tool_write_service.dart';
import 'package:ai_chat/services/memory/memory_session.dart';
import 'package:ai_chat/services/memory/memory_store.dart';
import 'package:ai_chat/services/prompt/user_context_message_builder.dart';
import 'package:ai_chat/models/prompt/runtime_user_context_snapshot.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  late Directory temp;
  late FileToolRootService root;
  late MemoryStore store;
  late bool recall;
  late bool save;
  late List<String> requests;
  late List<String> replies;

  setUp(() async {
    temp = await Directory.systemTemp.createTemp('memory-test-');
    root = FileToolRootService(rootDirectory: temp);
    final guard = FileToolSessionGuard();
    final policy = FileToolPathPolicy(rootService: root);
    store = MemoryStore(FileToolHostAdapters(
      rootService: root,
      sessionGuard: guard,
      pathPolicy: policy,
      budgetService: const FileToolBudgetService(),
      readFormatter: const FileToolReadFormatter(),
      discoveryService:
          FileToolDiscoveryService(rootService: root, pathPolicy: policy),
      writeService:
          FileToolWriteService(rootService: root, sessionGuard: guard),
    ));
    save = true;
    recall = true;
    requests = [];
    replies = [];
  });
  tearDown(() => temp.delete(recursive: true));

  MemorySession start({MemoryDecision? decide}) => MemorySession(
        store: store,
        canRecall: () async => recall,
        canSave: () async => save,
        decide: decide ??
            (prompt, input) async {
              requests.add(input);
              return replies.removeAt(0);
            },
      );

  ChatEvent event(String content,
          {ChatEventType type = ChatEventType.userMessage,
          Map<String, dynamic>? data}) =>
      ChatEvent(
          turnId: 8,
          groupId: 9,
          sequence: 1,
          eventType: type,
          content: content,
          payloadJson: data);

  Future<void> seed() =>
      store.save(name: '口味', description: '餐食偏好', type: 'user', text: '少放盐');

  test('both choices are independent and default to off across launches',
      () async {
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    final repository = AppSettingsRepository(prefs);
    expect(repository.useSavedMemory, isFalse);
    expect(repository.saveMemoryAutomatically, isFalse);
    await repository.saveMemoryAccess(recall: true);
    expect(AppSettingsRepository(prefs).useSavedMemory, isTrue);
    expect(repository.saveMemoryAutomatically, isFalse);
    await repository.saveMemoryAccess(save: true, recall: false);
    expect(repository.useSavedMemory, isFalse);
    expect(AppSettingsRepository(prefs).saveMemoryAutomatically, isTrue);
  });

  test('forms exactly once after completion, from visible user text only',
      () async {
    replies.add(
        '{"id":null,"name":"排版","description":"文档格式","type":"feedback","text":"用公制单位"}');
    final session = start();
    final transcript = [
      event('Use metric units.'),
      event('runtime', data: {'userMessageKind': 'systemReminder'}),
      event('private tool output', type: ChatEventType.toolResult),
      event('reasoning', type: ChatEventType.assistantReasoningDelta),
    ];
    expect(await session.runtimeContext(transcript), isEmpty);
    expect(requests, isEmpty);
    await Future.wait([session.complete(), session.complete()]);
    expect(jsonDecode(requests.single)['messages'], ['Use metric units.']);
    expect((await store.list()).single.text, '用公制单位');
    final index = await root.resolveFile('memories/MEMORY.md').readAsString();
    expect(index, contains('[排版]'));
    expect(index, isNot(contains('用公制单位')));
  });

  test('recall is bounded, deduplicated and exists only in runtime context',
      () async {
    await seed();
    save = false;
    replies.add('{"ignore":false,"ids":[0,0,99,"bad"]}');
    final session = start();
    final user = event('晚餐吃什么？');
    final recalled = await session.runtimeContext([user]);
    expect(recalled, contains('少放盐'));
    final extra = event('secret', type: ChatEventType.toolResult);
    expect(await session.runtimeContext([user, extra]), recalled);
    await session.complete();
    expect(requests.single, isNot(contains('少放盐')));
    final context = const UserContextMessageBuilder().buildMessages(
      snapshot: const RuntimeUserContextSnapshot(
          currentDateText: 'today', agentsMdText: ''),
      memory: recalled,
    );
    expect(context.single.text, contains('少放盐'));
    expect(user.content, '晚餐吃什么？');
  });

  test('ignore decision blocks both lookup and automatic updates', () async {
    await seed();
    replies.add('{"ignore":true,"ids":[0]}');
    final session = start();
    expect(await session.runtimeContext([event('请用全新的视角讨论')]), isEmpty);
    await session.complete();
    expect(requests, hasLength(1));
    expect((await store.list()).single.text, '少放盐');
  });

  test('manual file actions, attachments and oversized turns are excluded',
      () async {
    await seed();
    for (final excluded in [
      event('explicit write', type: ChatEventType.assistantToolCall, data: {
        'arguments': {'file_path': '/memories/demo.md'}
      }),
      event('changed', type: ChatEventType.toolResult, data: {
        'data': {'filePath': '/memories/test.md'}
      }),
      event('a doc', data: {
        'attachments': [
          {'path': 'doc'}
        ]
      }),
      event('x' * 2450),
    ]) {
      final session = start();
      expect(
          await session.runtimeContext([event('visible'), excluded]), isEmpty);
      await session.complete();
    }
    expect(requests, isEmpty);
  });

  test('corrections update the original file and manual deletion wins a race',
      () async {
    await seed();
    recall = false;
    final original = (await store.list()).single;
    replies.add(
        '{"id":0,"name":"口味","description":"烹饪","type":"user","text":"可以正常放盐"}');
    final session = start();
    await session.runtimeContext([event('可以正常放盐')]);
    await session.complete();
    final updated = (await store.list()).single;
    expect(updated.path, original.path);
    expect(updated.text, '可以正常放盐');
    await store.delete(updated);
    await expectLater(
        store.save(
            original: updated,
            name: '口味',
            description: '烹饪',
            type: 'user',
            text: '迟到的修改'),
        throwsStateError);
    expect(await store.list(), isEmpty);
    expect(await root.resolveFile('memories/MEMORY.md').exists(), isTrue);
    expect(
        await root.resolveFile('memories/${updated.path}').exists(), isFalse);
  });

  test('switching off during extraction discards the pending result', () async {
    final began = Completer<void>();
    final reply = Completer<String>();
    final session = start(decide: (instruction, data) {
      began.complete();
      return reply.future;
    });
    await session.runtimeContext([event('I usually prefer concise answers')]);
    final pending = session.complete();
    await began.future;
    save = false;
    reply.complete(
        '{"id":null,"name":"回复","description":"格式","type":"user","text":"简短"}');
    await pending;
    expect(await store.list(), isEmpty);
  });

  test('bad targets, malformed extraction and side failures are nonfatal',
      () async {
    recall = false;
    for (final response in [
      '{}',
      'not json',
      '{"id":42}',
      '{"id":"../escape.md"}',
      '{"id":null,"name":"bad","type":"unknown","description":"desc","text":"bad"}'
    ]) {
      replies.add(response);
      final session = start();
      await session.runtimeContext([event('user message')]);
      await session.complete();
    }
    final session = start(decide: (a, b) async => throw StateError('timeout'));
    await session.runtimeContext([event('user message')]);
    await session.complete();
    expect(await store.list(), isEmpty);
  });

  test('the memory index cannot read a workspace file or a symlink', () async {
    await seed();
    final topic = (await store.list()).single;
    final file = root.resolveFile('memories/${topic.path}');
    await file.copy(root.resolveHostPath('outside.md'));
    await Link(root.resolveHostPath('memories/link.md')).create(file.path);
    await root.resolveFile('memories/MEMORY.md').writeAsString(
        '- [a](../outside.md)\n- [b](link.md)\n- [c](MEMORY.md)');
    expect(await store.list(), isEmpty);
  });
}
