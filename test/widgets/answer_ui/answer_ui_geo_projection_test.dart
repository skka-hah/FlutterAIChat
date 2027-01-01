import 'dart:convert';

import 'package:ai_chat/models/chat/answer_geo.dart';
import 'package:ai_chat/models/chat/assistant_turn_block.dart';
import 'package:ai_chat/models/chat_message.dart';
import 'package:ai_chat/models/response/message_content_type.dart';
import 'package:ai_chat/models/tool/tool_result.dart';
import 'package:ai_chat/services/host/host_action_launcher.dart';
import 'package:ai_chat/services/presentation/answer_media_projector.dart';
import 'package:ai_chat/theme/app_theme.dart';
import 'package:ai_chat/widgets/answer_ui/answer_ui_markdown_bridge.dart';
import 'package:ai_chat/widgets/chat_blocks/answer_media_block.dart';
import 'package:ai_chat/widgets/chat_blocks/final_response_block.dart';
import 'package:ai_chat/widgets/markdown/flutter_markdown_impl.dart';
import 'package:answer_ui/answer_ui.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:url_launcher/url_launcher.dart' as url_launcher;

class _RecordingActionPort implements AnswerUiActionPort {
  final List<AnswerUiHostAction> actions = <AnswerUiHostAction>[];

  @override
  void handleAction(BuildContext context, AnswerUiHostAction action) {
    actions.add(action);
  }
}

