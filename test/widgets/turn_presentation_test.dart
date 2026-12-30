import 'package:ai_chat/models/chat/active_turn_status_presentation.dart';
import 'package:ai_chat/models/chat/assistant_turn_block.dart';
import 'package:ai_chat/models/chat/chat_attachment.dart';
import 'package:ai_chat/models/chat/tool_workflow_step.dart';
import 'package:ai_chat/models/chat/turn_presentation.dart';
import 'package:ai_chat/models/chat_message.dart';
import 'package:ai_chat/models/tool/tool_result.dart';
import 'package:ai_chat/providers/chat_dependency_providers.dart';
import 'package:ai_chat/providers/turn_presentation_providers.dart';
import 'package:ai_chat/repositories/app_settings_repository.dart';
import 'package:ai_chat/services/presentation/turn_presentation_policy.dart';
import 'package:ai_chat/services/tool_ui_renderer_registry.dart';
import 'package:ai_chat/theme/app_theme.dart';
import 'package:ai_chat/widgets/animations/action_mark.dart';
import 'package:ai_chat/widgets/chat_blocks/unified_turn_status_bar.dart';
import 'package:ai_chat/widgets/chat_timeline/context_boundary_divider.dart';
import 'package:ai_chat/widgets/chat_timeline/process_group.dart';
import 'package:ai_chat/widgets/tool_renderers/create_artifact_guideline_tool_renderer.dart';
import 'package:ai_chat/widgets/tool_renderers/generate_image_tool_renderer.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

final _date = DateTime(2026);
AssistantTurnBlock _block(int i, {String? tool, bool failed = false}) =>
    AssistantTurnBlock(
      id: 'block-$i',
      turnId: 'test',
      sequence: i,
      createdAt: _date,
      updatedAt: _date,
      type: tool == null
          ? AssistantTurnBlockType.analysis
          : AssistantTurnBlockType.toolResultSummary,
      reasoningText: tool == null ? '思考 $i' : null,
      toolResult: tool == null
          ? null
          : ToolResult(
              toolName: tool,
              status: failed
                  ? ToolExecutionStatus.failure
                  : ToolExecutionStatus.success,
              data: {'filePath': '/workspaces/.default/$i.md'},
            ),
    );

const _policy = TurnPresentationPolicy(
    ToolUiRendererRegistry(renderers: [GenerateImageToolUiRenderer()]));

List<TurnSection> _sections(List<AssistantTurnBlock> blocks) =>
    _policy.organize(blocks: blocks, active: true, sourceFor: (_) => null);

