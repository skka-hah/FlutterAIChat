import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../providers/follow_up_mode_provider.dart';
import '../../providers/speech_recognition_providers.dart';
import '../../providers/turn_presentation_providers.dart';
import '../../theme/app_control_style.dart';
import '../../theme/app_theme_context.dart';
import '../chat_timeline/turn_presentation_sheet.dart';
import '../shared/app_chat_icons.dart';
import '../shared/app_menu.dart';
import 'settings_row.dart';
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
        final overlay = Navigator.of(context)
            .overlay!
            .context
            .findRenderObject()! as RenderBox;
        final box = context.findRenderObject()! as RenderBox;
        final selection = await showMenu<SendMessageDispatchMode>(
          context: context,
          semanticLabel: '回答中发送',
          popUpAnimationStyle: appMenuAnimation(context),
          positionBuilder: (_, __) {
            final end = box.localToGlobal(box.size.bottomRight(Offset.zero),
                ancestor: overlay);
            return RelativeRect.fromSize(end & Size.zero, overlay.size);
          },
          items: [
            for (final entry in _options.entries)
              PopupMenuItem(
                value: entry.key,
                padding: EdgeInsets.symmetric(
                    horizontal: spec.core.spacing.lg,
                    vertical: spec.core.spacing.xs),
                child: Semantics(
                  selected: mode == entry.key,
                  inMutuallyExclusiveGroup: true,
                  child: Row(children: [
                    Expanded(
                        child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Text(entry.value.$1,
                            style: context.uiType(14, weight: FontWeight.w500)),
                        Text(entry.value.$2, style: context.captionStyle),
                      ],
                    )),
                    SizedBox(width: spec.core.spacing.sm),
                    Icon(mode == entry.key ? Icons.check_rounded : null,
                        size: 18, color: spec.workflowRunning),
                  ]),
                ),
              ),
          ],
        );
        if (selection != null && context.mounted) {
          await ref.read(followUpModeProvider.notifier).setMode(selection);
        }
      },
    );
  }
}
