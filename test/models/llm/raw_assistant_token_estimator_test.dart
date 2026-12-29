import 'package:ai_chat/models/llm/raw_assistant_token_estimator.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  const estimator = RawAssistantTokenEstimator();

  int estimate(Map<String, dynamic> fields) =>
      estimator.estimate({'role': 'assistant', ...fields});

  const answer = 'The train leaves at noon.';
  const reasoning = 'Compare morning and afternoon departures.';

  test('正文变长时估算值增加', () {
    final baseline = estimate({'content': answer});
    expect(baseline, greaterThan(0));
    expect(estimate({'content': '$answer $reasoning'}), greaterThan(baseline));
  });

  test('正文和 reasoning_content 分别计入估算', () {
    final both = estimate({'content': answer, 'reasoning_content': reasoning});
    expect(both, greaterThan(estimate({'content': answer})));
    expect(both, greaterThan(estimate({'reasoning_content': reasoning})));
  });

  test('正文为空时也统计每个工具的 function.arguments', () {
    int estimateCalls(List<String> arguments) => estimate({
          'content': null,
          'tool_calls': [
            for (final args in arguments)
              {
                'function': {'name': 'search', 'arguments': args},
              },
          ],
        });

    const first = '{"q":"morning departures"}';
    const second = '{"q":"afternoon departures"}';
    final both = estimateCalls([first, second]);
    expect(estimateCalls([first]), greaterThan(0));
    expect(both, greaterThan(estimateCalls(['', second])));
    expect(both, greaterThan(estimateCalls([first, ''])));
  });

  test('分块正文中每个 text 字段都计入估算', () {
    int estimateParts(String first, String second) => estimate({
          'content': [
            {'type': 'text', 'text': first},
            {'type': 'text', 'text': second},
          ],
        });

    final both = estimateParts(answer, reasoning);
    expect(both, greaterThan(estimateParts('', reasoning)));
    expect(both, greaterThan(estimateParts(answer, '')));
  });

  test('Responses 回放中多条消息、多个正文块和工具参数都占用预算', () {
    final repeated = answer * 400;
    const args = '{"query":"morning departures"}';
    final output = [
      {
        'type': 'message',
        'content': [
          {'type': 'output_text', 'text': repeated},
          {'type': 'output_text', 'text': answer},
        ],
      },
      {'type': 'function_call', 'name': 'search', 'arguments': args},
      {
        'type': 'message',
        'content': [
          {'type': 'output_text', 'text': reasoning},
        ],
      },
    ];
    expect(
      estimator.estimate({'output': output}),
      estimate({'content': '$repeated$answer$args$reasoning'}),
    );
  });

  test('Responses 不回放的推理摘要、元数据和无效项不占预算', () {
    expect(
      estimator.estimate({
        'output': [
          null,
          {
            'type': 'reasoning',
            'summary': [
              {'type': 'summary_text', 'text': reasoning},
            ],
          },
          {
            'type': 'message',
            'content': [
              {'type': 'other', 'text': reasoning},
              {'type': 'output_text', 'text': answer, 'annotations': reasoning},
            ],
          },
          {'type': 'other', 'arguments': reasoning},
        ],
      }),
      estimate({'content': answer}),
    );
  });

  test('Anthropic 回放的思考块和嵌套工具输入都占用预算', () {
    final text = {'type': 'text', 'text': answer};
    final thinking = {'type': 'thinking', 'thinking': reasoning};
    final tool = {
      'type': 'tool_use',
      'input': {
        'filters': [
          {'description': answer * 400},
        ],
      },
    };
    final withThinking = estimate({
      'content': [text, thinking]
    });
    expect(
        withThinking,
        greaterThan(estimate({
          'content': [text]
        })));
    expect(
      estimate({
        'content': [text, thinking, tool]
      }),
      greaterThan(withThinking + estimate({'content': answer * 390})),
    );
  });

  test('Chat Completions 的分块内容和推理别名也计入回放估算', () {
    for (final field in ['reasoning', 'thinking']) {
      expect(
        estimate({
          'content': [
            {'type': 'text', 'content': answer},
          ],
          field: reasoning,
        }),
        estimate({'content': answer, 'reasoning_content': reasoning}),
      );
    }
  });

  test('未知字段不影响正文估算', () {
    expect(
      estimate({'content': answer, 'future_provider_field': reasoning}),
      estimate({'content': answer}),
    );
  });

  test('空 map 返回 0', () {
    expect(estimator.estimate(const {}), 0);
  });
}
