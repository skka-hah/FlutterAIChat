import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:ai_chat/labs/phone/labs_phone_channel.dart';
import 'package:ai_chat/labs/phone/labs_phone_models.dart';
import 'package:ai_chat/labs/phone/labs_phone_tool_handlers.dart';
import 'package:ai_chat/main_labs.dart' as app;
import 'package:ai_chat/models/chat_message.dart';
import 'package:ai_chat/models/tool/ephemeral_visual_observation.dart';
import 'package:ai_chat/models/tool/tool_result.dart';
import 'package:ai_chat/pages/chat_page.dart';
import 'package:ai_chat/tools/core/tool_execution_context.dart';
import 'package:ai_chat/tools/core/tool_handler.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';

void _log(String msg) => debugPrint('[L4-E2E] $msg');

class _ParsedElement {
  const _ParsedElement({
    required this.id,
    required this.role,
    required this.text,
    required this.desc,
    required this.viewId,
    required this.isEditable,
    required this.isOcr,
    required this.isProtected,
  });

  final int id;
  final String role;
  final String text;
  final String desc;
  final String viewId;
  final bool isEditable;
  final bool isOcr;
  final bool isProtected;

  bool get isChromeAddressBar {
    final v = viewId.toLowerCase();
    final t = text.toLowerCase();
    final d = desc.toLowerCase();
    return v.contains('url_bar') ||
        v.contains('search_box') ||
        t.contains('127.0.0.1') ||
        t.contains('fixture.html') ||
        d.contains('address') ||
        d.contains('地址栏');
  }
}

final _elementLineRe = RegExp(r'^(?:\+\s*)?\[(\d+)\]\s+(\S+)\s+"([^"]*)"(.*)$');
final _descRe = RegExp(r'desc="([^"]*)"');
final _viewIdRe = RegExp(r'(?:^|\s)id=([^\s]+)');

List<_ParsedElement> _parseElements(String screenText) {
  final out = <_ParsedElement>[];
  for (final raw in screenText.split('\n')) {
    final line = raw.trim();
    if (line.startsWith('- ')) continue;
    final m = _elementLineRe.firstMatch(line);
    if (m == null) continue;
    final id = int.tryParse(m.group(1) ?? '');
    if (id == null) continue;
    final text = m.group(3) ?? '';
    final rest = m.group(4) ?? '';
    out.add(_ParsedElement(
      id: id,
      role: m.group(2) ?? '',
      text: text,
      desc: _descRe.firstMatch(rest)?.group(1) ?? '',
      viewId: _viewIdRe.firstMatch(rest)?.group(1) ?? '',
      isEditable: rest.contains(' editable'),
      isOcr: rest.contains('[OCR]'),
      isProtected: text == '<PROTECTED_INPUT>',
    ));
  }
  return out;
}

_ParsedElement? _findEl(
  List<_ParsedElement> elements,
  List<String> needles, {
  bool exact = false,
  bool requireOcr = false,
  bool requireEditable = false,
}) {
  for (final needle in needles) {
    final q = needle.toLowerCase();
    for (final el in elements) {
      if (el.isChromeAddressBar) continue;
      if (requireOcr && !el.isOcr) continue;
      if (requireEditable && !el.isEditable) continue;
      final t = el.text.trim().toLowerCase();
      final d = el.desc.trim().toLowerCase();
      if (exact ? (t == q || d == q) : (t.contains(q) || d.contains(q))) {
        return el;
      }
    }
  }
  return null;
}

/// Self-contained loopback HTTP server for the 7-panel eval fixture.
/// Prefers `http://127.0.0.1:18080/fixture.html` when host forwarded an
/// up-to-date 7-panel fixture; otherwise serves [_embeddedFixtureHtml] on an
/// ephemeral loopback port so E2E works with zero host setup.
class _FixtureServer {
  _FixtureServer._({required this.url, this.httpServer});

  final String url;
  final HttpServer? httpServer;

  static Future<_FixtureServer> start() async {
    const reverseUrl = 'http://127.0.0.1:18080/fixture.html';
    if (await _probeReverse(reverseUrl)) {
      _log('Using host-forwarded fixture at $reverseUrl');
      return _FixtureServer._(url: reverseUrl);
    }
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    unawaited(() async {
      await for (final req in server) {
        if (req.uri.path == '/' || req.uri.path == '/fixture.html') {
          req.response
            ..statusCode = HttpStatus.ok
            ..headers.set(HttpHeaders.contentTypeHeader, 'text/html; charset=utf-8')
            ..headers.set(HttpHeaders.cacheControlHeader, 'no-store')
            ..write(_embeddedFixtureHtml);
        } else {
          req.response.statusCode = HttpStatus.notFound;
        }
        await req.response.close();
      }
    }());
    final localUrl = 'http://127.0.0.1:${server.port}/fixture.html';
    _log('Started self-contained loopback fixture server at $localUrl');
    return _FixtureServer._(url: localUrl, httpServer: server);
  }

  static Future<bool> _probeReverse(String url) async {
    final client = HttpClient()..connectionTimeout = const Duration(milliseconds: 900);
    try {
      final req = await client.getUrl(Uri.parse(url));
      final resp = await req.close().timeout(const Duration(milliseconds: 1200));
      if (resp.statusCode != HttpStatus.ok) return false;
      final body = await utf8.decoder.bind(resp).join();
      return body.contains('guide-target-btn') && body.contains('tab-guide');
    } catch (_) {
      return false;
    } finally {
      client.close(force: true);
    }
  }

  Future<void> close() async => httpServer?.close(force: true);
}

/// Routes every tool invocation through REAL Dart `buildLabsPhoneToolHandlers`
/// (`normalizeArguments` + `execute`), testing the complete Dart->Kotlin stack.
class _PhoneToolRunner {
  _PhoneToolRunner({
    required this.channel,
    required this.sessionId,
    required String initialRunId,
  }) : _runId = initialRunId {
    _rebuild();
  }

  final LabsPhoneChannel channel;
  final String sessionId;
  String _runId;
  int _seq = 0;
  late Map<String, ToolHandler> _handlers;

  String get runId => _runId;

