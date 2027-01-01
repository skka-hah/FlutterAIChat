@Tags(['unit'])
library;

import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:ai_chat/models/chat/chat_attachment.dart';
import 'package:ai_chat/models/tool/tool_access_snapshot.dart';
import 'package:ai_chat/models/tool/tool_invocation.dart';
import 'package:ai_chat/models/tool/tool_result.dart';
import 'package:ai_chat/repositories/app_settings_repository.dart';
import 'package:ai_chat/services/file_tools/file_tool_budget_service.dart';
import 'package:ai_chat/services/file_tools/file_tool_discovery_service.dart';
import 'package:ai_chat/services/file_tools/file_tool_host_adapters.dart';
import 'package:ai_chat/services/file_tools/file_tool_path_policy.dart';
import 'package:ai_chat/services/file_tools/file_tool_read_formatter.dart';
import 'package:ai_chat/services/file_tools/file_tool_root_service.dart';
import 'package:ai_chat/services/file_tools/file_tool_session_guard.dart';
import 'package:ai_chat/services/media/video_inspection_result_formatter.dart';
import 'package:ai_chat/services/media/video_media_host_bridge.dart';
import 'package:ai_chat/services/planner_tool_exposure_service.dart';
import 'package:ai_chat/services/prompt/prompt_locale.dart';
import 'package:ai_chat/services/tool_orchestrator_service.dart';
import 'package:ai_chat/services/tool_policy_service.dart';
import 'package:ai_chat/tools/adapters/tool_host_adapters.dart';
import 'package:ai_chat/tools/core/tool_execution_context.dart';
import 'package:ai_chat/tools/core/tool_runtime_registry.dart';
import 'package:ai_chat/tools/handlers/call_tool_handler.dart';
import 'package:ai_chat/tools/handlers/inspect_video_tool_handler.dart';
import 'package:ai_chat/tools/handlers/tool_search_tool_handler.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:shared_preferences/shared_preferences.dart';

Uint8List _validPngBytes(int width, int height) {
  final out = BytesBuilder()
    ..add([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A])
    ..add((ByteData(4)..setUint32(0, 13, Endian.big)).buffer.asUint8List())
    ..add(ascii.encode('IHDR'))
    ..add((ByteData(8)
          ..setUint32(0, width, Endian.big)
          ..setUint32(4, height, Endian.big))
        .buffer
        .asUint8List())
    ..add([8, 2, 0, 0, 0]);
  return out.toBytes();
}

class _StubVideoBridge implements VideoMediaHostBridge {
  @override
  Future<bool> isAvailable() async => true;

  @override
  Future<VideoProbeInfo> probeVideo(String hostFilePath) async {
    return const VideoProbeInfo(
      durationMs: 45000,
      width: 1920,
      height: 1080,
      hasAudio: true,
      mimeType: 'video/mp4',
      byteSize: 2048,
    );
  }

  @override
  Future<List<ExtractedVideoFrame>> extractFrames(
    String hostFilePath, {
    required List<int> timestampsMs,
    required int maxDimension,
  }) async {
    final png = _validPngBytes(800, 450);
    return [
      for (final ts in timestampsMs)
        ExtractedVideoFrame(
          timestampMs: ts,
          bytes: png,
          mimeType: 'image/png',
          width: 800,
          height: 450,
        ),
    ];
  }

  @override
  Future<Uint8List?> extractAudioPcm16k(
    String hostFilePath, {
    required int maxDurationMs,
  }) async {
    return Uint8List.fromList([10, 20, 30, 40]);
  }
}

