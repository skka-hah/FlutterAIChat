import 'package:ai_chat/models/debug/debug_test_case.dart';
import 'package:ai_chat/theme/app_control_style.dart';
import 'package:ai_chat/theme/app_theme_context.dart';
import 'package:ai_chat/widgets/shared/app_bottom_sheet.dart';
import 'package:ai_chat/widgets/shared/app_icon.dart';
import 'package:ai_chat/widgets/shared/app_settings_row.dart';
import 'package:ai_chat/widgets/shared/app_toolbar_button.dart';
import 'package:flutter/material.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

/// Search sample prompts and insert one into the draft without sending.
class DebugTestCaseSheet extends StatefulWidget {
  final List<DebugTestCase> cases;
  final ValueChanged<DebugTestCase> onSelected;
  final VoidCallback? onShowIdleStatus;
  final VoidCallback? onClearIdleStatus;

  const DebugTestCaseSheet({
    super.key,
    required this.cases,
    required this.onSelected,
    this.onShowIdleStatus,
    this.onClearIdleStatus,
  });

  @override
  State<DebugTestCaseSheet> createState() => _DebugTestCaseSheetState();
}

class _DebugTestCaseSheetState extends State<DebugTestCaseSheet> {
  final _search = TextEditingController();

  @override
  void dispose() {
    _search.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final spec = context.appThemeSpec;
    final gap = spec.core.spacing;
    final query = _search.text.trim().toLowerCase();
    final matches = widget.cases.where((item) =>
        query.isEmpty ||
        [
          item.title,
          item.summary,
          item.id,
          item.prompt,
          _groupTitle(item.group),
          ...item.tags
        ].any((field) => field.toLowerCase().contains(query)));
    final groups = _groupCases(matches.toList());
    return Padding(
      padding: EdgeInsets.symmetric(horizontal: gap.lg),
      child: Column(
        children: [
          Row(children: [
            Expanded(
                child: Semantics(
                    header: true,
                    child: Text('测试案例', style: context.sectionTitle))),
            if (widget.onShowIdleStatus != null)
              AppToolbarButton(
                buttonKey: const ValueKey('debug-idle-status-button'),
                tooltip: '显示测试状态',
                icon: LucideIcons.eye,
                secondary: true,
                onPressed: widget.onShowIdleStatus,
              ),
            if (widget.onClearIdleStatus != null)
              AppToolbarButton(
                buttonKey: const ValueKey('debug-clear-idle-status-button'),
                tooltip: '清除测试状态',
                icon: LucideIcons.eyeOff,
                secondary: true,
                onPressed: widget.onClearIdleStatus,
              ),
            const AppSheetCloseButton(),
          ]),
          Expanded(
            child: ListView(
              keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
              padding: EdgeInsets.only(top: gap.xs, bottom: gap.lg),
              children: [
                if (widget.cases.isNotEmpty) ...[
                  TextField(
                    controller: _search,
                    onChanged: (_) => setState(() {}),
                    style: context.uiType(14),
                    textInputAction: TextInputAction.search,
                    decoration: InputDecoration(
                      hintText: '搜索案例或提示词',
                      hintMaxLines: 1,
                      prefixIcon: const AppIcon(LucideIcons.search,
                          size: AppIconSize.sm),
                      suffixIcon: _search.text.isEmpty
                          ? null
                          : IconButton(
                              tooltip: '清空搜索',
                              onPressed: () => setState(_search.clear),
                              icon: const AppIcon(LucideIcons.x,
                                  size: AppIconSize.sm),
                            ),
                    ),
                  ),
                  SizedBox(height: gap.xs),
                ],
                Text(
                  widget.cases.isEmpty
                      ? '暂无可用案例'
                      : groups.isEmpty
                          ? '没有匹配的案例'
                          : '点选后填入草稿，可继续编辑',
                  style: context.captionStyle,
                ),
                for (final (name, cases) in groups) ...[
                  Padding(
                    padding:
                        EdgeInsets.fromLTRB(gap.xs, gap.xl, gap.xs, gap.xs),
                    child: Semantics(
                        header: true,
                        child: Text(
                          _groupTitle(name),
                          style: context.uiType(13,
                              color: spec.secondaryText,
                              weight: FontWeight.w600),
                        )),
                  ),
                  Material(
                    color: spec.structuredSurface.withValues(alpha: .65),
                    borderRadius: BorderRadius.circular(spec.core.radius.lg),
                    child: Padding(
                      padding: EdgeInsets.symmetric(
                          horizontal: gap.lg, vertical: gap.xs),
                      child: Column(children: [
                        for (final item in cases)
                          AppSettingsRow(
                            key: ValueKey('debug-test-case-${item.id}'),
                            title: item.title,
                            description: item.summary,
                            disclosureIcon: LucideIcons.arrowUpLeft,
                            onTap: () => widget.onSelected(item),
                          ),
                      ]),
                    ),
                  ),
                ],
              ],
            ),
          ),
        ],
      ),
    );
  }

  List<(String, List<DebugTestCase>)> _groupCases(List<DebugTestCase> items) {
    const groupOrder = <String>[
      'visualization',
      'ask-user-question',
      'tool-call',
      'confirmation',
      'failure',
    ];

    final buckets = <String, List<DebugTestCase>>{};
    for (final item in items) {
      buckets.putIfAbsent(item.group, () => <DebugTestCase>[]).add(item);
    }

    final orderedGroups = <String>[
      ...groupOrder.where(buckets.containsKey),
      ...buckets.keys.where((key) => !groupOrder.contains(key)),
    ];

    return orderedGroups
        .map((group) =>
            (group, List<DebugTestCase>.unmodifiable(buckets[group]!)))
        .toList(growable: false);
  }

  String _groupTitle(String group) {
    switch (group) {
      case 'visualization':
        return '可视化讲解';
      case 'ask-user-question':
        return '澄清提问';
      case 'tool-call':
        return '工具调用';
      case 'confirmation':
        return '确认流程';
      case 'failure':
        return '异常与失败';
      default:
        return group;
    }
  }
}
