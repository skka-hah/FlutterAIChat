import 'package:ai_chat/models/agent/agent_loop_limits.dart';
import 'package:ai_chat/models/agent/model_tool_call.dart';
import 'package:ai_chat/repositories/app_settings_repository.dart';
import 'package:ai_chat/repositories/artifact_repository.dart';
import 'package:ai_chat/repositories/chat_event_repository.dart';
import 'package:ai_chat/repositories/chat_turn_repository.dart';
import 'package:ai_chat/services/application/application_react_compiler.dart';
import 'package:ai_chat/services/artifact/artifact_file_storage_service.dart';
import 'package:ai_chat/services/decision_tool_call_executor.dart';
import 'package:ai_chat/services/tool_call_service.dart';
import 'package:ai_chat/services/tool_executor.dart';
import 'package:ai_chat/storage/chat_storage.dart';
import 'package:ai_chat/theme/app_theme_spec.dart';
import 'package:ai_chat/tools/default_tool_runtime_registry.dart';
import 'package:ai_chat/tools/handlers/artifact_source_publisher.dart';
import 'package:ai_chat/tools/handlers/create_artifact_guideline_tool_handler.dart';
import 'package:ai_chat/tools/handlers/create_artifact_tool_handler.dart';
import 'package:flutter_test/flutter_test.dart';

class _Storage extends Fake implements ChatStorage {}

class _ArtifactRepository extends Fake implements ArtifactRepository {}

class _FileStorageService extends Fake implements ArtifactFileStorageService {}

class _Publisher extends Fake implements ArtifactSourcePublisher {
  @override
  final ArtifactRepository artifactRepository = _ArtifactRepository();
  @override
  final ArtifactFileStorageService fileStorageService = _FileStorageService();
  @override
  ApplicationReactCompiler get compileReact => (
        source, {
        bool allowThree = false,
        Map<String, String> files = const {},
      }) async =>
          '';
}

class _Settings extends Fake implements AppSettingsRepository {}

void main() {
  final storage = _Storage();
  final publisher = _Publisher();
  final tools = ToolExecutor(chatStorage: storage);
  final service = ToolCallService(
    toolExecutor: tools,
    runtimeRegistry: buildDefaultToolRuntimeRegistry(
      toolExecutor: tools,
      createArtifactGuidelineHandler: CreateArtifactGuidelineToolHandler(
        activeThemeSpecProvider: () => AppThemeSpec.claude(),
      ),
      createArtifactHandler: CreateArtifactToolHandler.withPublisher(publisher),
      applicationPublisher: publisher,
      applicationPlatformSupported: true,
      appSettingsRepository: _Settings(),
    ),
  );
  final executor = DefaultDecisionToolCallExecutor(
    turnRepository: ChatTurnRepository(storage),
    eventRepository: ChatEventRepository(storage),
    toolCallService: service,
    limits: const AgentLoopLimits(),
  );

  ModelToolCall call(String name, int sequence) =>
      ModelToolCall(toolName: name, arguments: const {}, sequence: sequence);

  for (final create in ['create_visualization', 'create_application']) {
    final guide = '${create}__guideline';

    test('$guide can overlap a lookup but $create stays isolated', () {
      expect(service.findDefinition(create), isNotNull);
      final search = call('web_search', 0);
      final readGuide = call(guide, 1);
      final publish = call(create, 2);
      final batches =
          executor.debugBuildExecutionBatches([search, readGuide, publish]);
      expect(batches, hasLength(2));
      expect(batches.first.isConcurrent, isTrue);
      expect(batches.first.toolCalls, [search, readGuide]);
      expect(batches.last.isConcurrent, isFalse);
      expect(batches.last.toolCalls, [publish]);
    });

    test('$guide never moves ahead of a pending question', () {
      final question = call('ask_user_question', 0);
      final batches =
          executor.debugBuildExecutionBatches([question, call(guide, 1)]);
      expect(batches.first.questionCount, 1);
      expect(batches.first.toolCalls, [question]);
    });
  }
}
