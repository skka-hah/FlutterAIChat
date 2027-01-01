import 'package:ai_chat/models/agent/read_only_subagent.dart';
import 'package:ai_chat/providers/chat_dependency_providers.dart';
import 'package:ai_chat/providers/follow_up_mode_provider.dart';
import 'package:ai_chat/repositories/app_settings_repository.dart';
import 'package:ai_chat/theme/app_theme.dart';
import 'package:ai_chat/widgets/settings/chat_preferences_panel.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:shared_preferences/shared_preferences.dart';

const _screen = Size(320, 760);

void main() {
  for (final scale in [1.0, 2.0]) {
    testWidgets('follow-up choice commits only a selected option at ${scale}x',
        (tester) async {
      final (scope, _, preferences) = await _pumpPreferences(tester, scale);
      final trigger = find.byKey(const ValueKey('settings-row-shell-回答中发送'));
      final queue = find.byKey(const ValueKey('follow-up-option-queue'));
      final steer = find.byKey(const ValueKey('follow-up-option-steer'));

      await _openMenu(tester, trigger, queue, steer);
      _expectSelected(tester, selected: queue, label: '排队', other: steer);
      await _dismissOutside(tester);
      expect(queue, findsNothing);
      expect(scope.read(followUpModeProvider), SendMessageDispatchMode.queue);

      await _openMenu(tester, trigger, queue, steer);
      _expectSelected(tester, selected: queue, label: '排队', other: steer);
      await _dismissWithBack(tester);
      expect(steer, findsNothing);
      expect(scope.read(followUpModeProvider), SendMessageDispatchMode.queue);
      expect(find.descendant(of: trigger, matching: find.text('排队')),
          findsOneWidget);

      await _openMenu(tester, trigger, queue, steer);
      await tester.tap(steer);
      await tester.pumpAndSettle();
      expect(steer, findsNothing);
      expect(scope.read(followUpModeProvider), SendMessageDispatchMode.steer);
      expect(find.descendant(of: trigger, matching: find.text('立即引导')),
          findsOneWidget);
      final reopenedScope = ProviderContainer(overrides: [
        sharedPreferencesProvider.overrideWithValue(preferences),
      ]);
      addTearDown(reopenedScope.dispose);
      expect(reopenedScope.read(followUpModeProvider),
          SendMessageDispatchMode.steer);

      await _openMenu(tester, trigger, queue, steer);
      _expectSelected(tester, selected: steer, label: '立即引导', other: queue);
      await _dismissWithBack(tester);
      expect(tester.takeException(), isNull);
    });

    testWidgets('parallelism choice writes only after selection at ${scale}x',
        (tester) async {
      final (_, repository, _) = await _pumpPreferences(tester, scale);
      final trigger = find.byKey(const ValueKey('settings-row-shell-子任务并行数'));
      final one = find.byKey(const ValueKey('subagent-parallelism-option-1'));
      final two = find.byKey(const ValueKey('subagent-parallelism-option-2'));

      await _openMenu(tester, trigger, one, two);
      _expectSelected(tester, selected: two, label: '最多 2 个', other: one);
      await _dismissOutside(tester);
      expect(one, findsNothing);
      expect(
          (await repository
              .getAdditionalConfig())[readOnlySubagentParallelismKey],
          isNull);

      await _openMenu(tester, trigger, one, two);
      _expectSelected(tester, selected: two, label: '最多 2 个', other: one);
      await _dismissWithBack(tester);
      expect(two, findsNothing);
      expect(
          (await repository
              .getAdditionalConfig())[readOnlySubagentParallelismKey],
          isNull);
      expect(find.descendant(of: trigger, matching: find.text('最多 2 个')),
          findsOneWidget);

      await _openMenu(tester, trigger, one, two);
      await tester.tap(one);
      await tester.pumpAndSettle();
      expect(one, findsNothing);
      expect(
          (await repository
              .getAdditionalConfig())[readOnlySubagentParallelismKey],
          '1');
      expect(find.descendant(of: trigger, matching: find.text('最多 1 个')),
          findsOneWidget);

      await _openMenu(tester, trigger, one, two);
      _expectSelected(tester, selected: one, label: '最多 1 个', other: two);
      await _dismissWithBack(tester);
      expect(tester.takeException(), isNull);
    });

    testWidgets('subagent model mode writes only after selection at ${scale}x',
        (tester) async {
      final (_, repository, _) = await _pumpPreferences(tester, scale);
      final trigger = find.byKey(const ValueKey('settings-row-shell-子任务模型'));
      final parent = find.byKey(
          const ValueKey('subagent-model-mode-option-parent'));
      final side = find.byKey(
          const ValueKey('subagent-model-mode-option-prefer_side'));

      await _openMenu(tester, trigger, parent, side);
      _expectSelected(tester, selected: parent, label: '跟随主模型', other: side);
      await _dismissOutside(tester);
      expect(
        (await repository.getAdditionalConfig())[readOnlySubagentModelModeKey],
        isNull,
      );

      await _openMenu(tester, trigger, parent, side);
      await tester.tap(side);
      await tester.pumpAndSettle();
      expect(
        (await repository.getAdditionalConfig())[readOnlySubagentModelModeKey],
        'prefer_side',
      );
      expect(
        find.descendant(of: trigger, matching: find.text('优先辅助模型')),
        findsOneWidget,
      );
      expect(tester.takeException(), isNull);
    });
  }
}

