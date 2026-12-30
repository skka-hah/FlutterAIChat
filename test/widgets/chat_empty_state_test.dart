import 'package:ai_chat/theme/app_theme.dart';
import 'package:ai_chat/widgets/chat_empty_state.dart';
import 'package:ai_chat/widgets/animations/welcome_art.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test(
      'local greeting changes only at the morning, noon and evening boundaries',
      () {
    for (final (hour, scene) in [
      (0, WelcomeScene.evening),
      (5, WelcomeScene.evening),
      (6, WelcomeScene.morning),
      (11, WelcomeScene.morning),
      (12, WelcomeScene.afternoon),
      (17, WelcomeScene.afternoon),
      (18, WelcomeScene.evening),
      (23, WelcomeScene.evening),
    ]) {
      expect(WelcomeScene.at(DateTime(2026, 1, 8, hour)), scene);
    }
  });

  Future<void> home(WidgetTester tester,
      {bool draft = false,
      bool reduce = false,
      bool setup = false,
      int conversation = 1,
      double available = 620}) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(390, 844);
    addTearDown(tester.view.reset);
    await tester.pumpWidget(MaterialApp(
      theme: AppTheme.light(),
      home: Scaffold(
        body: MediaQuery(
          data: MediaQueryData.fromView(tester.view)
              .copyWith(disableAnimations: reduce),
          child: SizedBox(
              height: available,
              child: ChatEmptyState(
                key: ValueKey(conversation),
                showModelSetupCallout: setup,
                onSuggestionSelected: draft ? null : (_) {},
              )),
        ),
      ),
    ));
  }

  final art = find.byType(WelcomeArt);
  testWidgets(
      'one entrance per conversation without moving the starter controls',
      (tester) async {
    await home(tester);
    final first = tester.widget<WelcomeArt>(art);
    final position = tester.getRect(find.text('润色'));
    expect(first.progress, 0);
    await tester.pump(const Duration(milliseconds: 300));
    final frame = tester.widget<WelcomeArt>(art);
    expect(frame.progress, inExclusiveRange(0, 1));
    expect(tester.getRect(find.text('润色')), position);
    await home(tester);
    expect(tester.widget<WelcomeArt>(art).progress, frame.progress);
    await tester.pumpAndSettle();
    expect(tester.widget<WelcomeArt>(art).progress, 1);
    expect(tester.getRect(find.text('润色')), position);
    expect(tester.binding.transientCallbackCount, 0);
    await home(tester, draft: true);
    expect(art, findsNothing);
    expect(find.text('今天想聊点什么？'), findsNothing);
    await home(tester);
    expect(tester.widget<WelcomeArt>(art).progress, 1);
    expect(tester.widget<WelcomeArt>(art).scene, first.scene);
    await home(tester, conversation: 2);
    expect(tester.widget<WelcomeArt>(art).progress, 0);
    await home(tester, conversation: 2, draft: true);
    await home(tester, conversation: 2);
    expect(tester.widget<WelcomeArt>(art).progress, 1);
  });

  testWidgets(
      'reduced motion shows the finished print and never restarts in place',
      (tester) async {
    await home(tester, reduce: true);
    expect(tester.widget<WelcomeArt>(art).progress, 1);
    await home(tester);
    expect(tester.widget<WelcomeArt>(art).progress, 1);
    await tester.pumpAndSettle();
    expect(tester.binding.transientCallbackCount, 0);
  });

  testWidgets('model setup and available space take priority over artwork',
      (tester) async {
    await home(tester, setup: true);
    expect(art, findsNothing);
    expect(find.text('去配置模型'), findsOneWidget);
    await home(tester, available: 205);
    expect(art, findsNothing);
    expect(find.text('计划').hitTestable(), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('assistant empty state offers an editable starter for delegation',
      (tester) async {
    final drafts = <String>[];
    await tester.pumpWidget(MaterialApp(
      theme: AppTheme.light(),
      home: Scaffold(
        body: ChatEmptyState(
          isAssistantHome: true,
          onSuggestionSelected: drafts.add,
        ),
      ),
    ));
    await tester.pumpAndSettle();
    expect(find.text('有什么事可以交给我？'), findsOneWidget);
    expect(find.text('今天想聊点什么？'), findsNothing);
    await tester.tap(find.text('交办任务'));
    expect(drafts, ['帮我安排一项任务：']);
  });

  for (final dark in [false, true]) {
    testWidgets(
        'starters fit a narrow phone in ${dark ? "dark" : "light"} mode',
        (tester) async {
      await tester.binding.setSurfaceSize(const Size(320, 440));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      final prompts = <String>[];
      await tester.pumpWidget(MaterialApp(
        theme: dark ? AppTheme.dark() : AppTheme.light(),
        home: Scaffold(
          body: MediaQuery(
            data: const MediaQueryData(
              disableAnimations: true,
              textScaler: TextScaler.linear(1.25),
            ),
            child: ChatEmptyState(onSuggestionSelected: prompts.add),
          ),
        ),
      ));

      for (final label in ['解释', '润色', '比较', '计划']) {
        final chip = find.text(label);
        final button =
            find.ancestor(of: chip, matching: find.byType(TextButton));
        expect(tester.getSize(button).shortestSide, greaterThanOrEqualTo(44));
        await tester.ensureVisible(chip);
        await tester.tap(chip);
        await tester.pump();
      }
      expect(prompts.toSet(), hasLength(4));
      expect(prompts.every((text) => text.trim().isNotEmpty), isTrue);
      expect(tester.takeException(), isNull);
    });
  }
}
