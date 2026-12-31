import 'dart:convert';
import 'dart:io';

import 'package:ai_chat/database/database_helper.dart';
import 'package:ai_chat/models/agent/model_tool_call.dart';
import 'package:ai_chat/models/artifact/application_display.dart';
import 'package:ai_chat/models/artifact/application_runtime.dart';
import 'package:ai_chat/models/chat_event.dart';
import 'package:ai_chat/models/chat_group.dart';
import 'package:ai_chat/models/chat_message.dart';
import 'package:ai_chat/models/response/message_content_type.dart';
import 'package:ai_chat/models/context/planner_context_carrier.dart';
import 'package:ai_chat/models/tool/tool_invocation.dart';
import 'package:ai_chat/repositories/app_settings_repository.dart';
import 'package:ai_chat/repositories/artifact_repository.dart';
import 'package:ai_chat/services/application/application_creation_projection.dart';
import 'package:ai_chat/services/application/application_lifecycle.dart';
import 'package:ai_chat/services/application/application_react_compiler.dart';
import 'package:ai_chat/services/application/application_source_path.dart';
import 'package:ai_chat/services/application/application_store.dart';
import 'package:ai_chat/services/application/capabilities.dart';
import 'package:ai_chat/services/artifact/artifact_file_storage_service.dart';
import 'package:ai_chat/services/artifact/artifact_icons.dart';
import 'package:ai_chat/services/prompt/prompt_builder_service.dart';
import 'package:ai_chat/services/prompt/prompt_locale.dart';
import 'package:ai_chat/services/prompt/prompt_stage.dart';
import 'package:ai_chat/services/session_context_service.dart';
import 'package:ai_chat/services/tool_call_service.dart';
import 'package:ai_chat/services/tool_executor.dart';
import 'package:ai_chat/services/tool_policy_service.dart';
import 'package:ai_chat/services/turn_delivery.dart';
import 'package:ai_chat/tools/core/tool_argument_log.dart';
import 'package:ai_chat/tools/core/tool_runtime_registry.dart';
import 'package:ai_chat/tools/default_tool_runtime_registry.dart';
import 'package:ai_chat/tools/handlers/artifact_source_publisher.dart';
import 'package:ai_chat/tools/handlers/create_artifact_tool_handler.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

const _app = 'create_application';
const _guide = 'create_application__guideline';
const _args = {
  'id': 'journal',
  'title': '工作笔记',
  'uses': <String>[],
  'source': '<label>笔记 <textarea></textarea></label>',
};

ChatEvent _event(ToolResult result) => ChatEvent(
      turnId: 3,
      groupId: 1,
      sequence: 2,
      eventType: result.status == ToolExecutionStatus.success
          ? ChatEventType.toolResult
          : ChatEventType.toolError,
      payloadJson: {
        ...result.toJson(),
        'providerCallId': 'call-1',
        'summary': 'ui-only',
      },
    );

String _replay(ToolResult result) {
  final carrier = SessionContextService.transcriptCarriers([_event(result)])
      .single as SyntheticCarrier;
  expect(carrier.role, SyntheticRole.toolResult);
  expect(carrier.toolCallId, 'call-1');
  expect(carrier.content, isNot(contains('ui-only')));
  return carrier.content;
}

