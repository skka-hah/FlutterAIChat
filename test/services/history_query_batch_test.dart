import 'package:ai_chat/models/chat_event.dart';
import 'package:ai_chat/models/chat_message.dart';
import 'package:ai_chat/services/tool_executor.dart';
import 'package:ai_chat/services/tool_result_context_projector.dart';
import 'package:ai_chat/storage/chat_storage.dart';
import 'package:ai_chat/tools/core/tool_execution_context.dart';
import 'package:ai_chat/tools/default_tool_runtime_registry.dart';
import 'package:flutter_test/flutter_test.dart';

class _History extends Fake implements ChatStorage {
  final scans = <(int, int?)>[];
  var yielded = 0;

  @override
  Stream<ChatMessage> messagesForSearch(int groupId,
      {int? beforeMessageId}) async* {
    scans.add((groupId, beforeMessageId));
    final texts = [
      'current',
      'Été 2',
      'Été 1',
      '唯一 %_[ ]',
      'Été 0',
      '清单${'🦊' * 500}预算',
    ];
    for (final (index, text) in texts.indexed) {
      final id = 10 - index;
      if (beforeMessageId != null && id >= beforeMessageId) continue;
      yielded++;
      yield ChatMessage(
        id: id,
        text: text,
        timestamp: DateTime(2026),
        role: MessageRole.user,
        status: MessageStatus.completed,
      );
    }
  }
}

void main() {
  late _History store;
  setUp(() => store = _History());
  Future<ToolResult> search(Map<String, dynamic> args) async {
    final handler = buildDefaultToolRuntimeRegistry(
            toolExecutor: ToolExecutor(chatStorage: store))
        .findHandler('search_chat_history')!;
    final input = await handler.normalizeArguments(
        rawArguments: args,
        userMessage: '',
        history: const [],
        now: DateTime(2026));
    expect(input.isValid, isTrue);
    return handler.execute(ToolExecutionContext(
        groupId: 7,
        toolName: handler.definition.name,
        arguments: input.normalizedArguments,
        history: const [],
        now: DateTime(2026),
        currentTurnEvents: [
          ChatEvent(
              groupId: 7,
              turnId: 11,
              sequence: 1,
              eventType: ChatEventType.turnStatus,
              payloadJson: const {'continuedFromMessageId': 10}),
        ]));
  }

  test('one bounded scan attributes rare, shared, literal and missing terms',
      () async {
    final result = await search({
      'queries': [' été ', '唯一', '%_[ ]', 'current'],
      'maxResults': 2,
    });
    expect(store.scans, [(7, 10)]);
    final rows = result.data['matches'] as List;
    expect(rows.map((m) => m['id']), [9, 7]);
    expect(rows.last['queryIndices'], [1, 2]);
    expect(result.data['matchCount'], 2);
    final projection =
        const ToolResultContextProjector().projectToContextText(result)!;
    expect(projection, contains('Q4 [empty] current'));
    expect(projection, contains('[Q2, Q3] 唯一 %_[ ]'));
    expect(projection, contains('id: 7'));
    expect(projection, isNot(contains('id: 10')));
  });

  test('distant matches in one message keep both excerpts and source IDs',
      () async {
    final result = await search({
      'queries': ['清单', '预算', ' 清单 ']
    });
    final rows = result.data['matches'] as List;
    expect(rows.map((m) => m['id']), [5, 5]);
    expect(rows.first['text'], startsWith('清单'));
    expect(rows.last['text'], endsWith('预算'));
    expect(result.data['queryOutcomes'], hasLength(2));
  });

  test('eagerly stops after covering every term, without scanning the tail',
      () async {
    final result = await search({
      'queries': ['été', '2'],
      'maxResults': 1
    });
    expect(store.yielded, 1);
    expect((result.data['matches'] as List).single['queryIndices'], [0, 1]);
  });
}