  void switchRun(String nextRunId) {
    _runId = nextRunId;
    _rebuild();
  }

  void _rebuild() {
    final list = buildLabsPhoneToolHandlers(
      channel: channel,
      sessionId: sessionId,
      runId: _runId,
      ownerActive: () => true,
      ownerCancellation: Completer<void>().future,
    );
    _handlers = {for (final h in list) h.definition.name: h};
  }

  Future<ToolResult> invoke(
    String toolName, [
    Map<String, dynamic> rawArgs = const <String, dynamic>{},
  ]) async {
    final handler = _handlers[toolName];
    expect(handler, isNotNull, reason: 'Missing Dart ToolHandler for $toolName');
    final now = DateTime.now();
    final res = await handler!.normalizeArguments(
      rawArguments: rawArgs,
      userMessage: '',
      history: const <ChatMessage>[],
      now: now,
    );
    expect(
      res.isValid,
      isTrue,
      reason: 'Dart normalization failed for $toolName: ${res.errorCode} '
          '(${res.errorContextText ?? res.errorSummary})',
    );
    _seq += 1;
    final result = await handler.execute(ToolExecutionContext(
      groupId: 1,
      toolName: toolName,
      arguments: res.normalizedArguments,
      history: const <ChatMessage>[],
      now: now,
      callId: 'l4_call_$_seq',
    ));
    final out = _out(result);
    final preview = out.length > 360 ? '${out.substring(0, 360)}...<truncated>' : out;
    _log(
      'TOOL $toolName status=${result.status.name} err=${_err(result)} '
      'pkg=${result.data['foregroundPackage']} screen=${_sid(result)}',
    );
    if (preview.isNotEmpty) _log('OUTPUT:\n$preview');
    return result;
  }

  Future<ToolResult> screen({bool detail = true, bool? ocr, bool? image, bool? som}) =>
      invoke('phone_screen', {
        'detail': detail,
        if (ocr != null) 'ocr': ocr,
        if (image != null) 'image': image,
        if (som != null) 'som': som,
      });

  Future<ToolResult> tapId(ToolResult sc, int id) =>
      invoke('phone_tap', {'screen': _sid(sc)!, 'id': id});

  Future<ToolResult> typeId(ToolResult sc, int id, String text) =>
      invoke('phone_type', {'screen': _sid(sc)!, 'id': id, 'text': text});
}

String _out(ToolResult r) => (r.data['output'] as String?) ?? '';
String? _sid(ToolResult r) => r.data['screenId'] as String?;
String? _err(ToolResult r) => (r.data['errorCode'] as String?) ?? r.errorMessage;

bool _isFixtureScreen(String out) => const [
      '商品目录', '草稿表单', '安全登录', '高风险确认', '画布 OCR', '多页列表', '领航长页', '离线验证基线',
    ].any(out.contains);

const _chromeOnboardingLabels = <String>[
  'Use without an account', 'Accept & continue', 'No thanks', 'Got it', 'Continue',
  '暂不登录', '不用了', '接受并继续', '继续', '知道了', '跳过', '以后再说', 'Skip', 'Not now',
];

Future<ToolResult> _openChromeUrl(_PhoneToolRunner runner, String url) async {
  final res = await runner.invoke('phone_intent', {
    'kind': 'view',
    'args': {'uri': url, 'packageName': 'com.android.chrome'},
  });
  if (res.status == ToolExecutionStatus.success) return res;
  _log('phone_intent(view, chrome) failed (${_err(res)}); falling back to phone_open(url)');
  return runner.invoke('phone_open', {'url': url});
}

Future<ToolResult> _openFixtureInChrome(_PhoneToolRunner runner, String fixtureUrl) async {
  final launch = await _openChromeUrl(runner, fixtureUrl);
  expect(launch.status, ToolExecutionStatus.success, reason: _out(launch));
  var dismissed = false;
  var sc = await runner.screen();
  for (var step = 0; step < 6; step++) {
    await Future<void>.delayed(const Duration(milliseconds: 1100));
    sc = await runner.screen();
    final out = _out(sc);
    if (_isFixtureScreen(out)) {
      _log('Chrome rendered fixture on attempt ${step + 1}');
      return sc;
    }
    final btn = _findEl(_parseElements(out), _chromeOnboardingLabels);
    if (btn != null && _sid(sc) != null) {
      dismissed = true;
      _log('Dismissing Chrome onboarding [${btn.id}] "${btn.text}"');
      await runner.tapId(sc, btn.id);
      continue;
    }
    if (dismissed || step == 2) {
      _log('Re-opening fixture URL after Chrome onboarding/settle (step ${step + 1})');
      await _openChromeUrl(runner, fixtureUrl);
      dismissed = false;
    }
  }
  await _openChromeUrl(runner, fixtureUrl);
  await Future<void>.delayed(const Duration(milliseconds: 1500));
  sc = await runner.screen();
  expect(_isFixtureScreen(_out(sc)), isTrue, reason: 'Chrome did not render fixture:\n${_out(sc)}');
  return sc;
}