void main() {
  setUpAll(() {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
  });

  late DatabaseHelper storage;
  late int groupId;
  late ArtifactSourcePublisher publisher;
  late AppSettingsRepository settings;
  late ToolPolicyService policy;
  late ToolRuntimeRegistry registry;
  late ToolExecutor executor;
  late ToolCallService tools;
  void Function()? beforeResolvingArtifactWorkspace;
  bool? lastAllowThree;
  Map<String, String>? lastCompiledFiles;

  ToolRuntimeRegistry buildRegistry({
    bool supported = true,
    bool hasStorage = true,
    bool hasSettings = true,
  }) =>
      buildDefaultToolRuntimeRegistry(
        toolExecutor: executor,
        appSettingsRepository: hasSettings ? settings : null,
        createArtifactHandler:
            CreateArtifactToolHandler.withPublisher(publisher),
        applicationPublisher: hasStorage ? publisher : null,
        applicationPlatformSupported: supported,
      );

  Future<ToolResult> execute(String name,
      [Map<String, dynamic> arguments = const {}]) async {
    final prepared = await tools.executeToolInvocation(
      groupId: groupId,
      invocation: ToolInvocation(
        toolName: name,
        arguments: arguments,
        status: ToolInvocationStatus.running,
        summary: '',
        requiresConfirmation: false,
      ),
    );
    return prepared.toolResult!;
  }

  setUp(() async {
    beforeResolvingArtifactWorkspace = null;
    lastAllowThree = null;
    lastCompiledFiles = null;
    final root = await Directory.systemTemp.createTemp('app-tools-');
    storage = DatabaseHelper(databaseName: '${root.path}/chat.db');
    final db = await storage.database;
    addTearDown(() async {
      await db.close();
      await root.delete(recursive: true);
    });
    groupId = await storage.insertGroup(ChatGroup(title: 'Applications'));
    publisher = ArtifactSourcePublisher(
      artifactRepository: ArtifactRepository(storage),
      fileStorageService: ArtifactFileStorageService(
        rootDirectory: Directory('${root.path}/agent'),
        workspaceIdResolver: (_) async {
          beforeResolvingArtifactWorkspace?.call();
          return null;
        },
      ),
      compileReact: (
        source, {
        bool allowThree = false,
        Map<String, String> files = const {},
      }) async {
        lastAllowThree = allowThree;
        lastCompiledFiles = Map<String, String>.from(files);
        if (source == 'invalid JSX' ||
            files.values.any((v) => v == 'invalid JSX')) {
          throw const ApplicationReactCompileException(
              'react_syntax_error', 'Unexpected token',
              line: 2, column: 3);
        }
        return '/* compiled $source | three=$allowThree | files=${files.keys.toList()..sort()} */';
      },
    );
    SharedPreferences.setMockInitialValues({});
    settings = AppSettingsRepository(await SharedPreferences.getInstance());
    policy = ToolPolicyService(repository: settings);
    executor = ToolExecutor(chatStorage: storage);
    registry = buildRegistry();
    tools = ToolCallService(
      runtimeRegistry: registry,
      toolExecutor: executor,
      toolPolicyService: policy,
    );
  });

  test('stopping before an HTML application is saved leaves no source file',
      () async {
    var stopped = false;
    beforeResolvingArtifactWorkspace = () => stopped = true;
    final result = await tools.executeToolInvocation(
      groupId: groupId,
      invocation: const ToolInvocation(
        toolName: _app,
        arguments: _args,
        status: ToolInvocationStatus.running,
        summary: '',
        requiresConfirmation: false,
      ),
      isCancellationRequested: () => stopped,
    );

    expect(stopped, isTrue);
    expect(result.toolResult?.isSkipped, isTrue);
    expect(result.toolResult?.data['reason'], 'turn_cancelled');
    final files =
        publisher.fileStorageService.rootDirectory.list(recursive: true);
    expect(await files.where((entry) => entry is File).isEmpty, isTrue);
  });

  test('only supported, fully wired mobile hosts expose both application tools',
      () {
    for (final platform in [
      'ios',
      'android',
      'macos',
      'web',
      'windows',
      'linux'
    ]) {
      final names =
          registry.getDefinitionsForPlatform(platform).map((d) => d.name);
      for (final name in [_app, _guide]) {
        expect(names.contains(name), ['ios', 'android'].contains(platform));
      }
    }
    for (final unavailable in [
      buildRegistry(supported: false),
      buildRegistry(hasStorage: false),
      buildRegistry(hasSettings: false),
    ]) {
      expect(unavailable.findHandler(_app), isNull);
      expect(unavailable.findHandler(_guide), isNull);
      expect(unavailable.findHandler('create_visualization'), isNotNull);
    }
  });

  test(
      'both locales present distinct tools and a runtime-aware creation schema',
      () {
    final app = registry.findHandler(_app)!.definition;
    final guide = registry.findHandler(_guide)!.definition;
    for (final locale in PromptLocale.values) {
      final prompt = const PromptBuilderService()
          .buildSystemPrompt(stage: PromptStage.planner, locale: locale);
      expect(prompt, contains('create_visualization__guideline'));
      expect(prompt, contains(_guide));
      final guideSchema = guide.toPlannerJsonSchema(locale: locale);
      expect(guideSchema['required'], isEmpty);
      expect(
          guideSchema['properties']['icon_queries']['items']['type'], 'string');
      expect(app.resolveDescriptionForModel(locale), contains(_guide));
      expect(app.resolveDescriptionForModel(locale),
          isNot(contains('artifact.storage.get')));
      final schema = app.toPlannerJsonSchema(locale: locale);
      expect(schema['required'], unorderedEquals(_args.keys));
      final fields = schema['properties'] as Map;
      expect(
          fields.keys,
          unorderedEquals([
            ..._args.keys,
            'description',
            'replaces_source_path',
            'runtime',
            'display',
            'orientation',
            'files',
          ]));
      expect(fields['uses']['type'], 'array');
      expect(fields['uses']['items']['type'], 'string');
      expect(fields['uses']['items']['enum'],
          unorderedEquals(ApplicationCapabilities.modules));
      expect(
          fields['runtime']['enum'], ['html', 'react', 'three', 'react-three']);
      expect(fields['display']['enum'], ['utility', 'immersive']);
      expect(
          fields['orientation']['enum'], ['auto', 'portrait', 'landscape']);
      expect(fields['files']['type'], 'object');
      expect(fields['source']['description'], contains('#artifact-root'));
      for (final property in fields.values) {
        expect(property['description'], isNotEmpty);
      }
    }
  });

  test(
      'icon discovery survives the real tool transcript without expanding it to the catalog',
      () async {
    final result = await execute(_guide, {
      'icon_queries': [
        ' Sprout ',
        'ship wheel',
        'SPROUT',
        'no-such-lucide-glyph'
      ]
    });
    final matches = result.data['icon_matches'] as Map;
    expect(matches.keys, ['sprout', 'ship wheel', 'no-such-lucide-glyph']);
    expect(matches['no-such-lucide-glyph'], isEmpty);
    final replay = _replay(result);
    expect(replay, contains('sprout'));
    expect(replay, contains('ship-wheel'));
    expect(replay, contains('artifact.clipboard.writeText'));
    expect(replay, isNot(contains('circle-question-mark')));
  });

  test(
      'JSX is compiled before publication and a failed edit preserves the build',
      () async {
    final args = {..._args, 'runtime': 'react', 'source': '<p>Original</p>'};
    final invalid = await execute(_app, {...args, 'source': 'invalid JSX'});
    expect(invalid.errorMessage, 'react_syntax_error');
    expect(invalid.data['line'], 2);
    expect(await publisher.artifactRepository.listByGroup(groupId), isEmpty);
    final result = await execute(_app, args);
    expect(result.status, ToolExecutionStatus.success);
    expect(result.data['runtime'], 'react-18.3.1');
    final path = result.data['sourcePath'] as String;
    final instance = result.data['instanceId'] as String;
    expect(path, endsWith('.jsx'));
    expect(_replay(result), isNot(contains('/* compiled')));
    await storage.insertMessage(
        ChatMessage(
          text: '',
          role: MessageRole.assistant,
          status: MessageStatus.completed,
          contentType: MessageContentType.toolResult,
          payloadJson: result.toJson(),
        ),
        groupId);
    final store =
        ApplicationStore.forSandbox(publisher.fileStorageService.rootDirectory);
    const source = '<p>Original</p>';
    expect(await store.readBuild(groupId, instance, 'react-18.3.1', source),
        '/* compiled <p>Original</p> | three=false | files=[] */');
    await expectLater(
        publisher.prepareApplicationWrite(groupId, path, source, 'invalid JSX'),
        throwsA(isA<ApplicationReactCompileException>()));
    expect(await publisher.fileStorageService.readArtifactSource(path), source);
    expect(await store.readBuild(groupId, instance, 'react-18.3.1', source),
        isNotNull);
    const second = '<p>Revised</p>';
    expect(
        await publisher.prepareApplicationWrite(groupId, path, source, second),
        isNotNull);
    expect(await store.readBuild(groupId, instance, 'react-18.3.1', source),
        isNotNull);
    expect(await store.readBuild(groupId, instance, 'react-18.3.1', second),
        '/* compiled <p>Revised</p> | three=false | files=[] */');
    final otherGroup = await storage.insertGroup(ChatGroup(title: 'Other'));
    await expectLater(
      publisher.prepareApplicationWrite(otherGroup, path, source, second),
      throwsA(isA<ApplicationReactCompileException>()
          .having((error) => error.code, 'code', 'react_edit_unavailable')),
    );
    expect(
      await publisher.prepareApplicationWrite(
          groupId, '/workspaces/owner/artifacts/reference.jsx', source, second),
      isNull,
    );
  });

  test('Three.js saves sanitized HTML and a versioned openable receipt',
      () async {
    const source = '<script src="https://example.org/external.js"></script>'
        '<canvas aria-label="Assembly"></canvas>'
        '<button type="button">Reset view</button><p>Exploded view fallback</p>'
        '<script>const {THREE,mount} = window.artifact3d;</script>';
    final result = await execute(_app, {
      ..._args,
      'runtime': 'three',
      'source': source,
    });

    expect(result.status, ToolExecutionStatus.success);
    expect(result.data['runtime'], 'three-0.180.0');
    expect(TurnDelivery.hasDisplayableResult(result), isTrue);
    final path = result.data['sourcePath'] as String;
    expect(path, endsWith('.html'));
    final saved = await publisher.fileStorageService.readArtifactSource(path);
    expect(saved, contains('window.artifact3d'));
    expect(saved, contains('Exploded view fallback'));
    expect(saved, isNot(contains('https://example.org/external.js')));

    final store =
        ApplicationStore.forSandbox(publisher.fileStorageService.rootDirectory);
    expect(
      await store.readBuild(groupId, result.data['instanceId'] as String,
          'three-0.180.0', source),
      isNull,
    );
    final carrier = _replay(result);
    expect(carrier, contains('Saved runtime: three-0.180.0'));
    expect(carrier, contains('Execution and device actions are unverified'));
    expect(carrier, isNot(contains('window.artifact3d')));
  });

  test(
      'the next planner transcript contains the SDK, with sharing filtered live',
      () async {
    final guide = await execute(_guide);
    final replay = _replay(guide);
    expect(replay, contains(ArtifactIcons.guide));
    for (final identifier in [
      '#artifact-root',
      'window.artifact',
      'artifact.storage.get',
      'artifact.photo.capture',
      'artifact.photo.pick',
      'artifact.ocr.read',
      'artifact.scan.code',
      'artifact.haptics.tap',
      'artifact.haptics.impact',
      'artifact.haptics.selection',
      'artifact.haptics.notification',
      'artifact.clipboard.writeText',
      'artifact.share.text',
      'artifact.chat.attach',
      'react-three',
      'immersive',
      'lucide-react',
      'mountLoop',
      '4 MiB',
    ]) {
      expect(replay, contains(identifier));
    }
    await policy.blockTool('share_result');
    final filtered = _replay(await execute(_guide));
    expect(filtered, isNot(contains('artifact.share.text')));
    expect(filtered, contains('artifact.clipboard.writeText'));
    expect(filtered, contains('artifact.chat.attach'));
    final denied = await execute(_app, {
      ..._args,
      'uses': ['share']
    });
    expect(denied.errorMessage, 'application_capability_unavailable');
    expect(_replay(denied), contains(_guide));
    expect(await publisher.artifactRepository.listByGroup(groupId), isEmpty);
    expect((await execute(_app, _args)).status, ToolExecutionStatus.success);
    await policy.unblockTool('share_result');
    expect(
        (await execute(_app, {
          ..._args,
          'uses': ['share']
        }))
            .status,
        ToolExecutionStatus.success);
  });

  test(
      'blocking the creator or its guide removes the pair and stops queued calls',
      () async {
    for (final blocked in [_app, _guide]) {
      await policy.blockTool(blocked);
      for (final name in [_app, _guide]) {
        final access = await policy
            .resolveToolAccess(registry.findHandler(name)!.definition);
        expect(access.isVisibleToPlanner, isFalse);
        final result = await execute(name, name == _app ? _args : {});
        expect(result.errorMessage, 'tool_blocked');
      }
      final visual = registry.findHandler('create_visualization')!.definition;
      expect(
          (await policy.resolveToolAccess(visual)).isVisibleToPlanner, isTrue);
      await policy.unblockTool(blocked);
    }
    expect(await publisher.artifactRepository.listByGroup(groupId), isEmpty);
  });

  test('same ID allocates fresh host identities and distinct editable files',
      () async {
    const hostile = '00000000000000000000000000000000';
    const source = '<p>独立应用</p><script>let revision = 1;</script>';
    final first = await execute(_app, {
      ..._args,
      'instanceId': hostile,
      'source': '$source<script src="remote.js"></script>',
      'description': '  随手记  ',
      'uses': ['photo', 'ocr', 'photo'],
    });
    final second = await execute(_app, _args);
    final ids = <Object?>{};
    for (final result in [first, second]) {
      expect(result.status, ToolExecutionStatus.success);
      final data = result.data;
      expect(data['artifactId'], _args['id']);
      expect(data['title'], _args['title']);
      expect(data['type'], 'html');
      expect(data['instanceId'], matches(RegExp(r'^[a-f0-9]{32}$')));
      expect(data['instanceId'], isNot(hostile));
      final file = File(
          '${publisher.fileStorageService.rootDirectory.path}${data['sourcePath']}');
      expect(data['fileVersion'], {
        'sizeBytes': await file.length(),
        'modifiedAtMillis': (await file.stat()).modified.millisecondsSinceEpoch,
      });
      expect(ids.add(data['instanceId']), isTrue);
      expect(data, isNot(contains('source')));
      expect(jsonEncode(result.toJson()), isNot(contains('let revision')));
      final replay = _replay(result);
      expect(replay, contains(data['sourcePath']));
      expect(replay, isNot(contains(data['instanceId'])));
      expect(replay, isNot(contains('let revision')));
    }
    expect(first.data['description'], '随手记');
    expect(first.data['uses'], ['photo', 'ocr']);
    expect(second.data['uses'], isEmpty);
    expect(first.data['bytes'], utf8.encode(source).length);
    final firstPath = first.data['sourcePath'] as String;
    final secondPath = second.data['sourcePath'] as String;
    expect(firstPath, isNot(secondPath));
    expect(await publisher.fileStorageService.readArtifactSource(firstPath),
        source);
    expect(await publisher.fileStorageService.readArtifactSource(secondPath),
        _args['source']);
    final latest = await publisher.artifactRepository
        .findByGroupAndArtifactId(groupId: groupId, artifactId: 'journal');
    expect(latest!.sourcePath, secondPath);
  });

  test('empty replacement placeholders create independent applications',
      () async {
    final original = await execute(_app, _args);
    expect(original.status, ToolExecutionStatus.success);
    await storage.insertMessage(
        ChatMessage(
          text: '',
          role: MessageRole.assistant,
          status: MessageStatus.completed,
          contentType: MessageContentType.toolResult,
          payloadJson: original.toJson(),
        ),
        groupId);

    final ids = {original.data['instanceId']};
    for (final placeholder in [null, '', ' \t\n ']) {
      final result =
          await execute(_app, {..._args, 'replaces_source_path': placeholder});
      expect(result.status, ToolExecutionStatus.success);
      expect(result.data, isNot(contains('replacesInstanceId')));
      expect(ids.add(result.data['instanceId']), isTrue);
    }
  });

  test('replacement must name a current application in this conversation',
      () async {
    Future<void> persist(ToolResult result, int owner) async {
      await storage.insertMessage(
          ChatMessage(
            text: '',
            role: MessageRole.assistant,
            status: MessageStatus.completed,
            contentType: MessageContentType.toolResult,
            payloadJson: result.toJson(),
          ),
          owner);
    }

    final first = await execute(_app, _args);
    final path = first.data['sourcePath'] as String;
    final foreign = await storage.insertGroup(ChatGroup(title: 'Other'));
    await persist(first, foreign);
    final denied =
        await execute(_app, {..._args, 'replaces_source_path': path});
    expect(denied.errorMessage, 'invalid_application_replacement');

    await persist(first, groupId);
    final badType = await execute(_app, {..._args, 'replaces_source_path': 42});
    expect(badType.errorMessage, 'invalid_application_replaces_source_path');
    final outside = await execute(
        _app, {..._args, 'replaces_source_path': '../other.html'});
    expect(outside.errorMessage, 'invalid_application_replacement');
    final replacement =
        await execute(_app, {..._args, 'replaces_source_path': ' $path '});
    expect(replacement.status, ToolExecutionStatus.success);
    expect(replacement.data['replacesInstanceId'], first.data['instanceId']);
    expect(replacement.data['instanceId'], isNot(first.data['instanceId']));
    await persist(replacement, groupId);
    final retired =
        await execute(_app, {..._args, 'replaces_source_path': path});
    expect(retired.errorMessage, 'invalid_application_replacement');
  });

  test('new creations cannot take over a deleted application file', () async {
    final first = await execute(_app, _args);
    final path = first.data['sourcePath'] as String;
    expect(path, isNot(contains(first.data['instanceId'])));
    final oldFile =
        File('${publisher.fileStorageService.rootDirectory.path}$path');
    await oldFile.delete();
    final second = await execute(_app, _args);
    final visual = await execute('create_visualization', {
      'id': _args['id'],
      'title': '说明图',
      'type': 'html',
      'source': '<p>说明</p>',
    });
    for (final result in [second, visual]) {
      expect(result.status, ToolExecutionStatus.success);
      expect(result.data['sourcePath'], isNot(path));
    }
    expect(await oldFile.exists(), isFalse);
  });

  test(
      'bad arguments and invalid markup produce actionable errors before writing',
      () async {
    for (final field in _args.keys) {
      final result = await execute(_app, {..._args}..remove(field));
      expect(result.errorMessage, 'invalid_application_$field');
      expect(_replay(result), contains(field));
    }
    for (final changes in [
      {'id': '../outside'},
      {'title': '   '},
      {'description': 12},
      {'uses': 'photo'},
      {
        'uses': ['camera']
      },
      {
        'uses': [1]
      },
      {'runtime': 'three-0.180.0'},
      {'source': '   '},
    ]) {
      final result = await execute(_app, {..._args, ...changes});
      expect(result.status, ToolExecutionStatus.failure);
    }
    final invalid = await execute(_app, {
      ..._args,
      'source': '<p id="one"></p><input id="one">',
    });
    final text = _replay(invalid);
    expect(text, contains('duplicate_element_id'));
    expect(text, contains('create_application'));
    expect(text, isNot(contains('create_visualization')));
    expect(await publisher.artifactRepository.listByGroup(groupId), isEmpty);
    expect(
        Directory(
                '${publisher.fileStorageService.rootDirectory.path}/workspaces')
            .existsSync(),
        isFalse);
    final log = toolArgumentsForLog(_app, _args);
    expect(log, isNot(contains(_args['source'])));
    expect(log, isNot(contains(_args['title'])));
  });

  test('a saved application stays displayable and leaves room for a reply',
      () async {
    final saved = await execute(_app, _args);
    expect(saved.data['artifactId'], _args['id']);
    expect(TurnDelivery.hasDisplayableResult(saved), isTrue);
    expect(
      TurnDelivery.verified(calls: const [
        ModelToolCall(
          toolName: _app,
          providerCallId: 'call-1',
          sequence: 1,
          arguments: {..._args, 'final_delivery': true},
        ),
      ], results: [
        _event(saved)
      ], steps: const []),
      isFalse,
    );

    for (final changes in [
      {'artifactId': ''},
      {'instanceId': 'journal'},
      {'type': 'svg'},
      {'title': ''},
      {'bytes': 0},
      {'sourcePath': '/memories/tool.html'},
      {
        'uses': ['unknown']
      },
    ]) {
      expect(
          TurnDelivery.hasDisplayableResult(ToolResult(
            toolName: _app,
            status: ToolExecutionStatus.success,
            data: {...saved.data, ...changes},
          )),
          isFalse,
          reason: changes.toString());
    }
    expect(TurnDelivery.supportsTool(_guide), isFalse);
  });

  test(
      'react-three, display, orientation and companion modules compile and edit safely',
      () async {
    const entry = 'import { step } from "./engine.js";\nexport default () => 1;';
    final result = await execute(_app, {
      ..._args,
      'id': 'cube-runner',
      'title': '方块跑酷',
      'runtime': 'react-three',
      'display': 'immersive',
      'orientation': 'landscape',
      'files': {
        './engine.js': 'export const step = () => 1;',
        'components/Hud.jsx': 'export const Hud = () => null;',
      },
      'source': entry,
    });
    expect(result.status, ToolExecutionStatus.success);
    expect(lastAllowThree, isTrue);
    expect(lastCompiledFiles, {
      'engine.js': 'export const step = () => 1;',
      'components/Hud.jsx': 'export const Hud = () => null;',
    });
    expect(result.data['runtime'], ApplicationRuntime.reactThree180.wireValue);
    expect(result.data['display'], 'immersive');
    expect(result.data['orientation'], 'landscape');
    final entryPath = result.data['sourcePath'] as String;
    final modulesDir = applicationModulesDirPath(entryPath)!;
    final enginePath = '$modulesDir/engine.js';
    expect(entryPath, endsWith('.app.jsx'));
    expect(result.data['modulePaths'], ['$modulesDir/components/Hud.jsx', enginePath]);
    expect(await publisher.fileStorageService.readArtifactSource(enginePath),
        'export const step = () => 1;');

    final creationMsg = ChatMessage(
      id: 10,
      text: '',
      role: MessageRole.assistant,
      status: MessageStatus.completed,
      timestamp: DateTime.fromMillisecondsSinceEpoch(10),
      contentType: MessageContentType.toolResult,
      payloadJson: result.toJson(),
    );
    await storage.insertMessage(creationMsg, groupId);
    final projected = ApplicationCreationProjection.savedApplication(
      message: creationMsg,
      result: result,
      groupId: groupId,
      turnId: 't1',
    )!;
    expect(projected.applicationRuntime, ApplicationRuntime.reactThree180);
    expect(projected.applicationDisplayMode, ApplicationDisplayMode.immersive);
    expect(projected.applicationOrientation, ApplicationOrientation.landscape);

    final store =
        ApplicationStore.forSandbox(publisher.fileStorageService.rootDirectory);
    final instance = result.data['instanceId'] as String;
    final initialFiles = {
      'engine.js': 'export const step = () => 1;',
      'components/Hud.jsx': 'export const Hud = () => null;',
    };
    final initialKey = applicationBuildSourceKey(entry, initialFiles);
    final wire = ApplicationRuntime.reactThree180.wireValue;
    expect(await store.readBuild(groupId, instance, wire, initialKey), isNotNull);

    await expectLater(
      publisher.prepareApplicationWrite(
          groupId, enginePath, 'export const step = () => 1;', 'invalid JSX'),
      throwsA(isA<ApplicationReactCompileException>()),
    );
    expect(await store.readBuild(groupId, instance, wire, initialKey), isNotNull);

    const nextEngine = 'export const step = () => 2;';
    expect(
      await publisher.prepareApplicationWrite(
          groupId, enginePath, 'export const step = () => 1;', nextEngine),
      isNotNull,
    );
    expect(lastAllowThree, isTrue);
    expect(lastCompiledFiles!['engine.js'], nextEngine);
    final nextKey =
        applicationBuildSourceKey(entry, {...initialFiles, 'engine.js': nextEngine});
    expect(await store.readBuild(groupId, instance, wire, initialKey), isNotNull);
    expect(await store.readBuild(groupId, instance, wire, nextKey), isNotNull);

    final editMsg = ChatMessage(
      id: 20,
      role: MessageRole.assistant,
      text: '',
      timestamp: DateTime.fromMillisecondsSinceEpoch(20),
      contentType: MessageContentType.toolResult,
      payloadJson: {'toolName': 'Edit', 'status': 'success', 'data': {'filePath': enginePath}},
    );
    expect(ApplicationLifecycle.affectsApplications(editMsg), isTrue);
    final lifecycle = ApplicationLifecycle.resolve([
      ChatMessage(id: 1, role: MessageRole.user, text: 'create', timestamp: DateTime.fromMillisecondsSinceEpoch(1)),
      creationMsg,
      ChatMessage(id: 15, role: MessageRole.user, text: 'edit', timestamp: DateTime.fromMillisecondsSinceEpoch(15)),
      editMsg,
    ], groupId);
    expect(lifecycle.entries[20]?.instanceId, instance);
    expect(lifecycle.entries[20]?.isApplicationUpdate, isTrue);
    expect(lifecycle.entries[20]?.applicationRuntime, ApplicationRuntime.reactThree180);
  });

  test('validates display, orientation and companion files strictly', () async {
    final tooMany = {for (var i = 0; i < 17; i++) 'm$i.js': 'export const v=$i;'};
    for (final (field, changes) in [
      ('display', {'display': 'fullscreen'}),
      ('orientation', {'orientation': 'upside-down'}),
      ('files', {'runtime': 'html', 'files': {'a.js': 'export const x=1;'}}),
      ('files', {'runtime': 'three', 'files': {'a.js': 'export const x=1;'}}),
      ('files', {'runtime': 'react', 'files': {'../a.js': 'export const x=1;'}}),
      ('files', {'runtime': 'react', 'files': {'notes.txt': 'plain'}}),
      ('files', {'runtime': 'react', 'files': {'./a.js': '1', 'a.js': '2'}}),
      ('files', {'runtime': 'react', 'files': tooMany}),
      ('files', {'runtime': 'react', 'files': {'big.js': 'a' * (384 * 1024 + 1)}}),
    ]) {
      final result = await execute(_app, {..._args, ...changes});
      expect(result.errorMessage, 'invalid_application_$field', reason: '$changes');
    }
  });
}
