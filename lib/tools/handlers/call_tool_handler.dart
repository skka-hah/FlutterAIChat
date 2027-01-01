import '../../models/chat_message.dart';
import '../../models/tool/localized_tool_text.dart';
import '../../models/tool/tool_argument_property.dart';
import '../../models/tool/tool_argument_schema.dart';
import '../../models/tool/tool_definition.dart';
import '../../models/tool/tool_result.dart';
import '../core/tool_argument_resolution.dart';
import '../core/tool_execution_context.dart';
import '../core/tool_handler.dart';
import 'tool_search_tool_handler.dart';

/// Invokes a deferred tool discovered via `tool_search`.
///
/// `ToolOrchestratorService` intercepts `call_tool` before execution to unwrap
/// the target tool name and arguments through the target's full policy,
/// argument normalization, confirmation/approval, and runtime execution flow.
class CallToolHandler extends ToolHandler {
  static const String toolName = 'call_tool';

  CallToolHandler({
    this.platformProvider,
  });

  /// Optional platform resolver used by `ToolOrchestratorService` to ensure
  /// `call_tool` cannot invoke handlers unsupported on the active platform.
  final String? Function()? platformProvider;

  static const String _englishDescription =
      'Invoke a deferred tool discovered via tool_search by providing its '
      'exact tool name and an arguments object matching its inputSchema. '
      'Target tools enforce their own access policy, argument validation, and '
      'user confirmation rules.';

  static const String _chineseDescription =
      '调用通过 tool_search 发现的扩展工具：传入精确的工具名 `name` 以及符合其 inputSchema 的参数对象 `arguments`。'
      '目标工具会完整执行自身的访问策略、参数校验和用户确认规则。';

  @override
  ToolDefinition get definition => const ToolDefinition(
        name: toolName,
        title: 'Call Deferred Tool',
        localizedTitle: LocalizedToolText(
          english: 'Call Deferred Tool',
          chinese: '调用扩展工具',
        ),
        descriptionForModel: _englishDescription,
        localizedDescriptionForModel: LocalizedToolText(
          english: _englishDescription,
          chinese: _chineseDescription,
        ),
        parameters: {
          'name': 'string',
          'arguments': 'object?',
        },
        argumentSchema: ToolArgumentSchema(
          properties: {
            'name': ToolArgumentProperty.string(
              description:
                  'Exact name of the deferred tool to invoke (as returned by tool_search).',
              localizedDescription: LocalizedToolText(
                english:
                    'Exact name of the deferred tool to invoke (as returned by tool_search).',
                chinese: '要调用的扩展工具精确名称（与 tool_search 返回的 name 一致）。',
              ),
            ),
            'arguments': ToolArgumentProperty(
              type: 'object',
              description:
                  'Optional JSON object of arguments for the target tool (defaults to {}).',
              localizedDescription: LocalizedToolText(
                english:
                    'Optional JSON object of arguments for the target tool (defaults to {}).',
                chinese: '可选的目标工具参数对象（默认为 {}）。',
              ),
            ),
          },
          required: ['name'],
        ),
        isConcurrencySafe: false,
        canReadAlongsideQuestion: false,
        requiresConfirmation: false,
        supportedPlatforms: [
          'android',
          'ios',
          'macos',
          'windows',
          'linux',
          'web',
        ],
      );

  @override
  Future<ToolArgumentResolution> normalizeArguments({
    required Map<String, dynamic> rawArguments,
    required String userMessage,
    required List<ChatMessage> history,
    required DateTime now,
  }) async {
    final rawName = rawArguments['name'];
    if (rawName is! String || rawName.trim().isEmpty) {
      return ToolArgumentResolution.invalid(
        errorCode: 'invalid_deferred_tool_name',
        errorSummary: '调用扩展工具失败：缺少有效的目标工具名称',
        errorContextText:
            'Provide a non-empty deferred tool name returned by tool_search.',
      );
    }
    final targetName = rawName.trim();
    if (targetName == toolName ||
        targetName == ToolSearchToolHandler.toolName) {
      return ToolArgumentResolution.invalid(
        errorCode: 'invalid_deferred_tool_name',
        errorSummary: '调用扩展工具失败：不支持递归调用 $targetName',
        errorContextText:
            'Cannot invoke "$targetName" recursively via call_tool.',
      );
    }

    final rawArgs = rawArguments['arguments'];
    final Map<String, dynamic> normalizedArgs;
    if (rawArgs == null) {
      normalizedArgs = <String, dynamic>{};
    } else if (rawArgs is! Map) {
      return ToolArgumentResolution.invalid(
        errorCode: 'invalid_deferred_tool_arguments',
        errorSummary: '调用扩展工具失败：arguments 必须是 JSON 对象',
        errorContextText:
            'The "arguments" field for call_tool must be a JSON object map.',
      );
    } else {
      final converted = <String, dynamic>{};
      for (final entry in rawArgs.entries) {
        if (entry.key is! String) {
          return ToolArgumentResolution.invalid(
            errorCode: 'invalid_deferred_tool_arguments',
            errorSummary: '调用扩展工具失败：arguments 的键必须为字符串',
            errorContextText:
                'All keys inside call_tool "arguments" must be strings.',
          );
        }
        converted[entry.key as String] = entry.value;
      }
      normalizedArgs = converted;
    }

    return ToolArgumentResolution.valid({
      'name': targetName,
      'arguments': normalizedArgs,
    });
  }

  @override
  Future<ToolResult> execute(ToolExecutionContext context) async {
    return const ToolResult(
      toolName: toolName,
      status: ToolExecutionStatus.failure,
      summary: '调用扩展工具失败：缺少运行时调度上下文',
      errorMessage: 'call_tool_requires_orchestrator',
      data: {
        'reason': 'call_tool_requires_orchestrator',
        'message':
            'call_tool must be dispatched through ToolOrchestratorService so target policy and confirmation rules are enforced.',
      },
    );
  }
}
