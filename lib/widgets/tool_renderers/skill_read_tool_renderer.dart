import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../models/chat/tool_workflow_step.dart';
import '../../models/chat_message.dart';
import '../../models/skill/bundled_skill.dart';
import '../../models/skill/skill_descriptor.dart';
import '../../models/skill/skill_read_receipt.dart';
import '../../models/tool/tool_result.dart';
import '../../providers/chat_collection_providers.dart';
import '../../providers/chat_dependency_providers.dart';
import '../../services/tool_ui_renderer_registry.dart';
import '../../theme/app_control_style.dart';
import '../../theme/app_theme_context.dart';
import '../markdown/flutter_markdown_impl.dart';
import '../settings/settings_activity.dart';
import '../shared/app_bottom_sheet.dart';
import 'research_tool_card_shell.dart';

/// Opens the installed Skill referenced by a successful reading receipt.
class SkillReadToolUiRenderer extends ToolUiRenderer {
  const SkillReadToolUiRenderer();

  @override
  bool supportsResult(String toolName) => toolName == 'skill';

  @override
  bool supportsWorkflowStep(String toolName) => false;

  @override
  Widget? buildWorkflowStep(
    BuildContext context, {
    required List<ToolWorkflowStep> steps,
    required ChatMessage? sourceMessage,
    required bool isExpanded,
    required VoidCallback? onTap,
  }) =>
      null;

  @override
  Widget? buildResult(
    BuildContext context, {
    required ToolResult result,
    required ChatMessage? sourceMessage,
  }) {
    final receipt = SkillReadReceipt.fromResult(result);
    if (receipt == null) return null;
    return _SkillReadCard(receipt: receipt);
  }
}

class _SkillReadCard extends ConsumerWidget {
  const _SkillReadCard({required this.receipt});

  final SkillReadReceipt receipt;

  String get _title {
    final bundled = bundledSkills
        .where((skill) =>
            skill.preinstalled &&
            skill.id == receipt.skillId &&
            receipt.qualifiedPath == preinstalledSkillPath(skill.id))
        .firstOrNull;
    return bundled?.title ?? receipt.name;
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final isLocal = ref.watch(
      currentGroupProvider.select((group) => group?.isLocal == true),
    );
    return ResearchToolCardShell(
      toolName: 'skill',
      actionLabel: '已读取 Skill',
      primaryText: _title,
      statusLabel: '读取完成',
      statusColor: context.appThemeSpec.workflowSuccess,
      compactSuccess: true,
      detailHint: '查看 Skill',
      onTap: isLocal ? () => _openDetails(context, ref) : null,
    );
  }

  void _openDetails(BuildContext context, WidgetRef ref) {
    if (ModalRoute.isCurrentOf(context) != true ||
        ref.read(currentGroupProvider)?.isLocal != true) {
      return;
    }
    final load = Future<SkillDescriptor?>.sync(() {
      return ref.read(skillRuntimeServiceProvider).inspectInstalledSkill(
            id: receipt.skillId,
            qualifiedPath: receipt.qualifiedPath,
          );
    });
    final gap = context.appThemeSpec.core.spacing;
    showAppBottomSheet<void>(
      context: context,
      mode: AppBottomSheetMode.adaptive,
      title: _title,
      bodyPadding: EdgeInsets.fromLTRB(gap.lg, gap.xs, gap.lg, gap.lg),
      body: FutureBuilder<SkillDescriptor?>(
        future: load,
        builder: (context, snapshot) {
          if (snapshot.connectionState != ConnectionState.done) {
            return const SettingsActivity(label: '正在读取 Skill');
          }
          if (snapshot.hasError) return const Text('暂时无法读取 Skill。');
          final skill = snapshot.data;
          if (skill == null) return const Text('此 Skill 已不可用。');
          return SingleChildScrollView(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              spacing: gap.md,
              children: [
                if (skill.description.isNotEmpty)
                  Text(skill.description, style: context.uiType(15)),
                if (skill.userInvocable && skill.isEnabled)
                  SelectableText('/${skill.id}', style: context.captionStyle),
                if (!skill.isEnabled)
                  Text('当前已停用', style: context.captionStyle),
                if (skill.bodyText.isNotEmpty)
                  FlutterMarkdownImpl(
                    data: skill.bodyText,
                    selectable: true,
                    embedded: true,
                  ),
              ],
            ),
          );
        },
      ),
    );
  }
}
