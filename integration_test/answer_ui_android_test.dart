import 'dart:io';
import 'dart:ui' as ui;

import 'package:ai_chat/providers/chat_dependency_providers.dart';
import 'package:ai_chat/services/answer_ui/host_answer_ui_engine.dart';
import 'package:ai_chat/theme/app_theme.dart';
import 'package:ai_chat/widgets/chat_blocks/final_response_block.dart';
import 'package:ai_chat/widgets/settings/chat_preferences_panel.dart';
import 'package:answer_ui/answer_ui.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:path_provider/path_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

const _compareAndCalcMarkdown = r'''
下面为你整理了三款轻量徒步背包的横向对比，并附上可交互的行程预算试算工具：

```ui
$days = 4
$people = 2
$comfort = false
root = Stack([tip, compare, calc])
tip = Callout("选型建议", "周末单日轻徒步优先选松林 23L，背负与容量最均衡；预算敏感可选云谷 18L。", "tip")
compare = CompareView([
  {title: "松林 23L", badge: "均衡推荐", specs: [["容量", "23L"], ["自重", "360g"], ["售价", "499元"]], pros: ["背负贴合", "仓位分区合理"], cons: ["防水一般"]},
  {title: "云谷 18L", badge: "最轻", specs: [["容量", "18L"], ["自重", "295g"], ["售价", "389元"]], pros: ["极轻便携", "性价比高"], cons: ["容量偏小"]},
  {title: "岩川 30L", specs: [["容量", "30L"], ["自重", "480g"], ["售价", "629元"]], pros: ["自带防雨罩", "装载力强"], cons: ["自重偏高"]}
], "松林 23L")
calc = Card("云南出行预算试算", [
  Slider($days, "行程天数", 2, 10, 1, "天"),
  Segmented($people, "同行人数", [["2人", 2], ["4人", 4], ["6人", 6]]),
  Toggle($comfort, "升级舒适型住宿", "人均每晚由 180 元升至 350 元"),
  Grid([
    Metric("预估总预算", $people * (1200 + $days * (150 + ($comfort ? 350 : 180))), "元", null, "accent"),
    Metric("人均总花销", 1200 + $days * (150 + ($comfort ? 350 : 180)), "元/人")
  ], 2),
  Row([
    ActionButton("带入草稿继续聊", @Draft("按 " + $people + " 人 " + $days + " 天" + ($comfort ? "舒适" : "经济") + "方案继续细化"), "primary", "send"),
    ActionButton("复制参数", @Copy($people + "人 " + $days + "天"), "secondary", "copy")
  ])
], "拖动滑块与开关，实时重算")
```
''';

const _chartsAndStudyMarkdown = r'''
以下是本周数据走势与复习测验：

```ui
root = Stack([charts, study])
charts = Tabs(["销量对比", "一周气温", "预算占比", "冲煮流程"], [
  BarChart([["南店", 128], ["北店", 95], ["西店", 173], ["东店", 142]], "本周门店销量", "件"),
  LineChart([["周一", 22], ["周二", 25], ["周三", 27], ["周四", 24], ["周五", 21], ["周六", 26], ["周日", 28]], "每日最高温", "°C", 25),
  DonutChart([["住宿", 1400], ["交通", 1200], ["餐饮", 900], ["门票", 450]], "旅行预算构成", "元"),
  Flowchart(["称豆研磨", ["92°C 闷蒸 30s", "温杯润纸"], "分段注水", "出杯享用"])
])
study = Stack([
  DataTable(["状态码", "含义", "常见原因"], [["401", "未认证", "缺少或失效 Token"], ["403", "无权限", "角色权限不足"], ["429", "限流", "请求过于频繁"]], true, "高频 HTTP 状态码"),
  Checklist([["护照与证件", "提前核对有效期", true], ["轻便雨具", "京都午后易阵雨"], ["充电宝", "20000mAh 以内"]], "出发打包清单"),
  Quiz("接口触发限流时，服务端通常返回哪个状态码？", ["401 Unauthorized", "403 Forbidden", "429 Too Many Requests", "502 Bad Gateway"], 2, "429 表示客户端在给定时间内发送了过多请求。"),
  Flashcard("401 vs 403 核心区别", "401 表示未认证（不知道你是谁）；403 表示已认证但无权限（知道你是谁，但不允许访问）。", "认证 vs 授权")
])
```
''';

