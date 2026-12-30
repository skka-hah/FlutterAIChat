import 'package:ai_chat/models/chat_message.dart';
import 'package:ai_chat/models/prompt/runtime_user_context_snapshot.dart';
import 'package:ai_chat/services/prompt/user_context_message_builder.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('UserContextMessageBuilder', () {
    test('puts workspace and platform in the prefix and the clock at the tail',
        () {
      const builder = UserContextMessageBuilder();
      const snapshot = RuntimeUserContextSnapshot(
        currentDateText: "Today's date is 2026-04-24.",
        agentsMdText: 'Project instructions here.',
        additionalSections: [
          '# currentWorkspace\nCurrent workspace: .default.',
          '# runtimePlatform\nCurrent runtime platform: Android phone app.',
        ],
      );
      final message = builder.buildPrefixMessages(snapshot: snapshot).single;
      final live = builder.buildLiveReminder(snapshot: snapshot)!;

      expect(message.role, MessageRole.user);
      expect(message.text, contains('<system-reminder>'));
      expect(message.text, isNot(contains('2026-04-24')));
      expect(message.text, contains('# agentsMd'));
      expect(message.text, contains('Project instructions here.'));
      expect(message.text, contains('# currentWorkspace'));
      expect(message.text, contains('# runtimePlatform'));
      expect(live.role, MessageRole.user);
      expect(live.text, contains("# currentDate\nToday's date is 2026-04-24."));
    });

    test('emits skills list reminder as a separate system reminder message',
        () {
      const builder = UserContextMessageBuilder();
      const skills = '可用技能\n- verify: Check formulas.\n- audit: Inspect links.';
      const snapshot = RuntimeUserContextSnapshot(
        currentDateText: "Today's date is 2026-05-09.",
        agentsMdText: '',
        skillsSectionText: skills,
      );
      final messages = builder.buildPrefixMessages(snapshot: snapshot);

      final skillMessage = messages.singleWhere((m) => m.text.contains(skills));
      expect(messages, hasLength(2));
      expect(skillMessage, same(messages.last));
      expect(skillMessage.role, MessageRole.user);
      expect(skillMessage.text, startsWith('<system-reminder>'));
      expect(skillMessage.text, endsWith('</system-reminder>'));
    });

    test('omits empty sections from reminder body', () {
      const builder = UserContextMessageBuilder();
      const snapshot = RuntimeUserContextSnapshot(
        currentDateText: '',
        agentsMdText: '',
      );
      final message = builder.buildPrefixMessages(snapshot: snapshot).single;

      expect(message.text, isNot(contains('# agentsMd')));
      expect(builder.buildLiveReminder(snapshot: snapshot), isNull);
    });
  });
}
