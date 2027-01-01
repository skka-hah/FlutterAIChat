import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:ai_chat/database/database_helper.dart';
import 'package:ai_chat/models/artifact/application_display.dart';
import 'package:ai_chat/models/artifact/application_runtime.dart';
import 'package:ai_chat/models/chat/chat_attachment.dart';
import 'package:ai_chat/models/chat_group.dart';
import 'package:ai_chat/models/chat_message.dart';
import 'package:ai_chat/models/response/message_content_type.dart';
import 'package:ai_chat/models/tool/tool_result.dart';
import 'package:ai_chat/repositories/artifact_repository.dart';
import 'package:ai_chat/services/application/application_headless_inspector.dart';
import 'package:ai_chat/services/application/application_snapshot_service.dart';
import 'package:ai_chat/services/artifact/artifact_file_storage_service.dart';
import 'package:ai_chat/services/attachments/chat_attachment_storage_service.dart';
import 'package:ai_chat/services/prompt/prompt_locale.dart';
import 'package:ai_chat/tools/core/tool_execution_context.dart';
import 'package:ai_chat/tools/handlers/artifact_source_publisher.dart';
import 'package:ai_chat/tools/handlers/create_application_tool_handler.dart';
import 'package:ai_chat/tools/handlers/inspect_application_tool_handler.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

