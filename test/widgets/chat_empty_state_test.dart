import 'package:ai_chat/theme/app_theme.dart';
import 'package:ai_chat/widgets/assistant_avatar.dart';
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
      bool assistant = false,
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
                assistantName: assistant ? '小伴' : null,
                onSuggestionSelected: draft ? null : (_) {},
              )),
        ),
      ),
    ));
  }

  final art = find.byType(WelcomeArt);
  double opacity(WidgetTester tester) => tester
      .widget<FadeTransition>(find
          .descendant(
            of: find.byType(ChatEmptyState),
            matching: find.byType(FadeTransition),
          )
          .first)
      .opacity
      .value;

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
    await tester.pump(const Duration(milliseconds: 101));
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

  testWidgets('draft hides the whole greeting before the fade finishes',
      (tester) async {
    await home(tester);
    await tester.pumpAndSettle();
    final starter = find.text('润色');
    final focus = Focus.of(tester.element(starter));
    expect(focus.canRequestFocus, isTrue);
    expect(find.semantics.byLabel('润色'), findsOneWidget);
    await home(tester, draft: true);
    expect(starter.hitTestable(), findsNothing);
    expect(focus.canRequestFocus, isFalse);
    expect(find.semantics.byLabel('润色'), findsNothing);
    await tester.pump(const Duration(milliseconds: 50));
    expect(opacity(tester), inExclusiveRange(0, 1));
    expect(starter, findsOneWidget);
    expect(art, findsOneWidget);
    await tester.pump(const Duration(milliseconds: 50));
    expect(opacity(tester), 0);
    await tester.pump(const Duration(milliseconds: 1));
    expect(starter, findsNothing);
    expect(art, findsNothing);
    await home(tester);
    expect(opacity(tester), 0);
    await tester.pump(const Duration(milliseconds: 90));
    expect(opacity(tester), inExclusiveRange(0, 1));
    expect(tester.widget<WelcomeArt>(art).progress, 1);
    await tester.pump(const Duration(milliseconds: 90));
    expect(opacity(tester), 1);
    expect(starter.hitTestable(), findsOneWidget);
    expect(find.semantics.byLabel('润色'), findsOneWidget);
  });

  testWidgets(
      'reversing the assistant greeting preserves opacity and still art',
      (tester) async {
    await home(tester, assistant: true);
    await tester.pumpAndSettle();
    await home(tester, assistant: true, draft: true);
    await tester.pump(const Duration(milliseconds: 65));
    final middle = opacity(tester);
    expect(middle, inExclusiveRange(0, 1));
    expect(find.byType(AssistantAvatarButton).hitTestable(), findsNothing);
    await home(tester, assistant: true);
    expect(opacity(tester), closeTo(middle, .001));
    expect(
        find.byKey(const ValueKey('assistant-avatar-entrance')), findsNothing);
    await tester.pump(const Duration(milliseconds: 15));
    expect(opacity(tester), greaterThan(middle));
    await home(tester, assistant: true, draft: true, reduce: true);
    expect(find.byType(AssistantAvatar), findsNothing);
    await home(tester, assistant: true, reduce: true);
    expect(find.byType(AssistantAvatarButton).hitTestable(), findsOneWidget);
    expect(opacity(tester), 1);
    await tester.pumpAndSettle();
    expect(tester.binding.transientCallbackCount, 0);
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

  testWidgets('assistant empty state offers tailored starters on narrow screens',
      (tester) async {
    await tester.binding.setSurfaceSize(const Size(320, 560));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final drafts = <String>[];
    await tester.pumpWidget(MaterialApp(
      theme: AppTheme.light(),
      home: Scaffold(
        body: MediaQuery(
          data: const MediaQueryData(
            disableAnimations: true,
            textScaler: TextScaler.linear(1.25),
          ),
          child: ChatEmptyState(
            assistantName: '栗子',
            onSuggestionSelected: drafts.add,
          ),
        ),
      ),
    ));
    await tester.pumpAndSettle();
    expect(find.text('我是栗子'), findsOneWidget);
    expect(find.text('今天想聊点什么？'), findsNothing);
    for (final label in ['交办任务', '深度调研', '今日日程', '调整性格']) {
      final chip = find.text(label);
      final button =
          find.ancestor(of: chip, matching: find.byType(TextButton));
      expect(tester.getSize(button).shortestSide, greaterThanOrEqualTo(44));
      await tester.ensureVisible(chip);
      await tester.tap(chip);
      await tester.pump();
    }
    expect(drafts.first, '帮我安排一项任务：');
    expect(drafts.toSet(), hasLength(4));
    expect(drafts.every((text) => text.trim().isNotEmpty), isTrue);
    expect(tester.takeException(), isNull);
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
