import 'dart:io';

import 'package:answer_ui/answer_ui.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

class _RecordingActionPort implements AnswerUiActionPort {
  final List<AnswerUiHostAction> actions = [];

  @override
  void handleAction(BuildContext context, AnswerUiHostAction action) {
    actions.add(action);
  }
}

class _FakeGeoPort implements AnswerUiGeoPort {
  const _FakeGeoPort({
    this.places = const <String, AnswerUiPlaceAsset>{},
    this.routes = const <String, AnswerUiRouteAsset>{},
  });

  final Map<String, AnswerUiPlaceAsset> places;
  final Map<String, AnswerUiRouteAsset> routes;

  @override
  AnswerUiPlaceAsset? resolvePlace(String placeId) => places[placeId];

  @override
  AnswerUiRouteAsset? resolveRoute(String routeId) => routes[routeId];
}

class _StubMapPort implements AnswerUiMapPort {
  _StubMapPort({this.returnNull = false});

  final bool returnNull;
  AnswerUiMapCanvasRequest? lastRequest;

  @override
  Widget? buildMapCanvas(
    BuildContext context,
    AnswerUiMapCanvasRequest request,
  ) {
    lastRequest = request;
    if (returnNull) return null;
    return const Center(child: Text('HOST_CUSTOM_MAP_CANVAS'));
  }
}

const _samplePlaces = <String, AnswerUiPlaceAsset>{
  'pl_duanqiao': AnswerUiPlaceAsset(
    id: 'pl_duanqiao',
    name: '断桥残雪',
    lat: 30.2591,
    lng: 120.1512,
    coordSystem: AnswerUiCoordSystem.gcj02,
    address: '杭州市西湖区白堤东端',
    category: '自然景观',
    rating: '4.8',
    openHours: '全天开放',
    day: 'Day 1',
    note: '晨光下视野开阔',
    sourceLabel: '高德地图 MCP',
  ),
  'pl_gushan': AnswerUiPlaceAsset(
    id: 'pl_gushan',
    name: '孤山公园',
    lat: 30.2528,
    lng: 120.1436,
    coordSystem: AnswerUiCoordSystem.gcj02,
    address: '杭州市西湖区孤山路',
    category: '城市公园',
    day: 'Day 1',
    sourceLabel: '高德地图 MCP',
  ),
  'pl_xiaohe': AnswerUiPlaceAsset(
    id: 'pl_xiaohe',
    name: '小河直街',
    lat: 30.3135,
    lng: 120.1408,
    coordSystem: AnswerUiCoordSystem.gcj02,
    address: '杭州市拱墅区小河直街',
    category: '历史街区',
    day: 'Day 2',
    sourceLabel: '高德地图 MCP',
  ),
};

const _sampleRoutes = <String, AnswerUiRouteAsset>{
  'rt_westlake': AnswerUiRouteAsset(
    id: 'rt_westlake',
    label: 'Day 1 环湖步行',
    day: 'Day 1',
    mode: AnswerUiNavigationMode.walking,
    distanceMeters: 1800,
    durationSeconds: 1440,
    stopIds: ['pl_duanqiao', 'pl_gushan'],
    points: [
      AnswerUiGeoPoint(
        lat: 30.2591,
        lng: 120.1512,
        coordSystem: AnswerUiCoordSystem.gcj02,
      ),
      AnswerUiGeoPoint(
        lat: 30.2560,
        lng: 120.1474,
        coordSystem: AnswerUiCoordSystem.gcj02,
      ),
      AnswerUiGeoPoint(
        lat: 30.2528,
        lng: 120.1436,
        coordSystem: AnswerUiCoordSystem.gcj02,
      ),
    ],
    sourceLabel: '高德地图 MCP',
  ),
};

