import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import '../../models/speech/speech_input_config.dart';

enum AliyunAsrEventType {
  partial,
  finalResult,
}

class AliyunAsrEvent {
  /// Semantic event type extracted from one provider message.
  final AliyunAsrEventType type;

  /// Human-readable transcript text carried by this event.
  final String text;

  /// End of confirmed speech relative to the first audio sample of this task.
  /// Missing timestamps and partial hypotheses have no replay boundary.
  final Duration? audioEnd;

  const AliyunAsrEvent({
    required this.type,
    required this.text,
    this.audioEnd,
  });

  const AliyunAsrEvent.partial(String text)
      : this(
          type: AliyunAsrEventType.partial,
          text: text,
        );

  const AliyunAsrEvent.finalResult(String text, {Duration? audioEnd})
      : this(
          type: AliyunAsrEventType.finalResult,
          text: text,
          audioEnd: audioEnd,
        );
}

/// Narrow transport client used by the higher-level Aliyun speech service.
abstract class AliyunRealtimeAsrClient {
  /// Parsed provider events emitted from the underlying realtime session.
  Stream<AliyunAsrEvent> get events;

  /// Transport- or provider-level errors for the active session.
  Stream<Object> get errors;

  /// Opens the realtime ASR session.
  Future<void> connect();

  /// Sends one encoded audio frame to the provider.
  Future<void> sendAudioFrame(Uint8List frame);

  /// Signals that the caller has finished sending audio for this session.
  Future<void> finish();

  /// Releases any transport resources held by the client.
  Future<void> close();
}

class AliyunRealtimeAsrMessageParser {
  const AliyunRealtimeAsrMessageParser();

  AliyunAsrEvent? parseMessage(Map<String, dynamic> message) {
    final header = message['header'];
    if (header is! Map) {
      return null;
    }
    final event = (header['event'] as String? ?? '').trim();
    if (event != 'result-generated') {
      return null;
    }

    final payload = message['payload'];
    if (payload is! Map) {
      return null;
    }
    final output = payload['output'];
    if (output is! Map) {
      return null;
    }
    final sentence = output['sentence'];
    if (sentence is! Map || sentence['heartbeat'] == true) {
      return null;
    }

    final text = (sentence['text'] as String? ?? '').trim();
    if (text.isEmpty) {
      return null;
    }
    if (sentence['sentence_end'] != true) return AliyunAsrEvent.partial(text);
    return AliyunAsrEvent.finalResult(text, audioEnd: _audioEnd(sentence));
  }

  Duration? _audioEnd(Map sentence) {
    // Paraformer may supply word timings but no sentence end on a final.
    // Never use an earlier word or the rounded billable usage.duration.
    final words = sentence['words'];
    final last = words is List && words.isNotEmpty ? words.last : null;
    final end = sentence['end_time'] ?? (last is Map ? last['end_time'] : null);
    if (end is! int || end <= 0) return null;
    final begin = sentence['begin_time'];
    if (begin != null && (begin is! int || begin < 0 || begin >= end)) {
      return null;
    }
    final offset = Duration(milliseconds: end);
    return offset.inMilliseconds == end ? offset : null;
  }
}

typedef AliyunWebSocketConnector = Future<WebSocket> Function(
  String url, {
  Map<String, dynamic>? headers,
});

class DashScopeAliyunRealtimeAsrClient implements AliyunRealtimeAsrClient {
  final SpeechInputConfig _config;
  final AliyunRealtimeAsrMessageParser _parser;
  final AliyunWebSocketConnector _connector;
  final Duration? _pingInterval;
  final StreamController<AliyunAsrEvent> _eventController =
      StreamController<AliyunAsrEvent>.broadcast();
  final StreamController<Object> _errorController =
      StreamController<Object>.broadcast();
  final Random _random = Random();

  StreamSubscription<dynamic>? _socketSubscription;
  WebSocket? _socket;
  String? _taskId;
  Completer<void>? _ack;
  String? _waitingFor;
  bool _isClosed = false;

  /// Set [pingInterval] for sessions that can recover from a silent peer.
  /// Other sessions retain the WebSocket's default ping behavior.
  DashScopeAliyunRealtimeAsrClient({
    required SpeechInputConfig config,
    AliyunRealtimeAsrMessageParser parser =
        const AliyunRealtimeAsrMessageParser(),
    AliyunWebSocketConnector? connector,
    Duration? pingInterval,
  })  : _config = config,
        _pingInterval = pingInterval,
        _parser = parser,
        _connector = connector ?? _defaultConnector;

  @override
  Stream<AliyunAsrEvent> get events => _eventController.stream;

  @override
  Stream<Object> get errors => _errorController.stream;

  @override
  Future<void> close() async {
    if (_isClosed) {
      return;
    }
    _isClosed = true;
    final ack = _ack;
    if (ack != null && !ack.isCompleted) ack.complete();
    await _disconnect();
    await _eventController.close();
    await _errorController.close();
  }

