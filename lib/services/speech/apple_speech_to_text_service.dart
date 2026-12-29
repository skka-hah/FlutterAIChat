import 'dart:async';

import 'package:flutter/services.dart';

import 'speech_to_text_service.dart';

/// One native recognizer can own the microphone stream at a time. Session IDs
/// prevent callbacks from a stopped draft from reaching a new draft.
class AppleSpeechPlatform {
  AppleSpeechPlatform(this._channel) {
    _channel.setMethodCallHandler(_receive);
  }

  /// Shared channel for settings, dictation and continuous conversation.
  static final instance =
      AppleSpeechPlatform(const MethodChannel('ai_chat/apple_speech'));

  final MethodChannel _channel;
  int _nextId = 0;
  AppleSpeechToTextService? _active;

  /// Checks device, locale and installed models without starting a download.
  Future<String> availability() async =>
      await _channel.invokeMethod<String>('availability').timeout(
            const Duration(seconds: 8),
          ) ??
      'unsupported';

  /// Explicitly install the system's Chinese speech model if needed.
  Future<String> prepare() async =>
      await _channel.invokeMethod<String>('prepare').timeout(
            const Duration(minutes: 4),
          ) ??
      'unsupported';

  Future<void> _receive(MethodCall call) async {
    final data = call.arguments;
    final active = _active;
    if (active == null || data is! Map || data['id'] != active._id) return;
    if (call.method == 'failed') {
      active._errors.add(PlatformException(code: data['code'] as String));
    } else if (call.method == 'result' && data['text'] is String) {
      (data['final'] == true ? active._finals : active._partials)
          .add(data['text'] as String);
    }
  }
}

/// Sends 16 kHz mono PCM16 directly to Apple on-device recognition. A failed
/// session never creates a network client or replays frames to another engine.
class AppleSpeechToTextService implements SpeechToTextService {
  AppleSpeechToTextService({AppleSpeechPlatform? platform})
      : _platform = platform ?? AppleSpeechPlatform.instance;

  final AppleSpeechPlatform _platform;
  final _partials = StreamController<String>.broadcast();
  final _finals = StreamController<String>.broadcast();
  final _errors = StreamController<Object>.broadcast();
  int? _id;
  bool _closed = false;

  /// The selected Apple module, available after a successful start.
  String? get engine => _engine;
  String? _engine;

  @override
  Stream<String> get partialResults => _partials.stream;
  @override
  Stream<String> get finalResults => _finals.stream;
  @override
  Stream<Object> get errors => _errors.stream;

  @override
  Future<void> startSession() async {
    if (_closed) throw StateError('speech_service_closed');
    if (_platform._active != null) throw PlatformException(code: 'busy');
    final id = ++_platform._nextId;
    _platform._active = this;
    _id = id;
    try {
      final name = await _platform._channel.invokeMethod<String>(
        'start',
        {'id': id},
      ).timeout(const Duration(seconds: 30));
      if (_id != id || name == null) throw PlatformException(code: 'cancelled');
      _engine = name;
    } catch (_) {
      await _cancel(id);
      rethrow;
    }
  }

  @override
  Future<void> sendAudioFrame(Uint8List frame) async {
    final id = _id;
    if (id == null || _closed) throw StateError('speech_session_not_started');
    await _platform._channel.invokeMethod<void>(
      'append',
      {'id': id, 'pcm': frame},
    );
  }

  @override
  Future<void> finishSession() async {
    final id = _id;
    if (id == null) return;
    try {
      await _platform._channel.invokeMethod<void>(
        'finish',
        {'id': id},
      ).timeout(const Duration(seconds: 12));
      _detach(id);
    } catch (_) {
      await _cancel(id);
      rethrow;
    }
  }

  void _detach(int id) {
    if (_id != id) return;
    _id = null;
    if (identical(_platform._active, this)) _platform._active = null;
  }

  Future<void> _cancel(int id) async {
    if (_id != id) return;
    _detach(id);
    try {
      await _platform._channel.invokeMethod<void>(
        'cancel',
        {'id': id},
      ).timeout(const Duration(seconds: 2));
    } on Exception {
      // The native session may have finished or become unavailable already.
    }
  }

  @override
  Future<void> close() async {
    if (_closed) return;
    _closed = true;
    final id = _id;
    if (id != null) await _cancel(id);
    await Future.wait([_partials.close(), _finals.close(), _errors.close()]);
  }
}