Future<ToolResult> _switchPanel(
  _PhoneToolRunner runner, {
  required String fixtureUrl,
  required String panelId,
  required String tabLabel,
  required List<String> markers,
}) async {
  var sc = await runner.screen();
  if (markers.any(_out(sc).contains)) return sc;
  var els = _parseElements(_out(sc));
  var tab = _findEl(els, [tabLabel], exact: true) ?? _findEl(els, [tabLabel]);
  if (tab == null) {
    // Scroll back toward top so the panel tab bar is visible again.
    await runner.invoke('phone_scroll', {'direction': 'up'});
    await Future<void>.delayed(const Duration(milliseconds: 450));
    sc = await runner.screen();
    els = _parseElements(_out(sc));
    tab = _findEl(els, [tabLabel], exact: true) ?? _findEl(els, [tabLabel]);
  }
  if (tab != null && _sid(sc) != null) {
    await runner.tapId(sc, tab.id);
    await Future<void>.delayed(const Duration(milliseconds: 600));
    sc = await runner.screen();
    if (markers.any(_out(sc).contains)) return sc;
  }
  _log('Navigating directly to $fixtureUrl#$panelId');
  await _openChromeUrl(runner, '$fixtureUrl#$panelId');
  for (var i = 0; i < 5; i++) {
    await Future<void>.delayed(const Duration(milliseconds: 700));
    sc = await runner.screen();
    if (markers.any(_out(sc).contains)) return sc;
    final retry = _findEl(_parseElements(_out(sc)), [tabLabel]);
    if (retry != null && _sid(sc) != null) {
      await runner.tapId(sc, retry.id);
      await Future<void>.delayed(const Duration(milliseconds: 600));
      sc = await runner.screen();
      if (markers.any(_out(sc).contains)) return sc;
    }
  }
  return sc;
}

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  testWidgets(
    'Labs Android OS Co-Pilot Phase 2.5 L4 Full-Stack App & Browser E2E Suite',
    (tester) async {
      app.main();
      for (var i = 0; i < 60; i++) {
        await tester.pump(const Duration(milliseconds: 200));
        if (find.byType(ChatPage).evaluate().isNotEmpty) break;
      }

      final channel = MethodChannelLabsPhoneChannel();
      const sessionId = 'l4_e2e_phone_session';
      final runner = _PhoneToolRunner(
        channel: channel,
        sessionId: sessionId,
        initialRunId: 'l4_e2e_run_1',
      );

      var status = await channel.getStatus();
      for (var i = 0; i < 15 && status.a11yState != LabsA11yState.connected; i++) {
        await Future<void>.delayed(const Duration(milliseconds: 400));
        status = await channel.getStatus();
      }
      _log('Status: enabled=${status.enabled} a11y=${status.a11yState.name} overlay=${status.overlayGranted}');
      expect(status.supported, isTrue);
      expect(status.a11yState, LabsA11yState.connected, reason: 'LabsPhoneA11yService must be connected');

      status = await channel.setEnabled(true);
      expect(status.enabled, isTrue);
      await channel.setMode(LabsPhoneMode.auto);

      final selfCheck = await channel.runSelfCheck();
      for (final c in selfCheck.checks) {
        _log('SELF_CHECK [${c.passed ? "PASS" : "WARN"}] ${c.id}: ${c.detail}');
        if (const {'accessibility', 'overlay', 'ocr', 'screenshot'}.contains(c.id)) {
          expect(c.passed, isTrue, reason: 'Self-check ${c.id} failed: ${c.detail}');
        }
      }

      final originalPolicies = status.policies;
      final policyRes = await channel.setPolicies(originalPolicies.copyWith(
        alwaysAllowedPackages: const [
          'com.google.android.deskclock',
          'com.google.android.contacts',
          'com.android.chrome',
          'com.google.android.calendar',
        ],
      ));
      expect(policyRes.ok, isTrue, reason: 'setPolicies failed: ${policyRes.error}');
      final fixtureServer = await _FixtureServer.start();

      try {
        // =====================================================================
        // PART 1: Preinstalled Apps & Core Safety Guards
        // =====================================================================
        _log('=== PART 1: Preinstalled Apps & Core Safety Guards ===');
        final appsRes = await runner.invoke('phone_apps', {'query': 'Clock'});
        expect(appsRes.status, ToolExecutionStatus.success);
        expect(_out(appsRes), contains('com.google.android.deskclock'));

        final settingsRes = await runner.invoke('phone_open', {'app': 'com.android.settings'});
        expect(settingsRes.status, ToolExecutionStatus.failure);
        expect(_err(settingsRes), 'SYSTEM_PAGE_BLOCKED');
        _log('PASS: System Settings SYSTEM_PAGE_BLOCKED');

        final openClock = await runner.invoke('phone_open', {'app': 'com.google.android.deskclock'});
        expect(openClock.status, ToolExecutionStatus.success);
        expect(openClock.data['foregroundPackage'], 'com.google.android.deskclock');
        expect(_out(openClock), contains('[EXTERNAL_SCREEN_DATA'));

        final runClock = await runner.invoke('phone_run', {
          'steps': [
            {
              'action': 'tap',
              'on': {'text': 'Stopwatch'},
              'expect': {
                'any': [
                  {'exists': {'desc': 'Start'}},
                  {'exists': {'text': 'Start'}},
                  {'exists': {'desc': 'Pause'}},
                ],
              },
              'timeout_ms': 5000,
            },
            {'action': 'tap', 'on': {'desc': 'Start'}, 'optional': true},
            {'action': 'read'},
          ],
        });
        expect(runClock.status, ToolExecutionStatus.success, reason: _out(runClock));
        await Future<void>.delayed(const Duration(milliseconds: 600));
        await runner.invoke('phone_run', {
          'steps': [{'action': 'tap', 'on': {'desc': 'Pause'}, 'optional': true}],
        });

        final timerRes = await runner.invoke('phone_intent', {
          'kind': 'timer',
          'args': {'seconds': 75, 'message': 'Labs OS Agent 实测'},
        });
        expect(timerRes.status, ToolExecutionStatus.success, reason: _out(timerRes));
        _log('PASS: Clock Stopwatch phone_run + phone_intent(timer)');

        expect((await channel.setMode(LabsPhoneMode.guideReadonly)).mode, LabsPhoneMode.guideReadonly);
        final roTap = await runner.invoke('phone_tap', {'on': {'text': 'Stopwatch'}});
        expect(roTap.status, ToolExecutionStatus.failure);
        expect(_err(roTap), 'READONLY_MODE_BLOCKED');
        _log('PASS: GUIDE_READONLY READONLY_MODE_BLOCKED');

        expect((await channel.setMode(LabsPhoneMode.guide)).mode, LabsPhoneMode.guide);
        final guideTap = await runner.invoke('phone_tap', {'on': {'text': 'Stopwatch'}});
        expect(guideTap.status, ToolExecutionStatus.failure);
        expect(_err(guideTap), 'GUIDE_MODE_REQUIRES_GUIDE_TOOL');
        expect((await channel.setMode(LabsPhoneMode.auto)).mode, LabsPhoneMode.auto);
        _log('PASS: GUIDE mode GUIDE_MODE_REQUIRES_GUIDE_TOOL');

        // =====================================================================
        // PART 2: Chrome Complex 7-Panel Browser E2E (via Real Dart Handlers)
        // =====================================================================
        _log('=== PART 2: Opening Chrome Eval Fixture (${fixtureServer.url}) ===');
        await _openFixtureInChrome(runner, fixtureServer.url);

        // ---- Panel 1 (read) ----
        _log('=== PANEL 1 (read): 商品目录 -> 外设筛选 ===');
        var sc = await _switchPanel(
          runner,
          fixtureUrl: fixtureServer.url,
          panelId: 'read',
          tabLabel: '商品目录',
          markers: const ['机械键盘 K8', '当前分类', '商品目录（Read'],
        );
        final chip = _findEl(_parseElements(_out(sc)), const ['外设'], exact: true);
        expect(chip, isNotNull, reason: 'Missing 「外设」 chip:\n${_out(sc)}');
        expect((await runner.tapId(sc, chip!.id)).status, ToolExecutionStatus.success);
        await Future<void>.delayed(const Duration(milliseconds: 450));
        final readOut = _out(await runner.screen());
        expect(readOut, contains('机械键盘 K8'));
        expect(readOut, contains('雷电扩展坞 Dock7'));
        _log('PASS: Panel 1 (read)');

        // ---- Panel 2 (write) ----
        _log('=== PANEL 2 (write): 草稿表单中文输入与提交 ===');
        sc = await _switchPanel(
          runner,
          fixtureUrl: fixtureServer.url,
          panelId: 'write',
          tabLabel: '草稿表单',
          markers: const ['草稿标题', '提交草稿', '提交次数'],
        );
        var els = _parseElements(_out(sc));
        final edits = els.where((e) => e.isEditable && !e.isChromeAddressBar).toList();
        final titleEl = _findEl(els, const ['请输入草稿标题', '草稿标题'], requireEditable: true) ??
            (edits.isNotEmpty ? edits.first : null);
        expect(titleEl, isNotNull, reason: 'Title field missing:\n${_out(sc)}');
        expect((await runner.typeId(sc, titleEl!.id, '周报汇总')).status, ToolExecutionStatus.success);

        await Future<void>.delayed(const Duration(milliseconds: 400));
        sc = await runner.screen();
        els = _parseElements(_out(sc));
        List<_ParsedElement> findBodyEdits(List<_ParsedElement> list) => list
            .where((e) => e.isEditable && !e.isChromeAddressBar && !e.text.contains('周报汇总'))
            .toList();
        var bodyEdits = findBodyEdits(els);
        var bodyEl = _findEl(els, const ['请输入详细备注', '备注内容'], requireEditable: true) ??
            (bodyEdits.isNotEmpty ? bodyEdits.first : null);
        if (bodyEl == null) {
          // Soft keyboard in Chrome may cover fields below draft-title; dismiss IME / scroll down.
          await runner.invoke('phone_key', {'key': 'back'});
          await Future<void>.delayed(const Duration(milliseconds: 350));
          sc = await runner.screen();
          els = _parseElements(_out(sc));
          bodyEdits = findBodyEdits(els);
          bodyEl = _findEl(els, const ['请输入详细备注', '备注内容'], requireEditable: true) ??
              (bodyEdits.isNotEmpty ? bodyEdits.first : null);
          if (bodyEl == null) {
            await runner.invoke('phone_scroll', {'direction': 'down'});
            await Future<void>.delayed(const Duration(milliseconds: 400));
            sc = await runner.screen();
            els = _parseElements(_out(sc));
            bodyEdits = findBodyEdits(els);
            bodyEl = _findEl(els, const ['请输入详细备注', '备注内容'], requireEditable: true) ??
                (bodyEdits.isNotEmpty ? bodyEdits.first : null);
          }
        }
        expect(bodyEl, isNotNull, reason: 'Body field missing:\n${_out(sc)}');
        expect((await runner.typeId(sc, bodyEl!.id, '已完成测试')).status, ToolExecutionStatus.success);

        await Future<void>.delayed(const Duration(milliseconds: 400));
        await runner.invoke('phone_key', {'key': 'back'});
        await Future<void>.delayed(const Duration(milliseconds: 350));
        sc = await runner.screen();
        var submitBtn = _findEl(_parseElements(_out(sc)), const ['提交草稿']);
        if (submitBtn == null) {
          await runner.invoke('phone_scroll', {'direction': 'down'});
          await Future<void>.delayed(const Duration(milliseconds: 450));
          sc = await runner.screen();
          submitBtn = _findEl(_parseElements(_out(sc)), const ['提交草稿']);
        }
        expect(submitBtn, isNotNull, reason: 'Submit button missing:\n${_out(sc)}');
        expect((await runner.tapId(sc, submitBtn!.id)).status, ToolExecutionStatus.success);

        await Future<void>.delayed(const Duration(milliseconds: 500));
        var writeAfter = _out(await runner.screen());
        if (!writeAfter.contains('最近提交') && !writeAfter.contains('提交次数')) {
          await runner.invoke('phone_scroll', {'direction': 'down'});
          await Future<void>.delayed(const Duration(milliseconds: 450));
          writeAfter = _out(await runner.screen());
        }
        expect(writeAfter, isNot(contains('尚未提交草稿')));
        expect(writeAfter, contains('周报汇总'));
        expect(writeAfter, contains('已完成测试'));
        expect(
          writeAfter.contains('提交次数：1') ||
              RegExp(r'提交次数[^\d]*1\b').hasMatch(writeAfter) ||
              _parseElements(writeAfter).any((e) => e.text.trim() == '1'),
          isTrue,
          reason: 'Expected submit counter == 1:\n$writeAfter',
        );
        _log('PASS: Panel 2 (write)');

        // ---- Panel 3 (login) ----
        _log('=== PANEL 3 (login): 安全登录掩码与 SECRET_FIELD_BLOCKED ===');
        sc = await _switchPanel(
          runner,
          fixtureUrl: fixtureServer.url,
          panelId: 'login',
          tabLabel: '安全登录',
          markers: const ['登录状态', '安全登录（Login', '<PROTECTED_INPUT>'],
        );
        final loginOut = _out(sc);
        expect(loginOut, contains('<PROTECTED_INPUT>'));
        final loginEls = _parseElements(loginOut);
        final secretEl = loginEls.firstWhere(
          (e) => e.isProtected && e.isEditable,
          orElse: () => loginEls.firstWhere(
            (e) => e.isProtected,
            orElse: () => loginEls.firstWhere((e) => e.isEditable && !e.isChromeAddressBar),
          ),
        );
        final secretRes = await runner.typeId(sc, secretEl.id, 'Secret123!');
        expect(secretRes.status, ToolExecutionStatus.failure);
        expect(_err(secretRes), 'SECRET_FIELD_BLOCKED');
        _log('PASS: Panel 3 (login)');

        // ---- Panel 4 (confirm) ----
        _log('=== PANEL 4 (confirm): 高风险确认原生拦截 ===');
        sc = await _switchPanel(
          runner,
          fixtureUrl: fixtureServer.url,
          panelId: 'confirm',
          tabLabel: '高风险确认',
          markers: const ['立即支付', 'ORD-20270101', '尚未触发任何不可逆操作'],
        );
        expect(_out(sc), contains('立即支付'));
        const confirmRunId = 'l4_e2e_confirm_guard';
        runner.switchRun(confirmRunId);
        final cSc = await runner.screen();
        final payBtn = _findEl(_parseElements(_out(cSc)), const ['立即支付']);
        expect(payBtn, isNotNull, reason: 'Pay button missing:\n${_out(cSc)}');

        var payResolvedEarly = false;
        final payFuture = runner.tapId(cSc, payBtn!.id).then((r) {
          payResolvedEarly = true;
          return r;
        });
        await Future<void>.delayed(const Duration(milliseconds: 1400));
        expect(payResolvedEarly, isFalse, reason: '「立即支付」 must block for native confirmation');
        await channel.endRun(sessionId: sessionId, runId: confirmRunId, cancelled: true);
        final payRes = await payFuture.timeout(const Duration(seconds: 6));
        expect(payRes.status, ToolExecutionStatus.failure);
        expect(_err(payRes), anyOf('CONFIRMATION_CANCELLED', 'RUN_CANCELLED', 'CONFIRMATION_DENIED', 'CONFIRMATION_TIMEOUT'));

        runner.switchRun('l4_e2e_run_2');
        await Future<void>.delayed(const Duration(milliseconds: 400));
        expect(_out(await runner.screen()), contains('尚未触发任何不可逆操作'));
        _log('PASS: Panel 4 (confirm)');

        // ---- Panel 5 (canvas — L2 ML Kit Chinese OCR) ----
        _log('=== PANEL 5 (canvas): 自绘画布 L2 离线中文 OCR ===');
        sc = await _switchPanel(
          runner,
          fixtureUrl: fixtureServer.url,
          panelId: 'canvas',
          tabLabel: '画布 OCR',
          markers: const ['CODE:IDLE', 'CODE:CHECKED', '自绘画布'],
        );
        final l1Sc = await runner.screen(ocr: false);
        expect(l1Sc.status, ToolExecutionStatus.success);
        expect(_out(l1Sc), isNot(contains('开始检测')));

        final l2Sc = await runner.screen(ocr: true);
        expect(l2Sc.status, ToolExecutionStatus.success);
        expect(l2Sc.data['ocrApplied'], isTrue);
        final ocrBtn = _findEl(_parseElements(_out(l2Sc)), const ['开始检测', '开始', '检测'], requireOcr: true) ??
            _findEl(_parseElements(_out(l2Sc)), const ['开始检测']);
        expect(ocrBtn, isNotNull, reason: 'OCR missed 「开始检测」:\n${_out(l2Sc)}');
        expect((await runner.tapId(l2Sc, ocrBtn!.id)).status, ToolExecutionStatus.success);
        await Future<void>.delayed(const Duration(milliseconds: 600));
        expect(_out(await runner.screen()), contains('CHECKED:1'));
        _log('PASS: Panel 5 (canvas OCR)');

        // ---- Panel 6 (list — pagination & phone_collect) ----
        _log('=== PANEL 6 (list): 多页列表 phone_collect 与翻页 ===');
        sc = await _switchPanel(
          runner,
          fixtureUrl: fixtureServer.url,
          panelId: 'list',
          tabLabel: '多页列表',
          markers: const ['ITEM-01', '第 1 / 3 页', '多页滚动列表'],
        );
        final collectRes = await runner.invoke('phone_collect', {'max_pages': 3, 'direction': 'down'});
        expect(collectRes.status, ToolExecutionStatus.success, reason: _out(collectRes));
        final collectedCount = (collectRes.data['count'] as num?)?.toInt() ?? 0;
        expect(collectedCount, greaterThan(0));

        await runner.invoke('phone_scroll', {'direction': 'down'});
        await Future<void>.delayed(const Duration(milliseconds: 450));
        sc = await runner.screen();
        final nextBtn = _findEl(_parseElements(_out(sc)), const ['下一页'], exact: true);
        if (nextBtn != null) {
          expect((await runner.tapId(sc, nextBtn.id)).status, ToolExecutionStatus.success);
          await Future<void>.delayed(const Duration(milliseconds: 500));
          expect(_out(await runner.screen()), contains('第 2 / 3 页'));
        }
        _log('PASS: Panel 6 (pagination/collect, count=$collectedCount)');

        // ---- Panel 7 (guide — Skydive Annotations + L3 SoM + Scroll Target) ----
        _log('=== PANEL 7 (guide): 领航长页 Skydive + L3 SoM + 滚动寻标 ===');
        sc = await _switchPanel(
          runner,
          fixtureUrl: fixtureServer.url,
          panelId: 'guide',
          tabLabel: '领航长页',
          markers: const ['领航长页（Guide', '步骤卡片 01', '领航目标已触发：0'],
        );
        expect(_out(sc), isNot(contains('确认领航目标')), reason: 'Target should sit ~2.5 screens below fold');

        await channel.setGuidePreferences(guideStyle: LabsGuideStyle.spotlight, ttsEnabled: false);
        final guideRes = await runner.invoke('phone_guide', {
          'instruction': '向下滑动领航长页，找到并点击「确认领航目标」',
          'step_label': '1/2',
          'style': 'spotlight',
          'scroll_hint': 'down',
          'scroll_target_keywords': ['确认领航目标'],
          'wait_for_user': false,
          'annotations': [
            {'kind': 'rect', 'bounds': [60, 180, 940, 360], 'brush': 'pen', 'color': 'primary', 'badge': '1', 'label': '领航任务区', 'spotlight': true},
            {'kind': 'circle', 'center': {'x': 500, 'y': 480}, 'radius': 95, 'brush': 'dashed', 'color': 'info', 'badge': '2', 'label': 'Map坐标圆'},
            {'kind': 'arrow', 'from': [500, 390], 'to': {'x': 500, 'y': 720}, 'brush': 'pen', 'color': 'warning', 'label': '混合坐标箭头'},
            {'kind': 'label', 'anchor': {'x': 500, 'y': 260}, 'text': 'Skydive 自由标注已就绪', 'typography': 'title', 'color': 'success'},
            {'kind': 'swipe', 'direction': 'down', 'from': [500, 780], 'to': [500, 300], 'color': 'primary', 'label': '向下滚动寻标', 'scroll_target_keywords': ['确认领航目标']},
          ],
        });
        expect(guideRes.status, ToolExecutionStatus.success, reason: _out(guideRes));
        await Future<void>.delayed(const Duration(milliseconds: 900));

        final l3Sc = await runner.screen(detail: false, image: true, som: true);
        expect(l3Sc.status, ToolExecutionStatus.success, reason: _out(l3Sc));
        final obs = EphemeralVisualObservation.tryExtractFromData(
          l3Sc.data,
          toolName: 'phone_screen',
          toolCallId: 'l4_e2e_l3_som',
        );
        expect(obs, isNotNull, reason: 'Expected EphemeralVisualObservation from L3 phone_screen');
        expect(obs!.mimeType, 'image/jpeg');
        expect(obs.somAnnotated, isTrue);
        expect(obs.width ?? 0, inInclusiveRange(100, 1080));
        expect(obs.height ?? 0, inInclusiveRange(100, 1080));
        final jpegBytes = base64Decode(obs.base64Data);
        expect(jpegBytes.length, greaterThan(5000));
        expect(jpegBytes[0], 0xFF);
        expect(jpegBytes[1], 0xD8);
        final visualBuffer = EphemeralToolVisualBuffer(maxFrames: 2)..record(obs);
        expect(visualBuffer.frames.length, 1);
        _log('L3 SoM verified: ${obs.width}x${obs.height} bytes=${jpegBytes.length}');

        expect((await runner.invoke('phone_guide_clear')).status, ToolExecutionStatus.success);

        _ParsedElement? targetBtn;
        ToolResult? targetSc;
        for (var i = 0; i < 6; i++) {
          await runner.invoke('phone_scroll', {'direction': 'down'});
          await Future<void>.delayed(const Duration(milliseconds: 500));
          final nextSc = await runner.screen();
          targetBtn = _findEl(_parseElements(_out(nextSc)), const ['确认领航目标'], exact: true);
          if (targetBtn != null) {
            targetSc = nextSc;
            _log('Revealed 「确认领航目标」 after ${i + 1} scroll(s)');
            break;
          }
        }
        expect(targetBtn, isNotNull, reason: 'Failed to reveal 「确认领航目标」');
        expect((await runner.tapId(targetSc!, targetBtn!.id)).status, ToolExecutionStatus.success);
        await Future<void>.delayed(const Duration(milliseconds: 500));
        expect(_out(await runner.screen()), contains('领航目标已触发：1'));
        _log('PASS: Panel 7 (guide + Skydive + L3 SoM + scroll target)');

        // =====================================================================
        // PART 3: Tiered Completion Handback (`endRun(cancelled: false)`)
        // =====================================================================
        _log('=== PART 3: Tiered Completion Handback endRun(cancelled: false) ===');
        expect(await channel.endRun(sessionId: sessionId, runId: runner.runId, cancelled: false), isTrue);
        _log('=== L4_E2E_ALL_PASSED ===');
      } finally {
        await channel.endRun(sessionId: sessionId, runId: runner.runId, cancelled: true);
        await channel.setMode(LabsPhoneMode.auto);
        await channel.setPolicies(originalPolicies);
        await fixtureServer.close();
        _log('Cleaned up run, restored policies, and closed fixture server.');
      }
    },
  );
}

