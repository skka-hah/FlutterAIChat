import 'dart:async';

import 'package:ai_chat/models/chat_group.dart';
import 'package:ai_chat/models/chat_message.dart';
import 'package:ai_chat/models/response/message_content_type.dart';
import 'package:ai_chat/models/session/turn_model_binding.dart';
import 'package:ai_chat/providers/chat_providers.dart';
import 'package:ai_chat/theme/app_theme.dart';
import 'package:ai_chat/widgets/interaction/pending_decisions.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

ChatMessage _questions({int count = 4, bool multiple = false, int id = 101}) =>
    ChatMessage(
      id: id,
      text: '出行安排',
      role: MessageRole.assistant,
      status: MessageStatus.completed,
      contentType: MessageContentType.askUserQuestionPrompt,
      payloadJson: {
        'type': 'prompt',
        'agentTurnId': 42,
        'status': 'awaitingResponse',
        'questions': [
          {
            'id': 'where',
            'question': '你准备去哪里？',
            'options': [
              for (var i = 0; i < count; i++) {'label': '目的地$i'}
            ]
          },
          if (multiple) {'id': 'when', 'question': '什么时候出发？', 'options': []}
        ],
      },
    );

void main() {
  final panel = find.byKey(const ValueKey('pending-decision-panel'));
  final open = find.byKey(const ValueKey('pending-decision-button'));
  final grip = find.byTooltip('收起待处理事项');
  final submit = find.text('提交并继续');
  final field = find.byType(EditableText);
  late ProviderContainer scope;
  late List<int?> sent;
  late Completer<void> response;

  Future<void> mount(WidgetTester tester, ChatMessage message,
      {bool reduced = false}) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(390, 780);
    addTearDown(tester.view.reset);
    if (reduced) {
      tester.binding.platformDispatcher.accessibilityFeaturesTestValue =
          const FakeAccessibilityFeatures(disableAnimations: true);
      addTearDown(tester
          .binding.platformDispatcher.clearAccessibilityFeaturesTestValue);
    }
    response = Completer<void>();
    sent = [];
    scope = ProviderContainer(overrides: [
      chatInteractionCoordinatorProvider.overrideWith((ref) =>
          DefaultChatInteractionCoordinator(ref,
              submitQuestionToBackend: (question, _) async {
            sent.add(question.id);
            await response.future;
          })),
    ]);
    addTearDown(() async {
      await tester.pumpWidget(const SizedBox.shrink());
      scope.dispose();
    });
    scope.read(currentGroupProvider.notifier).state =
        ChatGroup(id: 1, title: '行程');
    scope.read(selectedMessagesNotifierProvider).setMessages([message]);
    await tester.pumpWidget(UncontrolledProviderScope(
      container: scope,
      child: MaterialApp(
        theme: AppTheme.light(),
        home: const Scaffold(
            body: Stack(children: [
          Align(
              alignment: Alignment.bottomRight, child: PendingDecisionButton()),
          PendingDecisionPanel(),
        ])),
      ),
    ));
    await tester.pumpAndSettle();
    expect(panel, findsOneWidget);
  }

  testWidgets(
      'keyboard insets change the height cap continuously in both directions',
      (tester) async {
    await mount(tester, _questions(count: 8));
    await tester.tap(find.text('其他'));
    await tester.pumpAndSettle();
    await tester.enterText(field, '青岛');
    await tester.pumpAndSettle();
    double? previous;
    for (final inset in [308, 309, 310, 311, 310, 309, 308]) {
      tester.view.viewInsets = FakeViewPadding(bottom: inset.toDouble());
      await tester.pump(const Duration(milliseconds: 16));
      final bounds = tester.getRect(panel);
      if (previous != null) {
        expect((bounds.top - previous).abs(), lessThanOrEqualTo(1.01));
      }
      expect(bounds.bottom, closeTo(770 - inset, .01));
      previous = bounds.top;
    }
    await tester.pumpAndSettle();
    expect(field.hitTestable(), findsOneWidget);
    expect(tester.testTextInput.isVisible, isTrue);
  });

  testWidgets('toggling reduced motion keeps the visible composing answer',
      (tester) async {
    await mount(tester, _questions(count: 12));
    final dispatcher = tester.binding.platformDispatcher;
    addTearDown(dispatcher.clearAccessibilityFeaturesTestValue);
    await tester.ensureVisible(find.text('其他'));
    await tester.tap(find.text('其他'));
    await tester.pumpAndSettle();
    await tester.ensureVisible(field);
    await tester.showKeyboard(field);
    const answer = TextEditingValue(
      text: '去青dao',
      selection: TextSelection.collapsed(offset: 5),
      composing: TextRange(start: 2, end: 5),
    );
    tester.testTextInput.updateEditingValue(answer);
    tester.view.viewInsets = const FakeViewPadding(bottom: 300);
    await tester.pumpAndSettle();
    final position = tester.getRect(field);
    final focus = tester.widget<EditableText>(field).focusNode;
    final button =
        find.ancestor(of: submit, matching: find.byType(FilledButton));
    expect(submit.hitTestable(), findsOneWidget);
    expect(tester.getBottomLeft(button).dy,
        lessThan(tester.getBottomLeft(panel).dy));
    for (final reduced in [true, false]) {
      dispatcher.accessibilityFeaturesTestValue =
          FakeAccessibilityFeatures(disableAnimations: reduced);
      await tester.pumpAndSettle();
      final input = tester.widget<EditableText>(field);
      expect(input.focusNode, same(focus));
      expect(focus.hasFocus, isTrue);
      expect(input.controller.value, answer);
      expect(tester.testTextInput.isVisible, isTrue);
      expect(tester.getRect(field), position);
      expect(field.hitTestable(), findsOneWidget);
    }
  });

  testWidgets('reducing motion during a page turn finishes it permanently',
      (tester) async {
    await mount(tester, _questions(multiple: true));
    final dispatcher = tester.binding.platformDispatcher;
    addTearDown(dispatcher.clearAccessibilityFeaturesTestValue);
    await tester.tap(find.text('目的地0'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('下一题'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 40));
    expect(field.hitTestable(), findsNothing);
    dispatcher.accessibilityFeaturesTestValue =
        const FakeAccessibilityFeatures(disableAnimations: true);
    await tester.pump();
    final end = tester.getRect(panel);
    expect(field.hitTestable(), findsOneWidget);
    dispatcher.accessibilityFeaturesTestValue =
        const FakeAccessibilityFeatures();
    await tester.pump();
    expect(field.hitTestable(), findsOneWidget);
    expect(tester.getRect(panel), end);
    await tester.pumpAndSettle();
    expect(tester.getRect(panel), end);
  });

  testWidgets(
      'a short handle drag returns to the focused answer without dismissing the keyboard',
      (tester) async {
    await mount(tester, _questions());
    await tester.tap(find.text('其他'));
    await tester.pumpAndSettle();
    await tester.enterText(field, '青岛');
    tester.view.viewInsets = const FakeViewPadding(bottom: 300);
    await tester.pumpAndSettle();
    final input = tester.widget<EditableText>(field);
    final rect = tester.getRect(panel);
    final gesture =
        await tester.startGesture(tester.getCenter(grip) - const Offset(80, 0));
    await gesture.moveBy(const Offset(0, 25));
    await tester.pump();
    await tester.pump();
    expect(tester.getRect(panel).top, closeTo(rect.top + 25, .1));
    expect(submit.hitTestable(), findsNothing);
    expect(input.focusNode.hasFocus, isTrue);
    expect(tester.testTextInput.isVisible, isTrue);
    await gesture.up();
    await tester.pumpAndSettle();
    expect(tester.getRect(panel), rect);
    expect(tester.widget<EditableText>(field).focusNode, same(input.focusNode));
    expect(input.focusNode.hasFocus, isTrue);
    expect(tester.testTextInput.isVisible, isTrue);
    expect(input.controller.text, '青岛');
    expect(sent, isEmpty);
  });

  for (final reduced in [false, true]) {
    testWidgets(
        'resizing a question is bottom anchored with reduced motion $reduced',
        (tester) async {
      await mount(tester, _questions(multiple: true), reduced: reduced);
      final short = tester.getRect(panel);
      Future<Rect> resize(String action, Rect start,
          {required bool grows}) async {
        await tester.tap(find.text(action));
        await tester.pump();
        final first = tester.getRect(panel);
        await tester.pump(const Duration(milliseconds: 60));
        final middle = tester.getRect(panel);
        await tester.pumpAndSettle();
        final end = tester.getRect(panel);
        expect(end.height,
            grows ? greaterThan(start.height) : lessThan(start.height));
        expect(first.bottom, start.bottom);
        expect(middle.bottom, start.bottom);
        expect(end.bottom, start.bottom);
        expect(first, reduced ? end : start);
        if (reduced) {
          expect(middle, end);
        } else {
          expect(
              middle.height,
              inExclusiveRange(grows ? start.height : end.height,
                  grows ? end.height : start.height));
        }
        return end;
      }

      final tall = await resize('其他', short, grows: true);
      await tester.enterText(field, '青岛');
      await tester.pumpAndSettle();
      await resize('下一题', tall, grows: false);
      expect(find.text('什么时候出发？'), findsOneWidget);
      expect(sent, isEmpty);
    });
  }

  for (final replaced in [false, true]) {
    testWidgets(
        'a late failure belongs to the collapsed request only (replaced $replaced)',
        (tester) async {
      await mount(tester, _questions(count: 2));
      await tester.tap(find.text('目的地0'));
      await tester.pumpAndSettle();
      await tester.tap(submit);
      await tester.pump();
      await tester.tap(grip);
      await tester.pumpAndSettle();
      expect(panel, findsNothing);
      if (replaced) {
        scope
            .read(selectedMessagesNotifierProvider)
            .setMessages([_questions(id: 102)]);
      }
      response.completeError(const PendingTurnModelUnavailable('原模型不可用'));
      await tester.pumpAndSettle();
      if (!replaced) {
        await tester.tap(open);
        await tester.pumpAndSettle();
      }
      expect(panel, findsOneWidget);
      expect(find.text('原模型不可用'), replaced ? findsNothing : findsOneWidget);
      expect(find.text('结束本轮'), replaced ? findsNothing : findsOneWidget);
      expect(sent, [101]);
    });
  }
}