void main() {
  setUpAll(() {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
  });

  late Directory tempRoot;
  late DatabaseHelper storage;
  late int groupId;
  late ArtifactRepository artifactRepository;
  late ArtifactFileStorageService fileStorageService;
  late ArtifactSourcePublisher publisher;
  late CreateApplicationToolHandler createHandler;
  late InspectApplicationToolHandler inspectHandler;
  late int fallbackCompileCount;
  ApplicationHeadlessInspectionRequest? lastRequest;
  Future<ApplicationHeadlessInspectionOutcome> Function(
    ApplicationHeadlessInspectionRequest request, {
    bool Function()? isCancelled,
  })? inspectorImpl;

  Future<ToolResult> createApp({
    required int ownerGroupId,
    required Map<String, dynamic> arguments,
  }) async {
    final normalized = await createHandler.normalizeArguments(
      rawArguments: arguments,
      userMessage: 'create app',
      history: const [],
      now: DateTime.utc(2026, 1, 1),
    );
    expect(normalized.isValid, isTrue, reason: normalized.errorContextText);
    final result = await createHandler.execute(
      ToolExecutionContext(
        groupId: ownerGroupId,
        toolName: createHandler.definition.name,
        arguments: normalized.normalizedArguments,
        history: const [],
        now: DateTime.utc(2026, 1, 1),
      ),
    );
    expect(result.status, ToolExecutionStatus.success,
        reason: result.errorMessage);
    await storage.insertMessage(
      ChatMessage(
        text: '',
        role: MessageRole.assistant,
        status: MessageStatus.completed,
        contentType: MessageContentType.toolResult,
        payloadJson: result.toJson(),
      ),
      ownerGroupId,
    );
    return result;
  }

  Future<ToolResult> runInspect({
    required int targetGroupId,
    required Map<String, dynamic> rawArguments,
    bool Function()? isCancellationRequested,
  }) async {
    final resolution = await inspectHandler.normalizeArguments(
      rawArguments: rawArguments,
      userMessage: 'inspect',
      history: const [],
      now: DateTime.utc(2026, 1, 1),
    );
    if (!resolution.isValid) {
      return ToolResult(
        toolName: inspectHandler.definition.name,
        status: ToolExecutionStatus.failure,
        summary: resolution.errorSummary ?? 'invalid',
        errorMessage: resolution.errorCode,
        data: {
          if (resolution.errorContextText != null)
            'message': resolution.errorContextText,
        },
      );
    }
    return inspectHandler.execute(
      ToolExecutionContext(
        groupId: targetGroupId,
        toolName: inspectHandler.definition.name,
        arguments: resolution.normalizedArguments,
        history: const [],
        now: DateTime.utc(2026, 1, 1),
        isCancellationRequested: isCancellationRequested,
      ),
    );
  }

  setUp(() async {
    tempRoot = await Directory.systemTemp.createTemp('inspect-app-test-');
    storage = DatabaseHelper(databaseName: '${tempRoot.path}/chat.db');
    final db = await storage.database;
    addTearDown(() async {
      await db.close();
      await tempRoot.delete(recursive: true);
    });
    groupId = await storage.insertGroup(ChatGroup(title: 'Inspect Group'));
    artifactRepository = ArtifactRepository(storage);
    fileStorageService = ArtifactFileStorageService(
      rootDirectory: Directory('${tempRoot.path}/agent'),
    );
    fallbackCompileCount = 0;
    lastRequest = null;
    inspectorImpl = null;

    publisher = ArtifactSourcePublisher(
      artifactRepository: artifactRepository,
      fileStorageService: fileStorageService,
      compileReact: (source,
              {bool allowThree = false,
              Map<String, String> files = const {}}) async =>
          '/* compiled:${files.keys.length}:$allowThree */',
    );
    createHandler = CreateApplicationToolHandler(
      publisher: publisher,
      availableModules: () async => {'storage', 'haptics'},
    );
    inspectHandler = InspectApplicationToolHandler(
      artifactRepository: artifactRepository,
      fileStorageService: fileStorageService,
      compileReact: (source,
          {bool allowThree = false,
          Map<String, String> files = const {}}) async {
        fallbackCompileCount++;
        return '/* fallback-compiled:${files.keys.length}:$allowThree */';
      },
      inspector: (request, {bool Function()? isCancelled}) async {
        lastRequest = request;
        if (inspectorImpl != null) {
          return inspectorImpl!(request, isCancelled: isCancelled);
        }
        return const ApplicationHeadlessInspectionOutcome(
          success: true,
          reportJson: {'ready': true, 'elementCount': 4},
          runtimeErrors: [],
          elapsedMs: 120,
        );
      },
    );
  });

  group('InspectApplicationToolHandler definition & normalization', () {
    test('exposes mobile-only non-concurrent schema in English and Chinese',
        () {
      final def = inspectHandler.definition;
      expect(def.name, 'inspect_application');
      expect(def.supportedPlatforms, ['android', 'ios']);
      expect(def.isConcurrencySafe, isFalse);

      for (final locale in PromptLocale.values) {
        expect(def.resolveTitle(locale), isNotEmpty);
        expect(def.resolveDescriptionForModel(locale), isNotEmpty);
        final schema = def.toPlannerJsonSchema(locale: locale);
        expect(schema['required'], ['source_path']);
        final props = schema['properties'] as Map<String, dynamic>;
        expect(props.keys, unorderedEquals(['source_path', 'actions', 'viewport']));
        expect(props['actions']['maxItems'], 6);
        expect(props['viewport']['enum'], ['portrait', 'landscape']);
      }
    });

    test('rejects missing source_path, invalid viewport, and bad actions',
        () async {
      final tooManyActions = List.generate(
        7,
        (_) => {'type': 'wait', 'ms': 100},
      );
      final cases = <({String code, Map<String, dynamic> args})>[
        (code: 'invalid_inspect_application_source_path', args: const {}),
        (
          code: 'invalid_inspect_application_source_path',
          args: const {'source_path': '   '},
        ),
        (
          code: 'invalid_inspect_application_viewport',
          args: const {
            'source_path': '/workspaces/.default/artifacts/a.html',
            'viewport': 'square',
          },
        ),
        (
          code: 'invalid_inspect_application_actions',
          args: {
            'source_path': '/workspaces/.default/artifacts/a.html',
            'actions': tooManyActions,
          },
        ),
        (
          code: 'invalid_inspect_application_actions',
          args: const {
            'source_path': '/workspaces/.default/artifacts/a.html',
            'actions': [
              {'type': 'hover', 'target': '#btn'},
            ],
          },
        ),
        (
          code: 'invalid_inspect_application_actions',
          args: const {
            'source_path': '/workspaces/.default/artifacts/a.html',
            'actions': [
              {'type': 'tap'},
            ],
          },
        ),
        (
          code: 'invalid_inspect_application_actions',
          args: const {
            'source_path': '/workspaces/.default/artifacts/a.html',
            'actions': [
              {'type': 'input', 'target': '#name'},
            ],
          },
        ),
        (
          code: 'invalid_inspect_application_actions',
          args: const {
            'source_path': '/workspaces/.default/artifacts/a.html',
            'actions': [
              {'type': 'drag', 'from_x': 0.1, 'from_y': 0.2},
            ],
          },
        ),
        (
          code: 'invalid_inspect_application_actions',
          args: const {
            'source_path': '/workspaces/.default/artifacts/a.html',
            'actions': [
              {'type': 'wait', 'ms': 5000},
            ],
          },
        ),
      ];

      for (final testCase in cases) {
        final resolution = await inspectHandler.normalizeArguments(
          rawArguments: testCase.args,
          userMessage: 'inspect',
          history: const [],
          now: DateTime.utc(2026, 1, 1),
        );
        expect(resolution.isValid, isFalse, reason: '${testCase.args}');
        expect(resolution.errorCode, testCase.code, reason: '${testCase.args}');
      }
    });

    test('normalizes valid interaction steps and viewport cleanly', () async {
      final resolution = await inspectHandler.normalizeArguments(
        rawArguments: const {
          'source_path': ' /workspaces/.default/artifacts/demo.html ',
          'viewport': 'landscape',
          'actions': [
            {'type': 'tap', 'target': ' #start '},
            {'type': 'input', 'target': '#query', 'value': 'hello'},
            {
              'type': 'drag',
              'from_x': 10,
              'from_y': 20,
              'to_x': 80,
              'to_y': 20,
            },
            {'type': 'wait', 'ms': 250},
          ],
        },
        userMessage: 'inspect',
        history: const [],
        now: DateTime.utc(2026, 1, 1),
      );
      expect(resolution.isValid, isTrue);
      expect(
        resolution.normalizedArguments['source_path'],
        '/workspaces/.default/artifacts/demo.html',
      );
      expect(resolution.normalizedArguments['viewport'], 'landscape');
      expect((resolution.normalizedArguments['actions'] as List).length, 4);
    });
  });

  group('InspectApplicationToolHandler ownership & execution', () {
    test('rejects unknown path and applications owned by another conversation',
        () async {
      final otherGroupId =
          await storage.insertGroup(ChatGroup(title: 'Other Group'));
      final foreignApp = await createApp(
        ownerGroupId: otherGroupId,
        arguments: const {
          'id': 'foreign-app',
          'title': '他人应用',
          'uses': <String>[],
          'source': '<button id="go">Go</button>',
        },
      );
      final foreignPath = foreignApp.data['sourcePath'] as String;

      final unknownResult = await runInspect(
        targetGroupId: groupId,
        rawArguments: const {
          'source_path': '/workspaces/.default/artifacts/nonexistent.html',
        },
      );
      expect(unknownResult.status, ToolExecutionStatus.failure);
      expect(unknownResult.errorMessage, 'application_not_owned');
      expect(lastRequest, isNull);

      final foreignResult = await runInspect(
        targetGroupId: groupId,
        rawArguments: {'source_path': foreignPath},
      );
      expect(foreignResult.status, ToolExecutionStatus.failure);
      expect(foreignResult.errorMessage, 'application_not_owned');
      expect(lastRequest, isNull);
    });

    test('forwards actions and returns sanitized report without leaking source',
        () async {
      const secretSource =
          '<button id="play">Start</button><script>const SECRET_TOKEN = "do-not-leak";</script>';
      final created = await createApp(
        ownerGroupId: groupId,
        arguments: const {
          'id': 'arcade',
          'title': '街机小游戏',
          'uses': <String>[],
          'display': 'immersive',
          'orientation': 'landscape',
          'source': secretSource,
        },
      );
      final sourcePath = created.data['sourcePath'] as String;

      final syntheticFileUrl = ['file:', '//', 'Users/alice/private/app.html'].join();
      final syntheticHostPath = ['/', 'Users', '/alice/private/app.js'].join();
      inspectorImpl = (request, {bool Function()? isCancelled}) async {
        return ApplicationHeadlessInspectionOutcome(
          success: true,
          reportJson: {
            'ready': true,
            'visibleControls': 2,
            'source': 'LEAKED_SOURCE_BLOB',
            'outerHTML': '<div>LEAKED_HTML</div>',
            'note': 'Loaded from $syntheticFileUrl cleanly',
          },
          runtimeErrors: [
            'TypeError at $syntheticHostPath:12',
          ],
          elapsedMs: 245,
        );
      };

      final result = await runInspect(
        targetGroupId: groupId,
        rawArguments: {
          'source_path': sourcePath,
          'actions': const [
            {'type': 'tap', 'target': '#play'},
            {'type': 'wait', 'ms': 200},
          ],
        },
      );

      expect(result.status, ToolExecutionStatus.success);
      expect(lastRequest, isNotNull);
      expect(lastRequest!.sourcePath, sourcePath);
      expect(lastRequest!.entrySource, secretSource);
      expect(lastRequest!.runtime, ApplicationRuntime.html);
      expect(lastRequest!.displayMode, ApplicationDisplayMode.immersive);
      expect(lastRequest!.orientation, ApplicationOrientation.landscape);
      expect(lastRequest!.viewport, 'landscape');
      expect(lastRequest!.actions, [
        {'type': 'tap', 'target': '#play'},
        {'type': 'wait', 'ms': 200},
      ]);

      expect(result.data['sourcePath'], sourcePath);
      expect(result.data['title'], '街机小游戏');
      expect(result.data['elapsedMs'], 245);
      final report = result.data['report'] as Map<String, dynamic>;
      expect(report['ready'], isTrue);
      expect(report['visibleControls'], 2);
      expect(report.containsKey('source'), isFalse);
      expect(report.containsKey('outerHTML'), isFalse);
      expect(report['note'], isNot(contains('alice')));

      final serialized = jsonEncode(result.toJson());
      expect(serialized, isNot(contains('SECRET_TOKEN')));
      expect(serialized, isNot(contains('LEAKED_SOURCE_BLOB')));
      expect(serialized, isNot(contains('LEAKED_HTML')));
      expect(serialized, isNot(contains(syntheticHostPath)));
      expect(serialized, isNot(contains(tempRoot.path)));
    });

    test('uses cached React build and falls back to compileReact on cache miss',
        () async {
      final created = await createApp(
        ownerGroupId: groupId,
        arguments: const {
          'id': 'react-calc',
          'title': '计算器',
          'runtime': 'react',
          'uses': <String>[],
          'files': {'math.js': 'export const add = (a, b) => a + b;'},
          'source': 'import { add } from "./math.js"; export default () => add(1, 2);',
        },
      );
      final sourcePath = created.data['sourcePath'] as String;
      final instanceId = created.data['instanceId'] as String;

      // First run hits the saved build cache.
      final cachedResult = await runInspect(
        targetGroupId: groupId,
        rawArguments: {'source_path': sourcePath},
      );
      expect(cachedResult.status, ToolExecutionStatus.success);
      expect(fallbackCompileCount, 0);
      expect(lastRequest!.compiledScript, '/* compiled:1:false */');
      expect(lastRequest!.companionFiles, {
        'math.js': 'export const add = (a, b) => a + b;',
      });

      // Remove build cache file to verify fallback compilation path.
      final cacheFile = File(
        '${tempRoot.path}/application-data/$groupId/$instanceId.builds.json',
      );
      expect(await cacheFile.exists(), isTrue);
      await cacheFile.delete();

      final fallbackResult = await runInspect(
        targetGroupId: groupId,
        rawArguments: {'source_path': sourcePath},
      );
      expect(fallbackResult.status, ToolExecutionStatus.success);
      expect(fallbackCompileCount, 1);
      expect(lastRequest!.compiledScript, '/* fallback-compiled:1:false */');
    });

    test('respects cancellation before and after async inspection', () async {
      final created = await createApp(
        ownerGroupId: groupId,
        arguments: const {
          'id': 'cancel-demo',
          'title': '取消测试',
          'uses': <String>[],
          'source': '<p>Hello</p>',
        },
      );
      final sourcePath = created.data['sourcePath'] as String;

      final cancelledBefore = await runInspect(
        targetGroupId: groupId,
        rawArguments: {'source_path': sourcePath},
        isCancellationRequested: () => true,
      );
      expect(cancelledBefore.isSkipped, isTrue);
      expect(lastRequest, isNull);

      var cancelled = false;
      inspectorImpl = (request, {bool Function()? isCancelled}) async {
        cancelled = true;
        return const ApplicationHeadlessInspectionOutcome(
          success: true,
          reportJson: {'ready': true},
          elapsedMs: 50,
        );
      };
      final cancelledAfter = await runInspect(
        targetGroupId: groupId,
        rawArguments: {'source_path': sourcePath},
        isCancellationRequested: () => cancelled,
      );
      expect(cancelledAfter.isSkipped, isTrue);
    });
  });

  group('ApplicationSnapshotService', () {
    late ChatAttachmentStorageService attachmentStorage;
    late Directory attachmentRoot;

    setUp(() async {
      attachmentRoot =
          await Directory.systemTemp.createTemp('snapshot-attach-test-');
      addTearDown(() async {
        if (await attachmentRoot.exists()) {
          await attachmentRoot.delete(recursive: true);
        }
      });
      attachmentStorage = ChatAttachmentStorageService(
        resolveRootDirectory: () async => attachmentRoot,
      );
    });

    test('persists captured JPEG bytes as a ready persisted ChatAttachment',
        () async {
      final fakeJpeg = Uint8List.fromList([0xFF, 0xD8, 0xFF, 0xE0, 0x00, 0x10]);
      final service = ApplicationSnapshotService(
        captureBytes: ({int? webViewIdentifier}) async => fakeJpeg,
      );

      final attachment = await service.captureAsAttachment(
        storage: attachmentStorage,
        artifactId: 'Neon-Shooter 3D!',
      );

      expect(attachment, isNotNull);
      expect(attachment!.kind, ChatAttachmentKind.image);
      expect(attachment.source, ChatAttachmentSource.localFile);
      expect(attachment.status, ChatAttachmentStatus.ready);
      expect(attachment.mimeType, 'image/jpeg');
      expect(attachment.byteSize, fakeJpeg.length);
      expect(attachment.fileName, 'snapshot_neon-shooter-3d.jpg');
      expect(
        attachment.localPath,
        matches(
          RegExp(
            r'^/workspaces/\.default/attachments/persisted/appsnap_[^/]+_snapshot_neon-shooter-3d\.jpg$',
          ),
        ),
      );

      final savedFile = File(
        '${attachmentRoot.path}${attachment.localPath}',
      );
      expect(await savedFile.exists(), isTrue);
      expect(await savedFile.readAsBytes(), fakeJpeg);
    });

    test('returns null gracefully when capture fails, is empty, or oversized',
        () async {
      final failureServices = [
        ApplicationSnapshotService(
          captureBytes: ({int? webViewIdentifier}) async => null,
        ),
        ApplicationSnapshotService(
          captureBytes: ({int? webViewIdentifier}) async => Uint8List(0),
        ),
        ApplicationSnapshotService(
          captureBytes: ({int? webViewIdentifier}) async =>
              Uint8List(ApplicationSnapshotService.maxByteCount + 1),
        ),
        ApplicationSnapshotService(
          captureBytes: ({int? webViewIdentifier}) async =>
              throw MissingPluginException('missing'),
        ),
        ApplicationSnapshotService(
          captureBytes: ({int? webViewIdentifier}) async =>
              throw PlatformException(code: 'failed'),
        ),
      ];

      for (final service in failureServices) {
        final result = await service.captureAsAttachment(
          storage: attachmentStorage,
          artifactId: 'demo',
        );
        expect(result, isNull);
      }
    });

    test('guards against concurrent re-entrant snapshot capture calls',
        () async {
      final gate = Completer<Uint8List?>();
      final service = ApplicationSnapshotService(
        captureBytes: ({int? webViewIdentifier}) => gate.future,
      );

      final first = service.captureCurrentWebView();
      final second = await service.captureCurrentWebView();
      expect(second, isNull);

      final payload = Uint8List.fromList([0xFF, 0xD8, 0xFF, 0xD9]);
      gate.complete(payload);
      expect(await first, payload);
    });

    test(
        'accepts OpenAI strict-schema placeholder target="" and zero coords on wait/tap actions',
        () async {
      final created = await createApp(
        ownerGroupId: groupId,
        arguments: {
          'id': 'strict-actions',
          'title': 'Strict Actions',
          'description': 'Test strict-schema placeholders.',
          'runtime': 'html',
          'uses': const <String>[],
          'source': '<button>明细</button>',
        },
      );
      final sourcePath = created.data['sourcePath'] as String;
      inspectorImpl = (request, {isCancelled}) async {
        return const ApplicationHeadlessInspectionOutcome(
          success: true,
          reportJson: {'viewport': {'width': 390, 'height': 844}},
          elapsedMs: 25,
        );
      };

      final result = await runInspect(
        targetGroupId: groupId,
        rawArguments: {
          'source_path': sourcePath,
          'viewport': 'portrait',
          'actions': [
            {
              'type': 'wait',
              'target': '',
              'value': '',
              'from_x': 0,
              'from_y': 0,
              'to_x': 0,
              'to_y': 0,
              'ms': 500,
            },
            {
              'type': 'tap',
              'target': '明细',
              'value': '',
              'from_x': 0,
              'from_y': 0,
              'to_x': 0,
              'to_y': 0,
              'ms': 0,
            },
          ],
        },
      );

      expect(result.status, ToolExecutionStatus.success);
      expect(lastRequest, isNotNull);
      expect(lastRequest!.actions, [
        {'type': 'wait', 'ms': 500},
        {'type': 'tap', 'target': '明细'},
      ]);
    });
  });
}