const _naturalGpt6KyotoMarkdown = r'''
## 京都 2 天轻松行程

这版以**每天一个片区、留出休息时间**为主。住在京都站、四条河原町一带都方便；具体交通可按住宿位置调整。

### 第一天｜清水寺・东山・祇园

```ui
root = Timeline([["09:30","清水寺","慢慢逛寺院与周边，不必赶早打卡。"],["11:30","二年坂、三年坂","沿街散步、喝咖啡或挑些小店逛逛。"],["13:00","午餐与休息","在东山附近吃午饭，找家店坐一会儿。"],["14:30","八坂神社・祇园","看体力选择散步路线；不必把附近景点全塞进来。"],["17:00","回住宿休息","晚上在住宿附近吃饭，早点收工。"]])
```

东山一带步行路段较多，也有坡道，穿舒适的鞋会轻松不少。若人多或走累了，可以少逛一段街区，直接回去休息。

### 第二天｜岚山

```ui
root = Timeline([["09:00","前往岚山","建议搭电车前往，尽量避开拥挤的公交路段。"],["10:00","竹林小径・天龙寺","选一处重点慢逛；想进寺院再安排天龙寺。"],["12:30","午餐","在岚山附近用餐，坐下来休息。"],["14:00","渡月桥周边","沿河散步、喝茶；天气好时可以多留一会儿。"],["15:30","返回市区","留出弹性，不必再追加远处景点。"]])
```

如果第一天已经走得比较多，第二天就把岚山安排得更松：竹林、午餐、河边散步三项就够了。寺院入场与营业时间可能随日期变化，出发前再确认一次。

## 出发前打包清单

按季节增减衣物；京都夏天闷热、冬天偏冷，雨具也值得带上。

```ui
root = Checklist([["护照、机票与住宿信息"],["银行卡与少量日元现金"],["手机、充电线与充电器"],["日本可用的充电转换头（确认设备电压兼容）"],["交通 IC 卡或交通支付方式"],["舒适好走的鞋"],["换洗衣物与袜子"],["外套或防晒用品（按季节）"],["折叠伞或轻便雨衣"],["常用药与个人用品"],["纸巾、湿巾与小袋子"],["水瓶或随身小包"]],"京都出发前打包清单")
```
''';

const _naturalDeepSeekMortgageMarkdown = r'''
按 **200 万 / 30 年 / 年利率 3.2% / 等额本息** 计算：**每月大约还 8,649 元**，30 年下来总利息约 111 万元。

```ui
root = Grid([m1, m2, m3, m4], 2)
m1 = Metric("每月月供", 8649, "元")
m2 = Metric("还款总额", 311, "万元")
m3 = Metric("支付利息", 111, "万元")
m4 = Metric("首月利息", 5333, "元")
```

计算用的是标准等额本息公式 `M = P × r × (1+r)^n / [(1+r)^n − 1]`：其中月利率 r = 3.2%/12 ≈ 0.2667%，期数 n = 360。由于月供固定，前期利息占了大头，首月 8,649 元里有 5,333 元是利息，只有 3,316 元在还本金。

### 自己调金额、年限和利率

```ui
$amount = 200
$years = 30
$rate = 3.2
root = Card("等额本息试算器", [s1, s2, s3, d, g])
s1 = Slider($amount, "贷款金额", 50, 500, 10, "万元")
s2 = Slider($years, "贷款年限", 5, 30, 1, "年")
s3 = Slider($rate, "年利率", 2, 6, 0.05, "%")
d = Divider()
g = Grid([mm1, mm2, mm3, mm4], 2)
mm1 = Metric("每月月供", round($amount*10000*($rate/1200)*pow(1+$rate/1200,$years*12)/(pow(1+$rate/1200,$years*12)-1)), "元")
mm2 = Metric("还款总额", round($amount*10000*($rate/1200)*pow(1+$rate/1200,$years*12)/(pow(1+$rate/1200,$years*12)-1)*$years*12/10000), "万元")
mm3 = Metric("支付利息", round($amount*10000*($rate/1200)*pow(1+$rate/1200,$years*12)/(pow(1+$rate/1200,$years*12)-1)*$years*12/10000-$amount), "万元")
mm4 = Metric("首月利息", round($amount*10000*$rate/1200), "元")
```

### 同样 200 万，缩短年限能省多少

```ui
root = DataTable(["年限", "月供(元)", "总利息(万元)", "比 30 年省"], [
  ["30 年", 8649, 111.4, "—"],
  ["25 年", 9694, 90.8, 20.6],
  ["20 年", 11294, 71.1, 40.3"],
  ["15 年", 14005, 52.1, 59.3]
], true, "利率 3.2%，等额本息")
```

年限每缩短 5 年，月供增加约 1,000~2,700 元，利息则减少 20 万以上；供款压力能承受的话，缩短年限比提前还款更直接。

### 两个提醒

- **利率并非固定**：3.2% 是假设值，实际利率随 5 年期以上 LPR 加点浮动，具体以所在城市银行的报价为准；重定价日之后，月供会变化。试算器里的利率滑块可以自行调整。
- **等额本金作对比**：同样 200 万、30 年、3.2%，首月约 10,889 元，之后每月递减约 15 元，总利息约 96.3 万元，比等额本息少约 15 万元，代价是前期月供高出 2,000 多元。如果你打算几年内提前还款，等额本金更划算。

```ui
root = DonutChart([["本金",200],["利息",111.4]], "30 年还款构成（万元）")
```
''';

