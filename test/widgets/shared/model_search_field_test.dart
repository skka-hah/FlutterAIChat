import 'package:ai_chat/models/llm/llm_provider_model.dart';
import 'package:ai_chat/theme/app_theme.dart';
import 'package:ai_chat/widgets/shared/model_search_field.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('local model filter matches ID and alias, in either case', () {
    const model = LlmProviderModel(id: 'vendor-X/chat-3', name: '常用模型');
    for (final query in ['  ', '常用', 'CHAT-3', '模型  vendor-x', '3 常用']) {
      expect(matchesModel(model, query), isTrue);
    }
    expect(matchesModel(model, 'chat-4'), isFalse);
  });

  testWidgets('clear keeps the search field focused and uses a full tap target',
      (tester) async {
    final results = <String>[];
    await tester.pumpWidget(MaterialApp(
        theme: AppTheme.light(),
        home: Scaffold(
            body: Center(
                child: SizedBox(
                    width: 206,
                    child: MediaQuery(
                      data: const MediaQueryData(
                          textScaler: TextScaler.linear(2)),
                      child: ModelSearchField(onChanged: results.add),
                    ))))));
    final input = find.byType(TextField);
    final editor = tester.widget<EditableText>(find.byType(EditableText));
    expect(editor.focusNode.hasFocus, isFalse);
    await tester.enterText(input, 'foo');
    await tester.pump();
    final clear = find.byTooltip('清除搜索');
    expect(tester.getSize(clear).shortestSide, greaterThanOrEqualTo(44));
    await tester.tap(clear);
    await tester.pump();
    expect(editor.focusNode.hasFocus, isTrue);
    expect(results, ['foo', '']);
    expect(tester.takeException(), isNull);
  });
}
