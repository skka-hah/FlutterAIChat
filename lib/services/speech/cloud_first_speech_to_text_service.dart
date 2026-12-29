import 'dart:async';
import 'dart:collection';
import 'dart:math';
import 'dart:typed_data';

import '../../utils/logger.dart';
import 'aliyun_speech_to_text_service.dart';
import 'speech_to_text_service.dart';

/// One cloud attempt per recording. A failover never reopens the network until
/// the next recording, even if connectivity returns midway through a sentence.
class CloudFirstSpeechToTextService implements RoutedSpeechService {
  CloudFirstSpeechToTextService({
    required AliyunSpeechToTextService Function() createCloud,
    required SpeechToTextService Function() createLocal,
    this.cloudTimeout = const Duration(seconds: 2),
  })  : _createCloud = createCloud,
        _createLocal = createLocal;

  /// Maximum time for a cloud operation before handing off to local ASR.
  final Duration cloudTimeout;
  final AliyunSpeechToTextService Function() _createCloud;
  final SpeechToTextService Function() _createLocal;
  final _partials = StreamController<String>.broadcast();
  final _finals = StreamController<String>.broadcast();
  final _errors = StreamController<Object>.broadcast();
  final _subscriptions = <StreamSubscription<dynamic>>[];
  final _pending = _PendingAudio();
  SpeechToTextService? _active;
  bool _isOnDevice = false;
  Future<void> _tail = Future.value();
  bool _closed = false;
  bool _cloudFailed = false;
  bool _review = false;
  Object? _localFailure;

  @override
  bool get isOnDevice => _isOnDevice;
  @override
  Stream<String> get partialResults => _partials.stream;
  @override
  Stream<String> get finalResults => _finals.stream;
  @override
  Stream<Object> get errors => _errors.stream;

  // Recorder callbacks are fire-and-forget. A stop must wait for both the
  // replay and frames that arrived while Apple's recognizer was starting.
  Future<void> _queue(Future<void> Function() work) {
    final next = _tail.then<void>((_) async {
      if (!_closed) await work();
    });
    _tail = next.catchError((Object _) {});
    return next;
  }

  @override
  Future<void> startSession() => _queue(() async {
        if (_active != null) return;
        _review = _cloudFailed = false;
        _localFailure = null;
        _pending.clear();
        final cloud = _createCloud();
        _attach(cloud);
        try {
          await cloud.startSession().timeout(cloudTimeout);
        } catch (_) {
          _cloudFailed = true;
        }
        if (_cloudFailed) await _handoff(cloud, 'connect');
      });

  void _attach(SpeechToTextService service) {
    _active = service;
    _isOnDevice = service is! AliyunSpeechToTextService;
    bool current() => !_closed && identical(service, _active);
    _subscriptions.add(service.partialResults.listen((text) {
      if (current()) _partials.add(text);
    }));
    if (service is AliyunSpeechToTextService) {
      _subscriptions.add(service.finalSegments.listen((segment) {
        if (!current()) return;
        _pending.confirm(segment.audioEnd);
        _finals.add(segment.text);
      }));
      _subscriptions.add(service.errors.listen((_) {
        if (!current() || _cloudFailed) return;
        _cloudFailed = true;
        unawaited(_queue(() => _handoff(service, 'stream')).catchError(
          (Object error) {
            if (!_closed) _errors.add(error);
          },
        ));
      }));
    } else {
      _subscriptions.add(service.finalResults.listen((text) {
        if (current()) _finals.add(text);
      }));
      _subscriptions.add(service.errors.listen((error) {
        if (!current() || _localFailure != null) return;
        _localFailure = error;
        _errors.add(error);
      }));
    }
  }

  @override
  Future<void> sendAudioFrame(Uint8List frame) => _queue(() async {
        final service = _active;
        if (service == null || _localFailure != null || frame.isEmpty) return;
        if (service is AliyunSpeechToTextService) {
          _pending.append(frame);
          if (!_cloudFailed) {
            try {
              await service.sendAudioFrame(frame).timeout(cloudTimeout);
              return;
            } catch (_) {
              _cloudFailed = true;
            }
          }
          await _handoff(service, 'send');
        } else {
          try {
            await service.sendAudioFrame(frame);
          } catch (error) {
            _localFailure = error;
            rethrow;
          }
        }
      });

