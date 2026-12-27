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
      await conversation.submit();
      expect(conversation.pendingText, '暂时的识别');
      expect(conversation.canSubmit, isFalse);
      expect(conversation.notice, contains('核对'));
      expect(opened, 1);
      expect(audio.disposeCallCount, 1);
      expect(sent, isEmpty);
    });

    test('a long thinking pause keeps confirmed words without sending',
        () async {
      initialize();
      await conversation.start();
      speech.emitFinal('我想一下');
      await Future<void>.delayed(const Duration(milliseconds: 1350));
      expect(conversation.phase, VoiceConversationPhase.listening);
      expect(sent, isEmpty);
      await conversation.pause();
      expect(conversation.pendingText, '我想一下');
      expect(conversation.canSubmit, isTrue);
      await conversation.start();
      speech.emitFinal('再继续');
      await Future<void>.delayed(Duration.zero);
      expect(conversation.pendingText, '我想一下再继续');
      await conversation.pause();
      expect(sent, isEmpty);
    });

    test('submit waits for the last sentence and ignores a second tap',
        () async {
      initialize();
      await conversation.start();
      speech.emitFinal('前面。');
      speech.emitPartial('还');
      await Future<void>.delayed(Duration.zero);
      speech.finishing = Completer<void>();
      final submitted = conversation.submit();
      await conversation.submit();
      await Future<void>.delayed(Duration.zero);
      expect(conversation.phase, VoiceConversationPhase.finalizing);
      expect(sent, isEmpty);
      speech.emitFinal('还有尾音。');
      speech.finishing!.complete();
      await engine.nextPlayback.future.timeout(const Duration(seconds: 3));
      expect(sent, ['前面。还有尾音。']);
      expect(conversation.pendingText, isEmpty);
      await conversation.pause();
      await submitted;
    });

    test(
        'pause while submit flushes retains the corrected words and sends nothing',
        () async {
      initialize();
      await conversation.start();
      speech.emitPartial('明');
      await Future<void>.delayed(Duration.zero);
      speech.finishing = Completer<void>();
      final submitted = conversation.submit();
      final paused = conversation.pause();
      speech.emitFinal('明天');
      speech.finishing!.complete();
      await Future.wait([submitted, paused]);
      expect(sent, isEmpty);
      expect(conversation.pendingText, '明天');
      expect(conversation.phase, VoiceConversationPhase.ready);
      expect(audio.disposeCallCount, 1);
    });

    test('a failed send restores the transcript without retrying', () async {
      initialize();
      await conversation.start();
      speech.emitFinal('稍后再发');
      await Future<void>.delayed(Duration.zero);
      pending = Completer<String?>();
      final submitted = conversation.submit();
      await Future<void>.delayed(const Duration(milliseconds: 20));
      pending!.completeError(StateError('busy'));
      await submitted;
      expect(sent, ['稍后再发']);
      expect(conversation.pendingText, '稍后再发');
      expect(conversation.phase, VoiceConversationPhase.ready);
      expect(engine.spoken, isEmpty);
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
      final first = conversation.submit();
      await engine.nextPlayback.future.timeout(const Duration(seconds: 3));
      expect(sent, ['第一句第二句']);
      expect(conversation.phase, VoiceConversationPhase.speaking);
      expect(engine.spoken, ['完成 来源']);
      expect(opened, 1);
      engine.current.complete();
      await first;
      expect(opened, 2);
      expect(conversation.phase, VoiceConversationPhase.listening);
      engine.nextPlayback = Completer<void>();
      speech.emitFinal('再来一次');
      await Future<void>.delayed(Duration.zero);
      final second = conversation.submit();
      await engine.nextPlayback.future.timeout(const Duration(seconds: 3));
      expect(conversation.phase, VoiceConversationPhase.speaking);
      await conversation.interrupt();
      await second;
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
      final submitted = conversation.submit();
      await Future<void>.delayed(const Duration(milliseconds: 45));
      expect(conversation.phase, VoiceConversationPhase.waiting);
      await conversation.pause();
      pending!.complete('late');
      await submitted;
      expect(cancelled, 1);
      expect(engine.spoken, isEmpty);
      expect(opened, 1);
      expect(conversation.phase, VoiceConversationPhase.ready);
    });

    test('recognition failure pauses, preserving unsubmitted text', () async {
      initialize();
      await conversation.start();
      speech.emitFinal('不要自动发出去');
      await Future<void>.delayed(Duration.zero);
      speech._errorController.add(StateError('offline'));
      await Future<void>.delayed(const Duration(milliseconds: 45));
      expect(sent, isEmpty);
      expect(conversation.phase, VoiceConversationPhase.ready);
      expect(audio.stopCallCount, 1);
      expect(conversation.pendingText, '不要自动发出去');
      expect(conversation.canSubmit, isFalse);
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

    test('empty dictation distinguishes missing audio from no recognition',
        () async {
      final speech = _FakeSpeechToTextService();
      final audio = _FakeAudioCaptureService(permissionGranted: true);
      final editor = TextEditingController(text: '保留我的草稿');
      final controller = _dictation(speech, audio, editor);

      for (final peak in [1024, 0]) {
        await controller.pressStart();
        audio.emitFrame(Uint8List.fromList([0, peak >> 8]));
        await Future<void>.delayed(Duration.zero);
        await controller.releaseStop();
        expect(controller.state.errorMessage,
            peak > 0 ? 'speech_no_match' : 'speech_no_audio');
        expect(editor.text, '保留我的草稿');
        expect(controller.state.isSessionActive, isFalse);
      }
    });

    test('failed recognition connection never opens the microphone', () async {
      final speech = _FakeSpeechToTextService()..connecting = Completer<void>();
      final audio = _FakeAudioCaptureService(permissionGranted: true);
      final editor = TextEditingController(text: '草稿');
      final controller = _dictation(speech, audio, editor);
      final starting = controller.pressStart();
      await Future<void>.delayed(Duration.zero);
      speech.connecting!.completeError(TimeoutException('connect'));
      await starting;
      expect(controller.state.errorMessage, 'speech_connection_failed');
      expect(audio.startCallCount, 0);
      expect(editor.text, '草稿');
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

    test('keeps unconfirmed words editable without marking them as final',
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

      expect(textController.text, '会前 提醒大家');
      expect(controller.state.draftText, isEmpty);
      expect(controller.state.committedText, isEmpty);
      expect(controller.state.errorMessage, 'speech_input_incomplete');
      textController.text = '手动修改';
      speech.emitFinal('上一轮的迟到结果');
      await Future<void>.delayed(Duration.zero);
      expect(controller.state.phase, SpeechInputPhase.idle);
      expect(textController.text, '手动修改');

      await controller.pressStart();
      speech.emitFinal('再说一句');
      await controller.releaseStop();
      expect(textController.text, '手动修改再说一句');
      expect(controller.state.errorMessage, isNull);
      expect(speech.finishCallCount, 2);
    });

    test('stop before permission or connection completes cannot start capture',
        () async {
      final permission = Completer<bool>();
      final audio = _FakeAudioCaptureService(permissionGranted: true)
        ..permission = permission;
      final speech = _FakeSpeechToTextService();
      final text = TextEditingController(text: '修订正文')
        ..selection = const TextSelection(baseOffset: 4, extentOffset: 2);
      final controller = _dictation(speech, audio, text);
      final starting = controller.pressStart();
      await controller.releaseStop();
      permission.complete(true);
      await starting;
      expect(speech.startCallCount, 0);
      expect(audio.startCallCount, 0);
      expect(
          text.selection, const TextSelection(baseOffset: 4, extentOffset: 2));

      final gate = speech.connecting = Completer<void>();
      final next = controller.pressStart();
      await Future<void>.delayed(Duration.zero);
      expect(controller.state.phase, SpeechInputPhase.connecting);
      final stopping = controller.releaseStop();
      await controller.releaseStop();
      gate.complete();
      await Future.wait([next, stopping]);
      expect(speech.finishCallCount, 1);
      expect(audio.startCallCount, 0);
      expect(controller.state.phase, SpeechInputPhase.idle);
    });

    test('stop drains a delayed final once without reopening listening',
        () async {
      final speech = _FakeSpeechToTextService();
      final audio = _FakeAudioCaptureService(permissionGranted: true);
      final text = TextEditingController(text: '替换旧字之后')
        ..selection = const TextSelection(baseOffset: 4, extentOffset: 2);
      final controller = _dictation(speech, audio, text);
      final gate = speech.finishing = Completer<void>();
      await controller.pressStart();
      await controller.pressStart();
      speech.emitPartial('暂时');
      final stop = controller.releaseStop();
      await Future<void>.delayed(Duration.zero);
      speech.emitFinal('完成');
      await Future<void>.delayed(Duration.zero);
      expect(controller.state.phase, SpeechInputPhase.finalizing);
      await controller.releaseStop();
      gate.complete();
      await stop;
      expect(text.text, '替换完成之后');
      expect(text.selection.baseOffset, 4);
      expect(controller.state.committedText, '完成');
      expect(audio.startCallCount, 1);
      expect(speech.finishCallCount, 1);

      await controller.pressStart();
      speech.emitPartial('备注');
      await Future<void>.delayed(Duration.zero);
      text.text = '手动改写';
      speech.emitFinal('迟到的备注');
      await controller.releaseStop();
      expect(text.text, '手动改写');
    });

    test('disconnect after a confirmed segment keeps the provisional tail',
        () async {
      final speech = _FakeSpeechToTextService();
      final audio = _FakeAudioCaptureService(permissionGranted: true);
      final text = TextEditingController(text: '已输入');
      final controller = _dictation(speech, audio, text);
      await controller.pressStart();
      speech.emitFinal('第一句');
      await Future<void>.delayed(Duration.zero);
      speech.emitPartial('第二句');
      await Future<void>.delayed(Duration.zero);
      speech._errorController.add(StateError('offline'));
      await Future<void>.delayed(Duration.zero);
      await Future<void>.delayed(Duration.zero);
      expect(text.text, '已输入第一句第二句');
      expect(controller.state.committedText, '第一句');
      expect(controller.state.phase, SpeechInputPhase.error);
      expect(audio.stopCallCount, 1);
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

VoiceInputController _dictation(_FakeSpeechToTextService speech,
    _FakeAudioCaptureService audio, TextEditingController text) {
  final controller = VoiceInputController(
    textController: text,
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
  addTearDown(controller.close);
  return controller;
}

class _FakeSpeechToTextService implements SpeechToTextService {
  Completer<void>? connecting;
  Completer<void>? finishing;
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
    await finishing?.future;
  }

  @override
  Future<void> sendAudioFrame(Uint8List frame) async {
    sendFrameCount += 1;
  }

  @override
  Future<void> startSession() async {
    startCallCount += 1;
    await connecting?.future;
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
  var nextPlayback = Completer<void>();

  @override
  Future<void> speak(String text) {
    spoken.add(text);
    current = Completer<void>();
    if (!nextPlayback.isCompleted) nextPlayback.complete();
    return current.future;
  }

  @override
  Future<void> stop() async {
    stopped++;
  }
}