  @override
  Future<void> connect() async {
    if (_isClosed) {
      throw StateError('aliyun_asr_client_closed');
    }
    if (_socket != null) {
      return;
    }

    final socket = await _connector(
      _config.endpoint,
      headers: {
        'Authorization': 'Bearer ${_config.apiKey}',
      },
    );
    if (_isClosed) {
      await socket.close();
      return;
    }
    _socket = socket;
    _socketSubscription = socket.listen(
      (data) {
        if (identical(socket, _socket)) _handleSocketMessage(data);
      },
      onError: (Object error) {
        if (identical(socket, _socket)) _fail(error);
      },
      onDone: () {
        if (identical(socket, _socket) && _waitingFor != 'finished') {
          _fail(StateError('aliyun_asr_socket_closed'));
        }
      },
    );

    _taskId = _generateTaskId();
    try {
      if (_pingInterval != null) socket.pingInterval = _pingInterval;
      await _sendAndWait(
          socket,
          'task-started',
          {
            'header': {
              'action': 'run-task',
              'task_id': _taskId,
              'streaming': 'duplex',
            },
            'payload': {
              'task_group': 'audio',
              'task': 'asr',
              'function': 'recognition',
              'model': 'paraformer-realtime-v2',
              'parameters': {
                'format': 'pcm',
                'sample_rate': _config.sampleRate,
                'language_hints': _config.languageHints,
              },
              'input': {},
            },
          },
          const Duration(seconds: 8));
    } catch (_) {
      await _disconnect();
      rethrow;
    }
  }

  @override
  Future<void> finish() async {
    final socket = _socket;
    final taskId = _taskId;
    if (socket == null || taskId == null) {
      return;
    }
    try {
      await _sendAndWait(
          socket,
          'task-finished',
          {
            'header': {
              'action': 'finish-task',
              'task_id': taskId,
              'streaming': 'duplex',
            },
            'payload': {
              'input': {},
            },
          },
          const Duration(seconds: 4));
    } finally {
      await _disconnect();
    }
  }

  // A successful socket write does not acknowledge the task. In particular,
  // final sentences may arrive between finish-task and task-finished.
  Future<void> _sendAndWait(WebSocket socket, String event,
      Map<String, Object> message, Duration limit) async {
    _waitingFor = event;
    final ack = _ack = Completer<void>();
    try {
      socket.add(jsonEncode(message));
      await ack.future.timeout(limit);
    } finally {
      _ack = null;
      _waitingFor = null;
    }
  }

  void _fail(Object error) {
    if (_isClosed || _socket == null) return;
    final ack = _ack;
    if (ack != null && !ack.isCompleted) {
      ack.completeError(error);
    } else {
      _errorController.add(error);
    }
    unawaited(_disconnect());
  }

  Future<void> _disconnect() async {
    final socket = _socket;
    final subscription = _socketSubscription;
    _socketSubscription = null;
    _socket = null;
    _taskId = null;
    await subscription?.cancel();
    if (socket != null) {
      // Retire the old socket without waiting for a peer close handshake.
      unawaited(socket.close().then<void>((_) {}, onError: (_) {}));
    }
  }

  @override
  Future<void> sendAudioFrame(Uint8List frame) async {
    final socket = _socket;
    if (socket == null) {
      throw StateError('aliyun_asr_socket_not_connected');
    }
    socket.add(frame);
  }

  String _generateTaskId() {
    // Paraformer echoes the same UUID in all events from a single task.
    final bytes = List.generate(16, (_) => _random.nextInt(256));
    bytes[6] = (bytes[6] & 0x0f) | 0x40;
    bytes[8] = (bytes[8] & 0x3f) | 0x80;
    final hex =
        bytes.map((byte) => byte.toRadixString(16).padLeft(2, '0')).join();
    return '${hex.substring(0, 8)}-${hex.substring(8, 12)}-'
        '${hex.substring(12, 16)}-${hex.substring(16, 20)}-${hex.substring(20)}';
  }

  void _handleSocketMessage(dynamic rawMessage) {
    if (rawMessage is! String) {
      return;
    }
    try {
      final decoded = jsonDecode(rawMessage);
      if (decoded is! Map<String, dynamic>) {
        return;
      }

      final header = decoded['header'];
      if (header is Map) {
        final eventName = (header['event'] as String? ?? '').trim();
        if (header['task_id'] != _taskId) return;
        final ack = _ack;
        if (eventName == _waitingFor && ack != null && !ack.isCompleted) {
          if (eventName == 'task-finished') _waitingFor = 'finished';
          ack.complete();
          return;
        }
        if (eventName == 'task-finished' && _waitingFor != 'finished') {
          _fail(StateError('aliyun_asr_task_ended_early'));
          return;
        }
        if (eventName == 'task-failed') {
          _fail(
            StateError(
              (header['error_message'] as String? ?? 'aliyun_asr_task_failed')
                  .trim(),
            ),
          );
          return;
        }
      }

      final parsed = _parser.parseMessage(decoded);
      if (parsed != null) {
        _eventController.add(parsed);
      }
    } catch (error) {
      _errorController.add(error);
    }
  }

  static Future<WebSocket> _defaultConnector(
    String url, {
    Map<String, dynamic>? headers,
  }) async {
    final connection = WebSocket.connect(url, headers: headers);
    try {
      return await connection.timeout(const Duration(seconds: 10));
    } on TimeoutException {
      unawaited(
          connection.then<void>((socket) => socket.close(), onError: (_) {}));
      rethrow;
    }
  }
}
