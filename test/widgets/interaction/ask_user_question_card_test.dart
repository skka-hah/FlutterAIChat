import 'package:ai_chat/models/chat_message.dart';
import 'package:ai_chat/models/interaction/ask_user_question_response.dart';
import 'package:ai_chat/providers/chat_providers.dart';
import 'package:ai_chat/theme/app_theme.dart';
import 'package:ai_chat/widgets/interaction/ask_user_question_card.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  testWidgets('single-select question renders options and submits selected answer',
      (tester) async {
    final container = ProviderContainer();
    addTearDown(container.dispose);

    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp(
          theme: AppTheme.light(),
          home: Scaffold(
            body: AskUserQuestionCard(
              message: ChatMessage(
                id: 41,
                text: 'Which storage layer should we use?',
                role: MessageRole.assistant,
                payloadJson: const {
                  'questions': [
                    {
                      'id': 'storage_layer',
                      'header': 'Storage',
                      'question': 'Which storage layer should we use?',
                      'multiSelect': false,
                      'options': [
                        {
                          'label': 'SQLite',
                          'description': 'Local relational store',
                        },
                      ],
                    },
                  ],
                  'agentTurnId': 42,
                },
              ),
            ),
          ),
        ),
      ),
    );

    expect(find.text('Which storage layer should we use?'), findsOneWidget);
    expect(find.text('Storage'), findsOneWidget);
    expect(find.text('Local relational store'), findsOneWidget);
    await tester.tap(find.text('SQLite'));
    await tester.pump();

    final draft = container.read(questionCardDraftsProvider)[41];
    expect(draft?.selectedOptionLabelsByQuestionId['storage_layer'], ['SQLite']);
  });

  testWidgets('selecting Other reveals input field', (tester) async {
    final container = ProviderContainer();
    addTearDown(container.dispose);

    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp(
          theme: AppTheme.light(),
          home: Scaffold(
            body: AskUserQuestionCard(
              message: ChatMessage(
                id: 42,
                text: 'Which storage layer should we use?',
                role: MessageRole.assistant,
                payloadJson: const {
                  'questions': [
                    {
                      'id': 'storage_layer',
                      'header': 'Storage',
                      'question': 'Which storage layer should we use?',
                      'multiSelect': false,
                      'options': [{'label': 'SQLite', 'description': ''}],
                    },
                  ],
                  'agentTurnId': 42,
                },
              ),
            ),
          ),
        ),
      ),
    );

    await tester.tap(find.text('其他'));
    await tester.pump();

    expect(find.byType(TextField), findsOneWidget);
  });

  testWidgets('multi-question form shows only the current item and next action', (
    tester,
  ) async {
    final container = ProviderContainer();
    addTearDown(container.dispose);

    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp(
          theme: AppTheme.light(),
          home: Scaffold(
            body: AskUserQuestionCard(
              message: ChatMessage(
                id: 43,
                text: 'Need two answers',
                role: MessageRole.assistant,
                payloadJson: const {
                  'questions': [
                    {
                      'id': 'storage_layer',
                      'header': 'Storage',
                      'question': 'Which storage layer should we use?',
                      'multiSelect': false,
                      'options': [
                        {'label': 'SQLite', 'description': 'Local relational store'},
                      ],
                    },
                    {
                      'id': 'offline_mode',
                      'header': 'Offline',
                      'question': 'Do we need offline mode?',
                      'multiSelect': false,
                      'options': [
                        {'label': 'Yes', 'description': 'Support offline'},
                      ],
                    },
                  ],
                  'agentTurnId': 42,
                },
              ),
            ),
          ),
        ),
      ),
    );

    expect(find.text('Storage'), findsOneWidget);
    expect(find.text('Offline'), findsNothing);
    expect(find.text('下一题'), findsOneWidget);
    expect(find.text('提交并继续'), findsNothing);
    expect(find.text('跳过'), findsOneWidget);
    expect(
      tester.widget<FilledButton>(find.byType(FilledButton)).onPressed,
      isNull,
    );
    expect(
      tester.widget<TextButton>(find.widgetWithText(TextButton, '跳过')).onPressed,
      isNotNull,
    );
  });

  testWidgets('selecting an option enables next question action', (tester) async {
    final container = ProviderContainer();
    addTearDown(container.dispose);

    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp(
          theme: AppTheme.light(),
          home: Scaffold(
            body: AskUserQuestionCard(
              message: ChatMessage(
                id: 430,
                text: 'Need two answers',
                role: MessageRole.assistant,
                payloadJson: const {
                  'questions': [
                    {
                      'id': 'storage_layer',
                      'header': 'Storage',
                      'question': 'Which storage layer should we use?',
                      'multiSelect': false,
                      'options': [
                        {'label': 'SQLite', 'description': 'Local relational store'},
                      ],
                    },
                    {
                      'id': 'offline_mode',
                      'header': 'Offline',
                      'question': 'Do we need offline mode?',
                      'multiSelect': false,
                      'options': [],
                    },
                  ],
                  'agentTurnId': 42,
                },
              ),
            ),
          ),
        ),
      ),
    );

    final next = find.text('下一题');
    expect(tester.getSemantics(next),
        containsSemantics(hasEnabledState: true, isEnabled: false));
    await tester.tap(next);
    await tester.pumpAndSettle();
    expect(find.text('Which storage layer should we use?'), findsOneWidget);
    expect(find.text('Do we need offline mode?'), findsNothing);

    await tester.tap(find.text('SQLite'));
    await tester.pumpAndSettle();

    expect(tester.getSemantics(next), containsSemantics(hasTapAction: true));
    await tester.tap(next);
    await tester.pumpAndSettle();
    expect(find.text('Do we need offline mode?'), findsOneWidget);
    final draft = container.read(questionCardDraftsProvider)[430];
    expect(draft?.currentQuestionIndex, 1);
    expect(
        draft?.selectedOptionLabelsByQuestionId['storage_layer'], ['SQLite']);
  });

  testWidgets('last question shows submit action instead of next action', (
    tester,
  ) async {
    final container = ProviderContainer();
    addTearDown(container.dispose);

    container.read(questionCardDraftsProvider.notifier).setCurrentQuestionIndex(
          messageId: 47,
          index: 1,
        );

    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp(
          theme: AppTheme.light(),
          home: Scaffold(
            body: AskUserQuestionCard(
              message: ChatMessage(
                id: 47,
                text: 'Need two answers',
                role: MessageRole.assistant,
                payloadJson: const {
                  'questions': [
                    {
                      'id': 'storage_layer',
                      'header': 'Storage',
                      'question': 'Which storage layer should we use?',
                      'multiSelect': false,
                      'options': [],
                    },
                    {
                      'id': 'offline_mode',
                      'header': 'Offline',
                      'question': 'Do we need offline mode?',
                      'multiSelect': false,
                      'options': [],
                    },
                  ],
                  'agentTurnId': 42,
                },
              ),
            ),
          ),
        ),
      ),
    );

    expect(find.text('Offline'), findsOneWidget);
    expect(find.text('Storage'), findsNothing);
    expect(find.text('提交并继续'), findsOneWidget);
    expect(find.text('下一题'), findsNothing);
  });

  testWidgets('skip advances to the next question automatically', (tester) async {
    final container = ProviderContainer();
    addTearDown(container.dispose);

    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp(
          theme: AppTheme.light(),
          home: Scaffold(
            body: AskUserQuestionCard(
              message: ChatMessage(
                id: 48,
                text: 'Need two answers',
                role: MessageRole.assistant,
                payloadJson: const {
                  'questions': [
                    {
                      'id': 'storage_layer',
                      'header': 'Storage',
                      'question': 'Which storage layer should we use?',
                      'multiSelect': false,
                      'options': [],
                    },
                    {
                      'id': 'offline_mode',
                      'header': 'Offline',
                      'question': 'Do we need offline mode?',
                      'multiSelect': false,
                      'options': [],
                    },
                  ],
                  'agentTurnId': 42,
                },
              ),
            ),
          ),
        ),
      ),
    );

    await tester.tap(find.text('跳过'));
    await tester.pump();

    expect(find.text('Offline'), findsOneWidget);
    expect(find.text('Storage'), findsNothing);
    expect(find.text('Do we need offline mode?'), findsOneWidget);
  });

  for (final reanswer in [false, true]) {
    testWidgets(
        reanswer
            ? 'a new Chinese composition after skipping keeps focus and replaces the skip'
            : 'skipping the final text question clears the editor and submits an empty answer',
        (tester) async {
      final answers = <AskUserQuestionResponse>[];
      final container = ProviderContainer(overrides: [
        chatInteractionCoordinatorProvider.overrideWith(
          (ref) => DefaultChatInteractionCoordinator(
            ref,
            submitQuestionToBackend: (_, response) async =>
                answers.add(response),
          ),
        ),
      ]);
      addTearDown(container.dispose);
      await tester.pumpWidget(UncontrolledProviderScope(
        container: container,
        child: MaterialApp(
          theme: AppTheme.light(),
          home: Scaffold(
            body: AskUserQuestionCard(
              message: ChatMessage(
                id: 49,
                text: '出行安排',
                role: MessageRole.assistant,
                payloadJson: const {
                  'agentTurnId': 42,
                  'questions': [
                    {'id': 'from', 'question': '从哪里出发？'},
                    {'id': 'to', 'question': '准备去哪里？'},
                  ],
                },
              ),
            ),
          ),
        ),
      ));
      final field = find.byType(EditableText);
      EditableText editor() => tester.widget<EditableText>(field);
      await tester.enterText(field, '北京');
      await tester.pump();
      await tester.tap(find.text('下一题'));
      await tester.pumpAndSettle();
      expect(editor().controller.text, isEmpty);
      await tester.enterText(field, '青岛');
      await tester.pump();
      await tester.tap(find.text('跳过'));
      if (reanswer) {
        // A late IME update can arrive before the old editor is disposed.
        tester.testTextInput.updateEditingValue(
            const TextEditingValue(text: '青岛市'));
      }
      await tester.pumpAndSettle();
      expect(answers, isEmpty);
      expect(find.text('已跳过'), findsOneWidget);
      expect(editor().controller.text, isEmpty);
      expect(editor().focusNode.hasFocus, isFalse);
      expect(tester.testTextInput.isVisible, isFalse);
      final draft = container.read(questionCardDraftsProvider)[49]!;
      expect(draft.otherTextByQuestionId, {'from': '北京', 'to': ''});
      expect(draft.selectedOptionLabelsByQuestionId['to'], isEmpty);

      if (reanswer) {
        await tester.showKeyboard(field);
        const composing = TextEditingValue(
          text: 'nan',
          selection: TextSelection.collapsed(offset: 3),
          composing: TextRange(start: 0, end: 3),
        );
        tester.testTextInput.updateEditingValue(composing);
        await tester.pump();
        expect(editor().controller.value, composing);
        expect(editor().focusNode.hasFocus, isTrue);
        expect(find.text('已跳过'), findsNothing);
        await tester.enterText(field, '南京');
        await tester.pump();
      }
      await tester.tap(find.text('提交并继续'));
      await tester.pumpAndSettle();
      expect(answers.single.answersByQuestionId,
          {'from': '北京', 'to': reanswer ? '南京' : ''});
      expect(answers.single.freeTextAnswersByQuestionId,
          {'from': '北京', if (reanswer) 'to': '南京'});
    });
  }

  testWidgets(
      'ask user question card expands naturally without inner vertical scroll view',
      (tester) async {
    final container = ProviderContainer();
    addTearDown(container.dispose);

    final options = List.generate(
      18,
      (index) => {
        'label': 'Option ${index + 1}',
        'description': 'Description ${index + 1}',
      },
    );

    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp(
          theme: AppTheme.light(),
          home: Scaffold(
            body: ListView(
              children: [
                AskUserQuestionCard(
                  message: ChatMessage(
                    id: 44,
                    text: 'Need one answer',
                    role: MessageRole.assistant,
                    payloadJson: {
                      'questions': [
                        {
                          'id': 'long_list',
                          'header': 'Long List',
                          'question': 'Choose one option',
                          'multiSelect': false,
                          'options': options,
                        },
                      ],
                      'agentTurnId': 42,
                    },
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );

    final lastOption = find.text('Option 18');
    expect(
      find.descendant(
        of: find.byType(AskUserQuestionCard),
        matching: find.byType(Scrollable),
      ),
      findsNothing,
    );
    expect(lastOption, findsOneWidget);
  });

  testWidgets('ask user question card does not render inner vertical scrollables',
      (tester) async {
    final container = ProviderContainer();
    addTearDown(container.dispose);

    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp(
          theme: AppTheme.light(),
          home: Scaffold(
            body: AskUserQuestionCard(
              message: ChatMessage(
                id: 45,
                text: 'Need one answer',
                role: MessageRole.assistant,
                payloadJson: const {
                  'questions': [
                    {
                      'id': 'nested_scroll',
                      'header': 'Nested Scroll',
                      'question': 'Choose one option',
                      'multiSelect': false,
                      'options': [
                        {
                          'label': 'Option 1',
                          'description': 'Description 1',
                        },
                      ],
                    },
                  ],
                  'agentTurnId': 42,
                },
              ),
            ),
          ),
        ),
      ),
    );

    expect(
      find.descendant(
        of: find.byType(AskUserQuestionCard),
        matching: find.byType(Scrollable),
      ),
      findsNothing,
    );
  });

  testWidgets('dragging on option tile keeps question card content visible',
      (tester) async {
    final container = ProviderContainer();
    addTearDown(container.dispose);

    final options = List.generate(
      18,
      (index) => {
        'label': 'Option ${index + 1}',
        'description': 'Description ${index + 1}',
      },
    );

    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp(
          theme: AppTheme.light(),
          home: Scaffold(
            body: ListView(
              children: [
                AskUserQuestionCard(
                  message: ChatMessage(
                    id: 46,
                    text: 'Need one answer',
                    role: MessageRole.assistant,
                    payloadJson: {
                      'questions': [
                        {
                          'id': 'long_list_drag_tile',
                          'header': 'Long List',
                          'question': 'Choose one option',
                          'multiSelect': false,
                          'options': options,
                        },
                      ],
                      'agentTurnId': 42,
                    },
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );

    final lastOption = find.text('Option 18');
    final optionTile = find.text('Option 3');
    expect(lastOption, findsOneWidget);

    await tester.drag(optionTile, const Offset(0, -120));
    await tester.pumpAndSettle();

    expect(optionTile, findsOneWidget);
    expect(lastOption, findsOneWidget);
  });
}
