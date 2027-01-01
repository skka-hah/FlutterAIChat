import 'package:ai_chat/tools/core/tool_argument_log.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('toolArgumentsForLog', () {
    test('redacts Write content while keeping path and length', () {
      const secret = 'API_KEY=super-secret-value';
      final log = toolArgumentsForLog('Write', {
        'file_path': '/workspaces/ws1/config.env',
        'content': secret,
      });

      expect(log, contains('file_path=/workspaces/ws1/config.env'));
      expect(log, contains('contentChars=${secret.length}'));
      expect(log, isNot(contains(secret)));
    });

    test('redacts Edit old_string and new_string bodies', () {
      const oldSecret = 'old-password-123';
      const newSecret = 'new-password-456';
      final log = toolArgumentsForLog('Edit', {
        'file_path': '/workspaces/ws1/auth.dart',
        'old_string': oldSecret,
        'new_string': newSecret,
        'replace_all': true,
      });

      expect(log, contains('file_path=/workspaces/ws1/auth.dart'));
      expect(log, contains('oldChars=${oldSecret.length}'));
      expect(log, contains('newChars=${newSecret.length}'));
      expect(log, contains('replace_all=true'));
      expect(log, isNot(contains(oldSecret)));
      expect(log, isNot(contains(newSecret)));
    });

    test('redacts phone_type text and phone_run step bodies', () {
      const typedSecret = 'one-time-code-849201';
      final typeLog = toolArgumentsForLog('phone_type', {
        'text': typedSecret,
        'submit': true,
      });
      expect(typeLog, contains('textChars=${typedSecret.length}'));
      expect(typeLog, contains('submit=true'));
      expect(typeLog, isNot(contains(typedSecret)));

      final runLog = toolArgumentsForLog('phone_run', {
        'steps': [
          {'action': 'tap', 'on': {'text': 'Password'}},
          {'action': 'type', 'text': typedSecret},
        ],
      });
      expect(runLog, 'phone_run(stepCount=2)');
      expect(runLog, isNot(contains(typedSecret)));
    });

    test('redacts all argument values for mcp__* tools', () {
      const secretToken = 'ghp_very_secret_token';
      final log = toolArgumentsForLog('mcp__github__create_issue', {
        'token': secretToken,
        'body': 'confidential details',
        'repo': 'internal/app',
      });

      expect(
        log,
        'mcp__github__create_issue(redactedKeys=[body, repo, token])',
      );
      expect(log, isNot(contains(secretToken)));
      expect(log, isNot(contains('confidential details')));
      expect(log, isNot(contains('internal/app')));
    });
  });
}
