import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../providers/follow_up_mode_provider.dart';
import '../../providers/speech_recognition_providers.dart';
import '../../providers/turn_presentation_providers.dart';
import '../../theme/app_control_style.dart';
import '../../theme/app_theme_context.dart';
import '../chat_timeline/turn_presentation_sheet.dart';
import 'settings_row.dart';
import 'settings_segmented_control.dart';
import 'settings_summary_group.dart';
import 'speech_recognition_sheet.dart';

/// Keep frequent conversation defaults in reach without opening a subpage.
class ChatPreferencesPanel extends ConsumerWidget {
  const ChatPreferencesPanel({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final colors = context.appThemeSpec;
    final gap = colors.core.spacing;
    final mode = ref.watch(followUpModeProvider);
    return SettingsSummaryGroup(
      title: '对话',
      children: [
        Padding(
          padding: EdgeInsets.fromLTRB(gap.lg, gap.xs, gap.lg, gap.sm),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text('回答中发送', style: context.sectionTitle),
              SizedBox(height: gap.sm),
              SettingsSegmentedControl<SendMessageDispatchMode>(
                value: mode,
                options: const {
                  SendMessageDispatchMode.queue: '排队',
                  SendMessageDispatchMode.steer: '立即引导',
                },
                onChanged: ref.read(followUpModeProvider.notifier).setMode,
              ),
              SizedBox(height: gap.xs),
              Semantics(
                liveRegion: true,
                child: Text(
                  mode == SendMessageDispatchMode.queue
                      ? '答完后再处理新消息。'
                      : '优先用新消息调整当前回答。',
                  style: context.captionStyle,
                ),
              ),
            ],
          ),
        ),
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
      ],
    );
  }
}