const _naturalDeepSeekBackpackMarkdown = r'''
## 结论：优先选松林 23L

单日徒步的三项关键需求是「装得下、背得轻、价格可以接受」，松林正好落在中间：23L 装得下外套、雨具、1.5L 水、午餐和备用的干衣服，360g 依然属于超轻量级别，499 元是三款里最划算的。它唯一的短板是防水，加 40–60 元买个防雨罩就能补齐，总价约 550 元，仍然比岩川便宜，还轻了 120g。

```ui
root = CompareView([{title:"松林 23L",badge:"推荐",specs:[["容量","23 L"],["重量","360 g"],["价格","499 元"],["防水","一般（建议配防雨罩）"],["单日适配度","通用，4季可用"]],pros:["容量与重量最平衡","价格最低，性价比高","23L 装得下厚外套和雨具"],cons:["雨天需另配防雨罩"]},{title:"云谷 18L",specs:[["容量","18 L"],["重量","295 g"],["价格","389 元"],["防水","轻度防泼水"],["单日适配度","夏季/极简快走"]],pros:["最轻（295 g）","最便宜","背起来几乎没负担"],cons:["18L 偏小，秋冬带外套就紧张","只有防泼水，中雨要另加罩"]},{title:"岩川 30L",specs:[["容量","30 L"],["重量","480 g"],["价格","629 元"],["防水","自带防雨罩（省心）"],["单日适配度","冬季/摄影/多雨地区"]],pros:["自带防雨罩，雨天最省心","30L 装载余量大","可兼顾 1–2 日轻装"],cons:["单日使用偏大，容易晃","最重，比松林重 120 g","最贵，比松林贵 130 元"]}], "松林 23L")
```

### 决策路径

```ui
root = Flowchart([["你的单日行程是？", ["多雨地区 / 冬季厚装备 / 带摄影器材 → 岩川 30L", "夏季极简快走，带东西少 → 云谷 18L", "常规四季单日（多数人）→ 松林 23L"]], ["松林 23L 补一刀", ["加购独立防雨罩（约 40–60 元）", "总预算 550 元左右，仍低于岩川"]], ["下单前验证", ["把要带的装备装一遍", "背 5–8 kg 试背，看腰带是否贴合髋骨"]]])
```
''';

