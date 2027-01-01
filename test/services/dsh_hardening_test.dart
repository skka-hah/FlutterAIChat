@Tags(['unit'])
library;

import 'dart:async';
import 'dart:convert';

import 'package:ai_chat/labs/dsh/dsh_projection.dart';
import 'package:ai_chat/labs/dsh/dsh_session_backend.dart';
import 'package:ai_chat/labs/dsh/gateway_transport.dart';
import 'package:ai_chat/models/chat/runtime_streaming_preview_state.dart';
import 'package:ai_chat/models/chat/send_message_request.dart';
import 'package:ai_chat/models/chat_message.dart';
import 'package:ai_chat/services/chat_backends/chat_backend_contract.dart';
import 'package:flutter_test/flutter_test.dart';

class _TestDshTransport implements DshTransport {
  StreamController<DshJson> events = StreamController<DshJson>.broadcast();
  final Map<String, StreamController<DshJson>> follows = {};
  final List<({String endpoint, DshJson args})> calls = [];
  final List<DshJson> replies = [];
  void Function(StreamController<DshJson> controller)? onEventsOpened;

  @override
  Future<DshJson> call(String endpoint, DshJson args) async {
    if (endpoint == r'$events/result') {
      replies.add(args);
      return const {};
    }
    calls.add((endpoint: endpoint, args: args));
    if (endpoint == 'session/prompt') return const {'accepted': true};
    return const {};
  }

  @override
  Stream<DshJson> open(String endpoint, DshJson args) {
    if (endpoint == r'$events') {
      events = StreamController<DshJson>.broadcast();
      onEventsOpened?.call(events);
      return events.stream;
    }
    final id = (args['request'] as DshJson)['address']['sessionId'] as String;
    return follows.putIfAbsent(id, StreamController<DshJson>.broadcast).stream;
  }

  @override
  Future<void> close() async {
    await events.close();
    for (final controller in follows.values) {
      await controller.close();
    }
  }
}

class _TestPresentation implements ChatBackendPresentationSink {
  String? cursor;
  List<ChatBackendPendingInteraction> pending = const [];
  int replaceHistoryCount = 0;

  @override
  void addMessage(ChatMessage message) {}

  @override
  void replaceHistory(ChatBackendHistoryPage page) {
    replaceHistoryCount += 1;
    cursor = page.nextCursor;
  }

  @override
  void replaceMessage(ChatMessage message) {}

  @override
  void setExecutionState(ChatBackendExecutionState state,
      {String? statusText}) {}

  @override
  void setPendingInteractions(
      List<ChatBackendPendingInteraction> interactions) {
    pending = interactions;
  }

  @override
  void setStreamingPreview(RuntimeStreamingPreviewState preview) {}
}

void main() {
  ChatBackendSession session(String id) => ChatBackendSession(
        appSessionId: 1,
        backendId: DshSessionBackend.id,
        backendSessionId: jsonEncode(['host', id]),
      );

  group('DSH backend & projection hardening', () {
    test('malformed user-questions/request replies next instead of throwing',
        () async {
      final transport = _TestDshTransport();
      final backend =
          DshSessionBackend(transport: transport, hostIdentity: 'host');
      addTearDown(backend.close);
      final view = _TestPresentation();
      backend.observeSession(session('s1'), view);

      transport.events
        ..add({'type': 'ready', 'clientId': 'c1'})
        ..add({
          'type': 'waterfall',
          'eventId': 'evt_bad_q',
          'agentId': 's1',
          'event': 'user-questions/request',
          'request': {
            'questions': [
              {'id': 123, 'question': null},
            ],
          },
        });
      await pumpEventQueue();

      expect(view.pending, isEmpty);
      expect(transport.replies, [
        {
          'clientId': 'c1',
          'eventId': 'evt_bad_q',
          'outcome': {'kind': 'next'},
        },
      ]);
    });

    test('snapshot with hasMore=false publishes null cursor even when first seq > 0',
        () async {
      final transport = _TestDshTransport();
      final backend =
          DshSessionBackend(transport: transport, hostIdentity: 'host');
      addTearDown(backend.close);
      final view = _TestPresentation();
      backend.observeSession(session('s1'), view);

      transport.follows['s1']!.add({
        'type': 'snapshot',
        'cursor': 5,
        'hasMore': false,
        'records': [
          {
            'type': 'event',
            'event': {
              'seq': 5,
              'type': 'user/message',
              'surfaceOp': 'append',
              'time': 1000,
              'data': {
                'source': {'kind': 'user'},
                'content': [
                  {'type': 'text', 'text': 'hello'},
                ],
              },
            },
          },
        ],
      });
      await pumpEventQueue();

      expect(view.replaceHistoryCount, 1);
      expect(view.cursor, isNull);
    });

    test('recreates ready completer when events stream disconnects and reopens',
        () async {
      final transport = _TestDshTransport();
      final backend =
          DshSessionBackend(transport: transport, hostIdentity: 'host');
      addTearDown(backend.close);
      final view = _TestPresentation();
      backend.observeSession(session('s1'), view);
      transport.events.add({'type': 'ready', 'clientId': 'c1'});
      await pumpEventQueue();

      // Drop $events stream — backend must require a fresh ready frame before sending.
      final reopened = Completer<StreamController<DshJson>>();
      transport.onEventsOpened = (controller) {
        if (!reopened.isCompleted) reopened.complete(controller);
      };
      await transport.events.close();
      await pumpEventQueue();

      final sendFuture = backend.sendMessage(
        session('s1'),
        const SendMessageRequest(text: 'queued while reconnecting'),
        view,
        onTurnCompleted: () {},
      );
      await pumpEventQueue();
      expect(transport.calls, isEmpty);

      final nextEvents =
          await reopened.future.timeout(const Duration(seconds: 5));
      nextEvents.add({'type': 'ready', 'clientId': 'c2'});
      await sendFuture.timeout(const Duration(seconds: 2));

      expect(transport.calls.single.endpoint, 'session/prompt');
    });

    test('DshProjection buffers streaming chunks with StringBuffer and finalizes block-end',
        () {
      final projection = DshProjection(sessionId: 's1');
      projection.applyFrame({
        'type': 'snapshot',
        'cursor': 0,
        'records': const <Map<String, dynamic>>[],
        'assistantStream': {'revision': 0},
      });
      projection.applyFrame({
        'type': 'assistant-stream',
        'frame': {
          'type': 'start',
          'revision': 1,
          'attemptId': 'att_1',
          'turn': 1,
          'step': 1,
          'startedAfterSeq': 0,
        },
      });
      for (var i = 0; i < 200; i++) {
        projection.applyFrame({
          'type': 'assistant-stream',
          'frame': {
            'type': 'chunk',
            'revision': i + 2,
            'attemptId': 'att_1',
            'index': i,
            'time': 1000 + i,
            'chunk': {'type': 'text-delta', 'index': 0, 'text': 'a'},
          },
        });
      }
      expect(projection.preview.messages.single.blocks.single.text, 'a' * 200);

      projection.applyFrame({
        'type': 'assistant-stream',
        'frame': {
          'type': 'chunk',
          'revision': 202,
          'attemptId': 'att_1',
          'index': 200,
          'time': 2000,
          'chunk': {
            'type': 'block-end',
            'index': 0,
            'block': {'type': 'text', 'text': 'finalized'},
          },
        },
      });
      final block = projection.preview.messages.single.blocks.single;
      expect(block.isCompleted, isTrue);
      expect(block.text, 'finalized');
    });
  });
}
