import '../../models/chat_message.dart';
import '../../models/tool/localized_tool_text.dart';
import '../../models/tool/tool_argument_property.dart';
import '../../models/tool/tool_argument_schema.dart';
import '../../models/tool/tool_definition.dart';
import '../../models/tool/tool_policy.dart';
import '../../models/tool/tool_result.dart';
import '../../services/agent_run_manager.dart';
import '../../services/assistant_profile_store.dart';
import '../core/tool_argument_resolution.dart';
import '../core/tool_execution_context.dart';
import '../core/tool_handler.dart';

/// Applies a permitted, version-bound edit to the assistant's profile.
class UpdateAssistantPersonalityToolHandler extends ToolHandler {
  UpdateAssistantPersonalityToolHandler({
    required AssistantProfileStore store,
    required AgentRun? Function() executionOwner,
    required bool Function() ownsExecution,
  })  : _store = store,
        _executionOwner = executionOwner,
        _ownsExecution = ownsExecution;

  static const name = 'update_assistant_personality';

  final AssistantProfileStore _store;
  final AgentRun? Function() _executionOwner;
  final bool Function() _ownsExecution;

  @override
  ToolDefinition get definition => const ToolDefinition(
        name: name,
        title: 'Update assistant personality',
        localizedTitle: LocalizedToolText(
          english: 'Update assistant personality',
          chinese: '更新性格',
        ),
        descriptionForModel: _english,
        localizedDescriptionForModel:
            LocalizedToolText(english: _english, chinese: _chinese),
        requiresConfirmation: true,
        requiresBoundApproval: true,
        supportedPlatforms: ['android', 'ios', 'macos', 'web'],
        argumentSchema: ToolArgumentSchema(
          properties: {
            'text': ToolArgumentProperty.string(
              description: 'Complete replacement Markdown, up to '
                  '${AssistantProfileStore.maxTextLength} characters.',
              localizedDescription: LocalizedToolText(
                english: 'Complete replacement Markdown, up to '
                    '${AssistantProfileStore.maxTextLength} characters.',
                chinese: '完整的 Markdown 正文，最多 '
                    '${AssistantProfileStore.maxTextLength} 字。',
              ),
            ),
          },
          required: ['text'],
          additionalProperties: false,
        ),
      );

  @override
  Future<ToolArgumentResolution> normalizeArguments({
    required Map<String, dynamic> rawArguments,
    required String userMessage,
    required List<ChatMessage> history,
    required DateTime now,
  }) async {
    final text = rawArguments['text'];
    if (rawArguments.length != 1 || !_isValidText(text)) {
      return ToolArgumentResolution.invalid(
        errorCode: 'invalid_assistant_personality',
        errorSummary: '性格描述正文无效',
        errorContextText: 'Provide only the complete replacement Markdown.',
      );
    }
    final owner = _executionOwner();
    if (owner == null || !_ownsExecution()) return _unavailable();
    final revision = _store.planningRevisionFor(owner);
    if (revision == null) {
      return ToolArgumentResolution.invalid(
        errorCode: 'assistant_personality_unavailable',
        errorSummary: '暂时无法读取性格描述',
      );
    }
    return ToolArgumentResolution.valid({
      'text': text,
      'expectedRevision': revision,
    });
  }

  @override
  ToolArgumentResolution bindApprovalTarget(ToolExecutionContext context) =>
      _ownsCall(context) ? super.bindApprovalTarget(context) : _unavailable();

  @override
  Future<ToolResult> execute(ToolExecutionContext context) async {
    final access = context.toolAccess;
    final permitted = context.explicitlyConfirmed ||
        (access?.definition.name == name &&
            access?.executionDecision == ToolPolicyDecision.autoRun);
    if (!permitted) {
      return _failure(
          'assistant_personality_permission_required', '更新性格需要编辑权限');
    }
    bool canWrite() => _ownsCall(context);
    if (!canWrite()) {
      return _failure('assistant_personality_owner_unavailable', '当前对话已无法更新性格');
    }
    final arguments = context.arguments;
    final text = arguments['text'];
    final revision = arguments['expectedRevision'];
    if (arguments.length != 2 ||
        text is! String ||
        !_isValidText(text) ||
        revision is! String ||
        revision.isEmpty) {
      return _failure('invalid_assistant_personality', '性格描述提案无效');
    }
    try {
      await _store.save(text, expectedRevision: revision, canWrite: canWrite);
      return const ToolResult(
        toolName: name,
        status: ToolExecutionStatus.success,
        summary: '已保存性格描述',
        data: {'profileUpdated': true},
      );
    } on AssistantProfileConflict {
      return _failure('assistant_personality_conflict', '性格描述已改动，请重新审阅');
    } on AssistantProfileOwnerUnavailable {
      return _failure('assistant_personality_owner_unavailable', '当前对话已无法更新性格');
    } on ArgumentError {
      return _failure('invalid_assistant_personality', '性格描述提案无效');
    } catch (_) {
      return _failure('assistant_personality_save_failed', '未能保存性格描述');
    }
  }

  bool _ownsCall(ToolExecutionContext context) {
    final execution = context.localAgentExecution;
    final callId = context.callId;
    if (execution == null || callId == null) return false;
    final stepId = int.tryParse(callId.split(':').last);
    return stepId != null &&
        stepId > 0 &&
        callId == '${execution.turnId}:$stepId' &&
        context.toolName == name &&
        identical(execution.run, _executionOwner()) &&
        execution.run.groupId == context.groupId &&
        execution.run.turnId == execution.turnId &&
        execution.run.phase == AgentRunPhase.running &&
        !execution.run.isCancellationRequested &&
        context.isCancellationRequested?.call() != true &&
        _ownsExecution();
  }

  static bool _isValidText(Object? text) =>
      text is String && text.length <= AssistantProfileStore.maxTextLength;

  static ToolArgumentResolution _unavailable() =>
      ToolArgumentResolution.invalid(
        errorCode: 'assistant_personality_owner_unavailable',
        errorSummary: '当前对话已无法更新性格',
      );

  static ToolResult _failure(String code, String summary) => ToolResult(
        toolName: name,
        status: ToolExecutionStatus.failure,
        summary: summary,
        errorMessage: code,
      );
}

const _english =
    'Save a change when the user asks you to change how you generally '
    'speak or work, even if they do not explicitly ask you to save it. Apply '
    'style instructions scoped to the current answer or a particular deliverable '
    'only to that output. If the intended scope is unclear, ask whether the '
    'change should apply to future conversations. Display name changes belong '
    'in assistant settings. Work from the current profile, preserve unrelated '
    'preferences, and supply the complete replacement Markdown. Use empty text '
    'only if the user explicitly asks to clear the profile. The app asks for '
    'edit permission when necessary. Report a saved change after the tool reports '
    'success. The profile does not grant tool access or change approval requirements.';
const _chinese = '当用户要求改变你平时说话或做事的方式时，保存这项偏好，即使用户没有明确说要保存。'
    '限定于本次回答或某个具体交付物的风格要求只用于该输出。适用范围不清楚时，询问用户是否希望在后续对话中沿用。'
    '显示名称在助手设置中更改。'
    '基于当前性格描述保留无关偏好，并提交完整替换的 Markdown。只有用户明确要求清空性格描述时才提交空文本。'
    '缺少编辑权限时由应用申请授权。工具返回成功后再告知用户已保存。性格文件不授予工具访问权，也不修改审批要求。';
