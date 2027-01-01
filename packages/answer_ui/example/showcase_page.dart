import 'package:answer_ui/answer_ui.dart';
import 'package:flutter/material.dart';

/// Standalone component showcase for visual review across themes, narrow width
/// (320px), large system text scale, and live interactive streaming.
class AnswerUiShowcasePage extends StatefulWidget {
  const AnswerUiShowcasePage({super.key});

  @override
  State<AnswerUiShowcasePage> createState() => _AnswerUiShowcasePageState();
}

class _AnswerUiShowcasePageState extends State<AnswerUiShowcasePage> {
  final _engine = DefaultAnswerUiEngine();
  bool _dark = false;
  bool _narrow = false;
  bool _largeText = false;
  String? _lastAction;

  static const _demoSource = r'''
$loan = 200
$years = 30
$vip = false
root = Stack([tip, compare, calc, charts, study])
tip = Callout("综合建议", "预算可控时优先选择轻量与售后均衡的方案，下方可直接试算与排序。", "tip")
compare = CompareView([
  {title: "松林 23L", badge: "均衡推荐", specs: [["容量", "23L"], ["重量", "360g"], ["价格", "499元"]], pros: ["背负舒适", "仓位合理"], cons: ["防水一般"]},
  {title: "云谷 18L", badge: "最轻", specs: [["容量", "18L"], ["重量", "295g"], ["价格", "389元"]], pros: ["极轻便携", "性价比高"], cons: ["容量偏小"]},
  {title: "岩川 30L", specs: [["容量", "30L"], ["重量", "480g"], ["价格", "629元"]], pros: ["自带防雨罩", "装载力强"], cons: ["自重偏高"]}
], "松林 23L")
calc = Card("房贷与偏好试算", [
  Slider($loan, "贷款金额", 100, 300, 10, "万"),
  Segmented($years, "贷款年限", [["20年", 20], ["30年", 30]]),
  Toggle($vip, "首套利率优惠", "按 3.0% 估算"),
  Grid([
    Metric("参考月供", round(($loan * 10000) * ((($vip ? 0.03 : 0.032) / 12) * pow(1 + (($vip ? 0.03 : 0.032) / 12), $years * 12)) / (pow(1 + (($vip ? 0.03 : 0.032) / 12), $years * 12) - 1)), "元/月", null, "accent"),
    Metric("总贷款", $loan, "万元")
  ], 2),
  Row([
    ActionButton("带入草稿继续聊", @Draft("按贷款 " + $loan + " 万、" + $years + " 年方案继续分析"), "primary", "send"),
    ActionButton("复制参数", @Copy("贷款 " + $loan + " 万 / " + $years + " 年"), "secondary", "copy")
  ])
], "实时本地计算，无需额外等待")
charts = Tabs(["销量对比", "一周气温", "支出占比", "冲煮流程"], [
  BarChart([["南店", 128], ["北店", 95], ["西店", 173], ["东店", 142]], "本周门店销量", "件"),
  LineChart([["周一", 22], ["周二", 25], ["周三", 27], ["周四", 24], ["周五", 21], ["周六", 26], ["周日", 28]], "每日最高温", "°C", 25),
  DonutChart([["住宿", 1400], ["交通", 1200], ["餐饮", 900], ["门票", 450]], "旅行预算构成", "元"),
  Flowchart(["称豆研磨", ["92°C 闷蒸 30s", "准备滤杯"], "分段注水", "出杯享用"])
])
study = Stack([
  Checklist([["护照与证件", "提前核对有效期", true], ["轻便雨具", "京都午后易阵雨"], ["充电宝", "20000mAh 以内"]], "出发打包清单"),
  Quiz("接口触发限流时，服务端通常返回哪个状态码？", ["401 Unauthorized", "403 Forbidden", "429 Too Many Requests", "502 Bad Gateway"], 2, "429 表示客户端在给定时间内发送了过多请求。"),
  Flashcard("401 vs 403 核心区别", "401 表示未认证（你是谁不知道）；403 表示已认证但无权限（知道你是谁，但不允许访问）。", "认证 vs 授权")
])
''';

  @override
  Widget build(BuildContext context) {
    final themeData =
        _dark ? AnswerUiThemeData.dark() : AnswerUiThemeData.light();
    final content = AnswerUiTheme(
      data: themeData,
      child: _engine.buildBlock(
        blockKey: 'showcase-main',
        source: _demoSource,
        streaming: false,
        host: AnswerUiHostServices(
          actions: _ShowcaseActionPort((msg) => setState(() => _lastAction = msg)),
        ),
      ),
    );

    return Scaffold(
      backgroundColor: _dark ? const Color(0xFF161614) : const Color(0xFFFCFBF9),
      appBar: AppBar(
        title: const Text('Answer UI Showcase'),
        actions: [
          IconButton(
            tooltip: '切换亮暗',
            icon: Icon(_dark ? Icons.light_mode : Icons.dark_mode),
            onPressed: () => setState(() => _dark = !_dark),
          ),
          IconButton(
            tooltip: '320px 窄屏',
            icon: Icon(_narrow ? Icons.tablet : Icons.smartphone),
            onPressed: () => setState(() => _narrow = !_narrow),
          ),
          IconButton(
            tooltip: '大字号',
            icon: const Icon(Icons.text_fields),
            onPressed: () => setState(() => _largeText = !_largeText),
          ),
        ],
      ),
      body: MediaQuery(
        data: MediaQuery.of(context).copyWith(
          textScaler: TextScaler.linear(_largeText ? 1.45 : 1.0),
        ),
        child: SingleChildScrollView(
          padding: const EdgeInsets.all(16),
          child: Center(
            child: ConstrainedBox(
              constraints: BoxConstraints(maxWidth: _narrow ? 320 : 640),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  if (_lastAction != null)
                    Padding(
                      padding: const EdgeInsets.only(bottom: 12),
                      child: Text('Last host action: $_lastAction'),
                    ),
                  content,
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _ShowcaseActionPort implements AnswerUiActionPort {
  _ShowcaseActionPort(this.onLog);
  final ValueChanged<String> onLog;

  @override
  void handleAction(BuildContext context, AnswerUiHostAction action) {
    final msg = switch (action) {
      AnswerUiCopyAction(:final text) => 'COPY: $text',
      AnswerUiInsertDraftAction(:final text) => 'DRAFT: $text',
      AnswerUiOpenPhotoAction(:final photo) => 'PHOTO: ${photo.id}',
      AnswerUiOpenLinkAction(:final uri) => 'LINK: $uri',
      AnswerUiOpenMapAction(:final name, :final mode) =>
        'NAVIGATE(${mode.name}): $name',
      AnswerUiOpenPlaceAction(:final name) => 'OPEN_PLACE: $name',
      AnswerUiHostExternalAction(:final kind, :final payload) =>
        'EXTERNAL(${kind.name}): $payload',
    };
    onLog(msg);
  }
}
