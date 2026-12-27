import 'dart:async';

import 'package:ai_chat/controllers/voice_input_controller.dart';
import 'package:ai_chat/models/speech/speech_input_config.dart';
import 'package:ai_chat/models/speech/speech_input_state.dart';
import 'package:ai_chat/providers/chat_ui_providers.dart';
import 'package:ai_chat/providers/speech_output_provider.dart';
import 'package:ai_chat/services/speech/speech_output.dart';
import 'package:ai_chat/theme/app_theme.dart';
import 'package:ai_chat/widgets/chat_blocks/read_answer_button.dart';
import 'package:ai_chat/widgets/voice_conversation_sheet.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  testWidgets('opening and dismissing the voice sheet never activates capture',
      (tester) async {
    var captures = 0;
    await tester.pumpWidget(ProviderScope(
      overrides: [
        conversationCaptureProvider.overrideWithValue((config) {
          captures++;
          throw StateError('capture is not authorized');
        }),
      ],
      child: MaterialApp(
        theme: AppTheme.light(),
        home: const Scaffold(
            body: Center(
          child: VoiceConversationButton(
              config: SpeechInputConfig(
            enabled: true,
            provider: 'aliyun',
            endpoint: 'wss://speech.example/ws',
            apiKey: 'test',
            sampleRate: 16000,
            languageHints: ['zh'],
          )),
        )),
      ),
    ));
    await tester.tap(find.byTooltip('连续语音对话'));
    await tester.pumpAndSettle();
    expect(find.text('麦克风已关闭'), findsOneWidget);
    expect(find.text('开始'), findsOneWidget);
    expect(captures, 0);
    await tester.tap(find.text('结束'));
    await tester.pumpAndSettle();
    expect(captures, 0);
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
