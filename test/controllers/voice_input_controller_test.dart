import 'dart:async';
import 'dart:typed_data';

import 'package:ai_chat/controllers/voice_input_controller.dart';
import 'package:ai_chat/services/speech/speech_output.dart';
import 'package:ai_chat/models/speech/speech_input_config.dart';
import 'package:ai_chat/models/speech/speech_input_state.dart';
import 'package:ai_chat/services/audio/audio_capture_service.dart';
import 'package:ai_chat/services/speech/speech_to_text_service.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test('only one answer owns playback, late stops and old chunks are ignored',
      () async {
    final engine = _Engine();
    final output = SpeechOutput(engine);
    addTearDown(output.dispose);
    final first = Object();
    final second = Object();
    final older = output.play(first, '长' * 2000);
    await engine.waitForSpeakCount(1);
    expect(engine.spoken.single.length, 1500);
    final newer = output.play(second, '新答复');
    await engine.waitForSpeakCount(2);
    expect(await older, isFalse);
    await output.stop(owner: first);
    expect(output.isSpeaking(second), isTrue);
    expect(engine.spoken.last, '新答复');
    engine.current.complete();
    expect(await newer, isTrue);
  });

  group('VoiceInputController', () {
    test('stopping and continuing keep the same draft and insertion point',
        () async {
      final speech = _FakeSpeechToTextService();
      final audio = _FakeAudioCaptureService(permissionGranted: true);
      final editor = TextEditingController(text: '开头结尾')
        ..selection = const TextSelection.collapsed(offset: 2);
      final input = _dictation(speech, audio, editor);
      await input.pressStart();
      speech.emitFinal('我想一下');
      await pumpEventQueue();
      expect(input.state.phase, SpeechInputPhase.listening);
      expect(audio.stopCallCount, 0);
      expect(speech.finishCallCount, 0);
      expect(editor.text, '开头我想一下结尾');
      await input.releaseStop();
      expect(input.state.phase, SpeechInputPhase.idle);
      await input.pressStart();
      speech.emitFinal('再继续');
      await input.releaseStop();
      expect(editor.text, '开头我想一下再继续结尾');
      expect(audio.startCallCount, 2);
      expect(audio.stopCallCount, 2);
    });

    test('editing owns the caret even when a final transcript arrives late',
        () async {
      final speech = _FakeSpeechToTextService();
      final audio = _FakeAudioCaptureService(permissionGranted: true);
      final editor = TextEditingController(text: '123');
      final input = _dictation(speech, audio, editor);
      await input.pressStart();
      speech.emitPartial('明天');
      await pumpEventQueue();
      final gate = speech.finishing = Completer<void>();
      final stop = input.stopForEditing();
      editor.selection = const TextSelection.collapsed(offset: 1);
      speech.emitFinal('明天下午。');
      await pumpEventQueue();
      expect(input.inputBeforeRecording, editor.value);
      gate.complete();
      await stop;
      expect(editor.text, '123明天');
      expect(editor.selection, const TextSelection.collapsed(offset: 1));
      expect(input.state.committedText, isEmpty);
      expect(input.state.errorMessage, isNull);
      expect(audio.stopCallCount, 1);
    });

    test('missing audio frames release the recorder without restarting it',
        () async {
      final speech = _FakeSpeechToTextService();
      final audio = _FakeAudioCaptureService(permissionGranted: true);
      final editor = TextEditingController(text: '出行计划');
      final input = _dictation(speech, audio, editor);
      await input.pressStart();
      audio._frameController.addError(StateError('audio_capture_no_frames'));
      await pumpEventQueue();
      expect(editor.text, '出行计划');
      expect(input.state.phase, SpeechInputPhase.error);
      expect(input.state.errorMessage, 'speech_capture_failed');
      expect(audio.stopCallCount, 1);
      expect(audio.startCallCount, 1);
    });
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
      await speech.waitForSendFrameCount(1);
      speech.emitPartial('明天上午');
      await _waitForState(controller, (state) => state.draftText == '明天上午');

      expect(controller.state.draftText, '明天上午');
      expect(textController.text, '帮我记一下明天上午 今天');
      expect(textController.selection.baseOffset, 9);

      speech.emitFinal('明天上午十点开会');
      await controller.releaseStop();
      await pumpEventQueue();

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

      var expectedFrames = 0;
      for (final peak in [1024, 0]) {
        await controller.pressStart();
        expectedFrames += 1;
        audio.emitFrame(Uint8List.fromList([0, peak >> 8]));
        await speech.waitForSendFrameCount(expectedFrames);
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
      await speech.waitForStartCount(1);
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
      await _waitForState(controller, (state) => state.draftText == '明天上午十点');
      expect(controller.state.draftText, '明天上午十点');

      speech.emitFinal('明天上午十点开会');
      await _waitForState(
          controller, (state) => state.draftText == '明天上午十点开会');
      expect(controller.state.draftText, '明天上午十点开会');

      speech.emitPartial('然后提醒我带电脑');
      await _waitForState(
        controller,
        (state) => state.draftText == '明天上午十点开会然后提醒我带电脑',
      );
      expect(
        controller.state.draftText,
        '明天上午十点开会然后提醒我带电脑',
      );

      speech.emitFinal('然后提醒我带电脑');
      await controller.releaseStop();
      await pumpEventQueue();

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
      await _waitForState(controller, (state) => state.draftText == '提醒大家');
      expect(textController.text, '会前 提醒大家');

      await controller.releaseStop();
      await pumpEventQueue();

      expect(textController.text, '会前 提醒大家');
      expect(controller.state.draftText, isEmpty);
      expect(controller.state.committedText, isEmpty);
      expect(controller.state.errorMessage, 'speech_input_incomplete');
      textController.text = '手动修改';
      speech.emitFinal('上一轮的迟到结果');
      await pumpEventQueue();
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
      await speech.waitForStartCount(1);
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
      await speech.waitForFinishCount(1);
      speech.emitFinal('完成');
      await _waitForState(controller, (state) => state.draftText == '完成');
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
      await _waitForState(controller, (state) => state.draftText == '备注');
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
      await _waitForState(controller, (state) => state.draftText == '第一句');
      speech.emitPartial('第二句');
      await _waitForState(controller, (state) => state.draftText == '第一句第二句');
      speech._errorController.add(StateError('offline'));
      await _waitForState(
        controller,
        (state) => state.phase == SpeechInputPhase.error,
      );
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

Future<void> _waitForState(
  VoiceInputController controller,
  bool Function(SpeechInputState state) predicate,
) async {
  if (predicate(controller.state)) {
    return;
  }
  final completer = Completer<void>();
  void listener() {
    if (predicate(controller.state) && !completer.isCompleted) {
      completer.complete();
    }
  }

  controller.addListener(listener);
  try {
    await completer.future;
  } finally {
    controller.removeListener(listener);
  }
}

class _FakeSpeechToTextService implements SpeechToTextService {
  Completer<void>? connecting;
  Completer<void>? finishing;
  Completer<void>? _nextStart;
  Completer<void>? _nextSendFrame;
  Completer<void>? _nextFinish;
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

  Future<void> waitForStartCount(int count) async {
    while (startCallCount < count) {
      _nextStart ??= Completer<void>();
      await _nextStart!.future;
    }
  }

  Future<void> waitForSendFrameCount(int count) async {
    while (sendFrameCount < count) {
      _nextSendFrame ??= Completer<void>();
      await _nextSendFrame!.future;
    }
  }

  Future<void> waitForFinishCount(int count) async {
    while (finishCallCount < count) {
      _nextFinish ??= Completer<void>();
      await _nextFinish!.future;
    }
  }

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
    final waiting = _nextFinish;
    _nextFinish = null;
    waiting?.complete();
    await finishing?.future;
  }

  @override
  Future<void> sendAudioFrame(Uint8List frame) async {
    sendFrameCount += 1;
    final waiting = _nextSendFrame;
    _nextSendFrame = null;
    waiting?.complete();
  }

  @override
  Future<void> startSession() async {
    startCallCount += 1;
    final waiting = _nextStart;
    _nextStart = null;
    waiting?.complete();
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
  late Completer<void> current;
  Completer<void>? _nextSpeak;

  Future<void> waitForSpeakCount(int count) async {
    while (spoken.length < count) {
      _nextSpeak ??= Completer<void>();
      await _nextSpeak!.future;
    }
  }

  @override
  Future<void> speak(String text) {
    spoken.add(text);
    current = Completer<void>();
    final waiting = _nextSpeak;
    _nextSpeak = null;
    waiting?.complete();
    return current.future;
  }

  @override
  Future<void> stop() async {}
}
