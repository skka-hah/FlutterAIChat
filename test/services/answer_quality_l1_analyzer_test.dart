@Tags(['unit'])
library;

import 'dart:convert';
import 'dart:io';

import 'package:ai_chat/models/chat_event.dart';
import 'package:flutter_test/flutter_test.dart';

import '../testing/answer_quality_eval/answer_quality_l1_analyzer.dart';

void main() {
  const analyzer = AnswerQualityL1Analyzer();

  group('AnswerQualityL1Analyzer', () {
    test('detects reactive state mutation on a valid interactive Answer UI block',
        () {
      const answer = r'''
按每天往返两趟计算：

```ui
$fare = 3
$days = 22
root = Card("通勤试算", [s1, s2, m1])
s1 = Segmented($fare, "单程票价", [["3 元", 3], ["5 元", 5]])
s2 = Slider($days, "天数", 1, 30, 1, "天")
m1 = Metric("月花费", 2 * $fare * $days, "元")
```
''';
      final report = analyzer.analyze(
        answer: answer,
        events: const [],
        expectRichUi: true,
        expectInteractive: true,
        expectVisualization: false,
        isRestraintControl: false,
        allowTools: false,
      );

      expect(report.passed, isTrue, reason: report.failures.join(', '));
      expect(report.uiBlockCount, 1);
      expect(report.hasState, isTrue);
      expect(report.hasInteractiveControl, isTrue);
      expect(report.stateMutatesOutput, isTrue);
      expect(report.usedComponents, containsAll(['Card', 'Slider', 'Metric']));
    });

    test('fails when an interactive calculator declares state that never affects output',
        () {
      const answer = r'''
```ui
$days = 22
root = Card("静态卡片", [Slider($days, "天数", 1, 30, 1, "天"), Metric("月花费", 132, "元")])
```
''';
      final report = analyzer.analyze(
        answer: answer,
        events: const [],
        expectRichUi: true,
        expectInteractive: true,
        expectVisualization: false,
        isRestraintControl: false,
        allowTools: false,
      );

      expect(report.passed, isFalse);
      expect(report.failures, contains('reactive_state_did_not_mutate_output'));
    });

    test('enforces strict restraint on negative control cases', () {
      const cleanAnswer = '层叠的木构件托起屋檐。';
      final clean = analyzer.analyze(
        answer: cleanAnswer,
        events: const [],
        expectRichUi: false,
        expectInteractive: false,
        expectVisualization: false,
        isRestraintControl: true,
        allowTools: false,
      );
      expect(clean.passed, isTrue);

      const bloatedAnswer = '''
```ui
root = Callout("改写", "层叠的木构件托起屋檐。", "tip")
```
''';
      final bloated = analyzer.analyze(
        answer: bloatedAnswer,
        events: const [],
        expectRichUi: false,
        expectInteractive: false,
        expectVisualization: false,
        isRestraintControl: true,
        allowTools: false,
      );
      expect(bloated.passed, isFalse);
      expect(bloated.failures, contains('restraint_violated_ui_blocks:1'));
    });

    test('flags tool errors and ungrounded URLs in final answers', () {
      final toolErrEvent = ChatEvent(
        turnId: 1,
        groupId: 1,
        sequence: 1,
        eventType: ChatEventType.toolError,
        content: '请提供不超过 4 个有效查询词',
        payloadJson: const {
          'toolName': 'web_search',
          'status': 'failure',
          'summary': '请提供不超过 4 个有效查询词',
        },
        createdAt: DateTime(2027, 1, 2),
      );

      final report = analyzer.analyze(
        answer: '参考这里：[伪造链接](https://unverified.example/trip)',
        events: [toolErrEvent],
        expectRichUi: false,
        expectInteractive: false,
        expectVisualization: false,
        isRestraintControl: false,
        allowTools: true,
      );

      expect(report.passed, isFalse);
      expect(report.failures, contains('tool_errors:1'));
      expect(report.failures, contains('ungrounded_citations:1'));
    });

    test('distinguishes create_application tier mismatch and allows final_delivery visuals',
        () {
      final appEvent = ChatEvent(
        turnId: 1,
        groupId: 1,
        sequence: 1,
        eventType: ChatEventType.toolResult,
        content: 'ok',
        payloadJson: const {
          'toolName': 'create_application',
          'status': 'success',
          'data': {'id': 'commute-app'},
        },
        createdAt: DateTime(2027, 1, 2),
      );
      final appMismatch = analyzer.analyze(
        answer: '点击上方应用卡片即可使用。',
        events: [appEvent],
        expectRichUi: true,
        expectInteractive: true,
        expectVisualization: false,
        isRestraintControl: false,
        allowTools: false,
      );
      expect(appMismatch.passed, isFalse);
      expect(appMismatch.applicationCount, 1);
      expect(
        appMismatch.failures,
        contains('tier_mismatch_used_create_application_instead_of_native_ui'),
      );

      final vizEvent = ChatEvent(
        turnId: 2,
        groupId: 1,
        sequence: 1,
        eventType: ChatEventType.toolResult,
        content: 'ok',
        payloadJson: const {
          'toolName': 'create_visualization',
          'status': 'success',
          'data': {'id': 'moon-viz', 'type': 'html'},
        },
        createdAt: DateTime(2027, 1, 2),
      );
      final finalDeliveryViz = analyzer.analyze(
        answer: '',
        events: [vizEvent],
        expectRichUi: false,
        expectInteractive: true,
        expectVisualization: true,
        isRestraintControl: false,
        allowTools: true,
      );
      expect(finalDeliveryViz.passed, isTrue);
    });

    test('eval dataset and rubric files maintain balanced Dev/Holdout splits and weights',
        () {
      final dataset = jsonDecode(
        File('test/testing/answer_quality_eval/cases.json').readAsStringSync(),
      ) as Map<String, dynamic>;
      final cases = (dataset['cases'] as List).cast<Map<String, dynamic>>();
      final ids = cases.map((c) => c['id'] as String).toSet();
      expect(ids.length, cases.length);

      final devCount = cases.where((c) => c['split'] == 'dev').length;
      final holdoutCount = cases.where((c) => c['split'] == 'holdout').length;
      expect(devCount, 12);
      expect(holdoutCount, 6);

      final rubric = jsonDecode(
        File('test/testing/answer_quality_eval/rubric.json').readAsStringSync(),
      ) as Map<String, dynamic>;
      final criteria =
          (rubric['criteria'] as List).cast<Map<String, dynamic>>();
      final weightSum =
          criteria.fold<int>(0, (sum, c) => sum + (c['weight'] as int));
      expect(weightSum, 100);
      expect(
        AnswerQualityL1Analyzer.measureDefaultSystemPromptChars(),
        greaterThan(1000),
      );
    });
  });
}
