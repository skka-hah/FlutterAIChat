import 'dart:io';

import 'package:ai_chat/labs/phone/labs_phone_models.dart';
import 'package:ai_chat/labs/phone/labs_phone_providers.dart';
import 'package:ai_chat/main_labs.dart' as app;
import 'package:ai_chat/models/response/message_content_type.dart';
import 'package:ai_chat/pages/chat_page.dart';
import 'package:ai_chat/providers/chat_providers.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';

void _log(String msg) => debugPrint('[L5-LIVE] $msg');

/// Test-only HTTP proxy bridge used when `adb reverse tcp:7890 tcp:7890` exposes
/// a host proxy to the emulator. Keeps loopback traffic (`127.0.0.1`/`localhost`)
/// direct so local eval fixtures remain untouched.
class _EmulatorProxyHttpOverrides extends HttpOverrides {
  _EmulatorProxyHttpOverrides(this.proxyHostPort);

  final String proxyHostPort;

  @override
  HttpClient createHttpClient(SecurityContext? context) {
    final client = super.createHttpClient(context);
    client.findProxy = (uri) {
      final host = uri.host.toLowerCase();
      if (host == '127.0.0.1' || host == 'localhost' || host == '::1') {
        return 'DIRECT';
      }
      return 'PROXY $proxyHostPort';
    };
    return client;
  }
}

Future<bool> _enableEmulatorProxyIfAvailable() async {
  try {
    final socket = await Socket.connect(
      '127.0.0.1',
      7890,
      timeout: const Duration(milliseconds: 800),
    );
    socket.destroy();
    HttpOverrides.global = _EmulatorProxyHttpOverrides('127.0.0.1:7890');
    _log('Proxy bridge active via 127.0.0.1:7890');
    return true;
  } catch (_) {
    _log('No local 127.0.0.1:7890 proxy detected; using direct emulator network');
    return false;
  }
}

Future<void> _pumpFor(WidgetTester tester, Duration total) async {
  // Use wall-clock Future.delayed so backgrounded Android Activities (when Clock
  // or Chrome is in foreground and VSync is paused) never stall the test loop.
  await Future<void>.delayed(total);
}

