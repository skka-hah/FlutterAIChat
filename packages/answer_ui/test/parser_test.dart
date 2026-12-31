import 'package:answer_ui/answer_ui.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  const parser = UiStreamingParser();

  group('UiStreamingParser', () {
    test('parses positional and mixed-named arguments seamlessly', () {
      const source = r'''
$days = 5
root = Stack([s1, s2, c1])
s1 = Slider($days, "天数", 1, 14, 1, "天")
s2 = Slider($days, "Days", min: 1, max: 14, step=1, unit: "d")
c1 = MediaCard("松林 23L", photo: "p1", badge: "最轻", specs: [["容量", "23L"], ["重量", "360g"]])
''';
      final program = parser.parse(source);
      expect(program.diagnostics, isEmpty);
      expect(program.hasPendingTail, isFalse);
      expect(program.stateDecls.keys, contains('days'));
      expect(program.bindings.keys, containsAll(['root', 's1', 's2', 'c1']));

      final s2Expr = program.bindings['s2']!.expression as UiCallExpr;
      expect(s2Expr.args[0].name, isNull);
      expect(s2Expr.args[1].name, isNull);
      expect(s2Expr.args[2].name, 'min');
      expect(s2Expr.args[3].name, 'max');
      expect(s2Expr.args[4].name, 'step');
      expect(s2Expr.args[5].name, 'unit');
    });

    test('supports multi-line expressions and comments', () {
      const source = '''
// Top-level layout
root = Card("预算分摊", [
  Callout("提示", "优先控制交通", tone: "tip"),
  Metric("总额", 3000, unit: "元"),
])
''';
      final program = parser.parse(source);
      expect(program.diagnostics, isEmpty);
      expect(program.hasExplicitRoot, isTrue);
      final call = program.rootBinding!.expression as UiCallExpr;
      expect(call.callee, 'Card');
    });

    test('holds incomplete trailing statement as pending during streaming', () {
      const partial1 = '''
root = Stack([a, b])
a = Title("东京 3 日行程")
b = MediaCard("浅草寺", subtitle: "历史地标
''';
      final p1 = parser.parse(partial1, streaming: true);
      expect(p1.diagnostics, isEmpty);
      expect(p1.hasPendingTail, isTrue);
      expect(p1.bindings.keys, containsAll(['root', 'a']));
      expect(p1.bindings.containsKey('b'), isFalse);

      const partial2 = '''
root = Stack([a, b])
a = Title("东京 3 日行程")
b = MediaCard("浅草寺", specs: [
  ["开放", "全天"],
''';
      final p2 = parser.parse(partial2, streaming: true);
      expect(p2.diagnostics, isEmpty);
      expect(p2.hasPendingTail, isTrue);
      expect(p2.bindings.keys, containsAll(['root', 'a']));
    });

    test('recovers from malformed completed line without discarding siblings', () {
      const source = '''
root = Stack([a, b])
a = Title("正常标题")
broken = @@@ invalid syntax (((
b = Caption("后续正常说明")
''';
      final program = parser.parse(source, streaming: false);
      expect(program.diagnostics, hasLength(1));
      expect(program.diagnostics.first.line, 3);
      expect(program.bindings.keys, containsAll(['root', 'a', 'b']));
    });

    test('enforces byte and statement limits safely', () {
      const tight = UiStreamingParser(
        limits: UiParserLimits(maxBytes: 120, maxStatements: 3),
      );
      final source = List.generate(10, (i) => 'n$i = Title("Line $i")').join('\n');
      final program = tight.parse(source);
      expect(program.exceededLimit, isTrue);
      expect(program.bindings.length, lessThanOrEqualTo(3));
    });

    test('tolerates stray closing quote immediately after numeric literals', () {
      const source = '''
root = Stack([tbl, tip])
tbl = DataTable(["年限", "月供", "省息"], [
  ["25 年", 9694, 20.6],
  ["20 年", 11294, 40.3"],
  ["15 年", 14005, 59.3]
], true)
tip = Callout("提示", "缩短年限可显著减少总利息", "tip")
''';
      final streamingProg = parser.parse(source, streaming: true);
      expect(streamingProg.diagnostics, isEmpty);
      expect(streamingProg.hasPendingTail, isFalse);
      expect(streamingProg.bindings.keys, containsAll(['root', 'tbl', 'tip']));

      final finalProg = parser.parse(source, streaming: false);
      expect(finalProg.diagnostics, isEmpty);
      expect(finalProg.bindings.keys, containsAll(['root', 'tbl', 'tip']));
    });

    test('guards deeply nested unary operators against stack overflow', () {
      final deepUnary = 'root = Metric("x", ${'!' * 64}true)';
      final program = parser.parse(deepUnary, streaming: false);
      expect(program.diagnostics, isNotEmpty);
    });
  });
}
