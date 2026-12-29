import '../../models/chat_message.dart';
import '../../models/tool/localized_tool_text.dart';
import '../../models/tool/tool_argument_property.dart';
import '../../models/tool/tool_argument_schema.dart';
import '../../models/tool/tool_definition.dart';
import '../../models/tool/tool_result.dart';
import '../../services/agent_run_manager.dart';
import '../../services/skills/skill_installer_service.dart';
import '../core/tool_argument_resolution.dart';
import '../core/tool_execution_context.dart';
import '../core/tool_handler.dart';

/// Publishes an approved text-only skill from the owning local Agent run.
class CreateSkillToolHandler extends ToolHandler {
  CreateSkillToolHandler({
    required SkillInstallerService installer,
    required bool Function(ToolExecutionContext) consumeApproval,
  })  : _installer = installer,
        _consumeApproval = consumeApproval;

  static const name = 'create_skill';
  static const _english =
      'Use when the user explicitly asks to save a reusable workflow as a local '
      'Skill. Apply any available skill-creator guidance to prepare short '
      'instructions covering when to use it, required input, steps and checks. '
      'Submit one name, description and Markdown instruction body for the user '
      'to review and approve. The host generates the SKILL.md header. The '
      'tool installs a new instruction-only skill for future use.';
  static const _chinese = '当用户明确要求把可复用的流程保存为本地技能时使用。如果已有 skill-creator '
      '指导，按它梳理适用条件、输入、步骤和检查。提交一个名称、一句描述和 Markdown '
      '指令正文供用户审阅确认。宿主生成 SKILL.md 文件头，安装的新技能可在之后使用。';

  final SkillInstallerService _installer;
  final bool Function(ToolExecutionContext) _consumeApproval;

  @override
  ToolDefinition get definition => const ToolDefinition(
        name: name,
        title: 'Create Skill',
        localizedTitle: LocalizedToolText(
          english: 'Create Skill',
          chinese: '创建技能',
        ),
        descriptionForModel: _english,
        localizedDescriptionForModel:
            LocalizedToolText(english: _english, chinese: _chinese),
        requiresConfirmation: true,
        requiresExplicitApproval: true,
        supportedPlatforms: ['android', 'ios', 'macos', 'windows', 'linux'],
        argumentSchema: ToolArgumentSchema(
          properties: {
            'name': ToolArgumentProperty.string(
              description: 'A lowercase ID with letters, digits and single '
                  'hyphens, up to ${LocalSkillDraft.maxNameLength} characters.',
              localizedDescription: LocalizedToolText(
                english: 'Lowercase Skill ID with letters, digits and single '
                    'hyphens, up to ${LocalSkillDraft.maxNameLength} characters.',
                chinese: '技能 ID，只用小写字母、数字和单个连字符，最多 '
                    '${LocalSkillDraft.maxNameLength} 个字符。',
              ),
            ),
            'description': ToolArgumentProperty.string(
              description: 'One line explaining when to use the Skill, up to '
                  '${LocalSkillDraft.maxDescriptionLength} characters.',
              localizedDescription: LocalizedToolText(
                english:
                    'A one-line description of when to use the Skill, up to '
                    '${LocalSkillDraft.maxDescriptionLength} characters.',
                chinese: '用一行说明技能的适用场景，最多 '
                    '${LocalSkillDraft.maxDescriptionLength} 个字符。',
              ),
            ),
            'instructions': ToolArgumentProperty.string(
              description: 'Markdown instruction body up to '
                  '${LocalSkillDraft.maxInstructionsLength} characters.',
              localizedDescription: LocalizedToolText(
                english:
                    'The complete reusable Markdown instruction body, up to '
                    '${LocalSkillDraft.maxInstructionsLength} characters.',
                chinese: '完整的 Markdown 指令正文，最多 '
                    '${LocalSkillDraft.maxInstructionsLength} 个字符。',
              ),
            ),
          },
          required: ['name', 'description', 'instructions'],
        ),
      );

  @override
  Future<ToolArgumentResolution> normalizeArguments({
    required Map<String, dynamic> rawArguments,
    required String userMessage,
    required List<ChatMessage> history,
    required DateTime now,
  }) async {
    final draft = LocalSkillDraft.tryParse(rawArguments);
    if (draft == null) {
      return ToolArgumentResolution.invalid(
        errorCode: 'invalid_skill_draft',
        errorSummary: '技能草稿无效',
        errorContextText: 'Supply only a lowercase hyphenated name, a nonempty '
            'single-line description, and a nonempty Markdown instruction body '
            'within the field limits.',
      );
    }
    return ToolArgumentResolution.valid(draft.toArguments());
  }

  @override
  Future<ToolResult> execute(ToolExecutionContext context) async {
    final execution = context.localAgentExecution;
    bool ownsTurn() =>
        execution != null &&
        execution.run.groupId == context.groupId &&
        execution.run.turnId == execution.turnId &&
        execution.run.phase == AgentRunPhase.running &&
        !execution.run.isCancellationRequested;

    if (!context.explicitlyConfirmed ||
        (context.callId?.trim().isEmpty ?? true) ||
        !ownsTurn()) {
      return _failure('skill_confirmation_required', '创建技能需要当前会话确认');
    }
    final draft = LocalSkillDraft.tryParse(context.arguments);
    if (draft == null) return _failure('invalid_skill_draft', '技能草稿无效');

    try {
      final result = await _installer.createLocalSkill(
        draft: draft,
        consumeApproval: () => ownsTurn() && _consumeApproval(context),
      );
      return ToolResult(
        toolName: name,
        status: ToolExecutionStatus.success,
        summary: '已创建技能 /${result.skillId}',
        data: {'skillId': result.skillId, 'command': '/${result.skillId}'},
      );
    } on SkillInstallerException catch (error) {
      if (error.sourceConflict) {
        return _failure('skill_name_conflict', '技能名称已存在，请更换名称');
      }
      if (error.approvalRequired) {
        return _failure('skill_confirmation_required', '技能创建确认已失效');
      }
      return _failure('skill_creation_failed', '未能保存技能');
    } catch (_) {
      return _failure('skill_creation_failed', '未能保存技能');
    }
  }

  static ToolResult _failure(String code, String summary) => ToolResult(
        toolName: name,
        status: ToolExecutionStatus.failure,
        summary: summary,
        errorMessage: code,
      );
}
