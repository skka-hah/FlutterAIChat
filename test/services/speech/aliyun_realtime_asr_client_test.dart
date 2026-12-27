import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:ai_chat/models/speech/speech_input_config.dart';
import 'package:ai_chat/services/speech/aliyun_realtime_asr_client.dart';
import 'package:ai_chat/services/speech/aliyun_speech_to_text_service.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('discarding the draft closes a late connection without sending audio',
      () async {
    final pending = Completer<WebSocket>();
    final client = DashScopeAliyunRealtimeAsrClient(
      config: const SpeechInputConfig(
        enabled: true,
        provider: 'aliyun',
        endpoint: 'wss://speech.example/ws',
        apiKey: 'test',
        sampleRate: 16000,
        languageHints: ['zh'],
      ),
      connector: (_, {headers}) => pending.future,
    );
    final socket = _LateSocket();
    final connect = client.connect();
    await client.close();
    pending.complete(socket);
    await connect;
    expect(socket.closed, isTrue);
  });

  test('waits for matching acknowledgements and opens a fresh next task',
      () async {
    final sockets = <_SessionSocket>[];
    final service = AliyunSpeechToTextService(
      client: DashScopeAliyunRealtimeAsrClient(
        config: const SpeechInputConfig(
          enabled: true,
          provider: 'aliyun',
          endpoint: 'wss://speech.example/ws',
          apiKey: 'test',
          sampleRate: 16000,
          languageHints: ['zh'],
        ),
        connector: (_, {headers}) async {
          final socket = _SessionSocket();
          sockets.add(socket);
          return socket;
        },
      ),
    );
    addTearDown(service.close);
    final results = <String>[];
    service.finalResults.listen(results.add);
    final errors = <Object>[];
    service.errors.listen(errors.add);
    for (final answer in ['一次', '二次']) {
      var started = false;
      final start = service.startSession().then((_) => started = true);
      await Future<void>.delayed(Duration.zero);
      final socket = sockets.last;
      expect(socket.operations, ['run-task']);
      expect(
          socket.task,
          matches(RegExp(
              r'^[a-f0-9]{8}-[a-f0-9]{4}-4[a-f0-9]{3}-[89ab][a-f0-9]{3}-[a-f0-9]{12}$')));
      socket.emit('task-started', task: 'previous');
      await Future<void>.delayed(Duration.zero);
      expect(started, isFalse);
      socket.emit('task-started');
      await start;
      var finished = false;
      final stop = service.finishSession().then((_) => finished = true);
      expect(socket.operations, ['run-task', 'finish-task']);
      socket.emit('result-generated', task: 'previous', text: '错误');
      socket.emit('task-finished', task: 'previous');
      await Future<void>.delayed(Duration.zero);
      expect(finished, isFalse);
      socket.emit('result-generated', text: answer);
      socket.emit('task-finished');
      await stop;
      await Future<void>.delayed(Duration.zero);
      expect(socket.closed, isTrue);
    }
    expect(sockets, hasLength(2));
    expect(sockets.first.task, isNot(sockets.last.task));
    expect(results, ['一次', '二次']);
    expect(errors, isEmpty);
  });

  test('an unexpected provider stop retires the task, allowing a new attempt',
      () async {
    final sockets = <_SessionSocket>[];
    final client = DashScopeAliyunRealtimeAsrClient(
      config: const SpeechInputConfig(
        enabled: true,
        provider: 'aliyun',
        endpoint: 'wss://speech.example/ws',
        apiKey: 'test',
        sampleRate: 16000,
        languageHints: ['zh'],
      ),
      connector: (_, {headers}) async {
        final socket = _SessionSocket();
        sockets.add(socket);
        return socket;
      },
    );
    addTearDown(client.close);
    final interrupted = client.errors.first;
    final start = client.connect();
    await Future<void>.delayed(Duration.zero);
    sockets.single.emit('task-started');
    await start;
    sockets.single.emit('task-finished');
    expect(await interrupted, isA<StateError>());
    await Future<void>.delayed(Duration.zero);
    expect(sockets.single.closed, isTrue);
    final retry = client.connect();
    await Future<void>.delayed(Duration.zero);
    expect(sockets, hasLength(2));
    sockets.last.emit('task-failed');
    await expectLater(retry, throwsStateError);
    expect(sockets.last.closed, isTrue);
  });

  group('AliyunRealtimeAsrMessageParser', () {
    test('ignores task-started lifecycle event', () {
      final event = const AliyunRealtimeAsrMessageParser().parseMessage({
        'header': {
          'event': 'task-started',
        },
      });

      expect(event, isNull);
    });

    test('maps non-final result-generated payload into partial event', () {
      final event = const AliyunRealtimeAsrMessageParser().parseMessage({
        'header': {
          'event': 'result-generated',
        },
        'payload': {
          'output': {
            'sentence': {
              'text': '明天上午',
              'sentence_end': false,
            },
          },
        },
      });

      expect(event, isNotNull);
      expect(event!.type, AliyunAsrEventType.partial);
      expect(event.text, '明天上午');
    });

    test('maps final result-generated payload into final event', () {
      final event = const AliyunRealtimeAsrMessageParser().parseMessage({
        'header': {
          'event': 'result-generated',
        },
        'payload': {
          'output': {
            'sentence': {
              'text': '明天上午十点开会',
              'sentence_end': true,
            },
          },
        },
      });

      expect(event, isNotNull);
      expect(event!.type, AliyunAsrEventType.finalResult);
      expect(event.text, '明天上午十点开会');
    });

    test('ignores result-generated payload with blank text', () {
      final event = const AliyunRealtimeAsrMessageParser().parseMessage({
        'header': {
          'event': 'result-generated',
        },
        'payload': {
          'output': {
            'sentence': {
              'text': '   ',
              'sentence_end': false,
            },
          },
        },
      });

      expect(event, isNull);
    });
  });
}

class _LateSocket extends Fake implements WebSocket {
  bool closed = false;

  @override
  Future<void> close([int? code, String? reason]) async {
    closed = true;
  }
}

class _SessionSocket extends _LateSocket {
  final _events = StreamController<dynamic>();
  final operations = <String>[];
  String? task;

  @override
  void add(dynamic data) {
    final header = jsonDecode(data as String)['header'];
    operations.add(header['action'] as String);
    task ??= header['task_id'] as String;
    expect(header['task_id'], task);
  }

  void emit(String event, {String? task, String? text}) {
    _events.add(jsonEncode({
      'header': {'event': event, 'task_id': task ?? this.task},
      if (text != null)
        'payload': {
          'output': {
            'sentence': {
              'text': text,
              'sentence_end': true,
            }
          }
        },
    }));
  }

  @override
  StreamSubscription<dynamic> listen(
    void Function(dynamic)? onData, {
    Function? onError,
    void Function()? onDone,
    bool? cancelOnError,
  }) =>
      _events.stream.listen(onData,
          onError: onError, onDone: onDone, cancelOnError: cancelOnError);

  @override
  Future<void> close([int? code, String? reason]) async {
    await super.close(code, reason);
    await _events.close();
  }
}
