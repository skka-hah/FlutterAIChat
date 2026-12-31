import 'package:ai_chat/theme/app_theme.dart';
import 'package:ai_chat/widgets/settings/settings_row.dart';
import 'package:ai_chat/widgets/shared/app_action_tile.dart';
import 'package:ai_chat/widgets/shared/app_async_button.dart';
import 'package:ai_chat/widgets/shared/app_bottom_sheet.dart';
import 'package:ai_chat/widgets/shared/app_choice_group.dart';
import 'package:ai_chat/widgets/shared/app_choice_tile.dart';
import 'package:ai_chat/widgets/shared/app_collapsible.dart';
import 'package:ai_chat/widgets/shared/app_compact_switch.dart';
import 'package:ai_chat/widgets/shared/app_fields.dart';
import 'package:ai_chat/widgets/shared/app_item.dart';
import 'package:ai_chat/widgets/shared/app_menu.dart';
import 'package:ai_chat/widgets/shared/app_settings_row.dart';
import 'package:ai_chat/widgets/shared/app_toolbar_button.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../support/press_feedback.dart';

/// Every shared control must show press feedback from pointer down inside a
/// scrollable, including with reduced motion, without stacking native ink.
void main() {
  void noop() {}
  final menuItems = [const AppMenuItem(value: 'a', label: '甲')];
  final controls = <String, (Widget, {bool tap})>{
    'filled async button': (
      AppAsyncButton(
          label: '保存', busyLabel: '保存中', busy: false, onPressed: noop),
      tap: true
    ),
    'outlined async button': (
      AppAsyncButton(
          label: '取消',
          busyLabel: '处理中',
          busy: false,
          variant: AppAsyncButtonVariant.outlined,
          onPressed: noop),
      tap: true
    ),
    'text async button': (
      AppAsyncButton(
          label: '重试',
          busyLabel: '处理中',
          busy: false,
          variant: AppAsyncButtonVariant.text,
          onPressed: noop),
      tap: true
    ),
    'toolbar button': (
      AppToolbarButton(tooltip: '更多', icon: Icons.more_horiz, onPressed: noop),
      tap: true
    ),
    'sheet close button': (const AppSheetCloseButton(), tap: false),
    'action tile': (
      SizedBox(
          width: 96,
          child: AppActionTile(
              icon: Icons.copy_rounded, label: '复制', onPressed: noop)),
      tap: true
    ),
    'settings row': (
      AppSettingsRow(title: '模型', value: '示例', onTap: noop),
      tap: true
    ),
    'item': (AppItem(title: '技能', description: '说明', onTap: noop), tap: true),
    'choice tile': (
      AppChoiceTile(title: '排队', selected: false, onSelect: noop),
      tap: true
    ),
    'choice group': (
      AppChoiceGroup<String>(
          value: 'a', options: const {'a': '甲', 'b': '乙'}, onChanged: (_) {}),
      tap: true
    ),
    'select field': (
      AppSelectField(label: '供应商', placeholder: '选择', onTap: noop),
      tap: true
    ),
    'compact switch off': (
      AppCompactSwitch(value: false, onChanged: (_) {}),
      tap: false
    ),
    'compact switch on': (
      AppCompactSwitch(value: true, onChanged: (_) {}),
      tap: false
    ),
    'collapsible header': (
      AppCollapsible(
          expanded: false,
          onChanged: (_) {},
          header: const Text('详情'),
          child: const Text('正文')),
      tap: true
    ),
    'menu icon button': (
      AppMenuButton<String>(
          tooltip: '筛选',
          items: menuItems,
          onSelected: (_) {},
          icon: const Icon(Icons.filter_list)),
      tap: false
    ),
    'menu child button': (
      AppMenuButton<String>(
          tooltip: '筛选',
          items: menuItems,
          onSelected: (_) {},
          child: const Text('全部')),
      tap: false
    ),
    'menu row': (AppMenuRow(label: '重命名', onTap: noop), tap: true),
    'settings action row': (
      SettingsRow(title: '执行模式', trailing: const Text('自动'), onTap: noop),
      tap: true
    ),
    'settings toggle row': (
      SettingsRow.toggle(
          title: '自动整理',
          trailing: AppCompactSwitch(value: false, onChanged: (_) {})),
      tap: false
    ),
  };

  for (final reduced in [false, true]) {
    for (final MapEntry(key: name, value: (control, tap: tap))
        in controls.entries) {
      testWidgets('$name${reduced ? ' with reduced motion' : ''}',
          (tester) async {
        const target = ValueKey('target');
        await tester.pumpWidget(MaterialApp(
          theme: AppTheme.light(),
          home: MediaQuery(
            data: MediaQueryData(disableAnimations: reduced),
            child: Scaffold(
              // An opaque host above the Scaffold Material, as in chat.
              body: ColoredBox(
                color: AppTheme.light().scaffoldBackgroundColor,
                child: ListView(padding: const EdgeInsets.all(24), children: [
                  Align(
                      alignment: Alignment.centerLeft,
                      child: KeyedSubtree(key: target, child: control)),
                ]),
              ),
            ),
          ),
        ));
        await expectVisiblePressFeedback(tester, find.byKey(target), tap: tap);
      });
    }
  }
}