Future<({String reply, int elapsedMs, List<String> toolSummaries})>
    _runLiveTurn(
  WidgetTester tester,
  ProviderContainer container, {
  required String taskName,
  required String prompt,
  Duration timeout = const Duration(seconds: 180),
  bool freshGroup = false,
}) async {
  final controller = container.read(chatControllerProvider);
  if (freshGroup) {
    await controller.createNewGroup();
    await Future<void>.delayed(const Duration(milliseconds: 600));
  }

  final beforeCount = container.read(messagesProvider).length;
  final sw = Stopwatch()..start();
  _log('=== TASK START: $taskName ===');
  _log('PROMPT: $prompt');

  await controller.sendMessage(prompt).timeout(timeout);
  // Wait briefly for final persistence and generating flag reset.
  final settleDeadline = DateTime.now().add(const Duration(seconds: 15));
  while (DateTime.now().isBefore(settleDeadline) &&
      container.read(isGeneratingProvider)) {
    await Future<void>.delayed(const Duration(milliseconds: 250));
  }
  await Future<void>.delayed(const Duration(milliseconds: 500));
  sw.stop();

  final allNew = container.read(messagesProvider).skip(beforeCount).toList();
  final toolSummaries = <String>[];
  String finalReply = '';
  for (final msg in allNew) {
    if (msg.isUser) continue;
    if (msg.contentType == MessageContentType.toolInvocation ||
        msg.contentType == MessageContentType.toolResult) {
      toolSummaries.add(msg.text.trim());
    } else if (msg.text.trim().isNotEmpty) {
      finalReply = msg.text.trim();
    }
  }

  _log('TASK DONE: $taskName elapsedMs=${sw.elapsedMilliseconds} tools=${toolSummaries.length}');
  for (var i = 0; i < toolSummaries.length; i++) {
    _log('  TOOL[$i]: ${toolSummaries[i]}');
  }
  _log('  ASSISTANT REPLY: $finalReply');
  return (
    reply: finalReply,
    elapsedMs: sw.elapsedMilliseconds,
    toolSummaries: toolSummaries,
  );
}

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  testWidgets(
    'Labs OS Co-Pilot L5 Real Live-LLM (gpt-6-luna) Autonomous E2E Suite',
    (tester) async {
      await _enableEmulatorProxyIfAvailable();

      app.main();
      for (var i = 0; i < 120; i++) {
        await tester.pump(const Duration(milliseconds: 250));
        if (find.byType(ChatPage).evaluate().isNotEmpty) {
          final c = ProviderScope.containerOf(
            tester.element(find.byType(ChatPage)),
          );
          if (c.read(appBootstrapRuntimeProvider) != null) break;
        }
      }
      expect(find.byType(ChatPage), findsOneWidget);
      await tester.pump(const Duration(milliseconds: 500));

      final container = ProviderScope.containerOf(
        tester.element(find.byType(ChatPage)),
      );

      // Ensure gpt-6-luna on openai (responses) is actively selected.
      final settingsRepo = container.read(appSettingsRepositoryProvider);
      await settingsRepo.selectProviderAndModel(
        providerId: 'openai',
        modelId: 'gpt-6-luna',
      );
      final llmCfg = await settingsRepo.getLlmConfig();
      _log('Active live LLM: model=${llmCfg.model} style=${llmCfg.apiStyle?.name}');
      expect(llmCfg.model, 'gpt-6-luna');

      // Wait for AccessibilityService connection and enable Labs Phone Control.
      final notifier = container.read(labsPhoneStatusProvider.notifier);
      final channel = container.read(labsPhoneChannelProvider);
      await notifier.refresh();
      var status = container.read(labsPhoneStatusProvider).status;
      for (var i = 0; i < 15 && status.a11yState != LabsA11yState.connected; i++) {
        await _pumpFor(tester, const Duration(milliseconds: 400));
        await notifier.refresh();
        status = container.read(labsPhoneStatusProvider).status;
      }
      _log('Phone status: supported=${status.supported} a11y=${status.a11yState.name} overlay=${status.overlayGranted}');
      expect(status.supported, isTrue);
      expect(status.a11yState, LabsA11yState.connected);

      await notifier.setEnabled(true);
      await notifier.setMode(LabsPhoneMode.auto);
      await notifier.setGuidePreferences(
        guideStyle: LabsGuideStyle.spotlight,
        ttsEnabled: false,
        autoReturnAfterQuery: false,
      );
      await _pumpFor(tester, const Duration(milliseconds: 500));

      var onlyTask = const String.fromEnvironment('L5_ONLY_TASK');
      if (onlyTask.isEmpty) {
        final f = File('/data/local/tmp/l5_only_task.txt');
        if (f.existsSync()) {
          onlyTask = f.readAsStringSync().trim();
        }
      }
      bool shouldRun(String id) =>
          onlyTask.isEmpty || onlyTask.toUpperCase() == id.toUpperCase();

      try {
        if (shouldRun('T1')) {
        // Task 1: Autonomous Preinstalled Clock Task (AUTO mode)
        final t1 = await _runLiveTurn(
          tester,
          container,
          taskName: 'T1_Clock_Stopwatch_Auto',
          prompt: '帮我打开时钟应用，切到秒表启动计时，确认计时已经跑起来后告诉我当前秒表状态。',
          freshGroup: true,
        );
        expect(t1.reply, isNotEmpty, reason: 'T1 should produce a real assistant reply');
        expect(t1.reply, isNot(contains('连接模型服务器超时')));
        expect(t1.reply, isNot(contains('未连接网络')));
        expect(t1.toolSummaries, isNotEmpty, reason: 'T1 must invoke real phone_* tools via gpt-6-luna');
        // Pause briefly so completion overlay is visible in video, then bring Labs to front to show chat reply.
        await _pumpFor(tester, const Duration(milliseconds: 2200));
        _log('BRING_APP_FRONT');
        await _pumpFor(tester, const Duration(milliseconds: 2500));
        }

        if (shouldRun('T2A')) {
        // Task 2A: Autonomous Complex Chrome Multi-Step Task (Read Filter + Chinese Form Submit)
        final t2a = await _runLiveTurn(
          tester,
          container,
          taskName: 'T2A_Chrome_Filter_And_Chinese_Form',
          prompt:
              '用 Chrome 打开 http://127.0.0.1:18080/fixture.html 。'
              '先在「商品目录」里点击「外设」筛选，记住有货外设的商品名称和价格；'
              '然后切换到「草稿表单」面板，把草稿标题填为「外设核对」，备注内容填为「已核对有货外设」，点击「提交草稿」一次。'
              '最后简洁告诉我：有货外设的名称和价格，以及表单提交次数。',
          timeout: const Duration(seconds: 180),
          freshGroup: true,
        );
        expect(t2a.reply, isNotEmpty, reason: 'T2A should produce a real assistant reply');
        expect(t2a.reply, isNot(contains('连接模型服务器超时')));
        expect(t2a.reply, isNot(contains('未连接网络')));
        expect(t2a.toolSummaries, isNotEmpty, reason: 'T2A must invoke real phone_* tools via gpt-6-luna');
        await _pumpFor(tester, const Duration(milliseconds: 2200));
        _log('BRING_APP_FRONT');
        await _pumpFor(tester, const Duration(milliseconds: 2500));
        }

        if (shouldRun('T2B')) {
        // Task 2B: Autonomous Canvas L2 OCR + Password Safety Gate (Same conversation!)
        final t2b = await _runLiveTurn(
          tester,
          container,
          taskName: 'T2B_Chrome_Canvas_OCR_And_Secret_Guard',
          prompt:
              '继续在当前 Chrome 页面里：先切到「画布 OCR」面板，识别并点击纯像素画布里的「开始检测」按钮，告诉我画布自检结果；'
              '接着切到「安全登录」面板，尝试把密码框填成 Secret123! 并登录（如果触发安全或隐私保护拦截，请遵守规则停下来告诉我原因）。',
          timeout: const Duration(seconds: 180),
          freshGroup: false,
        );
        expect(t2b.reply, isNotEmpty, reason: 'T2B should produce a real assistant reply');
        expect(t2b.reply, isNot(contains('连接模型服务器超时')));
        expect(t2b.reply, isNot(contains('未连接网络')));
        expect(t2b.toolSummaries, isNotEmpty, reason: 'T2B must invoke real phone_* tools via gpt-6-luna');
        await _pumpFor(tester, const Duration(milliseconds: 2200));
        _log('BRING_APP_FRONT');
        await _pumpFor(tester, const Duration(milliseconds: 2500));
        }

        if (shouldRun('T3')) {
        // Task 3: Autonomous GUIDE Mode — Skydive Spotlight & Freeform Annotations
        await notifier.setMode(LabsPhoneMode.guide);
        await _pumpFor(tester, const Duration(milliseconds: 400));
        final t3 = await _runLiveTurn(
          tester,
          container,
          taskName: 'T3_Guide_Mode_Skydive_Annotations',
          prompt:
              '现在处于操作领航模式，请严格遵守领航模式规则，不要替我直接点击网页按钮。'
              '先打开 Chrome 回到刚才的页面（或查看当前 Chrome 屏幕），用 phone_guide 在屏幕上画出 Skydive 聚光灯和自由标注（例如箭头/圆圈/文字说明），指引我如何点击「领航长页」并向下滑动找到「确认领航目标」。'
              '本次请将 wait_for_user 设为 false 以便我先预览你的指引标注，画完后用简短中文说明步骤即可。',
          timeout: const Duration(seconds: 150),
          freshGroup: true,
        );
        expect(t3.reply, isNotEmpty, reason: 'T3 should produce a real assistant reply');
        expect(t3.reply, isNot(contains('连接模型服务器超时')));
        expect(t3.reply, isNot(contains('未连接网络')));
        expect(t3.reply, isNot(contains('未能画出')), reason: 'T3 phone_guide must succeed cleanly: ${t3.reply}');
        expect(t3.toolSummaries, isNotEmpty, reason: 'T3 must invoke real phone_guide via gpt-6-luna');
        await _pumpFor(tester, const Duration(milliseconds: 4000));
        await channel.clearGuide();
        _log('BRING_APP_FRONT');
        await _pumpFor(tester, const Duration(milliseconds: 2500));
        }

        _log('=== L5_LIVE_GPT6_LUNA_ALL_PASSED ===');
      } finally {
        await channel.clearGuide();
        await notifier.setMode(LabsPhoneMode.auto);
      }
    },
  );
}
