import 'package:ai_chat/theme/app_theme.dart';
import 'package:ai_chat/widgets/animations/action_mark.dart';
import 'package:ai_chat/widgets/chat_blocks/answer_action_button.dart';
import 'package:ai_chat/widgets/shared/app_animated_icon.dart';
import 'package:ai_chat/widgets/shared/app_chat_icons.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  final slot = find.byType(AppAnimatedIcon);
  double scale(WidgetTester tester) => tester
      .widget<ScaleTransition>(
        find.descendant(of: slot, matching: find.byType(ScaleTransition)),
      )
      .scale
      .value;

  Future<void> show(WidgetTester tester, AppChatIcon action,
      {bool reduce = false, bool playing = false}) async {
    await tester.pumpWidget(MaterialApp(
      theme: AppTheme.light(),
      home: MediaQuery(
        data: MediaQueryData(disableAnimations: reduce),
        child: Scaffold(
          body: AnswerActionButton.action(
            action: action,
            tooltip: playing ? '停止朗读' : null,
            activeGlyph: playing ? ActionGlyph.playback : null,
            onPressed: () {},
          ),
        ),
      ),
    ));
  }

  testWidgets('rapid icon changes keep only the current action and label',
      (tester) async {
    await show(tester, AppChatIcon.copy);
    final bounds = tester.getRect(slot);
    expect(bounds.size, const Size.square(18));
    expect(scale(tester), 1);
    expect(tester.getSize(find.byType(IconButton)).shortestSide,
        greaterThanOrEqualTo(44));
    for (final action in [
      AppChatIcon.copied,
      AppChatIcon.copy,
      AppChatIcon.read
    ]) {
      await show(tester, action);
      expect(scale(tester), .8);
      expect(tester.getRect(slot), bounds);
      expect(find.byTooltip(action.label), findsOneWidget);
      expect(find.byType(Icon), findsOneWidget);
      expect(find.byIcon(action.icon), findsOneWidget);
      await tester.pump(const Duration(milliseconds: 40));
      final middle = scale(tester);
      expect(middle, inExclusiveRange(.8, 1));
      await show(tester, action);
      expect(scale(tester), middle);
    }
    await tester.pump(const Duration(milliseconds: 140));
    expect(scale(tester), 1);
    await show(tester, AppChatIcon.read, playing: true);
    expect(find.byIcon(AppChatIcon.read.icon), findsNothing);
    expect(find.byType(ActionMark), findsOneWidget);
    expect(find.byTooltip('停止朗读'), findsOneWidget);
    await show(tester, AppChatIcon.read);
    expect(find.byType(ActionMark), findsNothing);
    expect(find.byTooltip('停止朗读'), findsNothing);
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
  });

  testWidgets('reduced motion settles a running swap and subsequent switches',
      (tester) async {
    await show(tester, AppChatIcon.copy);
    await show(tester, AppChatIcon.copied);
    await tester.pump(const Duration(milliseconds: 40));
    expect(scale(tester), lessThan(1));
    await show(tester, AppChatIcon.copied, reduce: true);
    expect(scale(tester), 1);
    await show(tester, AppChatIcon.copy, reduce: true);
    expect(scale(tester), 1);
    expect(find.byIcon(AppChatIcon.copy.icon), findsOneWidget);
    await show(tester, AppChatIcon.copy);
    expect(scale(tester), 1);
  });
}