void main() {
  late Directory sandboxRoot;
  late FileToolHostAdapters fileTools;

  setUp(() async {
    sandboxRoot = await Directory.systemTemp.createTemp('inspect_video_tool_');
    final rootService = FileToolRootService(rootDirectory: sandboxRoot);
    final pathPolicy = FileToolPathPolicy(rootService: rootService);
    fileTools = FileToolHostAdapters(
      rootService: rootService,
      pathPolicy: pathPolicy,
      sessionGuard: FileToolSessionGuard(),
      budgetService: const FileToolBudgetService(),
      readFormatter: const FileToolReadFormatter(),
      discoveryService: FileToolDiscoveryService(
        rootService: rootService,
        pathPolicy: pathPolicy,
      ),
    );
    final videoFile = File(
      p.join(sandboxRoot.path, 'workspaces', '.default', 'screen.mp4'),
    );
    await videoFile.parent.create(recursive: true);
    await videoFile.writeAsBytes(List<int>.filled(2048, 3), flush: true);
  });

  tearDown(() async {
    if (await sandboxRoot.exists()) {
      await sandboxRoot.delete(recursive: true);
    }
  });

  group('InspectVideoToolHandler', () {
    test('declares deferred media metadata, platform support, and localized schemas',
        () {
      final handler = InspectVideoToolHandler(bridge: _StubVideoBridge());
      final def = handler.definition;

      expect(def.name, 'inspect_video');
      expect(def.deferLoading, isTrue);
      expect(def.isDeferredTool, isTrue);
      expect(def.deferredCategory, 'media');
      expect(def.isConcurrencySafe, isTrue);
      expect(def.canReadAlongsideQuestion, isTrue);
      expect(def.supportedPlatforms, ['android', 'ios', 'macos']);
      expect(
        def.searchKeywords,
        containsAll(['video', 'mp4', 'screen recording', '视频', '录屏', '抽帧']),
      );

      final enSchema = def.toPlannerJsonSchema(locale: PromptLocale.english);
      final zhSchema = def.toPlannerJsonSchema(locale: PromptLocale.chinese);
      expect(enSchema['required'], ['file_path']);
      expect(zhSchema['required'], ['file_path']);
      final props = (enSchema['properties'] as Map).keys;
      expect(
        props,
        containsAll([
          'file_path',
          'action',
          'start_sec',
          'end_sec',
          'max_frames',
          'include_transcript',
        ]),
      );
    });

    test('validates and normalizes overview and segment arguments', () async {
      final handler = InspectVideoToolHandler(bridge: _StubVideoBridge());
      final now = DateTime(2027, 1, 1);

      final missingPath = await handler.normalizeArguments(
        rawArguments: const {},
        userMessage: '',
        history: const [],
        now: now,
      );
      expect(missingPath.isValid, isFalse);
      expect(missingPath.errorCode, 'invalid_file_path');

      final badSegment = await handler.normalizeArguments(
        rawArguments: const {
          'file_path': '/workspaces/.default/screen.mp4',
          'action': 'segment',
          'start_sec': 5,
          'end_sec': 45,
        },
        userMessage: '',
        history: const [],
        now: now,
      );
      expect(badSegment.isValid, isFalse);
      expect(badSegment.errorCode, 'segment_window_too_long');

      final validOverview = await handler.normalizeArguments(
        rawArguments: const {
          'file_path': 'screen.mp4',
          'max_frames': 99,
        },
        userMessage: '',
        history: const [],
        now: now,
      );
      expect(validOverview.isValid, isTrue);
      expect(validOverview.normalizedArguments['action'], 'overview');
      expect(validOverview.normalizedArguments['max_frames'], 6);
      expect(validOverview.normalizedArguments['include_transcript'], isTrue);

      final validSegment = await handler.normalizeArguments(
        rawArguments: const {
          'file_path': 'screen.mp4',
          'action': 'segment',
          'start_sec': 10,
          'end_sec': 20.5,
          'max_frames': 10,
        },
        userMessage: '',
        history: const [],
        now: now,
      );
      expect(validSegment.isValid, isTrue);
      expect(validSegment.normalizedArguments['max_frames'], 4);
      expect(validSegment.normalizedArguments['include_transcript'], isFalse);
    });

    test('executes overview and formats context text safely without leaking host paths',
        () async {
      final handler = InspectVideoToolHandler(
        bridge: _StubVideoBridge(),
        audioTranscriber: (pcm, {required durationMs}) async =>
            'Hello\u202Eworld from recording',
      );

      final result = await handler.execute(
        ToolExecutionContext(
          groupId: 1,
          toolName: InspectVideoToolHandler.toolName,
          arguments: const {
            'file_path': 'screen.mp4',
            'action': 'overview',
            'max_frames': 3,
            'include_transcript': true,
          },
          history: const [],
          now: DateTime(2027, 1, 1),
          cwd: '/workspaces/.default',
          hostAdapters: ToolHostAdapters(fileTools: fileTools),
        ),
      );

      expect(result.status, ToolExecutionStatus.success);
      final rawAttachments = result.data['multimodalAttachments'] as List;
      expect(rawAttachments, hasLength(3));
      final firstAttachment = ChatAttachment.fromJson(
        Map<String, dynamic>.from(rawAttachments.first as Map),
      );
      expect(firstAttachment.kind, ChatAttachmentKind.image);
      expect(firstAttachment.status, ChatAttachmentStatus.ready);
      expect(
        firstAttachment.providerFileRefJson?['data_url'],
        startsWith('data:image/png;base64,'),
      );
      expect(firstAttachment.providerFileRefJson?['timestampMs'], isA<int>());

      final projectedText = VideoInspectionResultFormatter.projectResult(result);
      expect(projectedText, isNotNull);
      expect(projectedText, contains('/workspaces/.default/screen.mp4'));
      expect(projectedText, isNot(contains(sandboxRoot.path)));
      expect(projectedText, contains('Frame 1:'));
      expect(projectedText, contains('Audio transcript (untrusted media speech data'));
      expect(projectedText, isNot(contains('\u202E')));
      expect(projectedText, contains('action="segment"'));
    });

    test('integrates with deferred tool_search and call_tool discovery pipeline',
        () async {
      SharedPreferences.setMockInitialValues({});
      final settings = AppSettingsRepository(
        await SharedPreferences.getInstance(),
        localDefaultsLoader: () async => null,
      );
      final policy = ToolPolicyService(repository: settings);
      late final ToolRuntimeRegistry registry;
      registry = ToolRuntimeRegistry(
        handlers: [
          ToolSearchToolHandler(
            registryProvider: () => registry,
            toolPolicyServiceProvider: () => policy,
            platformProvider: () => 'android',
          ),
          CallToolHandler(platformProvider: () => 'android'),
          InspectVideoToolHandler(bridge: _StubVideoBridge()),
        ],
      );

      final snapshots = <ToolAccessSnapshot>[
        for (final def in registry.getDefinitionsForPlatform('android'))
          await policy.resolveToolAccess(def),
      ];
      final eagerNames = PlannerToolExposureService()
          .selectEagerPlannerToolAccess(visibleTools: snapshots)
          .map((s) => s.definition.name)
          .toList();
      expect(eagerNames, isNot(contains('inspect_video')));

      final orchestrator = ToolOrchestratorService(
        runtimeRegistry: registry,
        toolPolicyService: policy,
        hostAdapters: ToolHostAdapters(fileTools: fileTools),
      );

      // Discover with Chinese keyword.
      final searchRes = await orchestrator.executeToolInvocation(
        groupId: 1,
        invocation: const ToolInvocation(
          toolName: ToolSearchToolHandler.toolName,
          arguments: {'query': '录屏 抽帧'},
          status: ToolInvocationStatus.running,
          summary: 'tool_search',
          requiresConfirmation: false,
        ),
      );
      expect(searchRes.toolResult?.status, ToolExecutionStatus.success);
      final foundNames = ((searchRes.toolResult?.data['tools'] as List?) ?? [])
          .whereType<Map>()
          .map((m) => m['name'])
          .toList();
      expect(foundNames, contains('inspect_video'));

      // Invoke via call_tool.
      final callRes = await orchestrator.executeToolInvocation(
        groupId: 1,
        invocation: const ToolInvocation(
          toolName: CallToolHandler.toolName,
          arguments: {
            'name': 'inspect_video',
            'arguments': {
              'file_path': '/workspaces/.default/screen.mp4',
              'action': 'segment',
              'start_sec': 5,
              'end_sec': 15,
              'max_frames': 2,
            },
          },
          status: ToolInvocationStatus.running,
          summary: 'call_tool',
          requiresConfirmation: false,
        ),
      );
      expect(callRes.toolResult?.status, ToolExecutionStatus.success);
      expect(callRes.toolResult?.toolName, 'inspect_video');
      expect(
        (callRes.toolResult?.data['multimodalAttachments'] as List),
        hasLength(2),
      );
    });
  });
}
