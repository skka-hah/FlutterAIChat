import 'package:ai_chat/theme/app_theme.dart';
import 'package:ai_chat/widgets/context_window/context_window_usage_indicator.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  testWidgets('usage entry exposes a labeled 44 point action before loading',
      (tester) async {
    var taps = 0;
    await tester.pumpWidget(MaterialApp(
      theme: AppTheme.light(),
      home: Scaffold(
        body: Center(child: ContextWindowUsageButton(onTap: () => taps++)),
      ),
    ));

    final usage = find.byKey(const ValueKey('context-window-usage-indicator'));
    expect(tester.getSize(usage).shortestSide, greaterThanOrEqualTo(44));
    final semantics = tester.ensureSemantics();
    try {
      expect(find.bySemanticsLabel('上下文用量'), findsOneWidget);
    } finally {
      semantics.dispose();
    }
    expect(find.byType(CircularProgressIndicator), findsNothing);
    await tester.tap(usage);
    expect(taps, 1);
  });
}
