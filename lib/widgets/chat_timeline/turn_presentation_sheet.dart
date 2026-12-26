import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../models/chat/turn_presentation.dart';
import '../../providers/turn_presentation_providers.dart';
import '../../theme/app_control_style.dart';
import '../../theme/app_theme_context.dart';
import '../shared/app_bottom_sheet.dart';

extension TurnPresentationLabel on TurnPresentationMode {
  String get label => this == TurnPresentationMode.smart ? '智能' : '详细';
}

/// Shared by the appearance settings and a long press on any process header.
Future<void> showTurnPresentationSheet(
    BuildContext context, WidgetRef ref) async {
  final spec = context.appThemeSpec;
  final gap = spec.core.spacing;
  final selected = ref.read(turnPresentationModeProvider);
  final next = await showAppBottomSheet<TurnPresentationMode>(
    context: context,
    mode: AppBottomSheetMode.adaptive,
    title: '对话过程',
    bodyPadding: EdgeInsets.fromLTRB(gap.xs, 0, gap.xs, gap.lg),
    body: Builder(
        builder: (sheet) => ListView(
              shrinkWrap: true,
              padding: EdgeInsets.zero,
              children: [
                for (final mode in TurnPresentationMode.values)
                  ListTile(
                    selected: mode == selected,
                    shape: RoundedRectangleBorder(
                        borderRadius:
                            BorderRadius.circular(spec.core.radius.md)),
                    title: Text(mode.label,
                        style: context.uiType(15, weight: FontWeight.w500)),
                    subtitle: Text(
                        mode == TurnPresentationMode.smart
                            ? '预览最近三步，回答完成后自动收起'
                            : '展开思考和工具调用，回答完成后保留',
                        style: context.uiType(13, color: spec.secondaryText)),
                    trailing: mode == selected
                        ? Icon(Icons.check_rounded,
                            color: spec.workflowRunning, size: 20)
                        : null,
                    onTap: () => Navigator.pop(sheet, mode),
                  ),
              ],
            )),
  );
  if (next != null && context.mounted) {
    await ref.read(turnPresentationModeProvider.notifier).select(next);
  }
}
