import 'package:ai_chat/models/debug/streaming_trace_snapshot.dart';
import 'package:ai_chat/providers/streaming_trace_providers.dart';
import 'package:ai_chat/services/debug/streaming_trace_recorder.dart';
import 'package:ai_chat/theme/app_theme.dart';
import 'package:ai_chat/widgets/chat_blocks/final_response_block.dart';
import 'package:ai_chat/widgets/markdown/flutter_markdown_impl.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  late StreamingTraceRecorder recorder;
  late ProviderContainer container;
  late ScrollController scroll;
  late List<Map<String, dynamic>> persisted;

  setUp(() {
    persisted = [];
    recorder = StreamingTraceRecorder(
      persistentLogger: (_, details) => persisted.add(details),
    );
    container = ProviderContainer(overrides: [
      selectedStreamingTraceNotifierProvider.overrideWithValue(recorder),
    ]);
    scroll = ScrollController();
    addTearDown(recorder.dispose);
    addTearDown(container.dispose);
    addTearDown(scroll.dispose);
  });

  Future<void> show(
    WidgetTester tester, {
    String text = 'First answer',
    String trace = 'trace-a',
    String turn = '1',
    bool streaming = true,
    bool hidden = false,
    double before = 0,
  }) async {
    await tester.pumpWidget(UncontrolledProviderScope(
      container: container,
      child: MaterialApp(
        theme: AppTheme.light(),
        home: Scaffold(
          body: SizedBox(
            width: 320,
            height: 140,
            child: SingleChildScrollView(
              controller: scroll,
              child: Column(children: [
                SizedBox(height: before),
                Offstage(
                    offstage: hidden,
                    child: FinalResponseBlock(
                      title: 'Report',
                      text: text,
                      streamTraceId: trace,
                      streamTurnId: turn,
                      isStreaming: streaming,
                      markdownCacheKey: 'same-row',
                      components: false,
                    )),
                const SizedBox(height: 400),
              ]),
            ),
          ),
        ),
      ),
    ));
  }

  List<StreamingTraceStage> visibleStages() => [
        for (final e in recorder.activeSnapshot?.entries ??
            const <StreamingTraceEntry>[])
          if (e.details['source'] == 'final_response_text') e.stage,
      ];
  const first = StreamingTraceStage.uiFirstVisible;
  const update = StreamingTraceStage.uiUpdated;

  testWidgets('a cached sliver waits for the first viewport intersection',
      (tester) async {
    await tester.pumpWidget(UncontrolledProviderScope(
      container: container,
      child: MaterialApp(
        theme: AppTheme.light(),
        home: Scaffold(
          body: SizedBox(
            height: 160,
            child: ListView(
              controller: scroll,
              cacheExtent: 400,
              children: const [
                SizedBox(height: 300),
                FinalResponseBlock(
                  title: '最终回答',
                  text: 'Cached response',
                  streamTraceId: 'trace-a',
                  streamTurnId: '1',
                  isStreaming: true,
                ),
                SizedBox(height: 350),
              ],
            ),
          ),
        ),
      ),
    ));
    expect(
        find.byType(FlutterMarkdownImpl, skipOffstage: false), findsOneWidget);
    expect(find.byType(FlutterMarkdownImpl), findsNothing);
    expect(visibleStages(), isEmpty);
    scroll.jumpTo(140);
    await tester.pump();
    expect(visibleStages(), isEmpty);
    scroll.jumpTo(150);
    await tester.pump();
    expect(visibleStages(), [first]);
  });

  testWidgets('a buffered update is visible only after the app resumes',
      (tester) async {
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    addTearDown(() => tester.binding
        .handleAppLifecycleStateChanged(AppLifecycleState.resumed));
    await show(tester);
    expect(visibleStages(), isEmpty);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pump();
    expect(visibleStages(), [first]);
  });

  testWidgets(
      'reports the first visible Markdown frame, not the title or cached content',
      (tester) async {
    await show(tester, before: 130);
    expect(tester.getTopLeft(find.text('Report')).dy, lessThan(140));
    expect(tester.getTopLeft(find.byType(FlutterMarkdownImpl)).dy,
        greaterThan(140));
    expect(visibleStages(), isEmpty);
    await show(tester, before: 130, text: 'Buffered answer');
    expect(visibleStages(), isEmpty);
    scroll.jumpTo(100);
    await tester.pump();
    expect(visibleStages(), [first]);
    expect(recorder.activeSnapshot!.entries.single.details['textLength'],
        'Buffered answer'.length);
    scroll.jumpTo(300);
    await tester.pump();
    await show(tester, before: 130, text: 'Later answer');
    expect(visibleStages(), [first]);
    scroll.jumpTo(100);
    await tester.pump();
    expect(visibleStages(), [first, update]);
    await tester.pump();
    expect(visibleStages(), [first, update]);
  });

  testWidgets(
      'one visible first frame per trace, even when the text is unchanged',
      (tester) async {
    await show(tester);
    expect(visibleStages(), [first]);
    await show(tester);
    expect(visibleStages(), [first]);
    recorder.recordStage(
        traceId: 'trace-b',
        turnId: '2',
        stage: StreamingTraceStage.turnStarted,
        timestamp: DateTime.now());
    await show(tester, trace: 'trace-b', turn: '2');
    expect(visibleStages(), [first]);
    await show(tester, trace: 'trace-b', turn: '2', text: 'Second answer');
    expect(visibleStages(), [first, update]);
    await tester.pumpWidget(const SizedBox.shrink());
    await show(tester, trace: 'trace-b', turn: '2', text: 'Second answer');
    expect(visibleStages().where((stage) => stage == first), hasLength(1));
  });

  testWidgets(
      'offstage, blank and completed responses do not leak a deferred frame',
      (tester) async {
    await show(tester, hidden: true);
    expect(visibleStages(), isEmpty);
    await show(tester, text: '   ');
    expect(visibleStages(), isEmpty);
    await show(tester, before: 400);
    await show(tester, before: 400, streaming: false);
    scroll.jumpTo(350);
    await tester.pump();
    expect(visibleStages(), isEmpty);
    await show(tester, before: 400);
    expect(visibleStages(), [first]);
    recorder.markCompleted(traceId: 'trace-a');
    await show(tester, text: 'Late change', before: 400);
    expect(visibleStages(), [first]);
    expect(recorder.activeSnapshot!.status,
        StreamingTraceLifecycleStatus.completed);
  });

  testWidgets(
      'persistent timing fields contain no answer text, and debug updates stay bounded',
      (tester) async {
    final long = 'Private content ' * 400;
    await show(tester, text: long);
    expect(visibleStages(), [first]);
    expect(persisted.single['textLength'], long.length);
    expect(persisted.single.containsKey('previewText'), isFalse);
    expect(persisted.single.toString(), isNot(contains('Private content')));
    await show(tester, text: '${long}end');
    final preview =
        recorder.activeSnapshot!.entries.last.details['previewText'] as String;
    expect(preview, startsWith('Private content'));
    expect(preview.length, lessThan(128));
    expect(persisted, hasLength(1));
  });
}
