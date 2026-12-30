import 'package:flutter/material.dart';

import '../theme/app_theme_context.dart';
import 'animations/action_mark.dart';
import 'shared/app_skeleton.dart';
import 'shared/app_status_indicator.dart';

/// Holds the conversation layout while startup loads the session.
class ChatMessageListSkeleton extends StatelessWidget {
  const ChatMessageListSkeleton({super.key});

  @override
  Widget build(BuildContext context) {
    final spec = context.appThemeSpec;
    final gap = spec.core.spacing;
    Widget answer(List<double> lines) => Column(
          spacing: gap.sm,
          children: [
            for (final width in lines)
              AppSkeleton(height: 14, widthFactor: width),
          ],
        );
    return ListView(
      physics: const NeverScrollableScrollPhysics(),
      padding: EdgeInsets.fromLTRB(
        gap.md,
        MediaQuery.paddingOf(context).top + kToolbarHeight + gap.lg,
        gap.md,
        gap.xl * 2,
      ),
      children: [
        const AppStatusIndicator(
          phase: AppStatusPhase.running,
          label: '正在加载会话',
          glyph: ActionGlyph.history,
        ),
        SizedBox(height: gap.lg),
        answer(const [.72, .88, .53]),
        SizedBox(height: gap.xl),
        AppSkeleton(
          widthFactor: .52,
          height: 56,
          alignment: AlignmentDirectional.centerEnd,
          color: spec.userBubbleSurface,
          radius: spec.core.radius.lg,
        ),
        SizedBox(height: gap.xl),
        answer(const [.86, .94, .78, .42]),
      ],
    );
  }
}
