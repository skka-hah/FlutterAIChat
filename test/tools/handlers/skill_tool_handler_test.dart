import 'dart:io';

import 'package:ai_chat/models/chat_event.dart';
import 'package:ai_chat/models/chat_message.dart';
import 'package:ai_chat/models/skill/invoked_skill_context.dart';
import 'package:ai_chat/models/skill/skill_catalog_entry.dart';
import 'package:ai_chat/models/skill/skill_descriptor.dart';
import 'package:ai_chat/models/tool/tool_result.dart';
import 'package:ai_chat/repositories/app_settings_repository.dart';
import 'package:ai_chat/services/skills/skill_context_formatter.dart';
import 'package:ai_chat/services/skills/skill_index_service.dart';
import 'package:ai_chat/services/skills/skill_runtime_service.dart';
import 'package:ai_chat/services/skills/skill_storage_service.dart';
import 'package:ai_chat/services/tool_result_context_projector.dart';
import 'package:ai_chat/tools/core/tool_execution_context.dart';
import 'package:ai_chat/tools/handlers/skill_tool_handler.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  group('SkillToolHandler', () {
    late Directory tempDir;
    late SkillStorageService storageService;
    late AppSettingsRepository settingsRepository;
    late _RecordingSkillIndexService indexService;
    late SkillRuntimeService runtimeService;
    late SkillToolHandler handler;

    setUp(() async {
      tempDir = await Directory.systemTemp.createTemp('skill-tool-handler-');
      storageService = SkillStorageService(
        rootDirectoryProvider: () async => tempDir,
      );
      SharedPreferences.setMockInitialValues({});
      final preferences = await SharedPreferences.getInstance();
      settingsRepository = AppSettingsRepository(
        preferences,
        localDefaultsLoader: () async => null,
      );
      indexService = _RecordingSkillIndexService(storageService: storageService);
      runtimeService = SkillRuntimeService(
        storageService: storageService,
        settingsRepository: settingsRepository,
        indexService: indexService,
      );
      handler = SkillToolHandler(
        skillRuntimeService: runtimeService,
      );

      final installedRoot = await storageService.installedSkillsDirectory();
      final skillDir = Directory('${installedRoot.path}/edge-to-edge');
      await skillDir.create(recursive: true);
      await File('${skillDir.path}/SKILL.md').writeAsString('''
---
name: edge-to-edge
description: Improve Android edge-to-edge handling.
---
# Workflow
Prefer Android edge-to-edge guidance for this task.
''');
    });

    tearDown(() async {
      if (await tempDir.exists()) {
        await tempDir.delete(recursive: true);
      }
    });

    test('normalizeArguments rejects missing skill name', () async {
      final resolution = await handler.normalizeArguments(
        rawArguments: const {},
        userMessage: 'use the skill',
        history: const [],
        now: DateTime(2026, 5, 9),
      );

      expect(resolution.isValid, isFalse);
      expect(resolution.errorCode, 'invalid_skill');
    });

    test('blank optional fields permit loading, searching and browsing',
        () async {
      for (final (skill, query, expected) in [
        ('edge-to-edge', '', {'skill': 'edge-to-edge'}),
        ('', 'edge-to-edge', {'catalog_query': 'edge-to-edge', 'offset': 0}),
        ('', '', {'catalog_query': '', 'offset': 0}),
      ]) {
        final resolution = await handler.normalizeArguments(
          rawArguments: {
            'skill': skill,
            'catalog_query': query,
            'offset': 0,
            'args': ''
          },
          userMessage: 'Use the skill',
          history: const [],
          now: DateTime(2026, 5, 9),
        );
        expect(resolution.isValid, isTrue);
        expect(resolution.normalizedArguments, expected);
        final result = await handler.execute(ToolExecutionContext(
          groupId: 1,
          toolName: 'skill',
          arguments: resolution.normalizedArguments,
          history: const [],
          now: DateTime(2026, 5, 9),
        ));
        expect(result.status, ToolExecutionStatus.success);
        if (skill.isNotEmpty) {
          expect(result.data['skillId'], 'edge-to-edge');
          expect(result.data['instructionBody'], contains('# Workflow'));
        } else {
          expect(result.data['catalogEntries'], hasLength(1));
          expect(result.data, isNot(contains('instructionBody')));
        }
      }
    });

    test('two nonempty requests and malformed query types are rejected',
        () async {
      for (final query in ['inventory', 0]) {
        final resolution = await handler.normalizeArguments(
          rawArguments: {'skill': 'edge-to-edge', 'catalog_query': query},
          userMessage: 'Use the skill',
          history: const [],
          now: DateTime(2026, 5, 9),
        );
        expect(resolution.errorCode, 'invalid_skill');
      }
    });

    test('search discovers a skill outside the reminder and pages metadata',
        () async {
      for (var i = 0; i < 21; i++) {
        final id = 'sample-${i.toString().padLeft(2, '0')}';
        final directory = await storageService.skillDirectory(id);
        await directory.create();
        await File('${directory.path}/SKILL.md').writeAsString(
          '---\nname: $id\ndescription: Inventory workflow $i\n'
          '---\nInstructions for $id',
        );
      }
      await settingsRepository.disableSkillId('sample-19');
      Future<ToolResult> search(String query, {int offset = 0}) async {
        final arguments = await handler.normalizeArguments(
          rawArguments: {'catalog_query': query, 'offset': offset},
          userMessage: 'Find a workflow',
          history: const [],
          now: DateTime(2026, 5, 9),
        );
        return handler.execute(ToolExecutionContext(
          groupId: 1,
          toolName: 'skill',
          arguments: arguments.normalizedArguments,
          history: const [],
          now: DateTime(2026, 5, 9),
        ));
      }

      final reminder = const SkillContextFormatter().formatCatalogReminder(
        await runtimeService.listSkillCatalogEntries(),
      );
      expect(reminder, isNot(contains('sample-20')));
      expect(reminder, contains('catalog_query'));
      final first = await search('inventory');
      expect(first.data['nextOffset'], 10);
      expect(first.data['catalogEntries'], hasLength(10));
      final second = await search('inventory', offset: 10);
      expect(second.data['nextOffset'], isNull);
      final seen =
          const ToolResultContextProjector().projectToContextText(second);
      expect(seen, contains('sample-20: Inventory workflow 20'));
      expect(seen, isNot(contains('sample-19')));
      expect(seen, isNot(contains('Instructions for')));
    });

    test('execution context exposes current turn events to skill handlers', () {
      final context = ToolExecutionContext(
        groupId: 1,
        toolName: 'skill',
        arguments: const {'skill': 'edge-to-edge'},
        history: const <ChatMessage>[],
        now: DateTime(2026, 5, 15),
        currentTurnEvents: [
          ChatEvent(
            turnId: 10,
            groupId: 1,
            sequence: 1,
            eventType: ChatEventType.toolResult,
            role: MessageRole.system,
            payloadJson: const {
              'toolName': 'skill',
              'status': 'success',
              'data': {'skillId': 'edge-to-edge'},
            },
          ),
        ],
      );

      expect(context.currentTurnEvents, hasLength(1));
    });

    test('execute fails when target skill is missing or disabled', () async {
      await settingsRepository.disableSkillId('edge-to-edge');

      final result = await handler.execute(
        ToolExecutionContext(
          groupId: 1,
          toolName: 'skill',
          arguments: const {'skill': 'edge-to-edge'},
          history: const <ChatMessage>[],
          now: DateTime(2026, 5, 9),
        ),
      );

      expect(result.status, ToolExecutionStatus.failure);
      expect(result.errorMessage, 'skill_not_available');
    });

    test('execute returns invoked skill payload for enabled skill', () async {
      final result = await handler.execute(
        ToolExecutionContext(
          groupId: 1,
          toolName: 'skill',
          arguments: const {'skill': 'edge-to-edge'},
          history: const <ChatMessage>[],
          now: DateTime(2026, 5, 9),
        ),
      );

      expect(result.status, ToolExecutionStatus.success);
      expect(result.toolName, 'skill');
      expect(result.data['skillId'], 'edge-to-edge');
      expect(result.data['name'], 'edge-to-edge');
      expect(result.data['baseDirectory'], '/skills/installed/edge-to-edge');
      expect(result.data['instructionBody'], contains('# Workflow'));
    });

    test('execute reuses duplicate skill invocation in the same turn',
        () async {
      final result = await handler.execute(
        ToolExecutionContext(
          groupId: 1,
          toolName: 'skill',
          arguments: const {'skill': 'edge-to-edge'},
          history: const <ChatMessage>[],
          currentTurnEvents: [
            ChatEvent(
              turnId: 10,
              groupId: 1,
              sequence: 1,
              eventType: ChatEventType.toolResult,
              role: MessageRole.system,
              payloadJson: const {
                'toolName': 'skill',
                'status': 'success',
                'data': {
                  'skillId': 'edge-to-edge',
                  'name': 'edge-to-edge',
                },
              },
            ),
          ],
          now: DateTime(2026, 5, 9),
        ),
      );

      expect(result.status, ToolExecutionStatus.success);
      expect(result.summary, contains('edge-to-edge'));
      expect(result.data, isNot(contains('instructionBody')));
      expect(result.data['skillId'], 'edge-to-edge');
      expect(result.data['duplicateInvocation'], isTrue);
      expect(result.data['reloadPerformed'], isFalse);
      expect(result.errorMessage, isNull);
      expect(indexService.bodyReads, 0);
    });

    test('opens the body once per turn and checks current availability',
        () async {
      Future<ToolResult> invoke(List<ChatEvent> currentTurnEvents) =>
          handler.execute(ToolExecutionContext(
            groupId: 1,
            toolName: 'skill',
            arguments: const {'skill': 'edge-to-edge'},
            history: const [],
            currentTurnEvents: currentTurnEvents,
            now: DateTime(2026, 5, 9),
          ));

      final firstRead = await invoke([]);
      expect(firstRead.data['instructionBody'], contains('# Workflow'));
      expect(indexService.bodyReads, 1);
      final currentTurnEvents = [
        ChatEvent(
          turnId: 10,
          groupId: 1,
          sequence: 1,
          eventType: ChatEventType.toolResult,
          role: MessageRole.system,
          payloadJson: firstRead.toJson(),
        ),
      ];
      final repeated = await invoke(currentTurnEvents);
      expect(repeated.status, ToolExecutionStatus.success);
      expect(repeated.data['reloadPerformed'], isFalse);
      expect(indexService.bodyReads, 1);

      await settingsRepository.disableSkillId('edge-to-edge');
      final disabled = await invoke(currentTurnEvents);
      expect(disabled.errorMessage, 'skill_not_available');
      expect(indexService.bodyReads, 1);

      await settingsRepository.enableSkillId('edge-to-edge');
      final nextTurn = await invoke([]);
      expect(nextTurn.data['instructionBody'], contains('# Workflow'));
      expect(indexService.bodyReads, 2);
    });

    test('the model reuses a skill activated by the user in this turn',
        () async {
      final result = await handler.execute(ToolExecutionContext(
        groupId: 1,
        toolName: 'skill',
        arguments: const {'skill': 'edge-to-edge'},
        history: const [],
        now: DateTime(2026, 5, 9),
        currentTurnEvents: [
          ChatEvent(
            turnId: 10,
            groupId: 1,
            sequence: 1,
            eventType: ChatEventType.userMessage,
            role: MessageRole.user,
            payloadJson: const {
              'userMessageKind': 'systemReminder',
              InvokedSkillContext.explicitEventKey: {'skillId': 'edge-to-edge'},
            },
          ),
        ],
      ));
      expect(result.data['reloadPerformed'], isFalse);
      expect(result.data.containsKey('instructionBody'), isFalse);
      expect(const ToolResultContextProjector().projectToContextText(result),
          contains('already loaded this turn'));
    });

    test('execute resolves skill by declared skill name', () async {
      final installedRoot = await storageService.installedSkillsDirectory();
      final skillDir = Directory('${installedRoot.path}/verify-workflow');
      await skillDir.create(recursive: true);
      await File('${skillDir.path}/SKILL.md').writeAsString('''
---
name: Verify Workflow
description: Run project verification after code changes.
---
# Workflow
Run tests before claiming success.
''');

      final result = await handler.execute(
        ToolExecutionContext(
          groupId: 1,
          toolName: 'skill',
          arguments: const {'skill': 'Verify Workflow'},
          history: const <ChatMessage>[],
          now: DateTime(2026, 5, 9),
        ),
      );

      expect(result.status, ToolExecutionStatus.success);
      expect(result.data['skillId'], 'verify-workflow');
      expect(result.data['name'], 'Verify Workflow');
    });

    test(
        'execute returns truncated invoked skill payload when body exceeds budget',
        () async {
      final installedRoot = await storageService.installedSkillsDirectory();
      final skillDir = Directory('${installedRoot.path}/long-skill');
      await skillDir.create(recursive: true);
      final longBody = '${List.filled(120, 'A').join()}tail-sentinel';
      await File('${skillDir.path}/SKILL.md').writeAsString('''
---
name: long-skill
description: Has a long body.
---
$longBody
''');
      final truncatingHandler = SkillToolHandler(
        skillRuntimeService: runtimeService,
        skillContextFormatter: const SkillContextFormatter(
          maxInstructionCharacters: 80,
        ),
      );

      final result = await truncatingHandler.execute(
        ToolExecutionContext(
          groupId: 1,
          toolName: 'skill',
          arguments: const {'skill': 'long-skill'},
          history: const <ChatMessage>[],
          now: DateTime(2026, 5, 9),
        ),
      );

      expect(result.status, ToolExecutionStatus.success);
      expect(result.data['instructionBodyTruncated'], isTrue);
      expect(
        result.data['originalInstructionLength'],
        greaterThan((result.data['instructionBody'] as String).length),
      );
      expect(result.data['instructionBody'], isNot(contains('tail-sentinel')));
    });
  });
}

class _RecordingSkillIndexService extends SkillIndexService {
  _RecordingSkillIndexService({required super.storageService});

  int bodyReads = 0;

  @override
  Future<SkillDescriptor?> loadSkill(SkillCatalogEntry entry) {
    bodyReads++;
    return super.loadSkill(entry);
  }
}
