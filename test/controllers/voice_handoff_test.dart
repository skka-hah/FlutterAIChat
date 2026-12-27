import 'dart:async';
import 'dart:io';

import 'package:ai_chat/controllers/voice_conversation_controller.dart';
import 'package:ai_chat/controllers/voice_input_controller.dart';
import 'package:ai_chat/models/speech/speech_input_config.dart';
import 'package:ai_chat/models/speech/speech_input_state.dart';
import 'package:ai_chat/services/audio/audio_capture_service.dart';
import 'package:ai_chat/services/speech/aliyun_realtime_asr_client.dart';
import 'package:ai_chat/services/speech/aliyun_speech_to_text_service.dart';
import 'package:ai_chat/services/speech/cloud_first_speech_to_text_service.dart';
import 'package:ai_chat/services/speech/speech_output.dart';
import 'package:ai_chat/services/speech/speech_to_text_service.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late _Mic mic;
  late _Cloud cloud;
  late _Device device;
  late VoiceInputController input;
  late CloudFirstSpeechToTextService recognizer;
  late List<String> sent;

  setUp(() {
    mic = _Mic();
    cloud = _Cloud();
    device = _Device();
    sent = [];
    recognizer = CloudFirstSpeechToTextService(
      createCloud: () => AliyunSpeechToTextService(client: cloud),
      createLocal: () => device,
      cloudTimeout: const Duration(milliseconds: 25),
    );
    input = VoiceInputController(
      textController: TextEditingController(),
      speechInputConfig: const SpeechInputConfig(
        enabled: true,
        provider: 'aliyun',
        endpoint: 'wss://speech.example/ws',
        apiKey: 'test',
        sampleRate: 16000,
        languageHints: ['zh'],
      ),
      speechToTextService: recognizer,
      audioCaptureService: mic,
    );
  });

  void useDictation() {
    addTearDown(() async {
      await input.close();
      input.textController.dispose();
      input.dispose();
    });
  }

  VoiceConversationController conversation() {
    final output = SpeechOutput(PlatformSpeechEngine());
    final voice = VoiceConversationController(
      capture: () => input,
      send: (text) async {
        sent.add(text);
        return null;
      },
      cancelTurn: () {},
      output: output,
    );
    addTearDown(() async {
      await voice.pause();
      voice.dispose();
      output.dispose();
    });
    return voice;
  }

  test('a stalled connection switches silently until the next recording',
      () async {
    useDictation();
    final lateStart = cloud.startGate = Completer<void>();
    device.lastSentence = '离线。';
    await input.pressStart();
    expect(input.state.isListening, isTrue);
    expect(input.state.errorMessage, isNull);
    expect(cloud.closed, isTrue);
    lateStart.complete();
    mic.emit(3);
    await pumpEventQueue();
    await input.releaseStop();
    expect(cloud.audio, isEmpty);
    expect(device.audio, _pcm(3));
    expect(input.textController.text, '离线。');

    cloud = _Cloud();
    await input.pressStart();
    mic.emit(5);
    await pumpEventQueue();
    cloud.results.add(const AliyunAsrEvent.finalResult('恢复。'));
    await input.releaseStop();
    expect(cloud.audio, _pcm(5));
    expect(device.starts, 1);
    expect(input.state.errorMessage, isNull);
    expect(input.textController.text, '离线。恢复。');
  });

  test('a finish timeout replays only the unconfirmed part of a frame',
      () async {
    useDictation();
    final lateFinish = cloud.finishGate = Completer<void>();
    device.lastSentence = '后半句。';
    await input.pressStart();
    mic.emit(1);
    mic.emit(2);
    await pumpEventQueue();
    cloud.results.add(const AliyunAsrEvent.finalResult('开头，',
        audioEnd: Duration(milliseconds: 25)));
    await input.releaseStop();
    lateFinish.complete();
    expect(device.audio, _pcm(2).sublist(5 * 32));
    expect(input.textController.text, '开头，后半句。');
    expect(input.state.errorMessage, isNull);
  });

  test('no empty replay if the last cloud final preceded a lost finish ACK',
      () async {
    useDictation();
    cloud.failFinish = true;
    await input.pressStart();
    mic.emit(1);
    await pumpEventQueue();
    cloud.results.add(const AliyunAsrEvent.finalResult('句子已完整。',
        audioEnd: Duration(milliseconds: 20)));
    await input.releaseStop();
    expect(device.starts, 0);
    expect(input.textController.text, '句子已完整。');
    expect(input.state.errorMessage, isNull);
  });

  test('competing write and socket failures replay the failed frame once',
      () async {
    useDictation();
    device.lastSentence = '一整句。';
    await input.pressStart();
    mic.emit(2);
    await pumpEventQueue();
    cloud.failSend = true;
    mic.emit(4);
    mic.emit(6);
    await pumpEventQueue();
    await input.releaseStop();
    expect(device.starts, 1);
    expect(device.audio, [..._pcm(2), ..._pcm(4), ..._pcm(6)]);
    expect(input.state.committedText, '一整句。');
    expect(input.state.errorMessage, isNull);
  });

  test(
      'closing while local startup is pending cancels replay and future frames',
      () async {
    useDictation();
    final gate = device.startGate = Completer<void>();
    await input.pressStart();
    mic.emit(2);
    await pumpEventQueue();
    cloud.disconnect();
    await pumpEventQueue();
    expect(device.starts, 1);
    mic.emit(3);
    await input.close();
    gate.complete();
    await pumpEventQueue();
    expect(device.audio, isEmpty);
    expect(device.closed, isTrue);
    expect(cloud.closed, isTrue);
  });

  test('an overlong unconfirmed suffix is bounded and requires review',
      () async {
    useDictation();
    await recognizer.startSession();
    for (int i = 0; i < 61; i++) {
      await recognizer.sendAudioFrame(Uint8List(32000)..fillRange(0, 32000, i));
    }
    cloud.failFinish = true;
    await expectLater(
        recognizer.finishSession(), throwsA(isA<IncompleteSpeechHandoff>()));
    expect(device.audio.length, 60 * 32000);
    expect(device.audio.first, 1);
    expect(device.audio.last, 60);
  });

  test('submit during a handoff waits for the missing suffix and new audio',
      () async {
    final voice = conversation();
    final gate = device.startGate = Completer<void>();
    addTearDown(() {
      if (!gate.isCompleted) gate.complete();
    });
    device.lastSentence = '去公园。';
    final phases = <VoiceConversationPhase>[];
    await voice.start();
    voice.addListener(() => phases.add(voice.phase));
    expect(voice.phase, VoiceConversationPhase.listening);
    mic.emit(1);
    mic.emit(2);
    await pumpEventQueue();
    cloud.results.add(const AliyunAsrEvent.finalResult(
      '明天，',
      audioEnd: Duration(milliseconds: 20),
    ));
    await pumpEventQueue();
    cloud.results.add(const AliyunAsrEvent.partial('去公'));
    await pumpEventQueue();
    expect(voice.pendingText, '明天，去公');
    cloud.disconnect();
    await pumpEventQueue();
    expect(phases, everyElement(VoiceConversationPhase.listening));
    expect(voice.phase, VoiceConversationPhase.listening);
    expect(voice.pendingText, '明天，去公');
    expect(voice.notice, isNull);
    expect(sent, isEmpty);
    mic.emit(3);
    await pumpEventQueue();
    final submit = voice.submit();
    await pumpEventQueue();
    expect(voice.phase, VoiceConversationPhase.finalizing);
    expect(sent, isEmpty);
    gate.complete();
    await submit;
    expect(sent, ['明天，去公园。']);
    expect(voice.pendingText, isEmpty);
    expect(mic.starts, 1);
    expect(mic.stops, 1);
    expect(cloud.audio, [..._pcm(1), ..._pcm(2)]);
    expect(device.audio, [..._pcm(2), ..._pcm(3)]);
  });

  test(
      'missing offline model after failed cloud setup gives actionable feedback',
      () async {
    useDictation();
    input.textController.text = '保留已有草稿';
    cloud.offline = true;
    device.startFailure = PlatformException(code: 'downloadable');
    await input.pressStart();
    expect(input.state.phase, SpeechInputPhase.error);
    expect(input.state.errorMessage, 'apple_downloadable');
    expect(voiceInputFailureMessage(input.state.errorMessage), contains('下载'));
    expect(mic.starts, 0);
    expect(input.textController.text, '保留已有草稿');
  });

  test('an unknown cloud boundary requires review even with a local final',
      () async {
    final voice = conversation();
    device.lastSentence = '再补充一句。';
    await voice.start();
    mic.emit(1);
    await pumpEventQueue();
    cloud.results.add(const AliyunAsrEvent.finalResult('第一句。'));
    await pumpEventQueue();
    cloud.disconnect();
    await pumpEventQueue();
    expect(voice.phase, VoiceConversationPhase.listening);
    expect(voice.notice, isNull);
    expect(voice.pendingText, '第一句。');
    mic.emit(2);
    await pumpEventQueue();
    await voice.submit();
    expect(device.audio, _pcm(2));
    expect(voice.pendingText, '第一句。再补充一句。');
    expect(voice.phase, VoiceConversationPhase.ready);
    expect(voice.needsReview, isTrue);
    expect(voice.canSubmit, isFalse);
    expect(voice.notice, contains('核对'));
    await voice.submit();
    expect(sent, isEmpty);
  });
}

