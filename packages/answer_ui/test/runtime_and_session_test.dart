import 'package:answer_ui/answer_ui.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('UiEvaluator & AnswerUiSession', () {
    test('resolves forward references and preserves user state across stream updates', () {
      final session = AnswerUiSession(catalog: standardAnswerUiCatalog);

      // Step 1: stream arrives with root + $days + slider, metric not defined yet
      session.update(r'''
$days = 5
root = Stack([s1, m1])
s1 = Slider($days, "天数", min: 1, max: 14, step: 1, unit: "天")
''', streaming: true);

      expect(session.tree, isNotNull);
      expect(session.tree!.hasPendingNodes, isTrue);
      final root1 = session.tree!.root as UiResolvedElement;
      expect(root1.children[0], isA<UiResolvedElement>());
      expect(root1.children[1], isA<UiResolvedPending>());

      // User drags slider mid-stream to 10 days!
      session.setState('days', 10);
      expect(session.readState('days'), 10);

      // Step 2: rest of program finishes streaming (re-declares $days = 5)
      session.update(r'''
$days = 5
root = Stack([s1, m1])
s1 = Slider($days, "天数", min: 1, max: 14, step: 1, unit: "天")
m1 = Metric("每日预算", round(3000 / $days), unit: "元/天")
''', streaming: false);

      // User's interactive choice MUST survive streaming & final takeover!
      expect(session.readState('days'), 10);
      expect(session.tree!.hasPendingNodes, isFalse);
      final root2 = session.tree!.root as UiResolvedElement;
      final metric = root2.children[1] as UiResolvedElement;
      expect(metric.typeName, 'Metric');
      expect(metric.props['value'], 300.0);
    });

    test('evaluates @Each, ternary, pure helpers, and @Draft/@Set actions', () {
      final session = AnswerUiSession(catalog: standardAnswerUiCatalog);
      session.update(r'''
$vip = false
items = [{name: "A", price: 100}, {name: "B", price: 250}]
root = Stack([
  Row(@Each(items, "it", Badge(it.name + ": " + it.price, tone: it.price > 150 ? "accent" : "default"))),
  Metric("总价", sum([100, 250]) * ($vip ? 0.8 : 1), unit: "元"),
  ActionButton("切换会员", @Toggle($vip)),
  ActionButton("带入草稿", @Draft("按当前总价 " + ($vip ? "VIP" : "普通") + " 继续"))
])
''', streaming: false);

      final root = session.tree!.root as UiResolvedElement;
      final row = root.children[0] as UiResolvedElement;
      expect(row.children, hasLength(2));
      expect((row.children[0] as UiResolvedElement).props['label'], 'A: 100');
      expect((row.children[1] as UiResolvedElement).props['tone'], 'accent');

      final metricBefore = root.children[1] as UiResolvedElement;
      expect(metricBefore.props['value'], 350.0);

      // Trigger @Toggle($vip)
      final toggleBtn = root.children[2] as UiResolvedElement;
      final hostAction1 =
          session.dispatchAction(toggleBtn.props['action'] as UiResolvedAction);
      expect(hostAction1, isNull);
      expect(session.readState('vip'), isTrue);

      final rootAfter = session.tree!.root as UiResolvedElement;
      expect((rootAfter.children[1] as UiResolvedElement).props['value'], 280.0);

      // Trigger @Draft(...)
      final draftBtn = rootAfter.children[3] as UiResolvedElement;
      final hostAction2 =
          session.dispatchAction(draftBtn.props['action'] as UiResolvedAction);
      expect(hostAction2, isA<AnswerUiInsertDraftAction>());
      expect(
        (hostAction2 as AnswerUiInsertDraftAction).text,
        '按当前总价 VIP 继续',
      );
    });

    test('degrades single invalid node gracefully while keeping sibling nodes intact', () {
      final session = AnswerUiSession(catalog: standardAnswerUiCatalog);
      session.update('''
root = Stack([good, unknown, badTone])
good = Title("完整标题")
unknown = MysteryWidget("保留可读文案")
badTone = Badge("标签", tone: "neon-purple")
''', streaming: false);

      final root = session.tree!.root as UiResolvedElement;
      expect(root.children, hasLength(3));
      expect((root.children[0] as UiResolvedElement).props['text'], '完整标题');
      expect((root.children[1] as UiResolvedFallback).text, '保留可读文案');
      // Invalid enum falls back to safe default token
      expect((root.children[2] as UiResolvedElement).props['tone'], 'default');
    });

    test('prevents infinite recursion on cyclic references', () {
      final session = AnswerUiSession(catalog: standardAnswerUiCatalog);
      session.update('''
root = Stack([a])
a = Stack([b])
b = Stack([a])
''', streaming: false);

      expect(session.tree, isNotNull);
      expect(
        session.tree!.diagnostics.any((d) => d.message.contains('Cyclic')),
        isTrue,
      );
    });

    test('projects readable plain text and generates bilingual A/B prompts', () {
      const source = r'''
$days = 3
root = Stack([
  Callout("结论", "推荐方案 A", tone: "tip"),
  BarChart([["南店", 128], ["西店", 173]], title: "本周销量", unit: "件"),
  Metric("天数", $days, unit: "天")
])
''';
      final projector = UiTextProjector(catalog: standardAnswerUiCatalog);
      final text = projector.projectSource(source);
      expect(text, contains('结论：推荐方案 A'));
      expect(text, contains('南店 · 128 件'));
      expect(text, contains('天数 · 3 天'));

      final promptA = UiPromptGenerator(
        catalog: standardAnswerUiCatalog,
        syntaxStyle: UiSyntaxStyle.positional,
      ).generate(
        locale: AnswerUiLocale.chinese,
        density: AnswerUiDensity.autoRich,
      );
      final promptB = UiPromptGenerator(
        catalog: standardAnswerUiCatalog,
        syntaxStyle: UiSyntaxStyle.mixedNamed,
      ).generate(
        locale: AnswerUiLocale.chinese,
        density: AnswerUiDensity.autoRich,
      );
      expect(promptA, contains('MediaCard(title, photo?:photoId'));
      expect(promptB, contains('MediaCard(title, photo?: photoId'));
      expect(promptA, contains('位置参数'));
      expect(promptB, contains('name: value'));
    });

    test('handles nested mortgage formulas and unquoted enum tokens cleanly', () {
      final session = AnswerUiSession(catalog: standardAnswerUiCatalog);
      session.update(r'''
$loan = 200
$years = 30
root = Stack([card], gap: md)
card = Card("月供试算", [grid, tip])
tip = Callout("提示", "等额本息估算", tone: tip)
grid = Grid([m1], columns: 2)
m1 = Metric(
  "参考月供",
  round(($loan * 10000) * (0.032 / 12 * pow(1 + 0.032 / 12, $years * 12)) / (pow(1 + 0.032 / 12, $years * 12) - 1)),
  unit: "元/月",
)
''', streaming: false);

      expect(session.tree!.diagnostics, isEmpty);
      final root = session.tree!.root as UiResolvedElement;
      expect(root.props['gap'], 'md');
      final card = root.children.first as UiResolvedElement;
      final grid = card.children[0] as UiResolvedElement;
      final tip = card.children[1] as UiResolvedElement;
      expect(tip.props['tone'], 'tip');
      final metric = grid.children.first as UiResolvedElement;
      expect(metric.props['value'], closeTo(8649, 10));
    });

    test('auto-seeds undeclared state bindings used by interactive controls', () {
      final session = AnswerUiSession(catalog: standardAnswerUiCatalog);
      session.update(r'''
root = Stack([seg, lbl])
seg = Segmented($scene, "使用场景", [["单日轻徒步", "day"], ["雨季重装", "rain"]])
lbl = Callout("推荐", $scene == "rain" ? "岩川 30L" : "松林 23L", "tip")
''', streaming: false);

      expect(session.tree!.diagnostics, isEmpty);
      expect(session.readState('scene'), 'day');
      final root = session.tree!.root as UiResolvedElement;
      expect((root.children[1] as UiResolvedElement).props['body'], '松林 23L');

      session.setState('scene', 'rain');
      final root2 = session.tree!.root as UiResolvedElement;
      expect((root2.children[1] as UiResolvedElement).props['body'], '岩川 30L');
    });

    test('auto-seeds positional Checklist/Tabs state and lets explicit late stream declarations take effect', () {
      final session = AnswerUiSession(catalog: standardAnswerUiCatalog);
      // Stream step 1: control arrives before explicit $tab = 1 declaration
      session.update(r'''
root = Stack([tabs, list])
tabs = Tabs(["概览", "细节"], [Text("A"), Text("B")], $tab)
list = Checklist([["带证件"]], "行前清单", $done)
''', streaming: true);

      expect(session.readState('tab'), 0);
      expect(session.readState('done'), 0);

      // Stream step 2: explicit $tab = 1 arrives later; user has not edited it
      session.update(r'''
$tab = 1
root = Stack([tabs, list])
tabs = Tabs(["概览", "细节"], [Text("A"), Text("B")], $tab)
list = Checklist([["带证件"]], "行前清单", $done)
''', streaming: false);

      expect(session.readState('tab'), 1);
      expect(session.readState('done'), 0);
    });

    test('projects nested Flowchart tuples into clean readable text without Dart brackets', () {
      const source = '''
root = Flowchart([["单日行程", ["雨天 → 岩川", "晴天 → 松林"]], "试背验证"])
''';
      final text = UiTextProjector(catalog: standardAnswerUiCatalog)
          .projectSource(source);
      expect(text, contains('单日行程：雨天 → 岩川 / 晴天 → 松林'));
      expect(text, isNot(contains('[')));
      expect(text, isNot(contains(']')));
    });
  });
}
