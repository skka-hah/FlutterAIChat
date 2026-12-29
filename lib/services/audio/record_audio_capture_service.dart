import 'dart:async';
import 'dart:typed_data';

import 'package:record/record.dart';

import 'audio_capture_service.dart';

/// Streams mono PCM16 and reports native recording interruptions to the owner.
class RecordAudioCaptureService implements AudioCaptureService {
  static const _frameTimeout = Duration(seconds: 5);
  final AudioRecorder _recorder;
  final StreamController<Uint8List> _audioFramesController =
      StreamController<Uint8List>.broadcast();

  StreamSubscription<Uint8List>? _recordingSubscription;
  StreamSubscription<RecordState>? _stateSubscription;
  int _session = 0;

  RecordAudioCaptureService({
    AudioRecorder? recorder,
  }) : _recorder = recorder ?? AudioRecorder();

  @override
  Stream<Uint8List> get audioFrames => _audioFramesController.stream;

  @override
  Future<void> dispose() async {
    _session++;
    await _detach();
    await _recorder.dispose();
    await _audioFramesController.close();
  }

  @override
  Future<bool> requestPermission() {
    return _recorder.hasPermission();
  }

  @override
  Future<void> start({required int sampleRate}) async {
    final session = ++_session;
    await _detach();
    if (session != _session) return;

    final stream = await _recorder.startStream(
      RecordConfig(
        encoder: AudioEncoder.pcm16bits,
        numChannels: 1,
        sampleRate: sampleRate,
      ),
    );
    if (session != _session) return;

    // A single interruption can produce a pause, a stop and a stream error.
    // The owner stops the recorder when it receives the first error.
    void interrupt(Object error, [StackTrace? trace]) {
      if (session != _session) return;
      _session++;
      _audioFramesController.addError(error, trace);
    }

    // On iOS, an interruption may only pause the engine, leaving PCM open.
    _stateSubscription = _recorder.onStateChanged().listen((state) {
      if (state == RecordState.pause || state == RecordState.stop) {
        interrupt(StateError('audio_capture_interrupted'));
      }
    }, onError: interrupt);

    // A live microphone produces PCM even during silence. Allow quiet frames,
    // but time out if the first or any subsequent buffer never arrives.
    _recordingSubscription = stream
        .where((frame) => frame.isNotEmpty)
        .timeout(
          _frameTimeout,
          onTimeout: (sink) =>
              sink.addError(StateError('audio_capture_no_frames')),
        )
        .listen(
      (frame) {
        if (session == _session) _audioFramesController.add(frame);
      },
      onError: interrupt,
      onDone: () => interrupt(StateError('audio_capture_interrupted')),
      cancelOnError: true,
    );
  }

  @override
  Future<void> stop() async {
    _session++;
    await _detach();
    await _recorder.stop();
  }

  Future<void> _detach() async {
    final frames = _recordingSubscription;
    final states = _stateSubscription;
    _recordingSubscription = null;
    _stateSubscription = null;
    await Future.wait([
      if (frames != null) frames.cancel(),
      if (states != null) states.cancel(),
    ]);
  }
}