Widget _wrap(
  Widget child, {
  double width = 390,
  double textScale = 1.0,
  bool disableAnimations = false,
  AnswerUiThemeData? themeData,
}) {
  final content = themeData == null
      ? child
      : AnswerUiTheme(data: themeData, child: child);
  return MaterialApp(
    home: MediaQuery(
      data: MediaQueryData(
        size: Size(width, 900),
        textScaler: TextScaler.linear(textScale),
        disableAnimations: disableAnimations,
      ),
      child: Scaffold(
        body: SingleChildScrollView(
          child: SizedBox(width: width, child: content),
        ),
      ),
    ),
  );
}

void main() {
  group('Pure-Dart & package isolation invariants', () {
    test('answer_ui_core.dart transitive import graph has zero Flutter or dart:ui imports', () {
      final visited = <String>{};
      final forbidden = <String>[];
      final importExportPattern = RegExp(
        r'''^\s*(?:import|export|part)\s+['"]([^'"]+)['"]''',
        multiLine: true,
      );

      void walk(File file) {
        final canonical = file.absolute.path;
        if (!visited.add(canonical)) return;
        final text = file.readAsStringSync();
        for (final match in importExportPattern.allMatches(text)) {
          final uri = match.group(1)!;
          if (uri == 'dart:ui' ||
              uri.startsWith('package:flutter/') ||
              uri.startsWith('package:ai_chat/')) {
            forbidden.add('${file.path} -> $uri');
          } else if (!uri.startsWith('dart:') && !uri.startsWith('package:')) {
            final target = File('${file.parent.path}/$uri');
            if (target.existsSync()) walk(target);
          }
        }
      }

      final coreEntry = File('lib/answer_ui_core.dart');
      expect(coreEntry.existsSync(), isTrue);
      walk(coreEntry);
      expect(visited.length, greaterThanOrEqualTo(6));
      expect(forbidden, isEmpty);
    });

    test('packages/answer_ui/lib has zero package:ai_chat reverse imports', () {
      final libDir = Directory('lib');
      final offenders = <String>[];
      for (final entity in libDir.listSync(recursive: true)) {
        if (entity is File && entity.path.endsWith('.dart')) {
          final content = entity.readAsStringSync();
          if (content.contains('package:ai_chat/')) {
            offenders.add(entity.path);
          }
        }
      }
      expect(offenders, isEmpty);
    });
  });

  group('DSL action dispatch & anti-hallucination guarantees', () {
    test('resolves verified @Navigate and @OpenPlace and rejects forged coordinates', () {
      final session = AnswerUiSession(catalog: standardAnswerUiCatalog);
      const geo = _FakeGeoPort(places: _samplePlaces, routes: _sampleRoutes);

      session.update('''
root = Stack([
  ActionButton("步行导航", @Navigate("pl_duanqiao", "walking")),
  ActionButton("按地名导航", @Navigate("外滩观景台", "transit")),
  ActionButton("伪造坐标导航", @Navigate("pl_forged", mode: "driving", lat: 31.23, lng: 121.47)),
  ActionButton("查看地点", @OpenPlace("pl_duanqiao")),
  ActionButton("查看未校验地点", @OpenPlace("灵隐寺", "杭州市西湖区法云弄1号"))
])
''', streaming: false);

      expect(session.tree!.diagnostics, isEmpty);
      final root = session.tree!.root as UiResolvedElement;

      // 1. Verified placeId resolves exact coords & coordSystem
      final navVerified = session.dispatchAction(
        (root.children[0] as UiResolvedElement).props['action']
            as UiResolvedAction,
        geoResolver: geo,
      );
      expect(navVerified, isA<AnswerUiOpenMapAction>());
      final verifiedAction = navVerified as AnswerUiOpenMapAction;
      expect(verifiedAction.placeId, 'pl_duanqiao');
      expect(verifiedAction.name, '断桥残雪');
      expect(verifiedAction.address, '杭州市西湖区白堤东端');
      expect(verifiedAction.lat, 30.2591);
      expect(verifiedAction.lng, 120.1512);
      expect(verifiedAction.coordSystem, AnswerUiCoordSystem.gcj02);
      expect(verifiedAction.mode, AnswerUiNavigationMode.walking);
      expect(verifiedAction.place, isNotNull);
      expect(verifiedAction.hasVerifiedCoordinates, isTrue);

      // 2. Name-only navigation has null coordinates
      final navNameOnly = session.dispatchAction(
        (root.children[1] as UiResolvedElement).props['action']
            as UiResolvedAction,
        geoResolver: geo,
      ) as AnswerUiOpenMapAction;
      expect(navNameOnly.name, '外滩观景台');
      expect(navNameOnly.placeId, isNull);
      expect(navNameOnly.lat, isNull);
      expect(navNameOnly.lng, isNull);
      expect(navNameOnly.mode, AnswerUiNavigationMode.transit);
      expect(navNameOnly.hasVerifiedCoordinates, isFalse);

      // 3. Forged placeId + raw DSL lat/lng MUST NOT pass unverified coordinates
      final navForged = session.dispatchAction(
        (root.children[2] as UiResolvedElement).props['action']
            as UiResolvedAction,
        geoResolver: geo,
      ) as AnswerUiOpenMapAction;
      expect(navForged.place, isNull);
      expect(navForged.lat, isNull);
      expect(navForged.lng, isNull);
      expect(navForged.hasVerifiedCoordinates, isFalse);

      // 4. Verified @OpenPlace
      final openVerified = session.dispatchAction(
        (root.children[3] as UiResolvedElement).props['action']
            as UiResolvedAction,
        geoResolver: geo,
      ) as AnswerUiOpenPlaceAction;
      expect(openVerified.placeId, 'pl_duanqiao');
      expect(openVerified.name, '断桥残雪');
      expect(openVerified.lat, 30.2591);
      expect(openVerified.place, isNotNull);

      // 5. Name-only @OpenPlace
      final openNameOnly = session.dispatchAction(
        (root.children[4] as UiResolvedElement).props['action']
            as UiResolvedAction,
        geoResolver: geo,
      ) as AnswerUiOpenPlaceAction;
      expect(openNameOnly.name, '灵隐寺');
      expect(openNameOnly.address, '杭州市西湖区法云弄1号');
      expect(openNameOnly.lat, isNull);
      expect(openNameOnly.place, isNull);
    });

    test('dispatches @Call, @Email, @Sms, @Timer, @CalendarIcs as sanitized AnswerUiHostExternalAction', () {
      final session = AnswerUiSession(catalog: standardAnswerUiCatalog);
      session.update('''
root = Stack([
  ActionButton("致电", @Call("+86-571-87977767")),
  ActionButton("发邮件", @Email("hi@example.com", "预订咨询", "您好")),
  ActionButton("发短信", @Sms("13800138000", "已到达")),
  ActionButton("倒计时", @Timer(900, "泡茶提醒")),
  ActionButton("导出日程", @CalendarIcs("西湖集合", "2027-01-02T09:00:00Z", "2027-01-02T11:00:00Z", "断桥残雪"))
])
''', streaming: false);

      expect(session.tree!.diagnostics, isEmpty);
      final root = session.tree!.root as UiResolvedElement;

      final callAct = session.dispatchAction(
        (root.children[0] as UiResolvedElement).props['action']
            as UiResolvedAction,
      ) as AnswerUiHostExternalAction;
      expect(callAct.kind, AnswerUiExternalActionKind.tel);
      expect(callAct.kind, AnswerUiExternalActionKind.dial);
      expect(callAct.payload['phoneNumber'], '+86-571-87977767');
      expect(() => callAct.payload['mut'] = 'x', throwsUnsupportedError);

      final emailAct = session.dispatchAction(
        (root.children[1] as UiResolvedElement).props['action']
            as UiResolvedAction,
      ) as AnswerUiHostExternalAction;
      expect(emailAct.kind, AnswerUiExternalActionKind.mailto);
      expect(emailAct.kind, AnswerUiExternalActionKind.email);
      expect(emailAct.payload['to'], 'hi@example.com');
      expect(emailAct.payload['subject'], '预订咨询');

      final smsAct = session.dispatchAction(
        (root.children[2] as UiResolvedElement).props['action']
            as UiResolvedAction,
      ) as AnswerUiHostExternalAction;
      expect(smsAct.kind, AnswerUiExternalActionKind.sms);
      expect(smsAct.payload['phoneNumber'], '13800138000');
      expect(smsAct.payload['body'], '已到达');

      final timerAct = session.dispatchAction(
        (root.children[3] as UiResolvedElement).props['action']
            as UiResolvedAction,
      ) as AnswerUiHostExternalAction;
      expect(timerAct.kind, AnswerUiExternalActionKind.timer);
      expect(timerAct.kind, AnswerUiExternalActionKind.startTimer);
      expect(timerAct.payload['durationSeconds'], 900);
      expect(timerAct.payload['label'], '泡茶提醒');

      final icsAct = session.dispatchAction(
        (root.children[4] as UiResolvedElement).props['action']
            as UiResolvedAction,
      ) as AnswerUiHostExternalAction;
      expect(icsAct.kind, AnswerUiExternalActionKind.calendarIcs);
      expect(icsAct.kind, AnswerUiExternalActionKind.exportIcs);
      expect(icsAct.payload['title'], '西湖集合');
      expect(icsAct.payload['location'], '断桥残雪');
    });
  });

  group('Prompt generation & Port 6 plain-text projection', () {
    test('prompt generator advertises MapView, PlaceCard, @Navigate and @OpenPlace in zh and en', () {
      for (final locale in AnswerUiLocale.values) {
        for (final style in UiSyntaxStyle.values) {
          final prompt = UiPromptGenerator(
            catalog: standardAnswerUiCatalog,
            syntaxStyle: style,
          ).generate(locale: locale, density: AnswerUiDensity.autoRich);
          expect(prompt, contains('MapView('));
          expect(prompt, contains('PlaceCard('));
          expect(prompt, contains('@Navigate('));
          expect(prompt, contains('@OpenPlace('));
        }
      }
    });

    test('projects MapView and PlaceCard cleanly to readable plain text without leaking DSL', () {
      const geo = _FakeGeoPort(places: _samplePlaces, routes: _sampleRoutes);
      const source = r'''
$day = "Day 1"
$selected = "pl_duanqiao"
root = Stack([
  MapView(
    [
      {id: "pl_duanqiao", day: "Day 1"},
      {id: "pl_gushan", day: "Day 1"}
    ],
    [{id: "rt_westlake", day: "Day 1"}],
    $day,
    $selected,
    "杭州环湖路线"
  ),
  PlaceCard(
    "断桥残雪",
    "pl_duanqiao",
    null,
    "自然景观",
    [["建议停留", "45 分钟"]],
    null,
    "晨光下视野开阔。"
  )
])
''';
      final engine = DefaultAnswerUiEngine();
      final text = engine.projectReadableText(source, geo: geo);

      expect(text, contains('杭州环湖路线'));
      expect(text, contains('[路线] Day 1 环湖步行（步行 · 1.8 km · 24 分钟）'));
      expect(text, contains('1. 断桥残雪（Day 1）· 杭州市西湖区白堤东端'));
      expect(text, contains('2. 孤山公园（Day 1）· 杭州市西湖区孤山路'));
      expect(text, contains('断桥残雪 [自然景观]'));
      expect(text, contains('地址：杭州市西湖区白堤东端'));
      expect(text, contains('- 建议停留：45 分钟'));
      expect(text, contains('营业：全天开放'));
      expect(text, contains('地点来源：高德地图 MCP'));
      expect(text, isNot(contains('pl_duanqiao')));
      expect(text, isNot(contains('rt_westlake')));
    });
  });

  group('MapView & PlaceCard widget integration', () {
    testWidgets(
      'renders offline vector canvas, syncs \$day and \$selected across streaming updates, and emits navigation actions',
      (tester) async {
        final engine = DefaultAnswerUiEngine();
        final actions = _RecordingActionPort();
        const geo = _FakeGeoPort(places: _samplePlaces, routes: _sampleRoutes);
        final host = AnswerUiHostServices(
          actions: actions,
          geoResolver: geo,
        );

        const partialSource = r'''
$day = "all"
$selected = "pl_duanqiao"
root = Stack([seg, map])
seg = Segmented($day, "日程", [["全部", "all"], ["Day 1", "Day 1"], ["Day 2", "Day 2"]])
map = MapView(
  [
    {id: "pl_duanqiao", day: "Day 1", tag: "1"},
    {id: "pl_gushan", day: "Day 1", tag: "2"},
    {id: "pl_xiaohe", day: "Day 2", tag: "3"}
  ],
  [{id: "rt_westlake", day: "Day 1"}],
  $day,
  $selected,
  "杭州两日路线"
)
''';

        const finalSource = '''
$partialSource
tip = Callout("说明", "已加载完成")
''';

        await tester.pumpWidget(_wrap(engine.buildBlock(
          blockKey: 'geo-stream-1',
          source: partialSource,
          streaming: true,
          host: host,
        )));
        await tester.pumpAndSettle();

        expect(find.text('杭州两日路线'), findsOneWidget);
        expect(find.textContaining('Day 1 环湖步行'), findsOneWidget);
        expect(find.text('断桥残雪'), findsAtLeastNWidgets(1));

        // Tap pin "2" (孤山公园) to update $selected mid-stream
        await tester.tap(find.text('2').first);
        await tester.pumpAndSettle();
        expect(find.textContaining('孤山路'), findsOneWidget);

        // Switch $day filter to Day 2 via Segmented
        await tester.tap(find.text('Day 2'));
        await tester.pumpAndSettle();

        // Stream completes with final takeover -> user's $selected and $day MUST survive
        await tester.pumpWidget(_wrap(engine.buildBlock(
          blockKey: 'geo-stream-1',
          source: finalSource,
          streaming: false,
          host: host,
        )));
        await tester.pumpAndSettle();

        expect(find.textContaining('孤山路'), findsOneWidget);

        // Tap Navigate button in footer
        await tester.tap(find.text('导航'));
        await tester.pumpAndSettle();
        expect(actions.actions, hasLength(1));
        final navAction = actions.actions.first as AnswerUiOpenMapAction;
        expect(navAction.placeId, 'pl_gushan');
        expect(navAction.name, '孤山公园');
        expect(navAction.lat, 30.2528);
        expect(navAction.lng, 120.1436);
        expect(navAction.mode, AnswerUiNavigationMode.walking);

        // Tap Open Place button in footer
        await tester.tap(find.text('查看地点'));
        await tester.pumpAndSettle();
        expect(actions.actions, hasLength(2));
        final openAction = actions.actions.last as AnswerUiOpenPlaceAction;
        expect(openAction.placeId, 'pl_gushan');

        // Toggle to List View and back to Map View
        await tester.tap(find.byTooltip('列表视图'));
        await tester.pumpAndSettle();
        expect(find.byTooltip('地图视图'), findsOneWidget);

        await tester.tap(find.byTooltip('地图视图'));
        await tester.pumpAndSettle();
        expect(find.byTooltip('列表视图'), findsOneWidget);
      },
    );

    testWidgets('delegates canvas to optional AnswerUiMapPort and falls back when null', (tester) async {
      final engine = DefaultAnswerUiEngine();
      const geo = _FakeGeoPort(places: _samplePlaces, routes: _sampleRoutes);
      const source = '''
root = MapView(["pl_duanqiao", "pl_gushan"], ["rt_westlake"], null, null, "宿主底图测试")
''';

      final customPort = _StubMapPort(returnNull: false);
      await tester.pumpWidget(_wrap(engine.buildBlock(
        blockKey: 'host-map-1',
        source: source,
        streaming: false,
        host: AnswerUiHostServices(geoResolver: geo, mapPort: customPort),
      )));
      await tester.pumpAndSettle();

      expect(find.text('HOST_CUSTOM_MAP_CANVAS'), findsOneWidget);
      expect(customPort.lastRequest, isNotNull);
      expect(customPort.lastRequest!.places, hasLength(2));

      final nullPort = _StubMapPort(returnNull: true);
      await tester.pumpWidget(_wrap(engine.buildBlock(
        blockKey: 'host-map-2',
        source: source,
        streaming: false,
        host: AnswerUiHostServices(geoResolver: geo, mapPort: nullPort),
      )));
      await tester.pumpAndSettle();

      expect(find.text('HOST_CUSTOM_MAP_CANVAS'), findsNothing);
      expect(find.byTooltip('重置视角'), findsOneWidget);
    });

    testWidgets('gracefully degrades MapView without verified coordinates to ordered topology list', (tester) async {
      final engine = DefaultAnswerUiEngine();
      final actions = _RecordingActionPort();

      // Even if untrusted DSL attempts to inject raw lat/lng, MapView MUST ignore them.
      const source = '''
root = MapView(
  [
    {title: "南锣鼓巷", day: "Day 1", address: "北京市东城区", lat: 39.937, lng: 116.403},
    {title: "什刹海", day: "Day 1", address: "北京市西城区", note: "傍晚散步"}
  ],
  null,
  null,
  null,
  "北京胡同漫步"
)
''';

      await tester.pumpWidget(_wrap(engine.buildBlock(
        blockKey: 'fallback-map',
        source: source,
        streaming: false,
        host: AnswerUiHostServices(actions: actions),
      )));
      await tester.pumpAndSettle();

      expect(find.text('北京胡同漫步'), findsOneWidget);
      expect(find.textContaining('未接入实时坐标'), findsOneWidget);
      expect(find.byTooltip('重置视角'), findsNothing);
      expect(find.text('南锣鼓巷'), findsOneWidget);
      expect(find.text('什刹海'), findsOneWidget);

      // Tap navigation icon for stop 2 -> emits name-only AnswerUiOpenMapAction
      await tester.tap(find.byTooltip('去地图搜索：什刹海'));
      await tester.pumpAndSettle();

      expect(actions.actions, hasLength(1));
      final nav = actions.actions.first as AnswerUiOpenMapAction;
      expect(nav.name, '什刹海');
      expect(nav.address, '北京市西城区');
      expect(nav.lat, isNull);
      expect(nav.lng, isNull);
      expect(nav.hasVerifiedCoordinates, isFalse);
    });

    testWidgets(
      'renders MapView and PlaceCard at 320px narrow width and 1.4x text scale without overflow and with >= 44px targets',
      (tester) async {
        final engine = DefaultAnswerUiEngine();
        final actions = _RecordingActionPort();
        const geo = _FakeGeoPort(places: _samplePlaces, routes: _sampleRoutes);

        const source = r'''
$selected = "pl_duanqiao"
root = Stack([
  MapView(
    [
      {id: "pl_duanqiao", day: "Day 1", tag: "1"},
      {id: "pl_gushan", day: "Day 1", tag: "2"}
    ],
    [{id: "rt_westlake", day: "Day 1"}],
    "all",
    $selected,
    "西湖深度漫步与沿线打卡路线总览",
    "compact"
  ),
  PlaceCard(
    "断桥残雪观景点（白堤东端入口）",
    "pl_duanqiao",
    null,
    "自然景观 · 4.8",
    [["建议停留", "45 分钟"], ["附近地铁", "龙翔桥站 C 口步行约 12 分钟"]],
    null,
    "清晨光线柔和，适合顺着白堤步行前往孤山公园。"
  ),
  PlaceCard(
    "无校验测试咖啡馆",
    null,
    "上海市徐汇区安福路 123 号",
    "精品咖啡",
    null,
    null,
    "手冲风味干净。"
  )
])
''';

        await tester.pumpWidget(_wrap(
          engine.buildBlock(
            blockKey: 'narrow-geo',
            source: source,
            streaming: false,
            host: AnswerUiHostServices(actions: actions, geoResolver: geo),
          ),
          width: 320,
          textScale: 1.4,
          disableAnimations: true,
        ));
        await tester.pumpAndSettle();

        expect(tester.takeException(), isNull);
        expect(find.text('西湖深度漫步与沿线打卡路线总览'), findsOneWidget);
        expect(find.text('断桥残雪观景点（白堤东端入口）'), findsOneWidget);
        expect(find.text('无校验测试咖啡馆'), findsOneWidget);

        // Check >= 44x44 touch targets for map controls and primary action buttons
        final resetBtnSize = tester.getSize(find.byTooltip('重置视角'));
        expect(resetBtnSize.width, greaterThanOrEqualTo(44));
        expect(resetBtnSize.height, greaterThanOrEqualTo(44));

        final navBtnSize = tester.getSize(find.text('导航').first);
        expect(navBtnSize.height, greaterThan(0));
        final navPressable = find.ancestor(
          of: find.text('导航').first,
          matching: find.byType(UiPressable),
        );
        final navHitSize = tester.getSize(navPressable.first);
        expect(navHitSize.height, greaterThanOrEqualTo(44));
        expect(navHitSize.width, greaterThanOrEqualTo(44));

        // Tap default Copy Address on unverified PlaceCard
        await tester.ensureVisible(find.text('复制地址'));
        await tester.tap(find.text('复制地址'));
        await tester.pumpAndSettle();
        expect(actions.actions.last, isA<AnswerUiCopyAction>());
        expect(
          (actions.actions.last as AnswerUiCopyAction).text,
          '上海市徐汇区安福路 123 号',
        );
      },
    );

    testWidgets('supports English AnswerUiStrings preset and dark theme cleanly', (tester) async {
      final engine = DefaultAnswerUiEngine();
      final darkBase = AnswerUiThemeData.dark();
      final darkEnTheme = AnswerUiThemeData(
        brightness: darkBase.brightness,
        paper: darkBase.paper,
        surfaceSubtle: darkBase.surfaceSubtle,
        surfaceMuted: darkBase.surfaceMuted,
        textPrimary: darkBase.textPrimary,
        textSecondary: darkBase.textSecondary,
        textTertiary: darkBase.textTertiary,
        textInverse: darkBase.textInverse,
        border: darkBase.border,
        subtleBorder: darkBase.subtleBorder,
        accent: darkBase.accent,
        positive: darkBase.positive,
        warning: darkBase.warning,
        danger: darkBase.danger,
        info: darkBase.info,
        chartPalette: darkBase.chartPalette,
        chartGrid: darkBase.chartGrid,
        chartAxis: darkBase.chartAxis,
        strings: const AnswerUiStrings.en(),
      );

      const source = '''
root = Stack([
  MapView([{title: "Central Park", address: "New York, NY"}], null, null, null, "NYC Walk"),
  PlaceCard("Blue Bottle Coffee", null, "450 W 15th St", "Cafe")
])
''';

      await tester.pumpWidget(_wrap(
        engine.buildBlock(
          blockKey: 'en-dark-geo',
          source: source,
          streaming: false,
          host: const AnswerUiHostServices(),
        ),
        themeData: darkEnTheme,
      ));
      await tester.pumpAndSettle();

      expect(tester.takeException(), isNull);
      expect(find.textContaining('No verified coordinates'), findsOneWidget);
      expect(find.text('Search in Maps'), findsOneWidget);
      expect(find.text('Copy address'), findsOneWidget);
    });
  });
}
