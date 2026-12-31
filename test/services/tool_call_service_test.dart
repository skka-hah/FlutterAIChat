import 'package:ai_chat/models/chat_message.dart';
import 'package:ai_chat/models/tool/tool_definition.dart';
import 'package:ai_chat/models/tool/tool_invocation.dart';
import 'package:ai_chat/repositories/app_settings_repository.dart';
import 'package:ai_chat/services/tool_call_service.dart';
import 'package:ai_chat/services/tool_executor.dart';
import 'package:ai_chat/services/tool_policy_service.dart';
import 'package:ai_chat/tools/core/tool_argument_resolution.dart';
import 'package:ai_chat/tools/core/tool_execution_context.dart';
import 'package:ai_chat/tools/core/tool_handler.dart';
import 'package:ai_chat/tools/core/tool_runtime_registry.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../testing/testing.dart';

void main() {
  group('ToolCallService.executeToolInvocation', () {
    test(
        'delegates confirmed invocation to runtime handler and returns tool result only',
        () async {
      final service = ToolCallService(
        runtimeRegistry: ToolRuntimeRegistry(
          handlers: [_FakeRuntimeToolHandler()],
        ),
        toolExecutor: ToolExecutor(
          chatStorage: FakeChatStorage(),
        ),
        toolPolicyService: await _createToolPolicyService(),
      );

      final result = await service.executeToolInvocation(
        groupId: 10,
        invocation: const ToolInvocation(
          toolName: 'debug_runtime_tool',
          arguments: {'topic': 'runtime'},
          status: ToolInvocationStatus.awaitingConfirmation,
          summary: '准备执行工具：Runtime Debug Tool',
          requiresConfirmation: true,
        ),
      );

      expect(result.toolResult, isNotNull);
      expect(result.toolResult!.toolName, 'debug_runtime_tool');
      expect(result.toolResult!.status, ToolExecutionStatus.success);
      expect(result.toolResult!.summary, 'runtime handler executed');
      expect(result.toolResult!.data['topic'], 'runtime');
    });
  });
}

Future<ToolPolicyService> _createToolPolicyService() async {
  SharedPreferences.setMockInitialValues({});
  final preferences = await SharedPreferences.getInstance();
  return ToolPolicyService(
    repository: AppSettingsRepository(
      preferences,
      localDefaultsLoader: () async => null,
    ),
  );
}

class _FakeRuntimeToolHandler extends ToolHandler {
  @override
  ToolDefinition get definition => const ToolDefinition(
        name: 'debug_runtime_tool',
        title: 'Runtime Debug Tool',
        parameters: {
          'topic': 'string',
        },
      );

  @override
  Future<ToolResult> execute(ToolExecutionContext context) async {
    return ToolResult(
      toolName: 'debug_runtime_tool',
      status: ToolExecutionStatus.success,
      summary: 'runtime handler executed',
      data: {
        'topic': context.arguments['topic'],
      },
    );
  }

  @override
  Future<ToolArgumentResolution> normalizeArguments({
    required Map<String, dynamic> rawArguments,
    required String userMessage,
    required List<ChatMessage> history,
    required DateTime now,
  }) async {
    return ToolArgumentResolution.valid(rawArguments);
  }
}
