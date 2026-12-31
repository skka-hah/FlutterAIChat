import 'package:answer_ui/answer_ui.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../models/agent/read_only_subagent.dart';
import '../../providers/chat_dependency_providers.dart';
import '../../providers/follow_up_mode_provider.dart';
import '../../providers/speech_recognition_providers.dart';
import '../../providers/turn_presentation_providers.dart';
import '../../services/answer_ui/host_answer_ui_engine.dart';
import '../../theme/app_control_style.dart';
import '../../theme/app_theme_context.dart';
import '../../utils/logger.dart';
import '../animations/action_mark.dart';
import '../chat_timeline/turn_presentation_sheet.dart';
import '../shared/app_chat_icons.dart';
import '../shared/app_menu.dart';
import 'settings_row.dart';
import 'diagnostic_settings_row.dart';
import 'settings_summary_group.dart';
import 'speech_recognition_sheet.dart';

/// Keep frequent conversation defaults in reach without opening a subpage.
class ChatPreferencesPanel extends ConsumerWidget {
  const ChatPreferencesPanel({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final colors = context.appThemeSpec;
    return SettingsSummaryGroup(
      title: '对话',
      children: [
        const _FollowUpRow(),
        const _AnswerUiDensityRow(),
        if (!kIsWeb) const _SubagentParallelismRow(),
        SettingsRow(
          title: '对话过程',
          leading: const Icon(Icons.account_tree_outlined),
          trailing: Text(
            ref.watch(turnPresentationModeProvider).label,
            style: context.uiType(13, color: colors.secondaryText),
          ),
          onTap: () => showTurnPresentationSheet(context, ref),
        ),
        if (ref.watch(appleSpeechSupportedPlatformProvider))
          const SpeechRecognitionSettingsRow(),
        if (Logger.diagnostics case final upload?)
          DiagnosticSettingsRow(upload: upload),
      ],
    );
  }
}

final _subagentParallelismProvider =
    FutureProvider.autoDispose<int>((ref) async {
  final settings = ref.watch(appSettingsRepositoryProvider);
  final values = await settings.getAdditionalConfig();
  return resolveReadOnlySubagentParallelism(
      values[readOnlySubagentParallelismKey]);
});

class _SubagentParallelismRow extends ConsumerStatefulWidget {
  const _SubagentParallelismRow();

  @override
  ConsumerState<_SubagentParallelismRow> createState() =>
      _SubagentParallelismRowState();
}

class _SubagentParallelismRowState
    extends ConsumerState<_SubagentParallelismRow> {
  bool _saving = false;

  Future<void> _choose(int count) async {
    if (_saving) return;
    final choice = await showAppMenu<int>(
      context: context,
      semanticLabel: '子任务并行数',
      selectedValue: count,
      items: [
        for (final option in [1, 2])
          AppMenuItem(
            key: ValueKey('subagent-parallelism-option-$option'),
            value: option,
            label: '最多 $option 个',
          ),
      ],
    );
    if (choice == null || choice == count || !mounted) return;
    setState(() => _saving = true);
    try {
      await ref.read(appSettingsRepositoryProvider).saveAdditionalConfigValue(
            key: readOnlySubagentParallelismKey,
            value: '$choice',
          );
      if (mounted) ref.invalidate(_subagentParallelismProvider);
    } catch (_) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('未能保存子任务并行数，请重试。')),
        );
      }
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final value = ref.watch(_subagentParallelismProvider);
    final count = value.valueOrNull;
    final color = context.appThemeSpec.secondaryText;
    final currentLabel = count == null ? '' : '最多 $count 个';
    final pending = _saving || value.isLoading;
    return SettingsRow(
      title: '子任务并行数',
      leading: const Icon(Icons.call_split_rounded),
      trailing: pending
          ? Semantics(
              label: _saving ? '正在保存' : '正在读取',
              child: const ActionMark(
                  glyph: ActionGlyph.process, running: true, size: 16),
            )
          : Text(value.hasError ? '重试' : currentLabel,
              style: context.uiType(13, color: color)),
      disclosureIcon: Icons.keyboard_arrow_down_rounded,
      onTap: pending
          ? null
          : value.hasError
              ? () => ref.invalidate(_subagentParallelismProvider)
              : count == null
                  ? null
                  : () => _choose(count),
    );
  }
}

class _FollowUpRow extends ConsumerWidget {
  const _FollowUpRow();

  static const _options = {
    SendMessageDispatchMode.queue: ('排队', '答完后再处理'),
    SendMessageDispatchMode.steer: ('立即引导', '调整当前回答'),
  };

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final mode = ref.watch(followUpModeProvider);
    final spec = context.appThemeSpec;
    return SettingsRow(
      title: '回答中发送',
      leading: Icon(AppChatIcon.send.icon),
      trailing: Text(_options[mode]!.$1,
          style: context.uiType(13, color: spec.secondaryText)),
      disclosureIcon: Icons.keyboard_arrow_down_rounded,
      onTap: () async {
        final selection = await showAppMenu<SendMessageDispatchMode>(
          context: context,
          semanticLabel: '回答中发送',
          selectedValue: mode,
          items: [
            for (final entry in _options.entries)
              AppMenuItem(
                key: ValueKey('follow-up-option-${entry.key.name}'),
                value: entry.key,
                label: entry.value.$1,
                description: entry.value.$2,
                icon: entry.key == SendMessageDispatchMode.queue
                    ? AppChatIcon.queued.icon
                    : AppChatIcon.promote.icon,
              ),
          ],
        );
        if (selection != null && selection != mode && context.mounted) {
          await ref.read(followUpModeProvider.notifier).setMode(selection);
        }
      },
    );
  }
}

class _AnswerUiDensityRow extends ConsumerWidget {
  const _AnswerUiDensityRow();

  static const _options = {
    AnswerUiDensity.autoRich: ('自动图文', '按需呈现卡片、图表与交互控件'),
    AnswerUiDensity.simpleText: ('简洁纯文', '默认文字作答，仅明确要求时出图'),
  };

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final density = ref.watch(answerUiDensityProvider);
    final spec = context.appThemeSpec;
    return SettingsRow(
      title: '回答呈现风格',
      leading: const Icon(Icons.dashboard_customize_outlined),
      trailing: Text(
        _options[density]!.$1,
        style: context.uiType(13, color: spec.secondaryText),
      ),
      disclosureIcon: Icons.keyboard_arrow_down_rounded,
      onTap: () async {
        final selection = await showAppMenu<AnswerUiDensity>(
          context: context,
          semanticLabel: '回答呈现风格',
          selectedValue: density,
          items: [
            for (final entry in _options.entries)
              AppMenuItem(
                key: ValueKey('answer-ui-density-option-${entry.key.name}'),
                value: entry.key,
                label: entry.value.$1,
                description: entry.value.$2,
                icon: entry.key == AnswerUiDensity.autoRich
                    ? Icons.auto_awesome_outlined
                    : Icons.notes_rounded,
              ),
          ],
        );
        if (selection != null && selection != density && context.mounted) {
          await ref.read(answerUiDensityProvider.notifier).setDensity(selection);
        }
      },
    );
  }
}