Future<(ProviderContainer, AppSettingsRepository, SharedPreferences)>
    _pumpPreferences(WidgetTester tester, double scale) async {
  tester.view.devicePixelRatio = 1;
  tester.view.physicalSize = _screen;
  addTearDown(tester.view.reset);
  SharedPreferences.setMockInitialValues({});
  final preferences = await SharedPreferences.getInstance();
  final repository = AppSettingsRepository(
    preferences,
    localDefaultsLoader: () async => null,
  );
  final scope = ProviderContainer(overrides: [
    sharedPreferencesProvider.overrideWithValue(preferences),
    appSettingsRepositoryProvider.overrideWithValue(repository),
  ]);
  addTearDown(scope.dispose);
  await tester.pumpWidget(UncontrolledProviderScope(
    container: scope,
    child: MaterialApp(
      theme: AppTheme.light(),
      builder: (context, child) => MediaQuery(
        data: MediaQuery.of(context)
            .copyWith(textScaler: TextScaler.linear(scale)),
        child: child!,
      ),
      home: const Scaffold(
        body: SafeArea(
            child: SingleChildScrollView(child: ChatPreferencesPanel())),
      ),
    ),
  ));
  await tester.pumpAndSettle();
  return (scope, repository, preferences);
}

Future<void> _openMenu(
    WidgetTester tester, Finder trigger, Finder first, Finder last) async {
  final anchor = tester.getRect(trigger);
  await tester.tap(trigger);
  await tester.pumpAndSettle();
  final firstRect = tester.getRect(first);
  final lastRect = tester.getRect(last);
  final opensBelow = firstRect.top >= anchor.bottom;
  final opensAbove = lastRect.bottom <= anchor.top;
  expect(opensBelow || opensAbove, isTrue);
  for (final item in [first, last]) {
    final row = tester.getRect(item);
    expect(row.left, greaterThanOrEqualTo(0));
    expect(row.right, lessThanOrEqualTo(_screen.width));
    expect(row.height, greaterThanOrEqualTo(44));
    expect(row.bottom, lessThanOrEqualTo(_screen.height));
  }
}

void _expectSelected(WidgetTester tester,
    {required Finder selected, required String label, required Finder other}) {
  final selection =
      find.descendant(of: selected, matching: find.byIcon(LucideIcons.check));
  final text = find.descendant(of: selected, matching: find.text(label));
  expect(tester.getRect(selection).left,
      greaterThanOrEqualTo(tester.getRect(text).right));
  expect(tester.getSemantics(selected).flagsCollection.isSelected, isTrue);
  expect(find.descendant(of: other, matching: find.byIcon(LucideIcons.check)),
      findsNothing);
}

Future<void> _dismissOutside(WidgetTester tester) async {
  await tester.tapAt(const Offset(8, 8));
  await tester.pumpAndSettle();
}

Future<void> _dismissWithBack(WidgetTester tester) async {
  await tester.binding.handlePopRoute();
  await tester.pumpAndSettle();
}
