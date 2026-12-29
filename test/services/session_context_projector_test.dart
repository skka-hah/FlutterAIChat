import 'package:ai_chat/models/chat_event.dart';
import 'package:ai_chat/models/chat_message.dart';
import 'package:ai_chat/models/context/model_context_item.dart';
import 'package:ai_chat/models/context/planner_context_carrier.dart';
import 'package:ai_chat/models/tool/tool_result.dart';
import 'package:ai_chat/services/application/application_react_compiler.dart';
import 'package:ai_chat/services/session_context_projector.dart';
import 'package:ai_chat/services/session_context_service.dart';
import 'package:ai_chat/tools/core/tool_execution_context.dart';
import 'package:ai_chat/tools/handlers/artifact_source_publisher.dart';
import 'package:ai_chat/tools/handlers/create_application_guideline_tool_handler.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('SessionContextProjector', () {
    SyntheticCarrier replay(ToolResult result,
        {Map<String, dynamic> extraData = const {}}) {
      return SessionContextService.transcriptCarriers([
        ChatEvent(
          turnId: 1,
          groupId: 1,
          sequence: 1,
          eventType: result.status == ToolExecutionStatus.success
              ? ChatEventType.toolResult
              : ChatEventType.toolError,
          role: MessageRole.system,
          content: 'UI summary only',
          payloadJson: {
            ...result.toJson(),
            'providerCallId': 'application-call',
            'data': {...result.data, ...extraData},
          },
        ),
      ]).single as SyntheticCarrier;
    }

    test('application guide replays React, Three.js, HTML and SDK contracts',
        () async {
      final guide = CreateApplicationGuidelineToolHandler(
          availableModules: () async => {'storage', 'chat'});
      final result = await guide.execute(ToolExecutionContext(
        groupId: 1,
        toolName: guide.definition.name,
        arguments: const {},
        history: const [],
        now: DateTime.utc(2026, 12, 29),
      ));
      final carrier = replay(result);

      expect(carrier.role, SyntheticRole.toolResult);
      expect(carrier.toolCallId, 'application-call');
      expect(carrier.content, contains('runtime "react"'));
      expect(carrier.content, contains('react-dom/client'));
      expect(carrier.content,
          contains('document.getElementById("artifact-root")'));
      expect(carrier.content, contains('Edit the .jsx sourcePath'));
      expect(carrier.content, contains('runtime "three"'));
      expect(carrier.content, contains('window.artifact3d'));
      expect(
          carrier.content,
          contains(
              'mount({canvas, scene, camera, resetButton, fallback, target})'));
      expect(carrier.content, contains('fallback content visible by default'));
      expect(carrier.content, contains('storage.get'));
      expect(carrier.content, contains('For HTML, write the inner HTML'));
      expect(carrier.content, isNot(contains('UI summary only')));
    });

    test('React guideline projection bounds known fields and omits extra data',
        () {
      final carrier = replay(ToolResult(
        toolName: 'create_application__guideline',
        status: ToolExecutionStatus.success,
        data: {
          'react': {
            'runtime': 'react',
            'authoring': '${'文' * 599}🌍outside the guide budget',
            'source': 'private authored source',
          },
        },
      ));

      expect(carrier.content, contains('🌍… [truncated]'));
      expect(carrier.content, isNot(contains('outside the guide budget')));
      expect(carrier.content, isNot(contains('private authored source')));
    });

    test(
        'React compile failures replay repair details for create, edit and write',
        () {
      const path = '/workspaces/shared/artifacts/roster.jsx';
      for (final tool in ['create_application', 'Edit', 'Write']) {
        final carrier = replay(
          applicationCompilationFailure(
            tool,
            const ApplicationReactCompileException(
              'react_syntax_error',
              'Unexpected token',
              line: 2,
              column: 3,
            ),
            path: tool == 'create_application' ? null : path,
          ),
          extraData: const {'source': 'private authored source'},
        );
        expect(carrier.role, SyntheticRole.toolResult);
        expect(carrier.toolCallId, 'application-call');
        expect(carrier.content, startsWith('$tool failed: react_syntax_error'));
        expect(carrier.content, contains('Unexpected token'));
        expect(carrier.content, contains('line 2, column 3'));
        if (tool != 'create_application') {
          expect(carrier.content, contains('path: $path'));
        }
        expect(carrier.content, isNot(contains('private authored source')));
        expect(carrier.content, isNot(contains('UI summary only')));
      }

      final unrelated = replay(const ToolResult(
        toolName: 'Edit',
        status: ToolExecutionStatus.failure,
        errorMessage: 'stale_file_version',
        data: {'message': 'private ordinary failure', 'line': 2, 'column': 3},
      ));
      expect(unrelated.content, contains('Read the current file'));
      expect(unrelated.content, isNot(contains('private ordinary failure')));
      expect(unrelated.content, isNot(contains('line 2')));
    });

    test(
        'projects payload-backed tool result and user interaction result into compact context messages',
        () {
      final projector = SessionContextProjector();

      final messages = projector.projectEventsToContext([
        ChatEvent(
          turnId: 1,
          groupId: 1,
          sequence: 1,
          eventType: ChatEventType.toolResult,
          role: MessageRole.system,
          content: '已读取文件：db/version.txt',
          payloadJson: const {
            'toolName': 'Read',
            'status': 'success',
            'summary': '已读取文件：db/version.txt',
            'data': {
              'filePath': 'db/version.txt',
              'message': '数据库版本是 9',
            },
          },
        ),
        ChatEvent(
          turnId: 1,
          groupId: 1,
          sequence: 2,
          eventType: ChatEventType.userInteractionResult,
          role: MessageRole.system,
          content: '用户回答：目标平台仅 Android',
        ),
        ChatEvent(
          turnId: 1,
          groupId: 1,
          sequence: 3,
          eventType: ChatEventType.assistantToolCall,
          role: MessageRole.assistant,
          content: '准备执行工具：read',
        ),
      ]);

      expect(messages.map((m) => m.text).join('\n'), contains('数据库版本是 9'));
      expect(messages.map((m) => m.text).join('\n'), contains('目标平台仅 Android'));
      // assistantToolCall no longer projects (round-trip uses snapshot)
      expect(messages.map((m) => m.role.name), ['user', 'user']);
    });

    test('projects tool result from structured payload instead of summary-only text', () {
      final projector = SessionContextProjector();

      final message = projector.projectEventToContext(
        ChatEvent(
          turnId: 1,
          groupId: 1,
          sequence: 1,
          eventType: ChatEventType.toolResult,
          role: MessageRole.system,
          content: '已读取文件：my_hobbies.md',
          payloadJson: const {
            'toolName': 'Read',
            'status': 'success',
            'summary': '已读取文件：my_hobbies.md',
            'data': {
              'filePath': 'agent/my_hobbies.md',
              'message': '已读取文件：agent/my_hobbies.md',
            },
          },
        ),
      );

      expect(
        message?.text,
        '[user tool_result] Read path: agent/my_hobbies.md\n'
        '已读取文件：agent/my_hobbies.md\ncontent: unavailable',
      );
      expect(message?.role, MessageRole.user);
    });

    test('assistant events project to null (round-trip uses snapshot)', () {
      final projector = SessionContextProjector();
      for (final type in [
        ChatEventType.assistantToolCall,
        ChatEventType.assistantPlannerMessage,
        ChatEventType.assistantQuestionPrompt,
      ]) {
        final item = projector.projectEventToContextItem(
          ChatEvent(
            turnId: 1,
            groupId: 1,
            sequence: 1,
            eventType: type,
            role: MessageRole.assistant,
            content: 'anything',
            payloadJson: const {'providerCallId': 'c1', 'toolName': 'X'},
          ),
        );
        expect(item, isNull, reason: '$type should not project');
      }
    });

    test(
        'projects successful outcome tool result as user tool-result instead of assistant summary',
        () {
      final projector = SessionContextProjector();
      final item = projector.projectEventToContextItem(
        ChatEvent(
          turnId: 1,
          groupId: 1,
          sequence: 1,
          eventType: ChatEventType.toolResult,
          role: MessageRole.system,
          content: '已编辑文件：my_hobbies.md',
          payloadJson: const {
            'toolName': 'Edit',
            'providerCallId': 'call_edit_1',
            'status': 'success',
            'summary': '已编辑文件：my_hobbies.md',
            'data': {
              'filePath': 'my_hobbies.md',
              'message': 'Successfully edited my_hobbies.md',
            },
          },
        ),
      );

      final message = projector.projectEventToContext(
        ChatEvent(
          turnId: 1,
          groupId: 1,
          sequence: 1,
          eventType: ChatEventType.toolResult,
          role: MessageRole.system,
          content: '已编辑文件：my_hobbies.md',
          payloadJson: const {
            'toolName': 'Edit',
            'providerCallId': 'call_edit_1',
            'status': 'success',
            'summary': '已编辑文件：my_hobbies.md',
            'data': {
              'filePath': 'my_hobbies.md',
              'message': 'Successfully edited my_hobbies.md',
            },
          },
        ),
      );

      expect(item, isNotNull);
      expect(item!.type, ModelContextItemType.userToolResult);
      expect(item.toolName, 'Edit');
      expect(item.providerCallId, 'call_edit_1');
      expect(item.text, 'Edit path: my_hobbies.md\nSuccessfully edited my_hobbies.md');
      expect(message, isNotNull);
      expect(message!.role, MessageRole.user);
      expect(message.payloadJson?['providerCallId'], 'call_edit_1');
      expect(
        message.text,
        '[user tool_result] Edit path: my_hobbies.md\nSuccessfully edited my_hobbies.md',
      );
    });

    test('projects structured action result instead of falling back to summary', () {
      final projector = SessionContextProjector();

      final message = projector.projectEventToContext(
        ChatEvent(
          turnId: 1,
          groupId: 1,
          sequence: 1,
          eventType: ChatEventType.toolResult,
          role: MessageRole.system,
          content: '已创建提醒：今晚 8 点同步',
          payloadJson: const {
            'toolName': 'create_reminder',
            'status': 'success',
            'summary': '已创建提醒：今晚 8 点同步',
            'data': {
              'title': '同步',
              'scheduledAt': '今晚 8 点',
            },
          },
        ),
      );

      expect(
        message?.text,
        '[user tool_result] create_reminder outcome: completion unconfirmed\ntitle: 同步\nrequested time: 今晚 8 点',
      );
      expect(message?.role, MessageRole.user);
    });

    test('projects skill tool result into invoked skill reminder text', () {
      final projector = SessionContextProjector();

      final message = projector.projectEventToContext(
        ChatEvent(
          turnId: 1,
          groupId: 1,
          sequence: 1,
          eventType: ChatEventType.toolResult,
          role: MessageRole.system,
          content: 'Skill loaded: verify',
          payloadJson: const {
            'toolName': 'skill',
            'status': 'success',
            'summary': 'Skill loaded: verify',
            'data': {
              'skillId': 'verify',
              'name': 'verify',
              'qualifiedPath': '/skills/installed/verify',
              'baseDirectory': '/skills/installed/verify',
              'instructionBody': 'After code changes, verify by:\n1. Run tests',
            },
          },
        ),
      );

      expect(message, isNotNull);
      expect(message!.role, MessageRole.user);
      expect(message.text, contains('<system-reminder>'));
      expect(message.text, contains('### Skill: verify'));
      expect(message.text, contains('Path: /skills/installed/verify'));
      expect(
        message.text,
        contains('Base directory for this skill: /skills/installed/verify'),
      );
      expect(message.text, contains('After code changes, verify by:'));
    });

    test('falls back to event content when tool error has no payload', () {
      final projector = SessionContextProjector();

      final message = projector.projectEventToContext(
        ChatEvent(
          turnId: 1,
          groupId: 1,
          sequence: 1,
          eventType: ChatEventType.toolError,
          role: MessageRole.system,
          content: 'Read failed: file not found',
        ),
      );

      expect(
        message?.text,
        '[user tool_result] Read failed: file not found',
      );
      expect(message?.role, MessageRole.user);
    });

    test(
        'empty tool payloads stay empty even if UI event content is available',
        () {
      final projector = SessionContextProjector();

      final message = projector.projectEventToContext(
        ChatEvent(
          turnId: 1,
          groupId: 1,
          sequence: 1,
          eventType: ChatEventType.toolResult,
          role: MessageRole.system,
          content: 'Tool finished but only summary is available',
          payloadJson: const {
            'toolName': 'unknown_tool',
            'status': 'success',
            'summary': '',
            'data': {},
          },
        ),
      );

      expect(
        message?.text,
        '[user tool_result] unknown_tool completed with empty result.',
      );
      expect(message?.role, MessageRole.user);
    });

    test(
        'projects AskUserQuestion answer as user tool_result when providerCallId is present',
        () {
      final projector = SessionContextProjector();

      final item = projector.projectEventToContextItem(
        ChatEvent(
          turnId: 1,
          groupId: 1,
          sequence: 3,
          eventType: ChatEventType.userInteractionResult,
          role: MessageRole.system,
          content: '用户回答：Android',
          payloadJson: const {'providerCallId': 'call_ask_1'},
        ),
      );

      expect(item?.type, ModelContextItemType.userToolResult);
      expect(item?.providerCallId, 'call_ask_1');
      expect(item?.text, contains('Android'));
    });

    test('projects snapshot text as a user context message', () {
      final projector = SessionContextProjector();

      final message = projector.projectSnapshotToContext(
        '当前目标：完成 Session 上下文管理',
      );

      expect(message.role, MessageRole.user);
      expect(message.text, contains('当前目标'));
      expect(message.status, MessageStatus.completed);
    });
  });
}