void main() {
  test('actual Skill reads stay visible with ordinary tool work grouped', () {
    AssistantTurnBlock skill(int index, Map<String, dynamic> data) =>
        _block(index, tool: 'skill').copyWith(
          toolResult: ToolResult(
            toolName: 'skill',
            status: ToolExecutionStatus.success,
            data: data,
          ),
        );
    final catalog = skill(1, {
      'catalogEntries': ['review']
    });
    final actualRead = skill(2, {
      'skillId': 'review',
      'name': 'Review',
      'qualifiedPath': '/skills/installed/review',
      'reloadPerformed': true,
    });
    final reuse = skill(3, {
      'skillId': 'review',
      'name': 'Review',
      'qualifiedPath': '/skills/installed/review',
      'reloadPerformed': false,
    });
    final sections = _sections([catalog, actualRead, reuse]);
    expect(sections, hasLength(3));
    expect(sections[0].process?.blocks.single, same(catalog));
    expect(sections[1].block, same(actualRead));
    expect(sections[2].process?.blocks.single, same(reuse));
  });

  testWidgets('long context boundaries wrap at the centre of a narrow column',
      (tester) async {
    const caption = '已压缩历史上下文，保留最近的对话';
    await tester.pumpWidget(MaterialApp(
      theme: AppTheme.light(),
      home: const Scaffold(
        body: MediaQuery(
          data: MediaQueryData(textScaler: TextScaler.linear(2)),
          child: SizedBox(
              width: 264, child: ContextBoundaryDivider(text: caption)),
        ),
      ),
    ));
    expect(tester.takeException(), isNull);
    expect(tester.getSize(find.text(caption)).height, greaterThan(40));
    expect(tester.getCenter(find.text(caption)).dx, closeTo(132, 1));
  });

  test('only an active preparation groups unclassified streaming text', () {
    const policy = TurnPresentationPolicy(ToolUiRendererRegistry(renderers: [
      CreateArtifactGuidelineToolUiRenderer(),
      CreateArtifactGuidelineToolUiRenderer.application(),
    ]));
    TurnSection last(List<AssistantTurnBlock> blocks) => policy
        .organize(blocks: blocks, active: true, sourceFor: (_) => null)
        .last;
    final draft = _block(2).copyWith(
      type: AssistantTurnBlockType.finalResponse,
      text: '模型正在说明方法',
      reasoningText: '',
      payload: {'isRuntimePreview': true},
    );
    for (final tool in [
      'create_visualization__guideline',
      'create_application__guideline',
    ]) {
      final preparation = _block(0, tool: tool);
      final process = last([preparation, _block(1), draft]).process!;
      expect(process.blocks.last, same(draft));
      expect(
          process.view(TurnPresentationMode.smart, ProcessDisclosure.automatic),
          ProcessView.preview);
      expect(
          process.view(
              TurnPresentationMode.detailed, ProcessDisclosure.automatic),
          ProcessView.expanded);
      // Identical text must remain available as an answer, including after
      // an unsuccessful guide, another action, or a direct answer handoff.
      for (final blocks in [
        [_block(0, tool: tool, failed: true), draft],
        [preparation, _block(1, tool: 'Read'), draft],
        [preparation, draft.copyWith(turnId: 'next')],
        [preparation, draft.copyWith(payload: {})],
        [
          preparation,
          draft.copyWith(
              payload: {'isRuntimePreview': true, 'isFinalAnswer': true})
        ],
      ]) {
        expect(last(blocks).block, same(blocks.last));
      }
    }
  });

  test('only intermediate work groups, preserving order and visible outputs',
      () {
    final blocks = [
      _block(0).copyWith(text: '计划', payload: {'isTerminal': false}),
      _block(1, tool: 'Read'),
      _block(2, tool: 'generate_image'),
      _block(3, tool: 'Read', failed: true),
      _block(4, tool: 'Write'),
      _block(5).copyWith(type: AssistantTurnBlockType.structuredOutput),
      _block(6).copyWith(type: AssistantTurnBlockType.artifact),
      _block(7).copyWith(text: '普通回答', reasoningText: ''),
      _block(8),
    ];
    final sections = _sections(blocks);
    expect(sections.first.process!.blocks, blocks.take(2));
    expect(sections.first.process!.previewing, isTrue);
    expect(sections.map((s) => s.block).whereType<AssistantTurnBlock>(),
        blocks.sublist(2, 8));
    expect(sections.last.process!.blocks, [blocks.last]);
  });

  test('nonterminal marker cannot hide partial failures or attached work', () {
    final block = _block(0).copyWith(
      type: AssistantTurnBlockType.finalResponse,
      text: '保留已生成的部分',
      reasoningText: '',
      payload: {'isTerminal': false},
    );
    final message = ChatMessage(text: block.text!, role: MessageRole.assistant);
    for (final source in [
      message.copyWith(status: MessageStatus.failed),
      message.copyWith(status: MessageStatus.interrupted),
      message.copyWith(attachments: [
        ChatAttachment.image(
          localId: 'photo',
          fileName: 'photo.jpg',
          mimeType: 'image/jpeg',
          status: ChatAttachmentStatus.ready,
        ),
      ]),
    ]) {
      final sections = _policy
          .organize(blocks: [block], active: true, sourceFor: (_) => source);
      expect(sections.single.block, same(block));
    }
  });

  test('explicit answer with reasoning ends preview without changing source',
      () {
    final answer = _block(1).copyWith(
        type: AssistantTurnBlockType.finalResponse,
        text: '正文',
        payload: {'isFinalAnswer': true});
    final sections = _sections([_block(0, tool: 'Read'), answer]);
    expect(sections.first.process!.previewing, isFalse);
    expect(sections.first.process!.blocks.last.text, isEmpty);
    expect(sections.last.block!.text, '正文');
    expect(sections.last.block!.reasoningText, isEmpty);
    expect(answer.reasoningText, '思考 1');
  });

  test(
      'proposed reads stay grouped, confirmation and cancellation stay visible',
      () {
    AssistantTurnBlock step(ToolWorkflowStepStatus status,
            {bool confirm = false}) =>
        _block(1).copyWith(
            type: AssistantTurnBlockType.toolWorkflow,
            workflowSteps: [
              ToolWorkflowStep(
                stepId: 'lookup',
                turnId: 'test',
                toolName: 'Read',
                title: '',
                summary: '',
                status: status,
                requiresConfirmation: confirm,
              )
            ]);
    final running =
        _sections([_block(0), step(ToolWorkflowStepStatus.proposed)]);
    expect(running.single.process!.toolCalls, 1);
    for (final barrier in [
      step(ToolWorkflowStepStatus.proposed, confirm: true),
      step(ToolWorkflowStepStatus.awaitingConfirmation),
      step(ToolWorkflowStepStatus.cancelled),
      step(ToolWorkflowStepStatus.failed),
    ]) {
      expect(_sections([_block(0), barrier]).last.block, same(barrier));
    }
  });

  late AppSettingsRepository repository;
  late ProviderContainer container;
  late ValueNotifier<bool> active;
  late ScrollController scroll;

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    repository = AppSettingsRepository(await SharedPreferences.getInstance());
    container = ProviderContainer(overrides: [
      appSettingsRepositoryProvider.overrideWithValue(repository),
    ]);
    active = ValueNotifier(true);
    scroll = ScrollController();
    addTearDown(container.dispose);
    addTearDown(active.dispose);
    addTearDown(scroll.dispose);
  });

  Future<void> mount(WidgetTester tester,
      {int calls = 4, bool reduce = false, bool settle = true}) async {
    await tester.pumpWidget(UncontrolledProviderScope(
      container: container,
      child: MaterialApp(
          theme: AppTheme.light(),
          builder: (context, child) => MediaQuery(
              data: MediaQuery.of(context).copyWith(disableAnimations: reduce),
              child: child!),
          home: Scaffold(
            body: ListView(controller: scroll, children: [
              ValueListenableBuilder<bool>(
                  valueListenable: active,
                  builder: (_, running, __) => ProcessGroup(
                        identity: 'turn-1',
                        process: TurnProcess(previewing: running, blocks: [
                          for (var i = 1; i <= calls && i < 4; i++)
                            _block(i, tool: 'Read'),
                          _block(5).copyWith(
                              text: '读取后按字段归并', payload: {'isTerminal': false}),
                          if (calls == 4) _block(4, tool: 'Read')
                        ]),
                        buildTool: (_, __, ___) => const Text('文件详情'),
                      )),
              const SizedBox(height: 180),
              const Text('正文阅读位置'),
              const SizedBox(height: 1200),
            ]),
          )),
    ));
    if (settle) await tester.pumpAndSettle();
  }

  testWidgets('new preview rows grow in place and never paint over details',
      (tester) async {
    double height() => tester.getSize(find.byType(ProcessGroup)).height;
    await mount(tester, calls: 1);
    final first = height();
    await mount(tester, calls: 2, settle: false);
    expect(height(), first);
    await tester.pump(const Duration(milliseconds: 60));
    final partial = height();
    expect(partial, greaterThan(first));
    await tester.pumpAndSettle();
    expect(height(), greaterThan(partial));
    await mount(tester);
    final header = find.text('执行过程');
    final top = tester.getTopLeft(header).dy;
    final preview = height();
    await tester.tap(header);
    await tester.pump();
    expect(height(), preview);
    await tester.pump(const Duration(milliseconds: 40));
    expect(height(), greaterThan(preview));
    expect(find.textContaining(' · 4.md'), findsNothing);
    expect(find.text('文件详情'), findsNWidgets(4));
    expect(tester.getTopLeft(header).dy, top);
    await tester.pumpAndSettle();
  });

  testWidgets('closing releases focus and a reversal reuses one detail body',
      (tester) async {
    active.value = false;
    await mount(tester);
    final header = find.text('执行过程');
    final detail = find.text('文件详情');
    final labels = find.bySemanticsLabel(RegExp('文件详情'));
    double answer() => tester.getTopLeft(find.text('正文阅读位置')).dy;
    await tester.tap(header);
    await tester.pumpAndSettle();
    final open = answer();
    final first = tester.element(detail.first);
    final focus =
        tester.widget<EditableText>(find.byType(EditableText)).focusNode;
    focus.requestFocus();
    await tester.pump();
    expect(focus.hasFocus, isTrue);
    expect(detail.hitTestable(), findsNWidgets(4));
    expect(labels, findsWidgets);
    await tester.tap(header);
    await tester.pump();
    expect(focus.canRequestFocus, isFalse);
    expect(detail.hitTestable(), findsNothing);
    expect(labels, findsNothing);
    await tester.pump(const Duration(milliseconds: 80));
    final paused = answer();
    expect(paused, lessThan(open));
    await tester.tap(header);
    await tester.pump();
    expect(answer(), paused);
    await tester.pump(const Duration(milliseconds: 40));
    expect(detail, findsNWidgets(4));
    expect(tester.element(detail.first), same(first));
    expect(answer(), greaterThan(paused));
    await tester.pumpAndSettle();
    expect(answer(), open);
  });

  testWidgets('returning to an auto-collapsed header still animates on tap',
      (tester) async {
    await mount(tester);
    scroll.jumpTo(155);
    await tester.pumpAndSettle();
    active.value = false;
    await tester.pumpAndSettle();
    scroll.jumpTo(0);
    await tester.pumpAndSettle();
    double height() => tester.getSize(find.byType(ProcessGroup)).height;
    final closed = height();
    await tester.tap(find.text('执行过程'));
    await tester.pump();
    expect(height(), closed);
    await tester.pump(const Duration(milliseconds: 80));
    final opening = height();
    expect(opening, greaterThan(closed));
    await tester.pumpAndSettle();
    expect(height(), greaterThan(opening));
  });

  testWidgets('reduced motion finishes in place without replacing open details',
      (tester) async {
    active.value = false;
    await mount(tester);
    final header = find.text('执行过程');
    double height() => tester.getSize(find.byType(ProcessGroup)).height;
    final closed = height();
    await tester.tap(header);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));
    final partial = height();
    final first = tester.element(find.text('文件详情').first);
    await mount(tester, reduce: true, settle: false);
    final open = height();
    expect(open, greaterThan(partial));
    expect(tester.element(find.text('文件详情').first), same(first));
    await mount(tester, settle: false);
    expect(height(), open);
    expect(tester.element(find.text('文件详情').first), same(first));
    await tester.tap(header);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));
    await mount(tester, reduce: true, settle: false);
    expect(height(), closed);
    expect(find.text('文件详情'), findsNothing);
    await tester.pumpAndSettle();
  });

  testWidgets('reasoning uses the live status without duplicating its motion',
      (tester) async {
    const status = ActiveTurnStatusPresentation(
      phase: ActiveTurnStatusPhase.thinking,
      sourceKind: ActiveTurnStatusSourceKind.toolEvent,
      turnId: 'test',
      allowFloating: true,
      text: '正在思考',
    );
    await tester.pumpWidget(UncontrolledProviderScope(
      container: container,
      child: MaterialApp(
        theme: AppTheme.light(),
        home: Scaffold(
          body: ProcessGroup(
            identity: 'turn',
            activeStatus: status,
            process: TurnProcess(previewing: true, blocks: [_block(1)]),
            buildTool: (_, __, ___) => const SizedBox.shrink(),
            buildStatus: (_) => const UnifiedTurnStatusBar(status: status),
          ),
        ),
      ),
    ));
    expect(find.text('正在思考'), findsOneWidget);
    expect(find.text('思考 1'), findsNothing);
    final marks = tester.widgetList<ActionMark>(find.byType(ActionMark));
    expect(marks.where((mark) => mark.running), hasLength(1));
  });

  testWidgets('smart preview shares a live target with the status, then rests',
      (tester) async {
    const status = ActiveTurnStatusPresentation(
      phase: ActiveTurnStatusPhase.executingTool,
      sourceKind: ActiveTurnStatusSourceKind.toolEvent,
      turnId: 'test',
      allowFloating: true,
      text: '正在读取网页',
      toolName: 'fetch_webpage',
    );
    final reading = _block(1).copyWith(
      type: AssistantTurnBlockType.toolWorkflow,
      workflowSteps: const [
        ToolWorkflowStep(
          stepId: 'parallel',
          turnId: 'test',
          toolName: 'Read',
          title: '读取文件',
          summary: '',
          status: ToolWorkflowStepStatus.running,
          requiresConfirmation: false,
          details: {'filePath': 'notes.md'},
        ),
        ToolWorkflowStep(
          stepId: 'read',
          turnId: 'test',
          toolName: 'fetch_webpage',
          title: '读取网页',
          summary: '',
          status: ToolWorkflowStepStatus.running,
          requiresConfirmation: false,
          details: {'url': 'https://example.org/about'},
        ),
      ],
    );
    await tester.pumpWidget(UncontrolledProviderScope(
      container: container,
      child: MaterialApp(
        theme: AppTheme.dark(),
        home: Scaffold(
          body: ValueListenableBuilder<bool>(
            valueListenable: active,
            builder: (_, running, __) => ProcessGroup(
              identity: 'turn',
              activeStatus: running ? status : null,
              process: TurnProcess(previewing: running, blocks: [
                _block(0, tool: 'web_search'),
                if (running) reading else _block(1, tool: 'fetch_webpage'),
              ]),
              buildTool: (_, __, ___) => const SizedBox.shrink(),
              buildStatus: running
                  ? (target) =>
                      UnifiedTurnStatusBar(status: status, target: target)
                  : null,
            ),
          ),
        ),
      ),
    ));
    final marks = find.byType(ActionMark);
    expect(find.text('正在读取网页 · example.org'), findsOneWidget);
    expect(find.textContaining(' · notes.md'), findsOneWidget);
    expect(
        tester.widgetList<ActionMark>(marks).map((m) => (m.glyph, m.running)), [
      (ActionGlyph.process, false),
      (ActionGlyph.webSearch, false),
      (ActionGlyph.read, false),
      (ActionGlyph.webpage, true),
    ]);
    active.value = false;
    await tester.pumpAndSettle();
    expect(tester.widget<ActionMark>(marks).glyph, ActionGlyph.process);
    expect(tester.widget<ActionMark>(marks).running, isFalse);
    expect(tester.binding.hasScheduledFrame, isFalse);
  });

  testWidgets(
      'only an active process without a status line animates its header',
      (tester) async {
    Future<void> show(ActiveTurnStatusPhase? phase, {bool line = false}) async {
      final status = phase == null
          ? null
          : ActiveTurnStatusPresentation(
              phase: phase,
              sourceKind: ActiveTurnStatusSourceKind.toolEvent,
              turnId: 'test',
              allowFloating: true,
              text: '下一步',
            );
      await tester.pumpWidget(UncontrolledProviderScope(
        container: container,
        child: MaterialApp(
          theme: AppTheme.light(),
          home: Scaffold(
            body: ProcessGroup(
              identity: 'turn',
              activeStatus: status,
              process: TurnProcess(
                  previewing: true, blocks: [_block(1, tool: 'Read')]),
              buildTool: (_, __, ___) => const SizedBox.shrink(),
              buildStatus:
                  line ? (_) => UnifiedTurnStatusBar(status: status!) : null,
            ),
          ),
        ),
      ));
    }

    Iterable<ActionGlyph> running() => tester
        .widgetList<ActionMark>(find.byType(ActionMark))
        .where((mark) => mark.running)
        .map((mark) => mark.glyph);
    await show(ActiveTurnStatusPhase.planning, line: true);
    expect(running(), [ActionGlyph.thinking]);
    await show(ActiveTurnStatusPhase.planning);
    expect(running(), [ActionGlyph.process]);
    await show(ActiveTurnStatusPhase.queued);
    expect(running(), isEmpty);
    await show(null);
    expect(running(), isEmpty);
    await tester.pumpAndSettle();
    expect(tester.binding.hasScheduledFrame, isFalse);
  });

  testWidgets(
      'smart shows only three recent actions and collapses without moving the answer',
      (tester) async {
    await mount(tester);
    expect(find.textContaining('思考 5'), findsNothing);
    expect(find.textContaining('读取后按字段归并'), findsNothing);
    expect(find.textContaining(' · 1.md'), findsNothing);
    expect(find.textContaining(' · 2.md'), findsOneWidget);
    expect(find.textContaining(' · 3.md'), findsOneWidget);
    expect(find.textContaining(' · 4.md'), findsOneWidget);
    scroll.jumpTo(155);
    await tester.pumpAndSettle();
    final before = tester.getTopLeft(find.text('正文阅读位置')).dy;
    active.value = false;
    await tester.pumpAndSettle();
    expect(find.textContaining(' · 4.md'), findsNothing);
    expect(tester.getTopLeft(find.text('正文阅读位置')).dy, closeTo(before, 1));
  });

  testWidgets(
      'explicit expansion wins over completion, mode switch resets overrides and persists',
      (tester) async {
    await mount(tester);
    await tester.tap(find.text('执行过程'));
    await tester.pumpAndSettle();
    active.value = false;
    await tester.pumpAndSettle();
    expect(find.text('文件详情'), findsNWidgets(4));
    expect(find.text('思考 5\n读取后按字段归并'), findsOneWidget);
    await tester.tap(find.text('执行过程'));
    await tester.pumpAndSettle();
    expect(find.text('文件详情'), findsNothing);
    await tester.longPress(find.text('执行过程'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('详细'));
    await tester.pumpAndSettle();
    expect(find.text('文件详情'), findsNWidgets(4));
    expect(find.text('思考 5\n读取后按字段归并'), findsOneWidget);
    expect(repository.turnPresentationMode, TurnPresentationMode.detailed);
    expect(container.read(processDisclosureProvider), isEmpty);
    await container
        .read(turnPresentationModeProvider.notifier)
        .select(TurnPresentationMode.smart);
    await tester.pumpAndSettle();
    expect(find.text('文件详情'), findsNothing);
  });
}
