import 'dart:convert';
import 'dart:io';

import 'package:ai_chat/models/debug/debug_test_case.dart';
import 'package:ai_chat/theme/app_theme.dart';
import 'package:ai_chat/widgets/debug/debug_test_case_sheet.dart';
import 'package:ai_chat/widgets/shared/app_bottom_sheet.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  testWidgets(
      'searching and clearing never fill a draft until a case is tapped',
      (tester) async {
    final data =
        jsonDecode(File('assets/debug/test_cases.json').readAsStringSync());
    final cases = (data['cases'] as List)
        .cast<Map<String, dynamic>>()
        .map(DebugTestCase.fromJson)
        .where((item) => item.enabled)
        .take(2)
        .toList();
    final selected = <DebugTestCase>[];
    await tester.binding.setSurfaceSize(const Size(320, 700));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    tester.platformDispatcher.textScaleFactorTestValue = 2;
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    await tester.pumpWidget(MaterialApp(
      theme: AppTheme.light(),
      home: Scaffold(
        body: AppBottomSheetScaffold(
          mode: AppBottomSheetMode.fixed80,
          body: DebugTestCaseSheet(
            cases: cases,
            onShowIdleStatus: () {},
            onClearIdleStatus: () {},
            onSelected: selected.add,
          ),
        ),
      ),
    ));
    final header = find.text('测试案例');
    final initialTop = tester.getTopLeft(header).dy;
    final input = find.byType(TextField);
    final first = find.byKey(ValueKey('debug-test-case-${cases.first.id}'));
    final last = find.byKey(ValueKey('debug-test-case-${cases.last.id}'));
    await tester.enterText(input, 'not-a-real-case-2345');
    await tester.pump();
    expect(find.text('没有匹配的案例'), findsOneWidget);
    expect(first, findsNothing);
    await tester.tap(find.byTooltip('清空搜索'));
    await tester.pump();
    expect(first, findsOneWidget);
    await tester.enterText(input, cases.last.id.toUpperCase());
    await tester.pump();
    expect(first, findsNothing);
    expect(last, findsOneWidget);
    expect(selected, isEmpty);
    await tester.ensureVisible(last);
    await tester.pumpAndSettle();
    expect(tester.getTopLeft(header).dy, initialTop);
    await tester.tap(last);
    await tester.pump();
    expect(selected, [cases.last]);
    expect(tester.takeException(), isNull);
  });
}
