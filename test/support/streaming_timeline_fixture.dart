import 'package:ai_chat/models/chat/runtime_streaming_preview_state.dart';
import 'package:ai_chat/models/chat_message.dart';
import 'package:ai_chat/models/llm/streaming_message_event.dart';
import 'package:ai_chat/models/response/message_content_type.dart';

/// 200 completed turns, including 40 tool results and 10 HTML sources, then
/// one user question awaiting turn 604.
List<ChatMessage> streamingTimelineHistory() => [
      for (var i = 1; i <= 200; i++) ...[
        _user(i * 3, 'Question $i'),
        if (i % 5 == 0) _result(i * 3 + 1, artifact: i % 20 == 0),
        _answer(i * 3 + 2, 'Answer $i'),
      ],
      _user(603, 'Latest question'),
    ];

/// 120 deterministic snapshots, up to 11,520 characters by default.
List<RuntimeStreamingPreviewState> streamingTimelineUpdates() => [
      for (var i = 1; i <= 120; i++)
        streamingTimelinePreview('Example.' * (12 * i)),
    ];

final _time = DateTime.utc(2026);

ChatMessage _user(int id, String text) => ChatMessage(
      id: id,
      role: MessageRole.user,
      timestamp: _time.add(Duration(seconds: id)),
      text: text,
    );

ChatMessage _answer(int id, String text) => ChatMessage(
      id: id,
      role: MessageRole.assistant,
      timestamp: _time.add(Duration(seconds: id)),
      text: text,
      payloadJson: {'isFinalAnswer': true, 'logicalId': 'final:$id'},
    );

ChatMessage _result(int id, {required bool artifact}) => ChatMessage(
      id: id,
      role: MessageRole.assistant,
      timestamp: _time.add(Duration(seconds: id)),
      text: 'Done',
      contentType: MessageContentType.toolResult,
      payloadJson: {
        'status': 'success',
        'providerCallId': 'call-$id',
        'toolName': artifact ? 'create_visualization' : 'Read',
        if (artifact)
          'data': {
            'artifactId': 'art-$id',
            'sourcePath': 'demo-$id.html',
            'type': 'html',
          },
      },
    );

/// A single preview update for the currently selected chat.
RuntimeStreamingPreviewState streamingTimelinePreview(
  String text, {
  String streamTurnId = '604',
}) {
  final now = _time.add(const Duration(days: 1));
  return RuntimeStreamingPreviewState(messages: [
    RuntimeStreamingPreviewMessage(
      messageId: 'answer',
      streamTurnId: streamTurnId,
      createdAt: now,
      updatedAt: now,
      blocks: [
        RuntimeStreamingPreviewBlock(
          contentBlockId: 'answer:text',
          blockType: StreamingContentBlockType.text,
          text: text,
          createdAt: now,
          updatedAt: now,
        ),
      ],
    ),
  ]);
}
