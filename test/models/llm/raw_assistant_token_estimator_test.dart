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
