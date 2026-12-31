import 'dart:async';
import 'dart:typed_data';

import 'package:ai_chat/services/audio/audio_capture_service.dart';
import 'package:ai_chat/services/audio/record_audio_capture_service.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:record/record.dart';

void main() {
  group('AudioCaptureService contract', () {
    for (final state in [RecordState.pause, RecordState.stop]) {
      test('native $state interrupts once even when the PCM stream stays open',
          () async {
        final recorder = _Recorder();
        final capture = RecordAudioCaptureService(recorder: recorder);
        addTearDown(capture.dispose);
        final errors = <Object>[];
        final frames = <Uint8List>[];
        final firstError = Completer<void>();
        final sub = capture.audioFrames.listen(
          frames.add,
          onError: (Object error) {
            errors.add(error);
            if (!firstError.isCompleted) {
              firstError.complete();
            }
          },
        );
        addTearDown(sub.cancel);
        await capture.start(sampleRate: 16000);
        recorder.states.add(RecordState.record);
        recorder.states.add(state);
        await firstError.future;
        expect(errors.single, isA<StateError>());
        recorder.states.add(RecordState.stop);
        recorder.frames.add(Uint8List(16));
        recorder.frames.addError(StateError('route changed'));
        await pumpEventQueue();
        expect(errors, hasLength(1));
        expect(frames, isEmpty);
        await capture.stop();
        expect(recorder.states.hasListener, isFalse);
      });
    }

    for (final hasFrames in [false, true]) {
      testWidgets(
          'times out when PCM ${hasFrames ? "stalls" : "never arrives"}',
          (tester) async {
        final recorder = _Recorder();
        final capture = RecordAudioCaptureService(recorder: recorder);
        addTearDown(capture.dispose);
        final errors = <Object>[];
        final frames = <Uint8List>[];
        final sub = capture.audioFrames.listen(frames.add, onError: errors.add);
        addTearDown(sub.cancel);
        await capture.start(sampleRate: 16000);
        if (hasFrames) {
          for (var i = 0; i < 3; i++) {
            await tester.pump(const Duration(seconds: 4));
            recorder.frames.add(Uint8List(3200));
            await tester.pump();
          }
          expect(frames, hasLength(3));
        }
        await tester.pump(const Duration(seconds: 4));
        expect(errors, isEmpty);
        recorder.frames.add(Uint8List(0));
        await tester.pump(const Duration(seconds: 1));
        expect(
            errors.single,
            isA<StateError>().having(
                (e) => e.message, 'message', 'audio_capture_no_frames'));
        await tester.pump(const Duration(seconds: 10));
        expect(errors, hasLength(1));
      });
    }

    test('stop, restart and disposal retire old recorder callbacks', () async {
      final recorder = _Recorder();
      final capture = RecordAudioCaptureService(recorder: recorder);
      final errors = <Object>[];
      final frames = <Uint8List>[];
      final firstFrame = Completer<void>();
      final sub = capture.audioFrames.listen((frame) {
        frames.add(frame);
        if (!firstFrame.isCompleted) {
          firstFrame.complete();
        }
      }, onError: errors.add);
      await capture.start(sampleRate: 16000);
      final old = recorder.frames;
      recorder.states.add(RecordState.pause);
      await capture.stop();
      await capture.start(sampleRate: 16000);
      expect(old.hasListener, isFalse);
      recorder.frames.add(Uint8List(2));
      await firstFrame.future;
      expect(frames, hasLength(1));
      await capture.dispose();
      expect(recorder.states.hasListener, isFalse);
      expect(recorder.frames.hasListener, isFalse);
      expect(errors, isEmpty);
      await sub.cancel();
    });

    test(
        'forwards microphone interruption once and stays quiet on explicit stop',
        () async {
      final recorder = _Recorder();
      final capture = RecordAudioCaptureService(recorder: recorder);
      addTearDown(capture.dispose);
      final errors = <Object>[];
      Completer<void>? nextError;
      Future<void> waitForErrorCount(int count) async {
        while (errors.length < count) {
          nextError ??= Completer<void>();
          await nextError!.future;
        }
      }

      final sub = capture.audioFrames.listen(
        (_) {},
        onError: (Object error) {
          errors.add(error);
          final waiting = nextError;
          nextError = null;
          waiting?.complete();
        },
      );
      addTearDown(sub.cancel);
      await capture.start(sampleRate: 16000);
      recorder.frames.addError(StateError('input route changed'));
      await waitForErrorCount(1);
      expect(errors, hasLength(1));
      await capture.stop();
      await capture.start(sampleRate: 16000);
      await recorder.frames.close();
      await waitForErrorCount(2);
      expect(errors, hasLength(2));
      await capture.stop();
      await capture.start(sampleRate: 16000);
      await capture.stop();
      expect(errors, hasLength(2));
    });

    test('fake implementation can grant permission and publish frames',
        () async {
      final service = _FakeAudioCaptureService();
      final frames = <Uint8List>[];

      final subscription = service.audioFrames.listen(frames.add);

      final granted = await service.requestPermission();
      await service.start(sampleRate: 16000);
      service.emitFrame(Uint8List.fromList(const [1, 2, 3, 4]));
      await service.stop();
      await service.dispose();

      expect(granted, isTrue);
      expect(service.startCallCount, 1);
      expect(service.stopCallCount, 1);
      expect(frames, hasLength(1));
      expect(frames.single, Uint8List.fromList(const [1, 2, 3, 4]));

      await subscription.cancel();
    });
  });
}

class _Recorder extends Fake implements AudioRecorder {
  late StreamController<Uint8List> frames;
  final states = StreamController<RecordState>.broadcast();

  @override
  Stream<RecordState> onStateChanged() => states.stream;

  @override
  Future<Stream<Uint8List>> startStream(RecordConfig config) async {
    frames = StreamController<Uint8List>.broadcast();
    return frames.stream;
  }

  @override
  Future<String?> stop() async {
    states.add(RecordState.stop);
    await frames.close();
    return null;
  }

  @override
  Future<void> dispose() async {
    await states.close();
    await frames.close();
  }
}

class _FakeAudioCaptureService implements AudioCaptureService {
  final StreamController<Uint8List> _controller =
      StreamController<Uint8List>.broadcast();

  int startCallCount = 0;
  int stopCallCount = 0;

  @override
  Stream<Uint8List> get audioFrames => _controller.stream;

  @override
  Future<void> dispose() async {
    await _controller.close();
  }

  void emitFrame(Uint8List frame) {
    _controller.add(frame);
  }

  @override
  Future<bool> requestPermission() async => true;

  @override
  Future<void> start({required int sampleRate}) async {
    startCallCount += 1;
  }

  @override
  Future<void> stop() async {
    stopCallCount += 1;
  }
}
