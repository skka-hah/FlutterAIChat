import 'package:ai_chat/models/chat_message.dart';
import 'package:ai_chat/models/prompt/runtime_user_context_snapshot.dart';
import 'package:ai_chat/services/prompt/user_context_message_builder.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('UserContextMessageBuilder', () {
    test('renders snapshot into synthetic user reminder message', () {
      const builder = UserContextMessageBuilder();
      final messages = builder.buildMessages(
        snapshot: const RuntimeUserContextSnapshot(
          currentDateText: "Today's date is 2026-04-24.",
          agentsMdText: 'Project instructions here.',
          additionalSections: [
            '# runtimePlatform\nCurrent runtime platform: Android phone app.'
          ],
        ),
      );
      final message = messages.single;

      expect(message.role, MessageRole.user);
      expect(message.text, contains('<system-reminder>'));
      expect(message.text, contains('# currentDate'));
      expect(message.text, contains('2026-04-24'));
      expect(message.text, contains('# agentsMd'));
      expect(message.text, contains('Project instructions here.'));
      expect(message.text, contains('# runtimePlatform'));
    });

    test('emits skills list reminder as a separate system reminder message',
        () {
      const builder = UserContextMessageBuilder();
      const skills = '可用技能\n- verify: Check formulas.\n- audit: Inspect links.';
      final messages = builder.buildMessages(
        snapshot: const RuntimeUserContextSnapshot(
          currentDateText: "Today's date is 2026-05-09.",
          agentsMdText: '',
          skillsSectionText: skills,
        ),
      );

      final skillMessage = messages.singleWhere((m) => m.text.contains(skills));
      final dateMessage =
          messages.singleWhere((m) => m.text.contains('2026-05-09'));
      expect(skillMessage, isNot(same(dateMessage)));
      expect(dateMessage.text, isNot(contains('Check formulas.')));
      expect(skillMessage.role, MessageRole.user);
      expect(skillMessage.text, startsWith('<system-reminder>'));
      expect(skillMessage.text, endsWith('</system-reminder>'));
    });

    test('omits empty sections from reminder body', () {
      const builder = UserContextMessageBuilder();
      final messages = builder.buildMessages(
        snapshot: const RuntimeUserContextSnapshot(
          currentDateText: "Today's date is 2026-04-24.",
          agentsMdText: '',
        ),
      );
      final message = messages.single;

      expect(message.text, isNot(contains('# agentsMd')));
      expect(message.text, contains('# currentDate'));
    });
  });
}
