import 'dart:async';
import 'dart:typed_data';

import 'package:ai_chat/controllers/voice_input_controller.dart';
import 'package:ai_chat/models/speech/speech_input_config.dart';
import 'package:ai_chat/models/speech/speech_input_state.dart';
import 'package:ai_chat/models/chat_group.dart';
import 'package:ai_chat/models/chat_turn.dart';
import 'package:ai_chat/repositories/chat_turn_repository.dart';
import 'package:ai_chat/services/agent_run_manager.dart';
import 'package:ai_chat/providers/chat_providers.dart';
import 'package:ai_chat/services/audio/audio_capture_service.dart';
import 'package:ai_chat/services/speech/speech_to_text_service.dart';
import 'package:ai_chat/providers/speech_output_provider.dart';
import 'package:ai_chat/services/speech/speech_output.dart';
import 'package:ai_chat/theme/app_theme.dart';
import 'package:ai_chat/widgets/chat_blocks/read_answer_button.dart';
import 'package:ai_chat/widgets/voice_conversation_sheet.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  Future<_Capture> openBar(WidgetTester tester,
      {bool reduced = false, bool newChat = false}) async {
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    final capture = _Capture();
    final scope = ProviderContainer(overrides: [
      conversationCaptureProvider.overrideWithValue(capture.open),
      speechOutputProvider.overrideWith((ref) => SpeechOutput(capture.engine)),
      chatControllerProvider.overrideWithValue(_Chat(capture)),
      chatTurnRepositoryProvider.overrideWithValue(_Turns()),
    ]);
    addTearDown(scope.dispose);
    scope.read(currentGroupProvider.notifier).state =
        ChatGroup(id: newChat ? null : 7, title: 'A');
    capture.scope = scope;
    var active = false;
    await tester.pumpWidget(UncontrolledProviderScope(
      container: scope,
      child: MaterialApp(
        theme: reduced ? AppTheme.dark() : AppTheme.light(),
        home: Scaffold(
          body: StatefulBuilder(
              builder: (context, setState) => MediaQuery(
                    data: MediaQuery.of(context).copyWith(
                      disableAnimations: reduced,
                      textScaler: TextScaler.linear(reduced ? 1.6 : 1),
                    ),
                    child: RepaintBoundary(
                        key: const ValueKey('voice-test-frame'),
                        child: SizedBox(
                            width: 320,
                            child: Column(children: [
                              const Expanded(child: Text('前一条回答')),
                              if (active)
                                VoiceConversationBar(
                                  config: const SpeechInputConfig.apple(),
                                  onExit: () => setState(() => active = false),
                                )
                              else
                                VoiceConversationButton(
                                    onPressed: () =>
                                        setState(() => active = true)),
                            ]))),
                  )),
        ),
      ),
    ));
    expect(capture.count, 0);
    await tester.tap(find.byTooltip('连续语音对话'));
    await tester.pump();
    await tester.pump();
    expect(capture.count, 1);
    expect(find.byType(BottomSheet), findsNothing);
    expect(find.text('前一条回答').hitTestable(), findsOneWidget);
    expect(find.byTooltip('完成并发送'), findsOneWidget);
    return capture;
  }

  Future<Uint8List> frame(WidgetTester tester) async {
    final box = tester.renderObject<RenderRepaintBoundary>(
        find.byKey(const ValueKey('voice-test-frame')));
    return (await tester.runAsync(() async {
      final image = await box.toImage();
      final bytes = await image.toByteData();
      image.dispose();
      return bytes!.buffer.asUint8List();
    }))!;
  }

  testWidgets('the listening meter keeps moving and settles on pause',
      (tester) async {
    await openBar(tester);
    await tester.pump(const Duration(milliseconds: 650));
    final first = await frame(tester);
    await tester.pump(const Duration(milliseconds: 340));
    final second = await frame(tester);
    await tester.pump(const Duration(milliseconds: 370));
    expect(first, isNot(orderedEquals(second)));
    expect(second, isNot(orderedEquals(await frame(tester))));
    await tester.tap(find.byTooltip('暂停语音对话'));
    await _flush(tester);
    await tester.pumpAndSettle();
    final paused = await frame(tester);
    await tester.pump(const Duration(seconds: 1));
    expect(await frame(tester), orderedEquals(paused));
    await tester.tap(find.byTooltip('退出语音对话'));
    await _flush(tester);
  });

  testWidgets('inline voice pauses without submitting and returns text on exit',
      (tester) async {
    final capture = await openBar(tester);
    final long = '先说这么多，' * 50;
    capture.speech.finals.add(long);
    await tester.pump();
    await tester.pump(const Duration(seconds: 3));
    final caption = find.byKey(const ValueKey('voice-conversation-caption'));
    expect(find.text(long), findsOneWidget);
    expect(tester.getSize(caption).height, lessThanOrEqualTo(116));
    final scroll = tester.state<ScrollableState>(
        find.descendant(of: caption, matching: find.byType(Scrollable)));
    expect(scroll.position.maxScrollExtent, greaterThan(0));
    await tester.drag(caption, const Offset(0, 60));
    await tester.pump();
    expect(scroll.position.pixels, greaterThan(0));
    await tester.tap(find.byTooltip('暂停语音对话'));
    await _flush(tester);
    expect(find.text('已暂停'), findsOneWidget);
    expect(find.text(long), findsOneWidget);
    await tester.tap(find.byTooltip('继续收音'));
    await tester.pump();
    expect(capture.count, 2);
    capture.speech.partials.add('保留尚未确认的尾句');
    await tester.pump();
    await tester.tap(find.byTooltip('退出语音对话'));
    await _flush(tester);
    expect(find.byTooltip('连续语音对话'), findsOneWidget);
    final draft = capture.scope.read(activeComposerDraftProvider);
    expect(draft.text.text, '$long保留尚未确认的尾句');
    expect(draft.document.exportPlainText(), draft.text.text);
  });

  testWidgets(
      'backgrounding pauses and another chat never gets the original draft',
      (tester) async {
    final capture = await openBar(tester, reduced: true);
    await tester.pumpAndSettle();
    final still = await frame(tester);
    await tester.pump(const Duration(seconds: 1));
    expect(await frame(tester), orderedEquals(still));
    expect(find.text('正在聆听'), findsOneWidget);
    capture.speech.finals.add('只属于会话 A');
    await tester.pump();
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    await _flush(tester);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pump();
    expect(find.text('已暂停'), findsOneWidget);
    expect(capture.count, 1);
    final active = capture.scope.read(currentGroupProvider.notifier);
    final a = active.state;
    active.state = ChatGroup(id: 8, title: 'B');
    await _flush(tester);
    expect(find.byType(VoiceConversationBar), findsNothing);
    expect(capture.scope.read(textControllerProvider).text, isEmpty);
    active.state = a;
    expect(capture.scope.read(textControllerProvider).text, '只属于会话 A');
    expect(capture.count, 1);
  });

  testWidgets('switching chats while listening saves even an unconfirmed tail',
      (tester) async {
    final capture = await openBar(tester);
    capture.speech.partials.add('尚未说完');
    await tester.pump();
    final first = capture.scope.read(activeComposerDraftProvider);
    capture.scope.read(currentGroupProvider.notifier).state =
        ChatGroup(id: 9, title: 'C');
    await _flush(tester);
    expect(first.text.text, '尚未说完');
    expect(capture.scope.read(textControllerProvider).text, isEmpty);
    expect(find.byType(VoiceConversationBar), findsNothing);
  });

  testWidgets(
      'manual send uses the newly persisted conversation and allows interruption',
      (tester) async {
    final capture = await openBar(tester, newChat: true);
    capture.speech.finals.add('周末去哪？');
    await tester.pump();
    expect(capture.sent, isEmpty);
    await tester.tap(find.byTooltip('完成并发送'));
    await _flush(tester);
    expect(capture.sent, ['周末去哪？']);
    expect(capture.engine.text, '去公园。');
    expect(find.text('正在朗读'), findsOneWidget);
    await tester.tap(find.byTooltip('打断并说话'));
    await tester.pump();
    expect(capture.engine.stops, 1);
    expect(capture.count, 2);
    await tester.tap(find.byTooltip('退出语音对话'));
    await _flush(tester);
    expect(capture.scope.read(textControllerProvider).text, isEmpty);
  });

  testWidgets('a provisional tail goes to the editable draft for review',
      (tester) async {
    final capture = await openBar(tester);
    capture.speech.finals.add('原话。');
    capture.speech.partials.add('还要说');
    await tester.pump();
    await tester.tap(find.byTooltip('完成并发送'));
    await _flush(tester);
    expect(capture.sent, isEmpty);
    expect(find.byTooltip('完成并发送'), findsNothing);
    await tester.tap(find.byTooltip('核对草稿'));
    await _flush(tester);
    expect(capture.scope.read(textControllerProvider).text, '原话。还要说');
  });

  testWidgets('reading an answer cannot take over an active microphone',
      (tester) async {
    final engine = _FakeEngine();
    await tester.pumpWidget(ProviderScope(
      overrides: [
        speechOutputProvider.overrideWith((ref) => SpeechOutput(engine)),
        voiceInputControllerProvider.overrideWithValue(_ListeningInput()),
      ],
      child: MaterialApp(
        theme: AppTheme.light(),
        home: Scaffold(body: ReadAnswerButton(text: () => '回答')),
      ),
    ));
    await tester.tap(find.byTooltip('朗读回答'));
    await tester.pump();
    expect(find.text('请先停止听写，再朗读回答。'), findsOneWidget);
    expect(engine.text, isNull);
  });

  testWidgets('read button starts and stops the readable answer on demand',
      (tester) async {
    final engine = _FakeEngine();
    await tester.pumpWidget(ProviderScope(
      overrides: [
        speechOutputProvider.overrideWith((ref) => SpeechOutput(engine)),
      ],
      child: MaterialApp(
        theme: AppTheme.dark(),
        home: Scaffold(
            body: ReadAnswerButton(
                text: () =>
                    '**回答** [来源](https://example.com)\n\n```\nraw code\n```')),
      ),
    ));
    expect(engine.text, isNull);
    await tester.tap(find.byTooltip('朗读回答'));
    await tester.pumpAndSettle();
    expect(engine.text, '回答 来源');
    await tester.tap(find.byTooltip('停止朗读'));
    await tester.pumpAndSettle();
    expect(engine.stops, 1);
    expect(find.byTooltip('朗读回答'), findsOneWidget);
  });
}