void main() {
  AssistantTurnBlock projectBlockWithReceipts({
    required String answerMarkdown,
    required List<ChatMessage> receipts,
    int turnId = 1,
  }) {
    final answerMessage = ChatMessage(
      id: 900,
      text: answerMarkdown,
      role: MessageRole.assistant,
      timestamp: DateTime(2027, 1, 1, 12, 0, 10),
      status: MessageStatus.completed,
      contentType: MessageContentType.plainText,
      payloadJson: {'agentTurnId': turnId, 'isFinalAnswer': true},
    );
    final rawBlock = AssistantTurnBlock(
      id: 'final:$turnId',
      turnId: '$turnId',
      type: AssistantTurnBlockType.finalResponse,
      sequence: 1,
      createdAt: answerMessage.timestamp,
      updatedAt: answerMessage.timestamp,
      text: answerMarkdown,
      payload: {'sourceMessageId': 900, 'isFinalAnswer': true},
    );
    final projector = AnswerMediaProjector(
      messages: [...receipts, answerMessage],
      artifactBlocks: const [],
    );
    return projector.projectSaved([rawBlock]).single;
  }

  List<ChatMessage> buildVerifiedHangzhouReceipts({int turnId = 1}) {
    return [
      ChatMessage(
        id: 1,
        text: 'amap poi search',
        role: MessageRole.assistant,
        timestamp: DateTime(2027, 1, 1, 12, 0, 1),
        status: MessageStatus.completed,
        contentType: MessageContentType.toolResult,
        payloadJson: {
          'agentTurnId': turnId,
          'toolName': 'mcp__amap__maps_text_search',
          'status': ToolExecutionStatus.success.name,
          'data': {
            'mcpServerId': 'amap',
            'mcpServerName': '高德地图 MCP',
            'remoteToolName': 'maps_text_search',
            'content': jsonEncode({
              'pois': [
                {
                  'id': 'B023B08W8A',
                  'name': '断桥残雪',
                  'address': '杭州市西湖区白堤东端',
                  'location': '120.151455,30.259610',
                  'type': '风景名胜;国家级景点',
                },
                {
                  'id': 'B023B09XYZ',
                  'name': '孤山公园',
                  'address': '杭州市西湖区孤山路1号',
                  'location': '120.140812,30.254201',
                  'type': '公园广场;公园',
                },
              ],
            }),
          },
        },
      ),
      ChatMessage(
        id: 2,
        text: 'amap walking route',
        role: MessageRole.assistant,
        timestamp: DateTime(2027, 1, 1, 12, 0, 2),
        status: MessageStatus.completed,
        contentType: MessageContentType.toolResult,
        payloadJson: {
          'agentTurnId': turnId,
          'toolName': 'mcp__amap__maps_direction_walking',
          'status': ToolExecutionStatus.success.name,
          'data': {
            'mcpServerId': 'amap',
            'mcpServerName': '高德地图 MCP',
            'remoteToolName': 'maps_direction_walking',
            'content': jsonEncode({
              'route': {
                'paths': [
                  {
                    'distance': '1850',
                    'duration': '1440',
                    'steps': [
                      {
                        'polyline':
                            '120.151455,30.259610;120.146000,30.257000;120.140812,30.254201',
                      },
                    ],
                  },
                ],
              },
            }),
          },
        },
      ),
    ];
  }

  group('Answer UI Geo Projection end-to-end', () {
    testWidgets(
      'renders MapView vector canvas from verified receipts and dispatches @Navigate with verified coordinates',
      (tester) async {
        const answerMarkdown = '''
以下是杭州西湖步行推荐：

```ui
\$selected = "pl_1"
root = Stack([
  MapView(
    [
      {id: "pl_1", day: "Day 1", tag: "1"},
      {id: "pl_2", day: "Day 1", tag: "2"}
    ],
    [{id: "rt_1", label: "白堤漫步", day: "Day 1", mode: "walking"}],
    "Day 1",
    \$selected,
    "西湖环线",
    "standard"
  ),
  PlaceCard("孤山公园", "pl_2")
], "md")
```''';

        final projected = projectBlockWithReceipts(
          answerMarkdown: answerMarkdown,
          receipts: buildVerifiedHangzhouReceipts(),
        );
        expect(projected.answerGeo.isNotEmpty, isTrue);

        final recorder = _RecordingActionPort();

        await tester.pumpWidget(
          MaterialApp(
            theme: AppTheme.light(),
            home: Scaffold(
              body: SingleChildScrollView(
                child: AnswerUiPhase(
                  streaming: false,
                  answerId: 'geo-e2e-1',
                  actionPort: recorder,
                  child: AnswerGeoScope(
                    geo: projected.answerGeo,
                    child: AnswerMediaScope(
                      byLine: const {},
                      byId: const {},
                      child: FlutterMarkdownImpl(
                        data: projected.text!,
                        components: true,
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        // Vector map canvas is mounted (InteractiveViewer + CustomPaint) with no unverified fallback notice.
        expect(find.byType(InteractiveViewer), findsOneWidget);
        expect(find.text('西湖环线'), findsOneWidget);
        expect(find.textContaining('高德地图 MCP'), findsWidgets);
        expect(
          find.textContaining('未接入实时坐标'),
          findsNothing,
        );

        // Tap Pin "2" (孤山公园) to switch selection in MapView.
        await tester.tap(find.text('2'));
        await tester.pumpAndSettle();
        expect(find.text('杭州市西湖区孤山路1号'), findsWidgets);

        // Tap the first "导航" button (in MapView selected footer) and verify verified coordinates.
        await tester.tap(find.text('导航').first);
        await tester.pumpAndSettle();

        expect(recorder.actions, hasLength(1));
        final action = recorder.actions.single as AnswerUiOpenMapAction;
        expect(action.name, '孤山公园');
        expect(action.hasVerifiedCoordinates, isTrue);
        expect(action.effectiveLat, closeTo(30.254201, 1e-6));
        expect(action.effectiveLng, closeTo(120.140812, 1e-6));
        expect(action.effectiveCoordSystem, AnswerUiCoordSystem.gcj02);
        expect(action.mode, AnswerUiNavigationMode.walking);
        expect(action.place?.verified, isTrue);
      },
    );

    testWidgets(
      'FinalResponseBlock wires AnswerGeoScope and HostAnswerUiActionPort through to external map launcher',
      (tester) async {
        const answerMarkdown = '''
```ui
root = Stack([
  MapView(["pl_1"], null, null, null, "单点验证"),
  ActionButton("立即步行导航", @Navigate("pl_1", "walking"), "primary")
], "sm")
```''';

        final projected = projectBlockWithReceipts(
          answerMarkdown: answerMarkdown,
          receipts: buildVerifiedHangzhouReceipts(),
        );

        final launchedUris = <Uri>[];
        final launcher = HostActionLauncher(
          platformOverride: TargetPlatform.android,
          isWebOverride: false,
          canLaunchUrl: (uri) async => uri.scheme == 'geo',
          launchUrl: (
            uri, {
            mode = url_launcher.LaunchMode.platformDefault,
          }) async {
            launchedUris.add(uri);
            return true;
          },
        );

        await tester.pumpWidget(
          MaterialApp(
            theme: AppTheme.light(),
            home: Scaffold(
              body: SingleChildScrollView(
                child: AnswerUiPhase(
                  streaming: false,
                  answerId: 'geo-final-block',
                  actionPort: HostAnswerUiActionPort(actionLauncher: launcher),
                  child: AnswerGeoScope(
                    geo: projected.answerGeo,
                    child: FlutterMarkdownImpl(
                      data: projected.text!,
                      components: true,
                    ),
                  ),
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        await tester.tap(find.text('立即步行导航'));
        await tester.pumpAndSettle();

        expect(launchedUris, hasLength(1));
        expect(launchedUris.single.scheme, 'geo');
        expect(launchedUris.single.queryParameters['q'], contains('断桥残雪'));

        // Also confirm FinalResponseBlock mounts cleanly with answerGeo.
        await tester.pumpWidget(
          ProviderScope(
            child: MaterialApp(
              theme: AppTheme.light(),
              home: Scaffold(
                body: SingleChildScrollView(
                  child: FinalResponseBlock(
                    title: '最终回答',
                    text: projected.text!,
                    markdownCacheKey: 'final-geo-check',
                    answerGeo: projected.answerGeo,
                  ),
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
        expect(find.byType(InteractiveViewer), findsOneWidget);
        expect(find.text('单点验证'), findsOneWidget);
      },
    );

    test(
      'Port 6 readableAnswer resolves placeId and routeId via HostAnswerUiGeoPort',
      () {
        const answerMarkdown = '''
为你整理了路线：

```ui
root = Stack([
  MapView(
    ["pl_1", "pl_2"],
    [{id: "rt_1", label: "白堤漫步", mode: "walking"}],
    null,
    null,
    "西湖步行图"
  ),
  PlaceCard("断桥残雪", "pl_1")
], "md")
```''';

        final projected = projectBlockWithReceipts(
          answerMarkdown: answerMarkdown,
          receipts: buildVerifiedHangzhouReceipts(),
        );

        final readable = readableAnswer(
          answerMarkdown,
          geoResolver: HostAnswerUiGeoPort(projected.answerGeo),
        );

        expect(readable, contains('西湖步行图'));
        expect(readable, contains('白堤漫步'));
        expect(readable, contains('1.9 km'));
        expect(readable, contains('断桥残雪'));
        expect(readable, contains('杭州市西湖区白堤东端'));
        expect(readable, contains('孤山公园'));
        expect(readable, contains('杭州市西湖区孤山路1号'));
        expect(readable, contains('地点来源：高德地图 MCP'));
        expect(readable, isNot(contains('MapView')));
        expect(readable, isNot(contains('pl_1')));
      },
    );

    testWidgets(
      'unverified or fabricated placeId gracefully degrades to topology list with keyword-only navigation',
      (tester) async {
        const answerMarkdown = '''
```ui
root = MapView(
  [
    {id: "pl_fabricated_999", title: "虚构咖啡馆", address: "南京西路100号"}
  ],
  null,
  null,
  null,
  "未校验地点"
)
```''';

        final recorder = _RecordingActionPort();

        await tester.pumpWidget(
          MaterialApp(
            theme: AppTheme.light(),
            home: Scaffold(
              body: SingleChildScrollView(
                child: AnswerUiPhase(
                  streaming: false,
                  answerId: 'geo-unverified',
                  actionPort: recorder,
                  child: const AnswerGeoScope(
                    geo: ResolvedAnswerGeo.empty,
                    child: FlutterMarkdownImpl(
                      data: answerMarkdown,
                      components: true,
                    ),
                  ),
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        // Must degrade to Mode C topology list — no InteractiveViewer vector canvas.
        expect(find.byType(InteractiveViewer), findsNothing);
        expect(find.textContaining('未接入实时坐标'), findsOneWidget);
        expect(find.text('虚构咖啡馆'), findsOneWidget);
        expect(find.text('南京西路100号'), findsOneWidget);

        await tester.tap(find.byTooltip('去地图搜索：虚构咖啡馆'));
        await tester.pumpAndSettle();

        expect(recorder.actions, hasLength(1));
        final action = recorder.actions.single as AnswerUiOpenMapAction;
        expect(action.name, '虚构咖啡馆');
        expect(action.address, '南京西路100号');
        expect(action.hasVerifiedCoordinates, isFalse);
        expect(action.effectiveLat, isNull);
        expect(action.effectiveLng, isNull);
        expect(action.place, isNull);
      },
    );
  });
}
