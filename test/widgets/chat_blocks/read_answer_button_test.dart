import 'dart:async';

import 'package:ai_chat/controllers/voice_input_controller.dart';
import 'package:ai_chat/models/chat_group.dart';
import 'package:ai_chat/models/speech/speech_input_state.dart';
import 'package:ai_chat/providers/chat_collection_providers.dart';
import 'package:ai_chat/providers/chat_ui_providers.dart';
import 'package:ai_chat/providers/speech_output_provider.dart';
import 'package:ai_chat/services/speech/speech_output.dart';
import 'package:ai_chat/theme/app_theme.dart';
import 'package:ai_chat/widgets/animations/action_mark.dart';
import 'package:ai_chat/widgets/chat_blocks/final_response_block.dart';
import 'package:ai_chat/widgets/chat_blocks/read_answer_button.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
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
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 270));
    expect(engine.text, '回答 来源');
    final mark = tester.widget<ActionMark>(find.byType(ActionMark));
    expect(mark.glyph, ActionGlyph.playback);
    expect(mark.running, isTrue);
    expect(tester.binding.hasScheduledFrame, isTrue);
    await tester.tap(find.byTooltip('停止朗读'));
    await tester.pumpAndSettle();
    expect(engine.stops, 1);
    expect(find.byType(ActionMark), findsNothing);
    expect(tester.binding.hasScheduledFrame, isFalse);
    expect(find.byTooltip('朗读回答'), findsOneWidget);
  });

  testWidgets('scrolling and history eviction keep playback until chat switch',
      (tester) async {
    final engine = _FakeEngine();
    final scope = ProviderContainer(overrides: [
      speechEngineProvider.overrideWithValue(engine),
    ]);
    addTearDown(scope.dispose);
    scope.read(currentGroupProvider.notifier).state =
        ChatGroup(id: 1, title: '原会话');
    final scroll = ScrollController();
    addTearDown(scroll.dispose);
    Future<void> show({required String row}) => tester.pumpWidget(
          UncontrolledProviderScope(
            container: scope,
            child: MaterialApp(
              theme: AppTheme.light(),
              home: Scaffold(
                body: ListView.builder(
                  controller: scroll,
                  cacheExtent: 0,
                  itemCount: 20,
                  itemBuilder: (context, index) => index == 0
                      ? FinalResponseBlock(
                          key: ValueKey(row),
                          title: '',
                          text: '回答',
                          markdownCacheKey: 'answer:$row')
                      : const SizedBox(height: 150),
                ),
              ),
            ),
          ),
        );
    await show(row: 'a');
    await tester.tap(find.byTooltip('朗读回答'));
    await tester.pump();
    expect(engine.text, '回答');
    scroll.jumpTo(1250);
    await tester.pump();
    expect(find.byTooltip('停止朗读').hitTestable(), findsNothing);
    expect(engine.stops, 0);
    scroll.jumpTo(0);
    await tester.pump();
    expect(find.byTooltip('停止朗读').hitTestable(), findsOneWidget);

    // Replacing a whole history window disposes kept-alive children too.
    await show(row: 'b');
    await tester.pump();
    expect(engine.stops, 0);
    expect(find.byTooltip('朗读回答'), findsOneWidget);
    await show(row: 'a');
    await tester.pump();
    expect(find.byTooltip('停止朗读'), findsOneWidget);
    scope.read(currentGroupProvider.notifier).state =
        ChatGroup(id: 2, title: '另一会话');
    await tester.pumpAndSettle();
    expect(engine.stops, 1);
    expect(find.byTooltip('朗读回答'), findsOneWidget);
    expect(find.byType(ActionMark), findsNothing);
  });

  testWidgets('leaving the answer stops playback', (tester) async {
    final engine = _FakeEngine();
    await tester.pumpWidget(ProviderScope(
      overrides: [
        speechOutputProvider.overrideWith((ref) => SpeechOutput(engine)),
      ],
      child: MaterialApp(
        theme: AppTheme.light(),
        home: Scaffold(body: ReadAnswerButton(text: () => '回答')),
      ),
    ));
    await tester.tap(find.byTooltip('朗读回答'));
    await tester.pump();
    expect(engine.text, '回答');
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pumpAndSettle();
    expect(engine.stops, 1);
    expect(tester.takeException(), isNull);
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