class _ListeningInput extends Fake implements VoiceInputController {
  @override
  SpeechInputState get state =>
      const SpeechInputState(phase: SpeechInputPhase.listening);
}

class _FakeEngine implements SpeechEngine {
  String? text;
  int stops = 0;

  @override
  Future<void> speak(String text) {
    this.text = text;
    return Completer<void>().future;
  }

  @override
  Future<void> stop() async {
    stops++;
  }
}

// Let stream cancellation complete outside the widget test clock.
Future<void> _flush(WidgetTester tester) async {
  for (var i = 0; i < 4; i++) {
    await tester.runAsync(() => Future<void>.delayed(Duration.zero));
    await tester.pump(const Duration(milliseconds: 100));
  }
}

class _Chat extends Fake implements ChatController {
  _Chat(this.capture);
  final _Capture capture;

  @override
  Future<void> sendMessage(String text) async {
    capture.sent.add(text);
    final scope = capture.scope;
    final group = scope.read(currentGroupProvider.notifier);
    group.state = group.state!.copyWith(id: 7);
    final run = scope.read(agentRunManagerProvider).start(
        groupId: 7,
        execute: (run) async {
          run.bindTurn(12);
          return AgentRunOutcome.completed;
        })!;
    final send = scope.read(selectedChatSendNotifierProvider);
    send.setPhase(ChatSendPhase.queued);
    await run.done;
    send.setPhase(ChatSendPhase.idle);
  }
}

