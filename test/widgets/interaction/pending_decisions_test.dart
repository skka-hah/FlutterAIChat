import 'package:ai_chat/models/chat_group.dart';
import 'package:ai_chat/providers/chat_providers.dart';
import 'package:ai_chat/providers/pending_decision_providers.dart';
import 'package:ai_chat/theme/app_theme.dart';
import 'package:ai_chat/widgets/interaction/pending_decisions.dart';
import 'package:ai_chat/widgets/shared/app_chat_icons.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

const _form = ChatBackendPendingInteraction(
  reference: ChatBackendInteractionReference(
    backendId: 'dsh',
    executionId: 'run',
    interactionId: 'questions',
    kind: 'question',
    appSessionId: 1,
  ),
  title: '路线',
  prompt: '',
  questions: [
    ChatBackendQuestion(
      id: 'street',
      prompt: '更想沿着哪种街道走？',
      options: [
        ChatBackendQuestionOption(label: '安静的街巷'),
        ChatBackendQuestionOption(label: '有小店的街道'),
      ],
    ),
    ChatBackendQuestion(id: 'time', prompt: '什么时候出发？'),
  ],
);

const _approval = ChatBackendPendingInteraction(
  reference: ChatBackendInteractionReference(
    backendId: 'dsh',
    executionId: 'run',
    interactionId: 'write',
    kind: 'approval',
    appSessionId: 1,
    payload: {'toolName': 'Write'},
  ),
  title: '保存路线',
  prompt: '允许覆盖原有的散步路线吗？',
  actions: ['allow-once', 'reject'],
);

class _Recorder extends Fake implements ChatController {
  final actions = <String>[];
  final answers = <Map<String, Object?>>[];

  @override
  Future<void> resolveBackendPendingInteraction(
    ChatBackendPendingInteraction interaction, {
    required String action,
    Map<String, Object?> payload = const {},
  }) async {
    actions.add(action);
    answers.add(payload);
  }
}

void main() {
  late ProviderContainer container;
  late _Recorder recorder;
  final open = find.byKey(const ValueKey('pending-decision-button'));
  final panel = find.byKey(const ValueKey('pending-decision-panel'));

  setUp(() {
    recorder = _Recorder();
    container = ProviderContainer(overrides: [
      chatControllerProvider.overrideWithValue(recorder),
    ]);
    container.read(currentGroupProvider.notifier).state =
        ChatGroup(id: 1, backendId: 'dsh', title: '路线');
    container
        .read(chatBackendPendingInteractionsForSessionProvider(1).notifier)
        .state = const [_form, _approval];
  });

  Future<void> mount(WidgetTester tester, {bool reduce = false}) async {
    addTearDown(() async {
      await tester.pumpWidget(const SizedBox.shrink());
      container.dispose();
    });
    await tester.pumpWidget(UncontrolledProviderScope(
      container: container,
      child: MaterialApp(
        theme: reduce ? AppTheme.dark() : AppTheme.light(),
        home: MediaQuery(
          data: MediaQueryData.fromView(tester.view).copyWith(
            disableAnimations: reduce,
            textScaler: TextScaler.linear(reduce ? 1.4 : 1),
          ),
          child: const Scaffold(
            body: Stack(children: [
              Align(
                  alignment: Alignment.bottomRight,
                  child: PendingDecisionButton()),
              PendingDecisionPanel(),
            ]),
          ),
        ),
      ),
    ));
    expect(find.byTooltip('待处理 3 项'), findsOneWidget);
    expect(tester.getSize(open).shortestSide, greaterThanOrEqualTo(44));
    final icon = tester.widget<Icon>(find.byIcon(AppChatIcon.pending.icon));
    expect(icon.size, AppChatIcon.pending.size);
    expect(panel, findsNothing);
    await tester.tap(open);
    await tester.pumpAndSettle();
  }

  testWidgets(
      'browse and collapse preserve drafts without granting permissions',
      (tester) async {
    await mount(tester);
    expect(find.text('1 / 3'), findsOneWidget);
    expect(find.text('什么时候出发？'), findsNothing);
    expect(find.text(_approval.prompt), findsNothing);
    await tester.tap(find.text('安静的街巷'));
    await tester.pumpAndSettle();
    await tester.drag(panel, const Offset(-210, 0));
    await tester.pumpAndSettle();
    expect(find.text('2 / 3'), findsOneWidget);
    await tester.enterText(find.byType(TextField), '午后');
    await tester.pump();
    await tester.tap(find.byTooltip('查看下一项'));
    await tester.pumpAndSettle();
    expect(find.text('3 / 3'), findsOneWidget);
    expect(find.text(_approval.prompt), findsOneWidget);
    expect(find.textContaining('始终允许'), findsNothing);
    expect(find.text('午后'), findsNothing);
    await tester.drag(find.text('3 / 3'), const Offset(0, 85));
    await tester.pumpAndSettle();
    expect(panel, findsNothing);
    expect(container.read(pendingDecisionHeightProvider), 0);
    await tester.tap(open);
    await tester.pumpAndSettle();
    expect(find.text('3 / 3'), findsOneWidget);
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowLeft);
    await tester.pumpAndSettle();
    expect(find.text('午后'), findsOneWidget);
    expect(recorder.actions, isEmpty);
    await tester.tap(find.text('提交并继续'));
    await tester.pumpAndSettle();
    expect(recorder.actions, ['answer']);
    expect(recorder.answers.single['answers'], [
      {
        'id': 'street',
        'selected': ['安静的街巷']
      },
      {'id': 'time', 'selected': <String>[], 'custom': '午后'},
    ]);
    container
        .read(chatBackendPendingInteractionsForSessionProvider(1).notifier)
        .state = const [_approval];
    await tester.pumpAndSettle();
    expect(find.text('仅本次允许'), findsOneWidget);
    await tester.tap(find.text('仅本次允许'));
    await tester.pumpAndSettle();
    expect(recorder.actions, ['answer', 'allow-once']);
    container
        .read(chatBackendPendingInteractionsForSessionProvider(1).notifier)
        .state = const [];
    await tester.pumpAndSettle();
    expect(panel, findsNothing);
    expect(open, findsNothing);
  });

  testWidgets(
      'narrow large text and reduced motion preserve keyboard navigation',
      (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(320, 540);
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.view.resetPhysicalSize);
    await mount(tester, reduce: true);
    expect(tester.getSize(panel).width, 300);
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
    await tester.pumpAndSettle();
    expect(find.text('2 / 3'), findsOneWidget);
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
    await tester.pumpAndSettle();
    expect(find.text('3 / 3'), findsOneWidget);
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pumpAndSettle();
    expect(panel, findsNothing);
    expect(recorder.actions, isEmpty);
  });

  testWidgets(
      'switching conversations closes the panel and keeps drafts isolated',
      (tester) async {
    await mount(tester);
    await tester.tap(find.text('安静的街巷'));
    await tester.pump();
    await tester.tap(find.text('下一题'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField), '早晨');
    await tester.pump();
    container.read(currentGroupProvider.notifier).state =
        ChatGroup(id: 2, title: '无关会话');
    await tester.pumpAndSettle();
    expect(panel, findsNothing);
    expect(open, findsNothing);
    container.read(currentGroupProvider.notifier).state =
        ChatGroup(id: 1, backendId: 'dsh', title: '路线');
    await tester.pumpAndSettle();
    expect(panel, findsNothing);
    await tester.tap(open);
    await tester.pumpAndSettle();
    expect(find.text('早晨'), findsOneWidget);
    expect(recorder.actions, isEmpty);
  });
}
