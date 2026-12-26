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
            toolName: 'create_artifact',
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

    test('prompt enforces host-root authoring scope and preflight checklist',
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
      final incomplete = await handler.normalizeArguments(
        rawArguments: {
          'id': 'sample',
          'title': 'Sample',
          'source': '<p>OK</p>'
        },
        userMessage: '',
        history: const <ChatMessage>[],
        now: DateTime(2026, 4, 30, 10),
      );
      expect(incomplete.errorCode, 'invalid_artifact_type');
      expect(
          incomplete.errorContextText, contains('id, type, title and source'));
      expect(incomplete.errorContextText, contains('Use html'));
      expect(incomplete.errorContextText, contains('Use svg'));

      final definition = handler.definition;
      for (final locale in PromptLocale.values) {
        final description = definition.resolveDescriptionForModel(locale);
        final schema = definition.toPlannerJsonSchema(locale: locale);
        final fields = schema['properties'] as Map;
        expect(fields['type']['enum'],
            ArtifactType.values.map((value) => value.wireValue).toList());
        final type = fields['type']['description'] as String;
        final source = fields['source']['description'] as String;
        expect(schema['required'], ['id', 'type', 'title', 'source']);
        for (final token in [
          'create_artifact__guideline',
          '#artifact-root',
          '<preflight_checklist>',
          '--app-artifact-*',
          'photoId',
          'image_search',
          'fetch_webpage',
          'Canvas',
        ]) {
          expect(description, contains(token));
        }
        expect(description, isNot(contains('.viz')));
        expect(
            description,
            isNot(matches(RegExp(
                r'\bbuttons?\b|control styling|data-variant|按钮|控件样式',
                caseSensitive: false))));
        expect(description, isNot(contains('Edit/Write')));
        expect(description, isNot(matches(RegExp(r'#[0-9a-fA-F]{6}|rgba?\('))));
        expect(description, isNot(contains('incomplete intermediate HTML')));
        expect(
            description,
            isNot(contains(
                'degrade gracefully while the source is streaming in')));
        expect(type, contains('html'));
        expect(type, contains('svg'));
        expect(type, contains('Canvas'));
        expect(source, contains('#artifact-root'));
        expect(type, isNot(matches(RegExp('walkthrough|分步演示'))));
      }

      final english =
          definition.resolveDescriptionForModel(PromptLocale.english);
      final chinese =
          definition.resolveDescriptionForModel(PromptLocale.chinese);
      expect(english, definition.descriptionForModel);
      expect(english, contains('required authoring contract'));
      expect(chinese, contains('强制编写规范'));
      expect(english, contains('Omit the document wrapper'));
      expect(chinese, contains('省去文档外壳'));
      expect(english, contains('conversation handle vertical scrolling'));
      expect(chinese, contains('纵向滚动交给聊天列表'));
      expect(english, contains('complete HTML elements and SVG layers'));
      expect(chinese, contains('已闭合的 HTML 元素和 SVG 图层'));
      expect(
          english, matches(RegExp(r'<style>.*visible markup.*<script>.*last')));
      expect(chinese, matches(RegExp(r'<style>.*可见内容.*<script>.*最后')));
      expect(english, contains('this turn'));
      expect(chinese, contains('本轮'));
      expect(
          english,
          isNot(matches(RegExp(
              'one screen|three screens|advance and revisit each stage'))));
      expect(chinese, isNot(matches(RegExp('[13] 屏|推进和回看每个阶段'))));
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
        toolName: 'create_artifact',
        arguments: const {
          'id': 'circle',
          'type': 'html',
          'title': '半径与面积',
          'source': '<svg><line id="r"/></svg><input id="r"><script></script>',
        },
        history: const [],
        now: DateTime(2026, 12, 1),
      ));

      expect(result.status, ToolExecutionStatus.failure);
      expect(result.errorMessage, 'duplicate_element_id');
      expect(const ToolResultContextProjector().projectToContextText(result),
          contains('Duplicate element id "r"'));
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
          toolName: 'create_artifact',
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
      expect(result.data['message'], contains('sourcePath'));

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