class _Turns extends Fake implements ChatTurnRepository {
  @override
  Future<ChatTurn?> getTurn(int id) async => ChatTurn(
      id: id,
      groupId: 7,
      status: ChatTurnStatus.completed,
      userInput: '周末去哪？',
      finalResponseText: '去公园。');
}

class _Capture {
  final sent = <String>[];
  final engine = _FakeEngine();
  late ProviderContainer scope;
  late _Speech speech;
  int count = 0;

  VoiceInputController open(SpeechInputConfig config) {
    count++;
    return VoiceInputController(
      textController: TextEditingController(),
      speechInputConfig: config,
      speechToTextService: speech = _Speech(),
      audioCaptureService: _Audio(),
    );
  }
}

class _Speech extends Fake implements SpeechToTextService {
  final partials = StreamController<String>.broadcast();
  final finals = StreamController<String>.broadcast();

  @override
  Stream<String> get partialResults => partials.stream;

  @override
  Stream<String> get finalResults => finals.stream;

  @override
  Stream<Object> get errors => const Stream.empty();

  @override
  Future<void> startSession() async {}

  @override
  Future<void> finishSession() async {}

  @override
  Future<void> close() async {
    await partials.close();
    await finals.close();
  }
}

class _Audio extends Fake implements AudioCaptureService {
  @override
  Stream<Uint8List> get audioFrames => const Stream.empty();

  @override
  Future<bool> requestPermission() async => true;

  @override
  Future<void> start({required int sampleRate}) async {}

  @override
  Future<void> stop() async {}

  @override
  Future<void> dispose() async {}
}