  Future<void> _handoff(AliyunSpeechToTextService cloud, String stage) async {
    if (_closed || !identical(_active, cloud)) return;
    // A confirmed sentence and socket closure can arrive in the same turn.
    await Future<void>.delayed(Duration.zero);
    if (_closed) return;
    await _detach();
    if (_closed) return;
    _review = _pending.hasGap;
    if (stage == 'finish' && _pending.isEmpty) return;
    Logger.runtime('SpeechInput', 'speech.input.offline_handoff', data: {
      'stage': stage,
      'review': _review,
    });
    try {
      final local = _createLocal();
      _attach(local);
      await local.startSession();
      for (final chunk in _pending.drain()) {
        if (_closed || _localFailure != null) return;
        await local.sendAudioFrame(chunk);
      }
    } catch (error) {
      _localFailure = error;
      rethrow;
    } finally {
      _pending.clear();
    }
  }

  @override
  Future<void> finishSession() => _queue(() async {
        try {
          final cloud = _active;
          if (cloud is AliyunSpeechToTextService) {
            if (!_cloudFailed) {
              try {
                await cloud.finishSession().timeout(cloudTimeout);
                await Future<void>.delayed(Duration.zero);
              } catch (_) {
                _cloudFailed = true;
              }
            }
            if (_cloudFailed) await _handoff(cloud, 'finish');
          }
          if (_closed) return;
          final local = _active;
          if (local != null && _isOnDevice && _localFailure == null) {
            await local.finishSession();
            await Future<void>.delayed(Duration.zero);
          }
          if (_localFailure case final failure?) throw failure;
          if (_review) throw const IncompleteSpeechHandoff();
        } finally {
          _pending.clear();
          await _detach();
        }
      });

  Future<void> _detach() async {
    final old = _active;
    _active = null;
    final subscriptions = _subscriptions.toList();
    _subscriptions.clear();
    await Future.wait(subscriptions.map((s) => s.cancel()));
    await old?.close();
  }

  @override
  Future<void> close() async {
    if (_closed) return;
    _closed = true;
    _pending.clear();
    await _detach();
    await Future.wait([
      _partials.close(),
      _finals.close(),
      _errors.close(),
    ]);
  }
}

/// Rolling, in-memory 16 kHz mono PCM16 suffix. Never replay a confirmed
/// sentence. If an end offset is missing, older frames are ambiguous.
class _PendingAudio {
  static const _bytesPerMs = 32;
  static const _capacity = 60000 * _bytesPerMs;
  final _frames = Queue<Uint8List>();
  int _begin = 0;
  int _end = 0;
  int _confirmed = 0;

  bool get hasGap => _begin > _confirmed;
  bool get isEmpty => _frames.isEmpty;

  void append(Uint8List frame) {
    _frames.add(Uint8List.fromList(frame));
    _end += frame.length;
    _discardThrough(_end - _capacity);
  }

  void confirm(Duration? time) {
    final ms = time?.inMilliseconds;
    if (ms == null ||
        ms <= _confirmed ~/ _bytesPerMs ||
        ms > _end ~/ _bytesPerMs) {
      _discardThrough(_end);
      return;
    }
    _confirmed = ms * _bytesPerMs;
    _discardThrough(_confirmed);
  }

  void _discardThrough(int boundary) {
    while (_begin < boundary) {
      final frame = _frames.removeFirst();
      final bytes = min(boundary - _begin, frame.length);
      _begin += bytes;
      if (bytes < frame.length) {
        _frames.addFirst(Uint8List.sublistView(frame, bytes));
      }
    }
  }

  // Coalesce recorder callbacks so a burst cannot fill the analyzer's
  // 128-input queue. A minute of audio takes at most 60 native calls.
  Iterable<Uint8List> drain() sync* {
    final data = BytesBuilder(copy: false);
    while (_frames.isNotEmpty) {
      data.add(_frames.removeFirst());
    }
    final bytes = data.takeBytes();
    for (int i = 0; i < bytes.length; i += 32000) {
      yield Uint8List.sublistView(bytes, i, min(i + 32000, bytes.length));
    }
  }

  void clear() {
    _frames.clear();
    _begin = _end = _confirmed = 0;
  }
}
