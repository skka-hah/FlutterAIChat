import 'package:ai_chat/models/agent/model_tool_call.dart';
import 'package:ai_chat/models/agent/chat_turn_step.dart';
import 'package:ai_chat/models/chat_event.dart';
import 'package:ai_chat/models/chat_message.dart';
import 'package:ai_chat/models/response/message_content_type.dart';
import 'package:ai_chat/models/tool/tool_result.dart';
import 'package:ai_chat/services/turn_delivery.dart';
import 'package:ai_chat/services/presentation/turn_sources.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test(
      'opted-in batch requires every result, an identity match and visible data',
      () {
    const calls = [
      ModelToolCall(
          toolName: 'generate_image',
          providerCallId: 'i',
          sequence: 1,
          arguments: {}),
      ModelToolCall(
          toolName: 'create_visualization',
          providerCallId: 'a',
          sequence: 2,
          arguments: {'id': 'viz', 'final_delivery': true}),
    ];
    ChatEvent result(int index, Map<String, dynamic> data) => ChatEvent(
          turnId: 3,
          groupId: 2,
          sequence: index + 1,
          eventType: ChatEventType.toolResult,
          payloadJson: {
            'status': 'success',
            'toolName': calls[index].toolName,
            'providerCallId': calls[index].providerCallId,
            'data': data
          },
        );
    final image = result(0, {
      'generatedImages': [
        {
          'localId': 'image',
          'status': 'ready',
          'localPath': '/workspaces/example/a.png'
        }
      ]
    });
    final artifact = result(1, {
      'sourcePath': '/workspaces/example/a.html',
      'bytes': 100,
      'artifactId': 'viz'
    });
    bool accepts(List<ChatEvent> results) =>
        TurnDelivery.verified(calls: calls, results: results, steps: const []);
    expect(accepts([artifact, image]), isTrue);
    expect(
        TurnDelivery.verified(
          calls: calls,
          results: [artifact, image],
          steps: [
            ChatTurnStep(
              turnId: 3,
              stepIndex: 1,
              toolName: 'create_application',
              toolArgsJson: const {},
              status: ChatTurnStepStatus.completed,
            ),
          ],
        ),
        isFalse);
    expect(accepts([image]), isFalse);
    expect(
        TurnDelivery.verified(
          calls: [calls.last, calls.last],
          results: [artifact, artifact],
          steps: const [],
        ),
        isFalse);
    expect(accepts([image, image]), isFalse);
    expect(accepts([result(0, {}), artifact]), isFalse);
    expect(
        accepts([
          image,
          result(1, {'artifactId': 'viz'})
        ]),
        isFalse);
  });

  test('application delivery requires a supported runtime and matching source',
      () {
    bool displayable(String extension, {String? runtime}) =>
        TurnDelivery.hasDisplayableResult(ToolResult(
          toolName: 'create_application',
          status: ToolExecutionStatus.success,
          data: {
            'artifactId': 'form',
            'title': '表单',
            'type': 'html',
            'bytes': 17,
            'instanceId': '0123456789abcdef0123456789abcdef',
            'sourcePath': '/workspaces/example/artifacts/form.$extension',
            'uses': <String>[],
            if (runtime != null) 'runtime': runtime,
          },
        ));

    expect(displayable('html'), isTrue);
    expect(displayable('jsx', runtime: 'react-18.3.1'), isTrue);
    expect(displayable('html', runtime: 'react-18.3.1'), isFalse);
    expect(displayable('html', runtime: 'three-0.180.0'), isTrue);
    expect(displayable('jsx', runtime: 'three-0.180.0'), isFalse);
    expect(displayable('html', runtime: 'three-0.181.0'), isFalse);
    expect(displayable('jsx', runtime: 'react-99.0.0'), isFalse);
    expect(displayable('jsx'), isFalse);
  });

  test(
      'source sheet uses retrieved pages only and skips failed or unsafe links',
      () {
    ChatMessage page(String url,
            {String tool = 'fetch_webpage',
            String status = 'success',
            String text = 'body'}) =>
        ChatMessage(
          role: MessageRole.assistant,
          contentType: MessageContentType.toolResult,
          text: '',
          payloadJson: {
            'toolName': tool,
            'status': status,
            'data': {'url': url, 'processedContent': text}
          },
        );
    final pages = referencesForTurn(answer: '回答', messages: [
      page('https://site.example/a#1'),
      page('https://site.example/a#2'),
      page('https://site.example/empty', text: ''),
      page('https://site.example/unread', tool: 'web_search'),
      page('https://site.example/error', status: 'failure'),
      page('javascript:alert(1)'),
    ]);
    expect(pages.sources.single.uri.toString(), 'https://site.example/a#1');
    expect(pages.sources.single.retrieved, isTrue);
    expect(pages.sources.single.cited, isFalse);
  });
}
