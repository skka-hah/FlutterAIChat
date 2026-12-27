import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../models/chat/turn_presentation.dart';
import '../../providers/turn_presentation_providers.dart';
import '../shared/app_choice_tile.dart';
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
    bodyPadding: EdgeInsets.fromLTRB(gap.lg, 0, gap.lg, gap.lg),
    body: Builder(
        builder: (sheet) => ListView(
              shrinkWrap: true,
              padding: EdgeInsets.zero,
              children: [
                for (final mode in TurnPresentationMode.values)
                  Padding(
                    padding: EdgeInsets.only(top: gap.xs),
                    child: AppChoiceTile(
                      selected: mode == selected,
                      title: mode.label,
                      detail: mode == TurnPresentationMode.smart
                          ? '预览最近三次工具调用，回答完成后自动收起'
                          : '展开思考和工具调用，回答完成后保留',
                      onSelect: () => Navigator.pop(sheet, mode),
                    ),
                  ),
              ],
            )),
  );
  if (next != null && context.mounted) {
    await ref.read(turnPresentationModeProvider.notifier).select(next);
  }
}
