import 'dart:async';
import 'dart:typed_data';

import 'package:ai_chat/controllers/voice_input_controller.dart';
import 'package:ai_chat/controllers/voice_conversation_controller.dart';
import 'package:ai_chat/services/speech/speech_output.dart';
import 'package:ai_chat/models/speech/speech_input_config.dart';
import 'package:ai_chat/models/speech/speech_input_state.dart';
import 'package:ai_chat/services/audio/audio_capture_service.dart';
import 'package:ai_chat/services/speech/speech_to_text_service.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  group('continuous voice', () {
    late _FakeSpeechToTextService speech;
    late _FakeAudioCaptureService audio;
    late _Engine engine;
    late SpeechOutput output;
    late VoiceConversationController conversation;
    late List<String> sent;
    late int opened;
    late int cancelled;
    Completer<String?>? pending;

    void initialize({Duration limit = const Duration(seconds: 40)}) {
      engine = _Engine();
      output = SpeechOutput(engine);
      opened = 0;
      cancelled = 0;
      pending = null;
      sent = [];
      conversation = VoiceConversationController(
        endOfSpeech: const Duration(milliseconds: 20),
        listenLimit: limit,
        capture: () {
          opened++;
          speech = _FakeSpeechToTextService();
          audio = _FakeAudioCaptureService(permissionGranted: true);
          return VoiceInputController(
            textController: TextEditingController(),
            speechInputConfig: const SpeechInputConfig(
              enabled: true,
              provider: 'aliyun',
              endpoint: 'wss://speech.example/ws',
              apiKey: 'test',
              sampleRate: 16000,
              languageHints: ['zh'],
            ),
            speechToTextService: speech,
            audioCaptureService: audio,
          );
        },
        send: (text) async {
          expect(audio.disposeCallCount, 1);
          sent.add(text);
          if (pending != null) return pending!.future;
          return '**完成** [来源](https://example.com)';
        },
        cancelTurn: () => cancelled++,
        output: output,
      );
    }

    tearDown(() {
      conversation.dispose();
      output.dispose();
    });

    test('requires explicit start and never submits provisional speech',
        () async {
      initialize();
      expect(opened, 0);
      await conversation.start();
      speech.emitPartial('暂时的识别');
      await Future<void>.delayed(Duration.zero);
      await Future<void>.delayed(const Duration(milliseconds: 45));
      expect(sent, isEmpty);
      await conversation.pause();
      await Future<void>.delayed(Duration.zero);
      expect(opened, 1);
      expect(audio.disposeCallCount, 1);
      expect(sent, isEmpty);
    });

    test('reopens only after playback and allows a tap to interrupt it',
        () async {
      initialize();
      await conversation.start();
      speech.emitFinal('第一句');
      await Future<void>.delayed(Duration.zero);

      speech.emitPartial('第二');
      await Future<void>.delayed(Duration.zero);
      await Future<void>.delayed(const Duration(milliseconds: 45));
      expect(sent, isEmpty);
      speech.emitFinal('第二句');
      await Future<void>.delayed(Duration.zero);
      await Future<void>.delayed(const Duration(milliseconds: 45));
      expect(sent, ['第一句第二句']);
      expect(conversation.phase, VoiceConversationPhase.speaking);
      expect(engine.spoken, ['完成 来源']);
      expect(opened, 1);
      engine.current.complete();
      await Future<void>.delayed(Duration.zero);
      expect(opened, 2);
      expect(conversation.phase, VoiceConversationPhase.listening);
      speech.emitFinal('再来一次');
      await Future<void>.delayed(Duration.zero);
      await Future<void>.delayed(const Duration(milliseconds: 45));
      expect(conversation.phase, VoiceConversationPhase.speaking);
      await conversation.interrupt();
      expect(opened, 3);
      expect(engine.stopped, 1);
      engine.current.complete();
      await Future<void>.delayed(Duration.zero);
      expect(opened, 3);
      await conversation.pause();
    });

    test(
        'leaving while generating cancels only the owner and drops the late answer',
        () async {
      initialize();
      pending = Completer<String?>();
      await conversation.start();
      speech.emitFinal('晚餐建议');
      await Future<void>.delayed(Duration.zero);
      await Future<void>.delayed(const Duration(milliseconds: 45));
      expect(conversation.phase, VoiceConversationPhase.waiting);
      await conversation.pause();
      pending!.complete('late');
      await Future<void>.delayed(Duration.zero);
      expect(cancelled, 1);
      expect(engine.spoken, isEmpty);
      expect(opened, 1);
      expect(conversation.phase, VoiceConversationPhase.ready);
    });

    test('a silent microphone times out and needs an explicit restart',
        () async {
      initialize(limit: const Duration(milliseconds: 20));
      await conversation.start();
      await Future<void>.delayed(const Duration(milliseconds: 45));
      expect(conversation.phase, VoiceConversationPhase.ready);
      expect(audio.disposeCallCount, 1);
      expect(sent, isEmpty);
    });

    test('only one answer owns playback, late stops and old chunks are ignored',
        () async {
      initialize();
      final first = Object();
      final second = Object();
      final older = output.play(first, '长' * 2000);
      await Future<void>.delayed(Duration.zero);
      expect(engine.spoken.single.length, 1500);
      final newer = output.play(second, '新答复');
      await Future<void>.delayed(Duration.zero);
      expect(await older, isFalse);
      await output.stop(owner: first);
      expect(output.isSpeaking(second), isTrue);
      expect(engine.spoken.last, '新答复');
      engine.current.complete();
      expect(await newer, isTrue);
    });
  });

  group('VoiceInputController', () {
    test('returns configuration error when speech input is unavailable',
        () async {
      final controller = VoiceInputController(
        textController: TextEditingController(text: '已输入'),
        speechInputConfig: null,
        speechToTextService: _FakeSpeechToTextService(),
        audioCaptureService: _FakeAudioCaptureService(permissionGranted: true),
      );

      await controller.pressStart();

      expect(controller.state.phase, SpeechInputPhase.error);
      expect(controller.state.errorMessage, 'speech_input_unavailable');
      expect(controller.textController.text, '已输入');
    });

    test('returns permission error when microphone access is denied', () async {
      final controller = VoiceInputController(
        textController: TextEditingController(),
        speechInputConfig: const SpeechInputConfig(
          enabled: true,
          provider: 'aliyun',
          endpoint: 'wss://speech.example/ws',
          apiKey: 'speech-key',
          sampleRate: 16000,
          languageHints: ['zh', 'en'],
        ),
        speechToTextService: _FakeSpeechToTextService(),
        audioCaptureService: _FakeAudioCaptureService(permissionGranted: false),
      );

      await controller.pressStart();

      expect(controller.state.phase, SpeechInputPhase.error);
      expect(controller.state.errorMessage, 'microphone_permission_denied');
      expect(controller.state.hasPermission, isFalse);
    });

    test(
        'updates active text field at cursor from partial results and keeps final transcript',
        () async {
      final speech = _FakeSpeechToTextService();
      final audio = _FakeAudioCaptureService(permissionGranted: true);
      final textController = TextEditingController(text: '帮我记一下 今天');
      textController.selection = const TextSelection.collapsed(offset: 5);
      final controller = VoiceInputController(
        textController: textController,
        speechInputConfig: const SpeechInputConfig(
          enabled: true,
          provider: 'aliyun',
          endpoint: 'wss://speech.example/ws',
          apiKey: 'speech-key',
          sampleRate: 16000,
          languageHints: ['zh', 'en'],
        ),
        speechToTextService: speech,
        audioCaptureService: audio,
      );

      await controller.pressStart();
      expect(controller.state.phase, SpeechInputPhase.listening);

      audio.emitFrame(Uint8List.fromList(const [1, 2, 3]));
      speech.emitPartial('明天上午');
      await Future<void>.delayed(Duration.zero);

      expect(controller.state.draftText, '明天上午');
      expect(textController.text, '帮我记一下明天上午 今天');
      expect(textController.selection.baseOffset, 9);

      speech.emitFinal('明天上午十点开会');
      await controller.releaseStop();
      await Future<void>.delayed(Duration.zero);

      expect(controller.state.phase, SpeechInputPhase.idle);
      expect(controller.state.draftText, isEmpty);
      expect(textController.text, '帮我记一下明天上午十点开会 今天');
      expect(speech.finishCallCount, 1);
      expect(audio.stopCallCount, 1);
    });

    test('keeps earlier finalized speech when later partials arrive', () async {
      final speech = _FakeSpeechToTextService();
      final audio = _FakeAudioCaptureService(permissionGranted: true);
      final textController = TextEditingController(text: '帮我记一下 今天');
      textController.selection = const TextSelection.collapsed(offset: 5);
      final controller = VoiceInputController(
        textController: textController,
        speechInputConfig: const SpeechInputConfig(
          enabled: true,
          provider: 'aliyun',
          endpoint: 'wss://speech.example/ws',
          apiKey: 'speech-key',
          sampleRate: 16000,
          languageHints: ['zh', 'en'],
        ),
        speechToTextService: speech,
        audioCaptureService: audio,
      );

      await controller.pressStart();

      speech.emitPartial('明天上午十点');
      await Future<void>.delayed(Duration.zero);
      expect(controller.state.draftText, '明天上午十点');

      speech.emitFinal('明天上午十点开会');
      await Future<void>.delayed(Duration.zero);
      expect(controller.state.draftText, '明天上午十点开会');

      speech.emitPartial('然后提醒我带电脑');
      await Future<void>.delayed(Duration.zero);
      expect(
        controller.state.draftText,
        '明天上午十点开会然后提醒我带电脑',
      );

      speech.emitFinal('然后提醒我带电脑');
      await controller.releaseStop();
      await Future<void>.delayed(Duration.zero);

      expect(
        textController.text,
        '帮我记一下明天上午十点开会然后提醒我带电脑 今天',
      );
    });

    test('restores original text when released without final transcript',
        () async {
      final speech = _FakeSpeechToTextService();
      final audio = _FakeAudioCaptureService(permissionGranted: true);
      final textController = TextEditingController(text: '会前 ');
      textController.selection = const TextSelection.collapsed(offset: 3);
      final controller = VoiceInputController(
        textController: textController,
        speechInputConfig: const SpeechInputConfig(
          enabled: true,
          provider: 'aliyun',
          endpoint: 'wss://speech.example/ws',
          apiKey: 'speech-key',
          sampleRate: 16000,
          languageHints: ['zh', 'en'],
        ),
        speechToTextService: speech,
        audioCaptureService: audio,
      );

      await controller.pressStart();
      speech.emitPartial('提醒大家');
      await Future<void>.delayed(Duration.zero);
      expect(textController.text, '会前 提醒大家');

      await controller.releaseStop();
      await Future<void>.delayed(Duration.zero);

      expect(textController.text, '会前 ');
      expect(controller.state.draftText, isEmpty);
    });

    test('closing while permission is pending never opens the microphone',
        () async {
      final permission = Completer<bool>();
      final audio = _FakeAudioCaptureService(permissionGranted: true)
        ..permission = permission;
      final speech = _FakeSpeechToTextService();
      final controller = VoiceInputController(
        textController: TextEditingController(),
        speechInputConfig: const SpeechInputConfig(
          enabled: true,
          provider: 'aliyun',
          endpoint: 'wss://speech.example/ws',
          apiKey: 'test',
          sampleRate: 16000,
          languageHints: ['zh', 'en'],
        ),
        speechToTextService: speech,
        audioCaptureService: audio,
      );
      final starting = controller.pressStart();
      controller.dispose();
      await controller.close();
      permission.complete(true);
      await starting;
      expect(speech.startCallCount, 0);
      expect(audio.startCallCount, 0);
    });

    test('close disposes speech and audio resources once', () async {
      final speech = _FakeSpeechToTextService();
      final audio = _FakeAudioCaptureService(permissionGranted: true);
      final controller = VoiceInputController(
        textController: TextEditingController(),
        speechInputConfig: const SpeechInputConfig(
          enabled: true,
          provider: 'aliyun',
          endpoint: 'wss://speech.example/ws',
          apiKey: 'speech-key',
          sampleRate: 16000,
          languageHints: ['zh', 'en'],
        ),
        speechToTextService: speech,
        audioCaptureService: audio,
      );

      controller.dispose();
      await controller.close();
      await controller.close();

      expect(speech.closeCallCount, 1);
      expect(audio.disposeCallCount, 1);
    });
  });
}

