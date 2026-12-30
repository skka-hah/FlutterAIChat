import 'package:ai_chat/models/debug/streaming_trace_snapshot.dart';
import 'package:ai_chat/theme/app_theme.dart';
import 'package:ai_chat/widgets/debug/streaming_trace_overlay_card.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  testWidgets(
      'timeline fits a narrow screen above the keyboard and scrolls as one',
      (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(320, 640);
    tester.view.viewInsets = const FakeViewPadding(bottom: 340);
    addTearDown(tester.view.reset);
    tester.platformDispatcher.textScaleFactorTestValue = 2;
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    final start = DateTime(2026, 5, 31, 12);
    StreamingTraceEntry entry(
      StreamingTraceStage stage,
      int ms,
      Map<String, dynamic> details,
    ) =>
        StreamingTraceEntry(
          eventId: '$ms',
          traceId: 'trace',
          stage: stage,
          timestamp: start.add(Duration(milliseconds: ms)),
          elapsedMsFromStart: ms,
          title: stage.name,
          details: details,
        );
    final snapshot = StreamingTraceSnapshot(
      traceId: 'trace',
      turnId: 'turn',
      status: StreamingTraceLifecycleStatus.completed,
      currentStage: StreamingTraceStage.finalTakeover,
      summaryText: '',
      startedAt: start,
      takeoverAt: start.add(const Duration(seconds: 3)),
      entries: [
        entry(StreamingTraceStage.uiFirstVisible, 200,
            {'source': 'final_response_text'}),
        entry(StreamingTraceStage.toolCallCompleted, 1000, {'outputReady': true}),
        entry(StreamingTraceStage.uiFirstVisible, 1400,
            {'source': 'artifact_final_preview'}),
        entry(StreamingTraceStage.finalTakeover, 3000,
            {'answerAvailable': true, 'previewText': '最终内容'}),
      ],
    );
    await tester.pumpWidget(MaterialApp(
      theme: AppTheme.dark(),
      home: Stack(
        children: [
          Positioned(
            top: 44,
            right: 16,
            child: StreamingTraceOverlayCard(snapshot: snapshot),
          ),
        ],
      ),
    ));
    final card = tester.getRect(find.byType(StreamingTraceOverlayCard));
    expect(card.left, greaterThanOrEqualTo(16));
    expect(card.bottom, lessThan(300));
    expect(find.text('已收到最终回复'), findsOneWidget);
    expect(find.textContaining('文字首次可见'), findsOneWidget);
    expect(find.textContaining('成果就绪'), findsOneWidget);
    expect(find.textContaining('图解首次可见'), findsOneWidget);
    expect(find.textContaining('终稿送达'), findsOneWidget);
    final title = find.text('Streaming Timeline');
    final initialY = tester.getTopLeft(title).dy;
    await tester.drag(
        find.byType(SingleChildScrollView), const Offset(0, -120));
    await tester.pumpAndSettle();
    expect(tester.getTopLeft(title).dy, lessThan(initialY));
    expect(tester.takeException(), isNull);
  });
}
