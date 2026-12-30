import 'dart:async';

import 'package:ai_chat/theme/app_theme.dart';
import 'package:ai_chat/widgets/animations/action_mark.dart';
import 'package:ai_chat/models/chat_turn.dart';
import 'package:ai_chat/models/debug/debug_cache_panel_projection.dart';
import 'package:ai_chat/models/debug/debug_turn_inspector_context_section.dart';
import 'package:ai_chat/models/debug/debug_turn_inspector_projection.dart';
import 'package:ai_chat/models/debug/debug_turn_inspector_timeline_entry.dart';
import 'package:ai_chat/models/debug/debug_turn_option.dart';
import 'package:ai_chat/models/debug/llm_cache_request_record.dart';
import 'package:ai_chat/models/debug/llm_cache_stats_bucket.dart';
import 'package:ai_chat/models/debug/llm_cache_stats_summary.dart';
import 'package:ai_chat/providers/chat_dependency_providers.dart';
import 'package:ai_chat/services/debug/llm_cache_stats_service.dart';
import 'package:ai_chat/widgets/debug/debug_turn_inspector_sheet.dart';
import 'package:ai_chat/widgets/debug/model_cache_panel.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  testWidgets('large text keeps each cache request metric beside its label',
      (tester) async {
    await tester.binding.setSurfaceSize(const Size(320, 720));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    tester.platformDispatcher.textScaleFactorTestValue = 2;
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    SharedPreferences.setMockInitialValues({
      'debug.turn_inspector.last_tab_index': 3,
    });
    final preferences = await SharedPreferences.getInstance();
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          sharedPreferencesProvider.overrideWithValue(preferences),
        ],
        child: MaterialApp(
          theme: AppTheme.dark(),
          home: Scaffold(
            body: DebugTurnInspectorSheet(
              groupId: 7,
              initialProjection: _buildProjection(),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(tester.widget<TabBar>(find.byType(TabBar)).isScrollable, isTrue);
    for (var i = 0; i < 12 && find.text('输入 100').evaluate().isEmpty; i++) {
      await tester.drag(find.byType(ListView).last, const Offset(0, -400));
      await tester.pumpAndSettle();
    }
    expect(find.text('输入 100'), findsOneWidget);
    expect(find.text('读取 60'), findsOneWidget);
    expect(find.textContaining('900 ms'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('turn selection stays consistent through a failed read and retry',
      (tester) async {
    SharedPreferences.setMockInitialValues({});
    final preferences = await SharedPreferences.getInstance();
    await tester.binding.setSurfaceSize(const Size(320, 540));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final firstRead = Completer<DebugTurnInspectorProjection>();
    final turns = [
      ..._buildProjection().turnOptions,
      DebugTurnOption(
        turnId: 2,
        status: 'awaitingToolConfirmation',
        updatedAt: DateTime(2026, 5, 5, 12, 1),
        userInputPreview: 'next',
      ),
    ];
    final current = DebugTurnInspectorProjection(
      turnOptions: turns,
      selectedTurnId: 1,
      activeTurnOverview: null,
      timelineEntries: const [],
      contextSections: const [],
    );
    final calls = <int?>[];
    await tester.pumpWidget(ProviderScope(
      overrides: [sharedPreferencesProvider.overrideWithValue(preferences)],
      child: MaterialApp(
        theme: AppTheme.dark(),
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(context)
              .copyWith(textScaler: const TextScaler.linear(2)),
          child: child!,
        ),
        home: Scaffold(
            body: DebugTurnInspectorSheet(
          groupId: 7,
          initialProjection: current,
          projectionLoader: (_, id) async {
            calls.add(id);
            return calls.length == 1
                ? await firstRead.future
                : current.copyWithSelectedTurn(2);
          },
        )),
      ),
    ));
    await tester.tap(find.byTooltip('查看轮次'));
    await tester.pumpAndSettle();
    await tester.tap(find.textContaining('#2').last);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    expect(find.byType(ActionMark), findsOneWidget);
    expect(find.textContaining('#1'), findsOneWidget);
    await tester.tap(find.byTooltip('读取中'));
    expect(calls, [2]);
    firstRead.completeError(StateError('fetch failed'));
    await tester.pumpAndSettle();
    expect(find.textContaining('#1'), findsOneWidget);
    expect(find.byType(ActionMark), findsNothing);
    await tester.tap(find.text('重试'));
    await tester.pumpAndSettle();
    expect(calls, [2, 2]);
    expect(find.textContaining('#2'), findsOneWidget);
    expect(find.text('重试'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('debug inspector restores the last opened tab', (tester) async {
    SharedPreferences.setMockInitialValues({
      'debug.turn_inspector.last_tab_index': 2,
    });
    final preferences = await SharedPreferences.getInstance();

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          sharedPreferencesProvider.overrideWithValue(preferences),
        ],
        child: MaterialApp(
          theme: AppTheme.light(),
          home: Scaffold(
            body: SizedBox(
              height: 1800,
              child: DebugTurnInspectorSheet(
                groupId: 7,
                initialProjection: _buildProjection(),
                projectionLoader: (groupId, selectedTurnId) async {
                  return _buildProjection();
                },
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('Context'), findsOneWidget);
    await tester.tap(find.text('Context'));
    await tester.pumpAndSettle();
    expect(
        find.text(
            'core rule line 1\n\nplanner stage line 2\n\nuser prompt line 3'),
        findsOneWidget);
  });

  testWidgets('debug inspector refresh button reloads projection', (
    tester,
  ) async {
    SharedPreferences.setMockInitialValues({});
    final preferences = await SharedPreferences.getInstance();
    var refreshCount = 0;

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          sharedPreferencesProvider.overrideWithValue(preferences),
        ],
        child: MaterialApp(
          theme: AppTheme.light(),
          home: Scaffold(
            body: SizedBox(
              height: 1800,
              child: DebugTurnInspectorSheet(
                groupId: 7,
                initialProjection: _buildProjection(
                  status: ChatTurnStatus.running,
                ),
                projectionLoader: (groupId, selectedTurnId) async {
                  refreshCount += 1;
                  return _buildProjection(
                    status: ChatTurnStatus.completed,
                  );
                },
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.textContaining('"status": "running"'), findsOneWidget);

    await tester.tap(find.byTooltip('刷新'));
    await tester.pump();
    await tester.pumpAndSettle();

    expect(refreshCount, 1);
    expect(find.textContaining('"status": "completed"'), findsOneWidget);
  });

  testWidgets('context renders escaped newlines as multiline text', (
    tester,
  ) async {
    SharedPreferences.setMockInitialValues({
      'debug.turn_inspector.last_tab_index': 2,
    });
    final preferences = await SharedPreferences.getInstance();

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          sharedPreferencesProvider.overrideWithValue(preferences),
        ],
        child: MaterialApp(
          theme: AppTheme.light(),
          home: Scaffold(
            body: SizedBox(
              height: 1800,
              child: DebugTurnInspectorSheet(
                groupId: 7,
                initialProjection: _buildProjection(),
                projectionLoader: (groupId, selectedTurnId) async {
                  return _buildProjection();
                },
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.text('Context'));
    await tester.pumpAndSettle();
    expect(
      find.text(
          'core rule line 1\n\nplanner stage line 2\n\nuser prompt line 3'),
      findsOneWidget,
    );
  });

  testWidgets('planner messages support per-item expand and collapse', (
    tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(1200, 1800));
    addTearDown(() => tester.binding.setSurfaceSize(null));

    SharedPreferences.setMockInitialValues({
      'debug.turn_inspector.last_tab_index': 2,
    });
    final preferences = await SharedPreferences.getInstance();

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          sharedPreferencesProvider.overrideWithValue(preferences),
        ],
        child: MaterialApp(
          theme: AppTheme.light(),
          home: Scaffold(
            body: SizedBox(
              height: 1800,
              child: DebugTurnInspectorSheet(
                groupId: 7,
                initialProjection: _buildProjection(),
                projectionLoader: (groupId, selectedTurnId) async {
                  return _buildProjection();
                },
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.text('Context'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Planner Messages').first);
    await tester.pumpAndSettle();
    final second = find.text('Message 2');
    final firstDetails = find.text('system');
    final secondDetails = find.text('alpha\nbeta');
    expect(firstDetails, findsOneWidget);
    expect(secondDetails, findsNothing);

    await tester.ensureVisible(second);
    await tester.tap(second);
    await tester.pumpAndSettle();

    expect(firstDetails, findsOneWidget);
    expect(secondDetails, findsOneWidget);

    await tester.ensureVisible(second);
    await tester.tap(second);
    await tester.pumpAndSettle();

    expect(firstDetails, findsOneWidget);
    expect(secondDetails, findsNothing);
    expect(second, findsOneWidget);
  });

  testWidgets('context shows static prompt inputs section', (tester) async {
    SharedPreferences.setMockInitialValues({
      'debug.turn_inspector.last_tab_index': 2,
    });
    final preferences = await SharedPreferences.getInstance();

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          sharedPreferencesProvider.overrideWithValue(preferences),
        ],
        child: MaterialApp(
          theme: AppTheme.light(),
          home: Scaffold(
            body: SizedBox(
              height: 1800,
              child: DebugTurnInspectorSheet(
                groupId: 7,
                initialProjection: _buildProjection(),
                projectionLoader: (groupId, selectedTurnId) async {
                  return _buildProjection();
                },
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.text('Context'));
    await tester.pumpAndSettle();
    expect(find.text('toolList'), findsOneWidget);
    expect(find.text('skillList'), findsOneWidget);
  });

  testWidgets('context shows runtime preview summary for streaming response', (
    tester,
  ) async {
    SharedPreferences.setMockInitialValues({
      'debug.turn_inspector.last_tab_index': 2,
    });
    final preferences = await SharedPreferences.getInstance();

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          sharedPreferencesProvider.overrideWithValue(preferences),
        ],
        child: MaterialApp(
          theme: AppTheme.light(),
          home: Scaffold(
            body: SizedBox(
              height: 1800,
              child: DebugTurnInspectorSheet(
                groupId: 7,
                initialProjection: _buildProjection(
                  contextSections: const [
                    DebugTurnInspectorContextSection(
                      id: 'runtime-stream',
                      title: 'Runtime Preview State',
                      summary: '1 messages, 2 blocks, text/thinking',
                      defaultExpanded: false,
                      rawJson: {
                        'previewSummary': {
                          'messageCount': 1,
                          'blockCount': 2,
                          'blockTypes': ['text', 'thinking'],
                        },
                        'messages': [
                          {
                            'messageId': 'preview_1',
                            'blocks': [
                              {'blockType': 'text', 'text': 'hello'},
                              {'blockType': 'thinking', 'text': 'plan'},
                            ],
                          },
                        ],
                      },
                    ),
                  ],
                ),
                projectionLoader: (groupId, selectedTurnId) async {
                  return _buildProjection(
                    contextSections: const [
                      DebugTurnInspectorContextSection(
                        id: 'runtime-stream',
                        title: 'Runtime Preview State',
                        summary: '1 messages, 2 blocks, text/thinking',
                        defaultExpanded: false,
                        rawJson: {
                          'previewSummary': {
                            'messageCount': 1,
                            'blockCount': 2,
                            'blockTypes': ['text', 'thinking'],
                          },
                          'messages': [
                            {
                              'messageId': 'preview_1',
                              'blocks': [
                                {'blockType': 'text', 'text': 'hello'},
                                {'blockType': 'thinking', 'text': 'plan'},
                              ],
                            },
                          ],
                        },
                      ),
                    ],
                  );
                },
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.text('Context'));
    await tester.pumpAndSettle();

    expect(find.text('Runtime Preview State'), findsOneWidget);
    expect(find.text('1 messages, 2 blocks, text/thinking'), findsOneWidget);
    expect(find.text('previewSummary'), findsOneWidget);
    expect(find.text('blockTypes'), findsOneWidget);
  });

  testWidgets('cache tab renders summary and recent requests', (tester) async {
    SharedPreferences.setMockInitialValues({
      'debug.turn_inspector.last_tab_index': 3,
    });
    final preferences = await SharedPreferences.getInstance();

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          sharedPreferencesProvider.overrideWithValue(preferences),
        ],
        child: MaterialApp(
          theme: AppTheme.light(),
          home: Scaffold(
            body: SizedBox(
              height: 1800,
              child: DebugTurnInspectorSheet(
                groupId: 7,
                initialProjection: _buildProjection(),
                projectionLoader: (groupId, selectedTurnId) async {
                  return _buildProjection();
                },
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('Cache'), findsOneWidget);
    expect(find.text('缓存读取占比'), findsOneWidget);
    expect(find.text('请求命中率'), findsOneWidget);
    expect(find.text('按接口协议'), findsOneWidget);
    expect(find.text('按请求用途'), findsOneWidget);
    expect(find.text('请求明细'), findsOneWidget);
    expect(find.text('读取 60'), findsOneWidget);
    expect(find.text('未读取 40'), findsOneWidget);
    expect(find.text('Agent 规划'), findsOneWidget);
    expect(find.text('Responses'), findsWidgets);
    expect(
      find.textContaining(
        '请求对比（工具、指令、上下文） · 同轮 · 上下文仅追加 · 相同上下文项 4/4',
      ),
      findsOneWidget,
    );
    expect(find.textContaining('gpt-5.4'), findsWidgets);
  });

  testWidgets('cache tab renders warning state', (tester) async {
    SharedPreferences.setMockInitialValues({
      'debug.turn_inspector.last_tab_index': 3,
    });
    final preferences = await SharedPreferences.getInstance();

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          sharedPreferencesProvider.overrideWithValue(preferences),
        ],
        child: MaterialApp(
          theme: AppTheme.light(),
          home: Scaffold(
            body: SizedBox(
              height: 1800,
              child: DebugTurnInspectorSheet(
                groupId: 7,
                initialProjection: _buildProjection(
                  cachePanel: const DebugCachePanelProjection(
                    sampleSize: 100,
                    sourceLogPath: '/tmp/app.log',
                    summary: LlmCacheStatsSummary(
                      totalRequests: 0,
                      requestsWithCacheUsage: 0,
                      hitRequests: 0,
                      totalInputTokens: 0,
                      hitInputTokens: 0,
                    ),
                    bucketsByApiStyle: [],
                    recentRequests: [],
                    warningMessage: '当前平台无本地日志文件',
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('当前平台无本地日志文件'), findsOneWidget);
    expect(find.text('0.0%'), findsNothing);
  });

  testWidgets('cache panel distinguishes zero reads from unreported reads',
      (tester) async {
    const trace =
        '2026-12-30T12:00:00.000+08:00 INFO [trace] [ConfigurableHttpLLM] llm.request.done';
    final projection = await LlmCacheStatsService().readFromLines([
      '$trace apiStyle=chatCompletions purpose=planner estimatedInputTokens=0 '
          'cacheStrategy=observeOnly prefixChange=tools',
      '$trace apiStyle=anthropicMessages purpose=planner inputTokens=100 cacheReadInputTokens=0 cacheWriteInputTokens=20 prefixChange=comparisonLimit',
    ]);
    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.light(),
        home: Scaffold(body: ModelCachePanel(projection: projection)),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('Agent 规划 · 零命中'), findsOneWidget);
    expect(find.text('读取 0'), findsOneWidget);
    expect(find.text('写入 20'), findsOneWidget);
    expect(find.text('未读取 120（含写入）'), findsOneWidget);
    expect(find.textContaining('超出前缀比较范围'), findsOneWidget);

    await tester.drag(find.byType(ListView), const Offset(0, -450));
    await tester.pumpAndSettle();
    expect(find.text('Agent 规划 · 未报告'), findsOneWidget);
    expect(find.text('读取 —'), findsOneWidget);
    expect(find.text('输入 —'), findsOneWidget);
    expect(find.text('输入约 0'), findsNothing);
    expect(find.textContaining('工具或工具设置变化'), findsOneWidget);
    expect(find.textContaining('缓存策略'), findsNothing);
  });

  testWidgets('cache tab keeps model cache details readable on a narrow screen',
      (
    tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(390, 844));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    SharedPreferences.setMockInitialValues({
      'debug.turn_inspector.last_tab_index': 3,
    });
    final preferences = await SharedPreferences.getInstance();

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          sharedPreferencesProvider.overrideWithValue(preferences),
        ],
        child: MaterialApp(
          theme: AppTheme.light(),
          home: Scaffold(
            body: SizedBox(
              height: 844,
              child: DebugTurnInspectorSheet(
                groupId: 7,
                initialProjection: _buildProjection(),
                projectionLoader: (groupId, selectedTurnId) async {
                  return _buildProjection();
                },
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('输入 100'), findsOneWidget);
    expect(find.text('读取 60'), findsOneWidget);
    expect(find.textContaining('Responses'), findsWidgets);
    expect(find.textContaining('900 ms'), findsOneWidget);
    expect(find.textContaining('缓存策略 observeOnly'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}

DebugTurnInspectorProjection _buildProjection({
  ChatTurnStatus status = ChatTurnStatus.running,
  DebugCachePanelProjection? cachePanel,
  List<DebugTurnInspectorContextSection>? contextSections,
}) {
  return DebugTurnInspectorProjection(
    turnOptions: [
      DebugTurnOption(
        turnId: 1,
        status: 'running',
        updatedAt: DateTime(2026, 5, 5, 12, 0),
        userInputPreview: 'preview',
      ),
    ],
    selectedTurnId: 1,
    activeTurnOverview: DebugTurnOverview(
      turnId: 1,
      groupId: 7,
      status: status,
      sendPhase: 'planning',
      iterationCount: 1,
      toolCallCount: 0,
      providerStyle: 'responses',
      modelName: 'gpt-5.4',
      diagnosticCode: null,
      errorMessage: null,
      hasRuntimeDraft: false,
      runtimePreviewMessageCount: 0,
      hasPendingConfirmation: false,
      hasActiveQuestion: false,
      startedAt: DateTime(2026, 5, 5, 12, 0),
      updatedAt: DateTime(2026, 5, 5, 12, 1),
      durationMs: 60,
    ),
    timelineEntries: [
      DebugTurnTimelineEntry(
        id: '1',
        timestamp: DateTime(2026, 5, 5, 12, 0),
        kind: 'userMessage',
        title: 'userMessage',
        summary: 'hello',
        source: DebugTurnTimelineSource.persisted,
        severity: DebugTimelineSeverity.info,
      ),
    ],
    contextSections: contextSections ??
        const [
          DebugTurnInspectorContextSection(
            id: 'static-prompt-inputs',
            title: 'Static Prompt Inputs',
            summary: 'system prompt, tools, skills',
            defaultExpanded: false,
            rawJson: {
              'systemPrompt':
                  'core rule line 1\\n\\nplanner stage line 2\\n\\nuser prompt line 3',
              'toolList': [
                'create_visualization',
                'create_visualization__guideline'
              ],
              'skillList': ['edge-to-edge', 'artifact-authoring'],
            },
          ),
          DebugTurnInspectorContextSection(
            id: 'resolved-system-prompt',
            title: 'Resolved System Prompt',
            summary: 'system prompt preview',
            defaultExpanded: true,
            rawText:
                'core rule line 1\\n\\nplanner stage line 2\\n\\nuser prompt line 3',
          ),
          DebugTurnInspectorContextSection(
            id: 'planner-messages',
            title: 'Planner Messages',
            summary: '2 items',
            defaultExpanded: true,
            rawJson: {
              'messages': [
                {
                  'id': 101,
                  'role': 'system',
                  'status': 'completed',
                  'timestamp': '2026-05-05T12:00:00.000',
                  'text': 'line1\\nline2\\nline3',
                },
                {
                  'id': 102,
                  'role': 'user',
                  'status': 'completed',
                  'timestamp': '2026-05-05T12:00:10.000',
                  'text': 'second line A\\nsecond line B',
                  'payloadJson': {
                    'prompt': 'alpha\\nbeta',
                  },
                },
              ],
            },
          ),
          DebugTurnInspectorContextSection(
            id: 'transcript-events',
            title: 'Transcript Events',
            summary: '1 items',
            defaultExpanded: false,
            rawJson: {'events': []},
          ),
          DebugTurnInspectorContextSection(
            id: 'provider-state',
            title: 'Provider State',
            summary: '1 items',
            defaultExpanded: false,
            rawJson: {'state': []},
          ),
          DebugTurnInspectorContextSection(
            id: 'runtime-stream',
            title: 'Runtime Stream Entries',
            summary: '0 items',
            defaultExpanded: false,
            rawJson: {'entries': []},
          ),
          DebugTurnInspectorContextSection(
            id: 'trace-events',
            title: 'Trace Events',
            summary: '0 items',
            defaultExpanded: false,
            rawJson: {'events': []},
          ),
          DebugTurnInspectorContextSection(
            id: 'runtime-draft',
            title: 'Runtime Draft',
            summary: 'null',
            defaultExpanded: false,
            rawJson: {'draft': null},
          ),
          DebugTurnInspectorContextSection(
            id: 'active-question',
            title: 'Active Question',
            summary: 'null',
            defaultExpanded: false,
            rawJson: {'question': null},
          ),
        ],
    cachePanel: cachePanel ??
        DebugCachePanelProjection(
          sampleSize: 100,
          sourceLogPath: '/tmp/app.log',
          summary: const LlmCacheStatsSummary(
            totalRequests: 3,
            requestsWithCacheUsage: 3,
            hitRequests: 2,
            totalInputTokens: 200,
            hitInputTokens: 120,
          ),
          bucketsByApiStyle: const [
            LlmCacheStatsBucket(
              key: 'responses',
              summary: LlmCacheStatsSummary(
                totalRequests: 2,
                requestsWithCacheUsage: 2,
                hitRequests: 1,
                totalInputTokens: 140,
                hitInputTokens: 60,
              ),
            ),
            LlmCacheStatsBucket(
              key: 'chatCompletions',
              summary: LlmCacheStatsSummary(
                totalRequests: 1,
                requestsWithCacheUsage: 1,
                hitRequests: 1,
                totalInputTokens: 60,
                hitInputTokens: 60,
              ),
            ),
          ],
          bucketsByPurpose: const [
            LlmCacheStatsBucket(
              key: 'planner',
              summary: LlmCacheStatsSummary(
                totalRequests: 3,
                requestsWithCacheUsage: 3,
                hitRequests: 2,
                totalInputTokens: 200,
                hitInputTokens: 120,
              ),
            ),
          ],
          recentRequests: [
            LlmCacheRequestRecord(
              timestamp: DateTime(2026, 5, 5, 12, 2),
              apiStyle: 'responses',
              modelName: 'gpt-5.4',
              purpose: 'planner',
              cacheStrategy: 'observeOnly',
              inputTokens: 100,
              estimatedInputTokens: 120,
              cachedInputTokens: 60,
              totalMs: 900,
              firstChunkMs: 300,
              requestId: 'request_1',
              turnId: 1,
              prefixChange: 'appendOnly',
              prefixScope: 'sameTurn',
              sharedContextItems: 4,
              previousContextItems: 4,
            ),
          ],
        ),
  );
}
