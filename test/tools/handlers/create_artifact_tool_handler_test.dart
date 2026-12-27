import 'dart:io';

import 'package:ai_chat/models/artifact/artifact_type.dart';
import 'package:ai_chat/models/chat_message.dart';
import 'package:ai_chat/models/response/message_content_type.dart';
import 'package:ai_chat/models/tool/tool_result.dart';
import 'package:ai_chat/repositories/artifact_repository.dart';
import 'package:ai_chat/services/artifact/artifact_file_storage_service.dart';
import 'package:ai_chat/services/artifact/artifact_source_sanitizer.dart';
import 'package:ai_chat/services/artifact/artifact_turn_resolver.dart';
import 'package:ai_chat/services/prompt/prompt_locale.dart';
import 'package:ai_chat/services/tool_result_context_projector.dart';
import 'package:ai_chat/storage/chat_storage.dart';
import 'package:ai_chat/database/database_helper.dart';
import 'package:ai_chat/models/chat_group.dart';
import 'package:ai_chat/tools/core/tool_execution_context.dart';
import 'package:ai_chat/tools/handlers/create_artifact_tool_handler.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

void main() {
  setUpAll(() {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
  });

  group('CreateArtifactToolHandler', () {
    test('reopening older results preserves each saved version of one ID',
        () async {
      final root = await Directory.systemTemp.createTemp('artifact-history-');
      addTearDown(() => root.delete(recursive: true));
      final storage = DatabaseHelper(
          databaseName:
              'artifact-history-${DateTime.now().microsecondsSinceEpoch}.db');
      final db = await storage.database;
      addTearDown(() async {
        await db.close();
        await databaseFactory.deleteDatabase(db.path);
      });
      final group = await storage.insertGroup(ChatGroup(title: 'Revisions'));
      final files = ArtifactFileStorageService(rootDirectory: root);
      final repository = ArtifactRepository(storage);
      final handler = CreateArtifactToolHandler(
        artifactRepository: repository,
        fileStorageService: files,
        sanitizer: const ArtifactSourceSanitizer(),
      );
      for (final version in [1, 2]) {
        final time = DateTime(2026, 1, version);
        await storage.insertMessage(
            ChatMessage(
                text: 'Create version $version',
                role: MessageRole.user,
                timestamp: time),
            group);
        final result = await handler.execute(ToolExecutionContext(
            groupId: group,
            toolName: 'create_visualization',
            arguments: {
              'id': 'plan',
              'type': 'html',
              'title': 'Plan $version',
              'source':
                  '<p>v$version</p><script src="https://example.org/x.js"></script>',
            },
            history: const [],
            now: time));
        expect(result.status, ToolExecutionStatus.success);
        await storage.insertMessage(
            ChatMessage(
                text: result.summary,
                role: MessageRole.assistant,
                contentType: MessageContentType.toolResult,
                payloadJson: result.toJson(),
                timestamp: time.add(const Duration(seconds: 1))),
            group);
      }
      final resolver = ArtifactTurnResolver(fileStorageService: files);
      final messages = await storage.getMessagesByGroup(group);
      final cards = resolver.resolve(groupId: group, messages: messages);
      expect(cards.map((c) => c.source), ['<p>v1</p>', '<p>v2</p>']);
      expect(cards.map((c) => c.sourcePath).toSet(), hasLength(2));
      final record = await repository.findByGroupAndArtifactId(
          groupId: group, artifactId: 'plan');
      expect(record!.sourcePath, cards.last.sourcePath);
      // A page boundary can leave the invocation and newer result unloaded.
      final alone = resolver.resolve(groupId: group, messages: [messages[1]]);
      expect(alone.single.source, '<p>v1</p>');
    });

    test(
        'localized artifact schemas match the formats and fields accepted at runtime',
        () async {
      final tempDirectory = await Directory.systemTemp.createTemp(
        'create-artifact-prompt-',
      );
      final ChatStorage storage = DatabaseHelper(
        databaseName: 'create_artifact_prompt_test_v12.db',
      );
      final handler = CreateArtifactToolHandler(
        artifactRepository: ArtifactRepository(storage),
        fileStorageService:
            ArtifactFileStorageService(rootDirectory: tempDirectory),
        sanitizer: const ArtifactSourceSanitizer(),
      );

      addTearDown(() => tempDirectory.delete(recursive: true));
      const args = {
        'id': 'sample',
        'title': 'Sample',
        'type': 'html',
        'source': '<p>OK</p>',
      };
      final definition = handler.definition;
      for (final locale in PromptLocale.values) {
        final description = definition.resolveDescriptionForModel(locale);
        final schema = definition.toPlannerJsonSchema(locale: locale);
        final fields = schema['properties'] as Map;
        expect(schema['required'], unorderedEquals(args.keys));
        expect(
            fields['type']['enum'],
            unorderedEquals(
                ArtifactType.values.map((value) => value.wireValue)));
        expect(fields['final_delivery']['type'], 'boolean');
        for (final field in args.keys) {
          expect(fields[field]['type'], 'string');
          final localized = definition
              .argumentSchema!.properties[field]!.localizedDescription!;
          expect(
              fields[field]['description'],
              locale == PromptLocale.english
                  ? localized.english
                  : localized.chinese);
        }
        expect(fields['source']['description'], contains('#artifact-root'));
        for (final identifier in [
          'create_visualization__guideline',
          '#artifact-root',
          'photoId',
          'image_search',
          'fetch_webpage'
        ]) {
          expect(description, contains(identifier));
        }
      }

      for (final type in ArtifactType.values) {
        final input = {
          ...args,
          'type': type.wireValue,
          'source': type == ArtifactType.svg
              ? '<svg><text>OK</text></svg>'
              : '<p>OK</p>',
        };
        final valid = await handler.normalizeArguments(
            rawArguments: input,
            userMessage: '',
            history: const [],
            now: DateTime(2026));
        expect(valid.isValid, isTrue);
        expect(valid.normalizedArguments, input);
      }
      for (final field in args.keys) {
        final missing = await handler.normalizeArguments(
            rawArguments: {...args}..remove(field),
            userMessage: '',
            history: const [],
            now: DateTime(2026));
        expect(missing.isValid, isFalse);
        expect(missing.errorCode, 'invalid_artifact_$field');
        expect(missing.errorContextText, contains(field));
        if (field == 'type') {
          for (final format in ArtifactType.values) {
            expect(missing.errorContextText, contains(format.wireValue));
          }
        }
      }
    });

    test('id conflict returns actionable feedback without saving a file',
        () async {
      final root = await Directory.systemTemp.createTemp('artifact-conflict-');
      addTearDown(() => root.delete(recursive: true));
      final handler = CreateArtifactToolHandler(
        artifactRepository: ArtifactRepository(DatabaseHelper(
          databaseName: 'create_artifact_conflict_test.db',
        )),
        fileStorageService: ArtifactFileStorageService(rootDirectory: root),
      );

      final result = await handler.execute(ToolExecutionContext(
        groupId: 1,
        toolName: 'create_visualization',
        arguments: const {
          'id': 'circle',
          'type': 'html',
          'title': '半径与面积',
          'source':
              '<svg><line id="shared-value"/></svg><input id="shared-value"><script></script>',
        },
        history: const [],
        now: DateTime(2026, 12, 1),
      ));

      expect(result.status, ToolExecutionStatus.failure);
      expect(result.errorMessage, 'duplicate_element_id');
      final correction = result.data['message'] as String;
      expect(correction, contains('shared-value'));
      final text =
          const ToolResultContextProjector().projectToContextText(result);
      expect(text, contains('duplicate_element_id'));
      expect(text, contains(correction));
      expect(root.listSync(), isEmpty);
    });

    test('stores source and returns editable sourcePath', () async {
      final tempDirectory = await Directory.systemTemp.createTemp(
        'create-artifact-handler-',
      );
      final ChatStorage storage = DatabaseHelper(
        databaseName: 'create_artifact_handler_test_v12.db',
      );
      final groupId =
          await storage.insertGroup(ChatGroup(title: 'artifact handler group'));
      final repository = ArtifactRepository(storage);
      final handler = CreateArtifactToolHandler(
        artifactRepository: repository,
        fileStorageService:
            ArtifactFileStorageService(rootDirectory: tempDirectory),
        sanitizer: const ArtifactSourceSanitizer(),
      );

      final resolution = await handler.normalizeArguments(
        rawArguments: {
          'id': 'portfolio-pie',
          'type': 'html',
          'title': '投资组合饼图',
          'source': '<div>hello</div>',
        },
        userMessage: 'create artifact',
        history: const <ChatMessage>[],
        now: DateTime(2026, 4, 30, 10),
      );

      final result = await handler.execute(
        ToolExecutionContext(
          groupId: groupId,
          toolName: 'create_visualization',
          arguments: resolution.normalizedArguments,
          history: const <ChatMessage>[],
          now: DateTime(2026, 4, 30, 10),
        ),
      );

      expect(result.status, ToolExecutionStatus.success);
      expect(
        result.data['sourcePath'],
        '/workspaces/.default/artifacts/portfolio-pie.html',
      );
      expect(result.summary, contains('portfolio-pie'));
      expect(result.data['message'], contains(result.data['sourcePath']));
      expect(const ToolResultContextProjector().projectToContextText(result),
          contains(result.data['sourcePath']));

      final record = await repository.findByGroupAndArtifactId(
        groupId: groupId,
        artifactId: 'portfolio-pie',
      );
      expect(record, isNotNull);

      await storage.deleteGroup(groupId);
      await tempDirectory.delete(recursive: true);
    });
  });
}