// One distinctive 20 ms frame of mono PCM16 at 16 kHz.
Uint8List _pcm(int marker) => Uint8List(640)..fillRange(0, 640, marker);

class _Mic implements AudioCaptureService {
  final _frames = StreamController<Uint8List>.broadcast();
  int starts = 0;
  int stops = 0;

  void emit(int marker) => _frames.add(_pcm(marker));

  @override
  Stream<Uint8List> get audioFrames => _frames.stream;
  @override
  Future<bool> requestPermission() async => true;
  @override
  Future<void> start({required int sampleRate}) async => starts++;
  @override
  Future<void> stop() async => stops++;
  @override
  Future<void> dispose() => _frames.close();
}

class _Cloud implements AliyunRealtimeAsrClient {
  final results = StreamController<AliyunAsrEvent>.broadcast();
  final _errors = StreamController<Object>.broadcast();
  final audio = <int>[];
  bool offline = false;
  bool failSend = false;
  bool failFinish = false;
  bool closed = false;
  Completer<void>? startGate;
  Completer<void>? finishGate;

  void disconnect() => _errors.add(const SocketException('disconnected'));

  @override
  Stream<AliyunAsrEvent> get events => results.stream;
  @override
  Stream<Object> get errors => _errors.stream;
  @override
  Future<void> connect() async {
    if (offline) throw const SocketException('offline');
    await startGate?.future;
  }

  @override
  Future<void> sendAudioFrame(Uint8List frame) async {
    if (failSend) {
      disconnect();
      throw const SocketException('write failed');
    }
    audio.addAll(frame);
  }

  @override
  Future<void> finish() async {
    if (failFinish) throw const SocketException('finish failed');
    await finishGate?.future;
  }

  @override
  Future<void> close() async {
    closed = true;
    await results.close();
    await _errors.close();
  }
}

class _Device implements SpeechToTextService {
  final _finals = StreamController<String>.broadcast();
  final audio = <int>[];
  Completer<void>? startGate;
  PlatformException? startFailure;
  String lastSentence = '';
  int starts = 0;
  bool closed = false;

  @override
  Stream<String> get partialResults => const Stream.empty();
  @override
  Stream<String> get finalResults => _finals.stream;
  @override
  Stream<Object> get errors => const Stream.empty();
  @override
  Future<void> startSession() async {
    starts++;
    if (startFailure case final error?) throw error;
    await startGate?.future;
  }

  @override
  Future<void> sendAudioFrame(Uint8List frame) async => audio.addAll(frame);
  @override
  Future<void> finishSession() async => _finals.add(lastSentence);
  @override
  Future<void> close() async {
    closed = true;
    await _finals.close();
  }
}
