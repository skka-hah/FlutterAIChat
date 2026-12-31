import 'package:ai_chat/models/chat/active_turn_status_presentation.dart';
import 'package:ai_chat/theme/app_theme.dart';
import 'package:ai_chat/widgets/chat_blocks/unified_turn_status_bar.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  testWidgets('creation shows received content, a stall, and resumed progress',
      (tester) async {
    Future<void> show(
            {required int count, required DateTime at, bool running = true}) =>
        tester.pumpWidget(MaterialApp(
          theme: AppTheme.light(),
          home: Scaffold(
              body: UnifiedTurnStatusBar(
                  isRunning: running,
                  status: ActiveTurnStatusPresentation(
                    phase: ActiveTurnStatusPhase.streamingResponse,
                    text: '正在创建应用',
                    turnId: 'turn',
                    toolName: 'create_application',
                    sourceKind: ActiveTurnStatusSourceKind.runtimePreview,
                    allowFloating: true,
                    startedAt: DateTime.now(),
                    receivedCharacters: count,
                    lastProgressAt: at,
                  ))),
        ));
    final semantics = tester.ensureSemantics();
    await show(count: 1200, at: DateTime.now());
    expect(find.bySemanticsLabel('仍在生成'), findsOneWidget);
    expect(find.textContaining('1200 字符'), findsOneWidget);
    expect(find.textContaining('%'), findsNothing);
    await show(
        count: 1200, at: DateTime.now().subtract(const Duration(seconds: 21)));
    await tester.pump(const Duration(seconds: 1));
    expect(find.textContaining('暂未收到新内容'), findsOneWidget);
    expect(find.bySemanticsLabel('暂未收到新内容'), findsOneWidget);
    await show(count: 2400, at: DateTime.now());
    expect(find.textContaining('2400 字符'), findsOneWidget);
    expect(find.textContaining('暂未收到新内容'), findsNothing);
    await show(count: 2400, at: DateTime.now(), running: false);
    expect(find.textContaining('2400 字符'), findsNothing);
    await tester.pumpWidget(const SizedBox.shrink());
    semantics.dispose();
  });
}