Future<void> _captureBoundary(GlobalKey key, String filename) async {
  final boundary =
      key.currentContext?.findRenderObject() as RenderRepaintBoundary?;
  if (boundary == null) return;
  final image = await boundary.toImage(pixelRatio: 2.0);
  final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
  if (bytes == null) return;
  final dir = await getTemporaryDirectory();
  final file = File('${dir.path}/$filename');
  await file.writeAsBytes(bytes.buffer.asUint8List(), flush: true);
}

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  testWidgets(
      'Android emulator visual and interactive acceptance for Answer UI',
      (tester) async {
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    final boundaryKey = GlobalKey();
    String? drafted;

    // 1. Render CompareView + Interactive Budget Calculator in Claude light theme
    await tester.pumpWidget(
      ProviderScope(
        overrides: [sharedPreferencesProvider.overrideWithValue(prefs)],
        child: MaterialApp(
          debugShowCheckedModeBanner: false,
          theme: AppTheme.light(),
          home: Scaffold(
            backgroundColor: AppTheme.light().scaffoldBackgroundColor,
            body: SafeArea(
              child: RepaintBoundary(
                key: boundaryKey,
                child: ColoredBox(
                  color: AppTheme.light().scaffoldBackgroundColor,
                  child: SingleChildScrollView(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 12,
                      vertical: 12,
                    ),
                    child: FinalResponseBlock(
                      title: '最终回答',
                      text: _compareAndCalcMarkdown,
                      markdownCacheKey: 'android-accept-1',
                      isStreaming: false,
                      onInsertDraft: (text) => drafted = text,
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    await _captureBoundary(boundaryKey, 'answer_ui_01_compare_top.png');

    // Scroll to budget calculator & interact with Segmented, Toggle, and @Draft
    await tester.ensureVisible(find.text('4人'));
    await tester.pumpAndSettle();
    await _captureBoundary(boundaryKey, 'answer_ui_02_calc_before.png');

    await tester.tap(find.text('4人'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('升级舒适型住宿'));
    await tester.pumpAndSettle();

    // 4 * (1200 + 4 * (150 + 350)) = 4 * 3200 = 12800
    expect(find.textContaining('12800', findRichText: true), findsOneWidget);
    await _captureBoundary(boundaryKey, 'answer_ui_03_calc_after.png');

    await tester.ensureVisible(find.text('带入草稿继续聊'));
    await tester.tap(find.text('带入草稿继续聊'));
    await tester.pumpAndSettle();
    expect(drafted, '按 4 人 4 天舒适方案继续细化');

    // 2. Render Charts + DataTable + Checklist + Quiz + Flashcard in Olive Paper theme
    await tester.pumpWidget(
      ProviderScope(
        key: const ValueKey('scene-2'),
        overrides: [sharedPreferencesProvider.overrideWithValue(prefs)],
        child: MaterialApp(
          debugShowCheckedModeBanner: false,
          theme: AppTheme.dark(),
          home: Scaffold(
            backgroundColor: AppTheme.dark().scaffoldBackgroundColor,
            body: SafeArea(
              child: RepaintBoundary(
                key: boundaryKey,
                child: ColoredBox(
                  color: AppTheme.dark().scaffoldBackgroundColor,
                  child: const SingleChildScrollView(
                    key: ValueKey('scroll-2'),
                    padding: EdgeInsets.symmetric(
                      horizontal: 12,
                      vertical: 12,
                    ),
                    child: FinalResponseBlock(
                      title: '最终回答',
                      text: _chartsAndStudyMarkdown,
                      markdownCacheKey: 'android-accept-2',
                      isStreaming: false,
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    await _captureBoundary(boundaryKey, 'answer_ui_04_charts_bar.png');

    // Switch tab to LineChart
    await tester.tap(find.text('一周气温'));
    await tester.pumpAndSettle();
    await _captureBoundary(boundaryKey, 'answer_ui_05_charts_line.png');

    // Switch tab to DonutChart
    await tester.tap(find.text('预算占比'));
    await tester.pumpAndSettle();
    await _captureBoundary(boundaryKey, 'answer_ui_06_charts_donut.png');

    // Scroll down to DataTable + Checklist + Quiz + Flashcard and interact
    await tester.ensureVisible(find.text('轻便雨具'));
    await tester.tap(find.text('轻便雨具'));
    await tester.pumpAndSettle();
    expect(find.text('2 / 3 已完成'), findsOneWidget);

    await tester.ensureVisible(find.text('429 Too Many Requests'));
    await tester.tap(find.text('429 Too Many Requests'));
    await tester.pumpAndSettle();
    expect(find.textContaining('过多请求'), findsOneWidget);

    await tester.ensureVisible(find.text('401 vs 403 核心区别'));
    await tester.tap(find.text('401 vs 403 核心区别'));
    await tester.pumpAndSettle();
    expect(find.textContaining('未认证'), findsWidgets);
    await _captureBoundary(boundaryKey, 'answer_ui_07_study_interactive.png');

    // 3. Verify ChatPreferencesPanel density preference toggle
    final container = ProviderContainer(
      overrides: [sharedPreferencesProvider.overrideWithValue(prefs)],
    );
    addTearDown(container.dispose);

    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp(
          debugShowCheckedModeBanner: false,
          theme: AppTheme.light(),
          home: Scaffold(
            backgroundColor: AppTheme.light().scaffoldBackgroundColor,
            body: SafeArea(
              child: RepaintBoundary(
                key: boundaryKey,
                child: ColoredBox(
                  color: AppTheme.light().scaffoldBackgroundColor,
                  child: const Padding(
                    padding: EdgeInsets.all(16),
                    child: ChatPreferencesPanel(),
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('回答呈现风格'), findsOneWidget);
    expect(find.text('自动图文'), findsOneWidget);
    await _captureBoundary(boundaryKey, 'answer_ui_08_settings_density.png');

    await tester.tap(find.text('回答呈现风格'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('简洁纯文'));
    await tester.pumpAndSettle();
    expect(container.read(answerUiDensityProvider), AnswerUiDensity.simpleText);
    expect(find.text('简洁纯文'), findsOneWidget);

    // 4. Real UNEDITED gpt-6-luna output (Kyoto trip: interleaved Markdown + borderless Timelines + Checklist)
    await tester.pumpWidget(
      ProviderScope(
        key: const ValueKey('scene-natural-gpt6'),
        overrides: [sharedPreferencesProvider.overrideWithValue(prefs)],
        child: MaterialApp(
          debugShowCheckedModeBanner: false,
          theme: AppTheme.light(),
          home: Scaffold(
            backgroundColor: AppTheme.light().scaffoldBackgroundColor,
            body: SafeArea(
              child: RepaintBoundary(
                key: boundaryKey,
                child: ColoredBox(
                  color: AppTheme.light().scaffoldBackgroundColor,
                  child: const SingleChildScrollView(
                    key: ValueKey('scroll-natural-gpt6'),
                    padding: EdgeInsets.symmetric(horizontal: 12, vertical: 12),
                    child: FinalResponseBlock(
                      title: '最终回答',
                      text: _naturalGpt6KyotoMarkdown,
                      markdownCacheKey: 'android-natural-gpt6-kyoto',
                      isStreaming: false,
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    await _captureBoundary(boundaryKey, 'answer_ui_09_natural_gpt6_kyoto_top.png');

    await tester.ensureVisible(find.text('护照、机票与住宿信息'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('护照、机票与住宿信息'));
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.text('舒适好走的鞋'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('舒适好走的鞋'));
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.text('京都出发前打包清单'));
    await tester.pumpAndSettle();
    expect(find.text('2 / 12 已完成'), findsOneWidget);
    await _captureBoundary(boundaryKey, 'answer_ui_10_natural_gpt6_kyoto_checklist.png');

    // 5. Real UNEDITED deepseek-flash output (Mortgage: Grid + prose + interactive Card + DataTable + DonutChart)
    await tester.pumpWidget(
      ProviderScope(
        key: const ValueKey('scene-natural-deepseek-mortgage'),
        overrides: [sharedPreferencesProvider.overrideWithValue(prefs)],
        child: MaterialApp(
          debugShowCheckedModeBanner: false,
          theme: AppTheme.light(),
          home: Scaffold(
            backgroundColor: AppTheme.light().scaffoldBackgroundColor,
            body: SafeArea(
              child: RepaintBoundary(
                key: boundaryKey,
                child: ColoredBox(
                  color: AppTheme.light().scaffoldBackgroundColor,
                  child: const SingleChildScrollView(
                    key: ValueKey('scroll-natural-deepseek-mortgage'),
                    padding: EdgeInsets.symmetric(horizontal: 12, vertical: 12),
                    child: FinalResponseBlock(
                      title: '最终回答',
                      text: _naturalDeepSeekMortgageMarkdown,
                      markdownCacheKey: 'android-natural-deepseek-mortgage',
                      isStreaming: false,
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    await _captureBoundary(boundaryKey, 'answer_ui_11_natural_deepseek_mortgage_top.png');

    await tester.ensureVisible(find.text('利率 3.2%，等额本息'));
    await tester.ensureVisible(find.text('30 年还款构成（万元）'));
    await tester.pumpAndSettle();
    // Verify the stray-quote table row ("20 年", 11294, 71.1, 40.3") parsed cleanly!
    expect(find.text('11294'), findsOneWidget);
    await _captureBoundary(boundaryKey, 'answer_ui_12_natural_deepseek_mortgage_bottom.png');

    // 6. Real UNEDITED deepseek-flash backpack CompareView + nested Flowchart
    await tester.pumpWidget(
      ProviderScope(
        key: const ValueKey('scene-natural-deepseek-backpack'),
        overrides: [sharedPreferencesProvider.overrideWithValue(prefs)],
        child: MaterialApp(
          debugShowCheckedModeBanner: false,
          theme: AppTheme.light(),
          home: Scaffold(
            backgroundColor: AppTheme.light().scaffoldBackgroundColor,
            body: SafeArea(
              child: RepaintBoundary(
                key: boundaryKey,
                child: ColoredBox(
                  color: AppTheme.light().scaffoldBackgroundColor,
                  child: const SingleChildScrollView(
                    key: ValueKey('scroll-natural-deepseek-backpack'),
                    padding: EdgeInsets.symmetric(horizontal: 12, vertical: 12),
                    child: FinalResponseBlock(
                      title: '最终回答',
                      text: _naturalDeepSeekBackpackMarkdown,
                      markdownCacheKey: 'android-natural-deepseek-backpack',
                      isStreaming: false,
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    await tester.ensureVisible(find.text('下单前验证'));
    await tester.pumpAndSettle();
    await _captureBoundary(boundaryKey, 'answer_ui_13_natural_deepseek_flowchart.png');
  });
}
