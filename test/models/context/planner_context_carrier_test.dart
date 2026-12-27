import 'package:ai_chat/models/chat_turn.dart';
import 'package:ai_chat/models/chat/chat_attachment.dart';
import 'package:ai_chat/models/context/planner_context_carrier.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('SyntheticCarrier', () {
    test('system role 不带 toolCallId', () {
      const c = SyntheticCarrier.system('You are an agent.');
      expect(c.role, SyntheticRole.system);
      expect(c.content, 'You are an agent.');
      expect(c.toolCallId, isNull);
    });

    test('user role 不带 toolCallId', () {
      const c = SyntheticCarrier.user('hi');
      expect(c.role, SyntheticRole.user);
      expect(c.content, 'hi');
      expect(c.toolCallId, isNull);
    });

    test('toolResult 必须带 toolCallId', () {
      const c = SyntheticCarrier.toolResult(
        toolCallId: 'call_1',
        content: 'OK',
      );
      expect(c.role, SyntheticRole.toolResult);
      expect(c.toolCallId, 'call_1');
      expect(c.content, 'OK');
    });

    test('longer payloads consume more budget for each synthetic role', () {
      const text = 'Compare the printed edition with the annotated one.';
      for (final build in <SyntheticCarrier Function(String)>[
        SyntheticCarrier.system,
        SyntheticCarrier.user,
        (value) => SyntheticCarrier.toolResult(toolCallId: 'c', content: value),
      ]) {
        final short = build(text);
        expect(short.estimatedTokens, greaterThan(0));
        expect(build('$text\n${'附上原始摘录。' * 12}').estimatedTokens,
            greaterThan(short.estimatedTokens),
            reason: short.role.name);
      }
    });

    test('user role can carry attachments', () {
      final c = SyntheticCarrier.user(
        '',
        attachments: [
          ChatAttachment.image(
            localId: 'att-1',
            fileName: 'demo.png',
            mimeType: 'image/png',
            status: ChatAttachmentStatus.ready,
          ),
        ],
      );
      expect(c.role, SyntheticRole.user);
      expect(c.attachments, hasLength(1));
      expect(c.attachments.single.localId, 'att-1');
    });
  });

  group('RawAssistantCarrier', () {
    test('保留 apiStyle + rawJson', () {
      const c = RawAssistantCarrier(
        apiStyle: ChatTurnProviderStyle.openaiChatCompletions,
        rawJson: {'role': 'assistant', 'content': 'hi'},
      );
      expect(c.apiStyle, ChatTurnProviderStyle.openaiChatCompletions);
      expect(c.rawJson['content'], 'hi');
    });

    test('raw assistant budget accounts for reasoning beyond visible text', () {
      int estimate({String? reasoning}) => RawAssistantCarrier(
            apiStyle: ChatTurnProviderStyle.openaiChatCompletions,
            rawJson: {
              'role': 'assistant',
              'content': 'The next train departs at noon.',
              if (reasoning != null) 'reasoning_content': reasoning,
            },
          ).estimatedTokens;
      final baseline = estimate();
      expect(baseline, greaterThan(0));
      expect(estimate(reasoning: 'Compare connecting services. ' * 10),
          greaterThan(baseline));
    });
  });
}
