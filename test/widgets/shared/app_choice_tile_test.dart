import 'package:ai_chat/theme/app_theme.dart';
import 'package:ai_chat/widgets/shared/app_choice_tile.dart';
import 'package:flutter/material.dart';
import 'package:flutter/semantics.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

void main() {
  testWidgets(
      'compact single choice keeps a stable hit target and only marks the selected option',
      (tester) async {
    var taps = 0;
    Future<void> show(bool selected) => tester.pumpWidget(MaterialApp(
          theme: AppTheme.light(),
          home: Material(
            child: Center(
              child: SizedBox(
                width: 288,
                child: AppChoiceTile(
                  compact: true,
                  selected: selected,
                  title: '本地模型',
                  onSelect: () => taps++,
                ),
              ),
            ),
          ),
        ));
    await show(false);
    final tile = find.byType(AppChoiceTile);
    final size = tester.getSize(tile);
    expect(size.height, greaterThanOrEqualTo(44));
    expect(find.byIcon(LucideIcons.check), findsNothing);
    await tester.tapAt(tester.getBottomRight(tile) - const Offset(10, 5));
    expect(taps, 1);
    await show(true);
    expect(tester.getSize(tile), size);
    expect(find.byIcon(LucideIcons.check), findsOneWidget);
    final semantics = tester.getSemantics(tile);
    expect(semantics.flagsCollection.isInMutuallyExclusiveGroup, isTrue);
    expect(semantics.flagsCollection.isSelected, isTrue);
    expect(semantics.flagsCollection.hasCheckedState, isFalse);
  });

  testWidgets(
      'a recommended multi-choice remains unchecked until picked and locked while submitted',
      (tester) async {
    var taps = 0;
    Future<void> show(bool locked) => tester.pumpWidget(MaterialApp(
          theme: AppTheme.dark(),
          home: MediaQuery(
            data: const MediaQueryData(
                disableAnimations: true, textScaler: TextScaler.linear(2)),
            child: Material(
                child: Center(
              child: SizedBox(
                width: 260,
                child: AppChoiceTile(
                  compact: true,
                  selected: locked,
                  multiSelect: true,
                  recommended: true,
                  title: '安静的街巷',
                  detail: '沿梧桐树下的小巷散步。',
                  onSelect: locked ? null : () => taps++,
                ),
              ),
            )),
          ),
        ));
    await show(false);
    final tile = find.byType(AppChoiceTile);
    expect(tester.takeException(), isNull);
    final semantics = tester.getSemantics(tile);
    expect(semantics.label, contains('推荐'));
    expect(semantics.flagsCollection.hasCheckedState, isTrue);
    expect(semantics.flagsCollection.isChecked, isFalse);
    expect(semantics.flagsCollection.isInMutuallyExclusiveGroup, isFalse);
    await tester.tap(tile);
    expect(taps, 1);
    await show(true);
    final locked = tester.getSemantics(tile);
    expect(locked.flagsCollection.isChecked, isTrue);
    expect(locked.flagsCollection.isEnabled, isFalse);
    expect(locked.getSemanticsData().hasAction(SemanticsAction.tap), isFalse);
    await tester.tap(tile);
    expect(taps, 1);
  });
}
