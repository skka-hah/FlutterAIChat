import 'package:ai_chat/theme/app_theme.dart';
import 'package:ai_chat/widgets/chat_photo_sheet.dart';
import 'package:flutter/material.dart';
import 'package:flutter/semantics.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  testWidgets(
      'two-digit photo order fits at double text size and announces once',
      (tester) async {
    var taps = 0;
    Future<void> show(int order) => tester.pumpWidget(MaterialApp(
          theme: AppTheme.light(),
          home: MediaQuery(
            data: const MediaQueryData(
                textScaler: TextScaler.linear(2), disableAnimations: true),
            child: Center(
              child: RecentPhotoTile(
                index: 2,
                order: order,
                onTap: () => taps++,
                thumbnail: const ColoredBox(color: Colors.grey),
              ),
            ),
          ),
        ));
    await show(24);
    final tile = find.byType(RecentPhotoTile);
    final marker = find.text('24');
    final text = tester.getRect(marker);
    final badge = tester.getRect(
        find.ancestor(of: marker, matching: find.byType(Container)).first);
    expect(text.height, greaterThan(23));
    expect(badge.contains(text.topLeft), isTrue);
    expect(badge.contains(text.bottomRight), isTrue);
    expect(tester.getRect(tile).contains(badge.bottomRight), isTrue);
    final node = tester.getSemantics(tile);
    expect(node.value, '选取顺序 24');
    expect(node.label, '照片 3');
    expect(node.flagsCollection.isSelected, isTrue);
    expect(node.getSemanticsData().hasAction(SemanticsAction.tap), isTrue);
    await tester.tapAt(text.center);
    await show(0);
    expect(find.text('24'), findsNothing);
    expect(tester.getSemantics(tile).flagsCollection.isSelected, isFalse);
    await tester.sendKeyEvent(LogicalKeyboardKey.tab);
    await tester.pump();
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pumpAndSettle();
    expect(taps, 2);
    expect(tester.takeException(), isNull);
  });
}