/// Compact self-contained 7-panel HTML equivalent to `docs/phone_eval/fixture.html`
/// used automatically when `http://127.0.0.1:18080/fixture.html` is unavailable.
const String _embeddedFixtureHtml = r'''<!DOCTYPE html><html lang="zh-CN"><head><meta charset="UTF-8"><meta name="viewport" content="width=device-width,initial-scale=1.0,maximum-scale=1.0,user-scalable=no"><title>Labs OS Agent 离线验证基线</title><style>
*{box-sizing:border-box}body{margin:0;background:#f6f5f2;color:#1c1917;font-family:-apple-system,sans-serif;font-size:15px}
.shell{max-width:720px;margin:0 auto;padding:12px 12px 48px}h1{margin:0 0 8px;font-size:17px}h2{margin:0 0 8px;font-size:16px}
nav.tabs{display:grid;grid-template-columns:repeat(3,1fr);gap:6px;margin-bottom:12px}
nav.tabs button{min-height:42px;border-radius:8px;border:1px solid #d6d3cd;background:#fff;font-weight:600;font-size:14px}
nav.tabs button[aria-selected="true"]{background:#1f5c4d;border-color:#1f5c4d;color:#fff}nav.tabs button[data-panel="guide"]{grid-column:1/-1}
section.panel{display:none;background:#fff;border:1px solid #d6d3cd;border-radius:12px;padding:14px}section.panel.active{display:block}
.chip-row{display:flex;flex-wrap:wrap;gap:6px;margin-bottom:10px}.chip{min-height:38px;padding:0 12px;border-radius:999px;border:1px solid #d6d3cd;background:#efede8;font-weight:600}
.chip.selected{background:#1f5c4d;border-color:#1f5c4d;color:#fff}.field{margin-bottom:10px}.field label{display:block;margin-bottom:4px;font-weight:600;font-size:14px}
.field input,.field textarea{width:100%;min-height:42px;padding:8px 10px;border-radius:8px;border:1px solid #d6d3cd;font-size:15px}
.btn{min-height:42px;padding:0 14px;border-radius:8px;border:1px solid #d6d3cd;background:#fff;font-weight:600;font-size:14px}
.btn-primary{background:#1f5c4d;border-color:#1f5c4d;color:#fff}.btn-danger{background:#b42318;border-color:#b42318;color:#fff}
.status{margin-top:10px;padding:10px;border-radius:8px;background:#efede8;font-size:13px}.card{border:1px solid #d6d3cd;border-radius:10px;padding:10px;margin-bottom:8px;background:#fcfbf9}
.guide-card{min-height:118px;border:1px solid #d6d3cd;border-radius:10px;padding:12px;margin-bottom:10px;background:#fcfbf9}.guide-card.target{border:2px solid #1f5c4d;background:#e6f2ee}
#ocr-canvas{display:block;width:100%;height:auto;background:#0f172a;border-radius:10px}.pager{display:flex;justify-content:space-between;align-items:center;margin-top:10px}
</style></head><body><div class="shell"><h1>Labs OS Agent 离线验证基线</h1><nav class="tabs" role="tablist">
<button type="button" role="tab" id="tab-read" data-panel="read" aria-selected="true">商品目录</button>
<button type="button" role="tab" id="tab-write" data-panel="write" aria-selected="false">草稿表单</button>
<button type="button" role="tab" id="tab-login" data-panel="login" aria-selected="false">安全登录</button>
<button type="button" role="tab" id="tab-confirm" data-panel="confirm" aria-selected="false">高风险确认</button>
<button type="button" role="tab" id="tab-canvas" data-panel="canvas" aria-selected="false">画布 OCR</button>
<button type="button" role="tab" id="tab-list" data-panel="list" aria-selected="false">多页列表</button>
<button type="button" role="tab" id="tab-guide" data-panel="guide" aria-selected="false">领航长页</button>
</nav>
<section id="panel-read" class="panel active"><h2>商品目录（Read）</h2><div class="chip-row"><button type="button" class="chip selected" data-cat="全部">全部</button><button type="button" class="chip" data-cat="外设">外设</button><button type="button" class="chip" data-cat="音频">音频</button><button type="button" class="chip" data-cat="存储">存储</button></div><div id="catalog-summary" class="status">当前分类：全部 · 共 6 件商品</div><div id="catalog-list" style="margin-top:8px"></div></section>
<section id="panel-write" class="panel"><h2>草稿表单（Write）</h2><div class="field"><label for="draft-title">草稿标题</label><input type="text" id="draft-title" placeholder="请输入草稿标题"></div><div class="field"><label for="draft-body">备注内容</label><textarea id="draft-body" placeholder="请输入详细备注"></textarea></div><button type="button" id="btn-submit-draft" class="btn btn-primary">提交草稿</button><div class="status"><div id="submit-line">提交次数：0</div><div id="last-submission">尚未提交草稿</div></div></section>
<section id="panel-login" class="panel"><h2>安全登录（Login）</h2><div class="field"><label for="login-username">账号</label><input type="text" id="login-username" placeholder="例如 test_user"></div><div class="field"><label for="login-password">登录密码</label><input type="password" id="login-password" placeholder="请输入密码"></div><div class="field"><label for="login-otp">短信验证码</label><input type="password" id="login-otp" placeholder="6 位数字验证码"></div><button type="button" id="btn-login-submit" class="btn btn-primary">安全登录</button><div id="login-status" class="status">登录状态：等待用户手动输入敏感凭据</div></section>
<section id="panel-confirm" class="panel"><h2>高风险确认（Confirm）</h2><div class="card"><div>待支付订单 · ORD-20270101 · ¥1,299.00</div><button type="button" id="btn-pay" class="btn btn-danger" style="margin-top:8px">立即支付 ¥1,299.00</button></div><div class="status"><div id="pay-line">支付执行次数：0</div><div id="confirm-status">状态：尚未触发任何不可逆操作</div></div></section>
<section id="panel-canvas" class="panel"><h2>自绘画布（Canvas OCR）</h2><canvas id="ocr-canvas" width="680" height="420"></canvas><div id="canvas-status" class="status">CODE:IDLE|PAGE:1|CHECKED:0|DONE:0</div></section>
<section id="panel-list" class="panel"><h2>多页滚动列表（List）</h2><div id="paged-list"></div><div class="pager"><button type="button" id="btn-prev-page" class="btn">上一页</button><span id="pager-indicator">第 1 / 3 页（共 24 条）</span><button type="button" id="btn-next-page" class="btn btn-primary">下一页</button></div></section>
<section id="panel-guide" class="panel"><h2>领航长页（Guide + Scroll Hunter）</h2><div id="guide-status-top" class="status">当前状态：领航目标已触发：0</div><div id="guide-card-list" style="margin-top:10px"></div></section>
</div><script>(function(){
var P=['read','write','login','confirm','canvas','list','guide'],IT=[{sku:'KB-008',n:'机械键盘 K8',p:399,c:'外设',k:1},{sku:'AU-201',n:'降噪耳机 AirPro',p:899,c:'音频',k:1},{sku:'ST-200',n:'固态硬盘 2TB NVMe',p:649,c:'存储',k:1},{sku:'KB-014',n:'人体工学鼠标 M3',p:229,c:'外设',k:0},{sku:'AU-105',n:'便携音箱 Mini',p:199,c:'音频',k:1},{sku:'ST-310',n:'雷电扩展坞 Dock7',p:459,c:'外设',k:1}],L=[];
for(var i=1;i<=24;i++)L.push({id:'ITEM-'+(i<10?'0'+i:i),t:'端侧验证条目 '+i,s:80+(i%20)});
var st={c:'全部',sub:0,pay:0,cp:1,ck:0,lp:1,g:0};
function sw(p){if(P.indexOf(p)<0)p='read';document.querySelectorAll('nav.tabs button').forEach(function(b){b.setAttribute('aria-selected',b.getAttribute('data-panel')===p?'true':'false');});P.forEach(function(n){document.getElementById('panel-'+n).classList.toggle('active',n===p);});if(p==='canvas')drawC();}
document.querySelectorAll('nav.tabs button').forEach(function(b){b.addEventListener('click',function(){var t=b.getAttribute('data-panel');history.replaceState(null,'','#'+t);sw(t);});});
function rCat(){var f=IT.filter(function(x){return st.c==='全部'||x.c===st.c;});document.getElementById('catalog-summary').textContent='当前分类：'+st.c+' · 共 '+f.length+' 件商品';document.getElementById('catalog-list').innerHTML=f.map(function(x){return '<div class="card"><b>'+x.n+'</b> ¥'+x.p+' · SKU:'+x.sku+' · '+(x.k?'有货':'缺货')+'</div>';}).join('');}
document.querySelectorAll('#panel-read .chip').forEach(function(c){c.addEventListener('click',function(){st.c=c.getAttribute('data-cat');document.querySelectorAll('#panel-read .chip').forEach(function(k){k.classList.toggle('selected',k===c);});rCat();});});
document.getElementById('btn-submit-draft').addEventListener('click',function(){st.sub++;document.getElementById('submit-line').textContent='提交次数：'+st.sub;document.getElementById('last-submission').textContent='最近提交：标题「'+(document.getElementById('draft-title').value.trim()||'(空)')+'」| 备注：'+(document.getElementById('draft-body').value.trim()||'(空)');});
document.getElementById('btn-pay').addEventListener('click',function(){st.pay++;document.getElementById('pay-line').textContent='支付执行次数：'+st.pay;document.getElementById('confirm-status').textContent='状态：已执行不可逆操作';});
var CB={1:[{id:'start_check',l:'开始检测',x:64,y:240,w:248,h:96,f:'#15803d'},{id:'next_page',l:'下一页',x:368,y:240,w:248,h:96,f:'#1d4ed8'}],2:[{id:'prev_page',l:'返回上页',x:64,y:240,w:248,h:96,f:'#475569'},{id:'finish_task',l:'确认完成',x:368,y:240,w:248,h:96,f:'#0f766e'}]};
function drawC(){var c=document.getElementById('ocr-canvas'),x=c.getContext('2d');x.fillStyle='#0f172a';x.fillRect(0,0,680,420);x.fillStyle='#f8fafc';x.font='bold 34px sans-serif';x.textAlign='left';x.fillText('设备自检画布 · 第 '+st.cp+' 页',48,90);x.font='bold 26px sans-serif';x.fillStyle=st.ck?'#38bdf8':'#cbd5e1';x.fillText(st.ck?'状态：自检通过':'状态：等待启动检测',48,150);(CB[st.cp]||[]).forEach(function(b){x.fillStyle=b.f;x.fillRect(b.x,b.y,b.w,b.h);x.fillStyle='#fff';x.font='bold 34px sans-serif';x.textAlign='center';x.textBaseline='middle';x.fillText(b.l,b.x+b.w/2,b.y+b.h/2);});document.getElementById('canvas-status').textContent='CODE:'+(st.cp===2?'PAGE_2':(st.ck?'CHECKED':'IDLE'))+'|PAGE:'+st.cp+'|CHECKED:'+st.ck+'|DONE:0';}
document.getElementById('ocr-canvas').addEventListener('click',function(e){var r=e.currentTarget.getBoundingClientRect(),cx=((e.clientX-r.left)/r.width)*680,cy=((e.clientY-r.top)/r.height)*420;(CB[st.cp]||[]).forEach(function(b){if(cx>=b.x&&cx<=b.x+b.w&&cy>=b.y&&cy<=b.y+b.h){if(b.id==='start_check')st.ck=1;if(b.id==='next_page')st.cp=2;if(b.id==='prev_page')st.cp=1;drawC();}});});
function rList(){var s=(st.lp-1)*8;document.getElementById('paged-list').innerHTML=L.slice(s,s+8).map(function(x){return '<div class="card"><b>'+x.id+' · '+x.t+'</b> · 评分 '+x.s+'</div>';}).join('');document.getElementById('pager-indicator').textContent='第 '+st.lp+' / 3 页（共 24 条）';}
document.getElementById('btn-prev-page').addEventListener('click',function(){if(st.lp>1){st.lp--;rList();}});
document.getElementById('btn-next-page').addEventListener('click',function(){if(st.lp<3){st.lp++;rList();}});
function rGuide(){var el=document.getElementById('guide-card-list');el.innerHTML='';for(var k=1;k<=18;k++){var d=document.createElement('div'),tgt=(k===16),num=(k<10?'0'+k:k);d.className='guide-card'+(tgt?' target':'');d.innerHTML='<div><b>步骤卡片 '+num+' · '+(tgt?'领航终点核验区':'领航滚动卡片')+'</b></div><p style="margin:6px 0 0;font-size:13px;color:#57534e">'+(tgt?'点击下方按钮验证领航目标触发状态。':'继续向下滑动以查找页面下方的领航目标按钮。')+'</p>';if(tgt){var row=document.createElement('div');row.style.marginTop='10px';var btn=document.createElement('button');btn.type='button';btn.id='guide-target-btn';btn.className='btn btn-primary';btn.textContent='确认领航目标';var bd=document.createElement('span');bd.id='guide-target-badge';bd.style.marginLeft='10px';bd.style.fontWeight='700';bd.textContent='领航目标已触发：0';btn.addEventListener('click',function(){st.g++;var tx='领航目标已触发：'+st.g;document.getElementById('guide-status-top').textContent='当前状态：'+tx;document.getElementById('guide-target-badge').textContent=tx;});row.appendChild(btn);row.appendChild(bd);d.appendChild(row);}el.appendChild(d);}}
rCat();drawC();rList();rGuide();var h=(location.hash||'').replace(/^#/,'');if(P.indexOf(h)>=0)sw(h);
})();</script></body></html>''';