class _FakeSpeechToTextService implements SpeechToTextService {
  final StreamController<String> _partialController =
      StreamController<String>.broadcast();
  final StreamController<String> _finalController =
      StreamController<String>.broadcast();
  final StreamController<Object> _errorController =
      StreamController<Object>.broadcast();

  int startCallCount = 0;
  int sendFrameCount = 0;
  int finishCallCount = 0;
  int closeCallCount = 0;

  @override
  Stream<Object> get errors => _errorController.stream;

  @override
  Stream<String> get finalResults => _finalController.stream;

  @override
  Stream<String> get partialResults => _partialController.stream;

  @override
  Future<void> close() async {
    closeCallCount += 1;
    await _partialController.close();
    await _finalController.close();
    await _errorController.close();
  }

  void emitFinal(String text) {
    _finalController.add(text);
  }

  void emitPartial(String text) {
    _partialController.add(text);
  }

  @override
  Future<void> finishSession() async {
    finishCallCount += 1;
  }

  @override
  Future<void> sendAudioFrame(Uint8List frame) async {
    sendFrameCount += 1;
  }

  @override
  Future<void> startSession() async {
    startCallCount += 1;
  }
}

class _FakeAudioCaptureService implements AudioCaptureService {
  final bool permissionGranted;
  Completer<bool>? permission;
  final StreamController<Uint8List> _frameController =
      StreamController<Uint8List>.broadcast();

  int startCallCount = 0;
  int stopCallCount = 0;
  int disposeCallCount = 0;

  _FakeAudioCaptureService({
    required this.permissionGranted,
  });

  @override
  Stream<Uint8List> get audioFrames => _frameController.stream;

  @override
  Future<void> dispose() async {
    disposeCallCount += 1;
    await _frameController.close();
  }

  void emitFrame(Uint8List frame) {
    _frameController.add(frame);
  }

  @override
  Future<bool> requestPermission() =>
      permission?.future ?? Future.value(permissionGranted);

  @override
  Future<void> start({required int sampleRate}) async {
    startCallCount += 1;
  }

  @override
  Future<void> stop() async {
    stopCallCount += 1;
  }
}

class _Engine implements SpeechEngine {
  final spoken = <String>[];
  int stopped = 0;
  late Completer<void> current;

  @override
  Future<void> speak(String text) {
    spoken.add(text);
    current = Completer<void>();
    return current.future;
  }

  @override
  Future<void> stop() async {
    stopped++;
  }
}
