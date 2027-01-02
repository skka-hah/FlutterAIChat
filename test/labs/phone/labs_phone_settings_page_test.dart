import 'dart:async';

import 'package:ai_chat/labs/phone/labs_phone_channel.dart';
import 'package:ai_chat/labs/phone/labs_phone_models.dart';
import 'package:ai_chat/labs/phone/labs_phone_providers.dart';
import 'package:ai_chat/labs/phone/labs_phone_settings.dart';
import 'package:ai_chat/labs/phone/labs_phone_settings_page.dart';
import 'package:ai_chat/theme/app_theme.dart';
import 'package:ai_chat/widgets/shared/app_compact_switch.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

class _FakePhoneControlChannel implements LabsPhoneChannel {
  _FakePhoneControlChannel({required this.status});

  LabsPhoneStatus status;
  List<LabsInstalledApp> installedApps = const [
    LabsInstalledApp(label: '美团', packageName: 'com.sankuai.meituan'),
    LabsInstalledApp(label: '支付宝', packageName: 'com.eg.android.AlipayGphone'),
    LabsInstalledApp(label: '微信', packageName: 'com.tencent.mm'),
  ];
  final List<LabsPhoneSettingsTarget> openedTargets =
      <LabsPhoneSettingsTarget>[];
  final List<LabsPhonePolicies> savedPolicies = <LabsPhonePolicies>[];
  final List<LabsPhoneMode> savedModes = <LabsPhoneMode>[];
  final List<
      ({
        LabsGuideStyle? guideStyle,
        bool? ttsEnabled,
        bool? autoReturnAfterQuery,
      })> savedSettings = <({
    LabsGuideStyle? guideStyle,
    bool? ttsEnabled,
    bool? autoReturnAfterQuery,
  })>[];
  int listInstalledAppsCalls = 0;
  int clearGuideCalls = 0;
  int stopCount = 0;
  int selfCheckCalls = 0;
  Completer<LabsPhoneSelfCheckReport>? pendingSelfCheck;
  LabsPhoneSelfCheckReport nextSelfCheck = const LabsPhoneSelfCheckReport(
    ok: true,
    checks: [
      LabsPhoneSelfCheckItem(
        id: 'a11y',
        title: '无障碍树',
        passed: true,
        detail: '已读取当前窗口节点',
      ),
      LabsPhoneSelfCheckItem(
        id: 'ocr',
        title: '离线中文 OCR',
        passed: true,
        detail: 'ML Kit 中文识别可用',
      ),
      LabsPhoneSelfCheckItem(
        id: 'overlay',
        title: '悬浮窗',
        passed: false,
        detail: '未授予悬浮窗权限',
      ),
    ],
  );
  final StreamController<Map<String, dynamic>> eventController =
      StreamController<Map<String, dynamic>>.broadcast();

  @override
  Future<LabsPhoneStatus> getStatus() async => status;

  @override
  Future<LabsPhoneStatus> setEnabled(bool enabled) async {
    status = status.copyWith(enabled: enabled);
    return status;
  }

  @override
  Future<LabsPhoneStatus> setMode(LabsPhoneMode mode) async {
    savedModes.add(mode);
    status = status.copyWith(mode: mode);
    return status;
  }

  @override
  Future<LabsPhoneStatus> setGuidePreferences({
    LabsGuideStyle? guideStyle,
    bool? ttsEnabled,
    bool? autoReturnAfterQuery,
  }) async {
    savedSettings.add((
      guideStyle: guideStyle,
      ttsEnabled: ttsEnabled,
      autoReturnAfterQuery: autoReturnAfterQuery,
    ));
    status = status.copyWith(
      guideStyle: guideStyle ?? status.guideStyle,
      ttsEnabled: ttsEnabled ?? status.ttsEnabled,
      autoReturnAfterQuery:
          autoReturnAfterQuery ?? status.autoReturnAfterQuery,
    );
    return status;
  }

  @override
  Future<LabsPhoneStatus> updateSettings({
    LabsGuideStyle? guideStyle,
    bool? ttsEnabled,
    bool? autoReturnAfterQuery,
  }) =>
      setGuidePreferences(
        guideStyle: guideStyle,
        ttsEnabled: ttsEnabled,
        autoReturnAfterQuery: autoReturnAfterQuery,
      );

  @override
  Future<List<LabsInstalledApp>> listInstalledApps({String? query}) async {
    listInstalledAppsCalls++;
    if (query == null || query.trim().isEmpty) {
      return installedApps;
    }
    final q = query.trim().toLowerCase();
    return installedApps
        .where(
          (app) =>
              app.label.toLowerCase().contains(q) ||
              app.packageName.toLowerCase().contains(q),
        )
        .toList(growable: false);
  }

  @override
  Future<bool> clearGuide() async {
    clearGuideCalls++;
    return true;
  }

  @override
  Future<LabsPhonePolicyUpdateResult> setPolicies(
    LabsPhonePolicies policies,
  ) async {
    savedPolicies.add(policies);
    status = status.copyWith(policies: policies);
    return LabsPhonePolicyUpdateResult(ok: true, status: status);
  }

  @override
  Future<bool> openSettings(LabsPhoneSettingsTarget target) async {
    openedTargets.add(target);
    return true;
  }

  @override
  Future<LabsPhoneSelfCheckReport> runSelfCheck() async {
    selfCheckCalls++;
    if (pendingSelfCheck != null) {
      return pendingSelfCheck!.future;
    }
    return nextSelfCheck;
  }

  @override
  Future<LabsPhoneToolResponse> executeTool({
    required String tool,
    required Map<String, dynamic> arguments,
    required String sessionId,
    required String runId,
    required String callId,
  }) async =>
      const LabsPhoneToolResponse(ok: true, text: 'ok');

  @override
  Future<bool> endRun({
    required String sessionId,
    required String runId,
    bool cancelled = false,
  }) async =>
      true;

  @override
  Future<bool> stopActiveTask() async {
    stopCount++;
    status = status.copyWith(
      activeTask: false,
      paused: false,
      interrupted: true,
      clearForegroundPackage: true,
    );
    return true;
  }

  @override
  Future<bool> resumeHandoff() async => true;

  @override
  Future<bool> submitInterjection(String text) async => true;

  @override
  Stream<Map<String, dynamic>> events() => eventController.stream;

  Future<void> dispose() => eventController.close();
}

Future<void> _pumpHost(
  WidgetTester tester, {
  required _FakePhoneControlChannel channel,
  required Widget home,
  Size surfaceSize = const Size(390, 844),
}) async {
  await tester.binding.setSurfaceSize(surfaceSize);
  addTearDown(() => tester.binding.setSurfaceSize(null));
  await tester.pumpWidget(
    ProviderScope(
      overrides: [
        labsPhoneChannelProvider.overrideWithValue(channel),
      ],
      child: MaterialApp(
        theme: AppTheme.light(),
        home: home,
      ),
    ),
  );
  await tester.pumpAndSettle();
}

Future<void> _scrollAndTap(WidgetTester tester, Finder target) async {
  await Scrollable.ensureVisible(tester.element(target), alignment: 0.45);
  await tester.pumpAndSettle();
  await tester.tap(target);
}

void main() {
  group('LabsPhoneSettings overview', () {
    testWidgets('shows ready state and opens LabsPhoneSettingsPage on tap',
        (tester) async {
      final channel = _FakePhoneControlChannel(
        status: const LabsPhoneStatus(
          supported: true,
          enabled: true,
          a11yState: LabsA11yState.connected,
          overlayGranted: true,
          notificationGranted: true,
          batteryOptimizationIgnored: true,
          sdkInt: 35,
        ),
      );
      addTearDown(channel.dispose);

      await _pumpHost(
        tester,
        channel: channel,
        home: const Scaffold(
          body: Padding(
            padding: EdgeInsets.all(16),
            child: LabsPhoneSettings(),
          ),
        ),
      );

      expect(find.text('手机操控 (OS Agent)'), findsOneWidget);
      expect(find.text('全自动 · 已就绪'), findsOneWidget);
      expect(find.text('全自动 · 无障碍与悬浮窗已就绪'), findsOneWidget);
      expect(find.byKey(const ValueKey('labs-phone-inline-stop-button')),
          findsNothing);

      await tester.tap(find.byKey(const ValueKey('labs-phone-settings-entry')));
      await tester.pumpAndSettle();

      expect(find.byType(LabsPhoneSettingsPage), findsOneWidget);
      expect(find.text('基础与模式'), findsOneWidget);
      expect(find.text('权限状态'), findsOneWidget);
      expect(find.text('安全与高级'), findsOneWidget);
    });

    testWidgets('shows current collaboration mode badge on level-1 overview',
        (tester) async {
      final channel = _FakePhoneControlChannel(
        status: const LabsPhoneStatus(
          supported: true,
          enabled: true,
          a11yState: LabsA11yState.connected,
          overlayGranted: true,
          notificationGranted: true,
          batteryOptimizationIgnored: true,
          mode: LabsPhoneMode.guideReadonly,
        ),
      );
      addTearDown(channel.dispose);

      await _pumpHost(
        tester,
        channel: channel,
        home: const Scaffold(
          body: Padding(
            padding: EdgeInsets.all(16),
            child: LabsPhoneSettings(),
          ),
        ),
      );

      expect(find.text('只读领航 · 已就绪'), findsOneWidget);
      expect(find.text('只读领航 · 无障碍与悬浮窗已就绪'), findsOneWidget);
    });

    testWidgets('shows a11y killed warning when enabled_not_connected',
        (tester) async {
      final channel = _FakePhoneControlChannel(
        status: const LabsPhoneStatus(
          supported: true,
          enabled: true,
          a11yState: LabsA11yState.enabledNotConnected,
          overlayGranted: true,
        ),
      );
      addTearDown(channel.dispose);

      await _pumpHost(
        tester,
        channel: channel,
        home: const Scaffold(
          body: Padding(
            padding: EdgeInsets.all(16),
            child: LabsPhoneSettings(),
          ),
        ),
      );

      expect(find.text('需授权'), findsOneWidget);
      expect(find.text('无障碍服务已被系统回收，请重新开启'), findsOneWidget);
    });

    testWidgets('shows inline emergency stop when task is active',
        (tester) async {
      final channel = _FakePhoneControlChannel(
        status: const LabsPhoneStatus(
          supported: true,
          enabled: true,
          a11yState: LabsA11yState.connected,
          overlayGranted: true,
          activeTask: true,
          foregroundPackage: 'com.sankuai.meituan',
        ),
      );
      addTearDown(channel.dispose);

      await _pumpHost(
        tester,
        channel: channel,
        home: const Scaffold(
          body: Padding(
            padding: EdgeInsets.all(16),
            child: LabsPhoneSettings(),
          ),
        ),
      );

      expect(find.text('执行中'), findsOneWidget);
      final stopButton =
          find.byKey(const ValueKey('labs-phone-inline-stop-button'));
      expect(stopButton, findsOneWidget);

      await tester.tap(stopButton);
      await tester.pumpAndSettle();

      expect(channel.stopCount, 1);
      expect(find.byKey(const ValueKey('labs-phone-inline-stop-button')),
          findsNothing);
      expect(find.text('全自动 · 已就绪'), findsOneWidget);
    });
  });

  group('LabsPhoneSettingsPage', () {
    testWidgets('collapses secondary sections when disabled and expands on toggle',
        (tester) async {
      final channel = _FakePhoneControlChannel(
        status: const LabsPhoneStatus(
          supported: true,
          enabled: false,
          a11yState: LabsA11yState.connected,
          overlayGranted: true,
        ),
      );
      addTearDown(channel.dispose);

      await _pumpHost(
        tester,
        channel: channel,
        home: const LabsPhoneSettingsPage(),
      );

      expect(find.byKey(const ValueKey('labs-phone-enable-toggle')),
          findsOneWidget);
      expect(find.byKey(const ValueKey('labs-phone-mode-row')), findsNothing);
      expect(
        find.byKey(const ValueKey('labs-phone-permissions-section')),
        findsNothing,
      );
      expect(
        find.byKey(const ValueKey('labs-phone-security-advanced-section')),
        findsNothing,
      );

      // Turning ON reveals all 3 level-2 groups.
      await tester.tap(find.byKey(const ValueKey('labs-phone-enable-toggle')));
      await tester.pumpAndSettle();

      expect(channel.status.enabled, isTrue);
      expect(find.byKey(const ValueKey('labs-phone-mode-row')), findsOneWidget);
      expect(
        find.byKey(const ValueKey('labs-phone-permissions-section')),
        findsOneWidget,
      );
      expect(
        find.byKey(const ValueKey('labs-phone-security-advanced-section')),
        findsOneWidget,
      );
    });

    testWidgets(
        'promotes permissions section FIRST with Android 13+ restricted-settings hint when missing core permissions',
        (tester) async {
      final channel = _FakePhoneControlChannel(
        status: const LabsPhoneStatus(
          supported: true,
          enabled: true,
          a11yState: LabsA11yState.enabledNotConnected,
          overlayGranted: false,
          notificationGranted: false,
          batteryOptimizationIgnored: false,
        ),
      );
      addTearDown(channel.dispose);

      await _pumpHost(
        tester,
        channel: channel,
        home: const LabsPhoneSettingsPage(),
      );

      expect(find.text('权限准备'), findsOneWidget);
      expect(
        find.byKey(const ValueKey('labs-phone-oem-restricted-hint')),
        findsOneWidget,
      );
      expect(find.textContaining('允许受限设置'), findsOneWidget);

      // Verify permissions section is rendered ABOVE basic & mode section.
      final permTop = tester
          .getTopLeft(
            find.byKey(const ValueKey('labs-phone-permissions-section')),
          )
          .dy;
      final basicTop = tester
          .getTopLeft(
            find.byKey(const ValueKey('labs-phone-basic-mode-section')),
          )
          .dy;
      expect(permTop, lessThan(basicTop));

      expect(find.text('已开启但被回收'), findsOneWidget);
      expect(find.text('未授权'), findsOneWidget);
      expect(find.text('未开启'), findsOneWidget);
      expect(find.text('未设置'), findsOneWidget);

      for (final (key, expectedTarget) in [
        ('labs-phone-perm-accessibility', LabsPhoneSettingsTarget.accessibility),
        ('labs-phone-perm-overlay', LabsPhoneSettingsTarget.overlay),
        ('labs-phone-perm-notifications', LabsPhoneSettingsTarget.notifications),
        ('labs-phone-perm-battery', LabsPhoneSettingsTarget.battery),
      ]) {
        final target = find.byKey(ValueKey(key));
        await _scrollAndTap(tester, target);
        await tester.pumpAndSettle();
        expect(channel.openedTargets.last, expectedTarget);
      }
    });

    testWidgets(
        'switches run mode, guide canvas style, TTS, and autoReturnAfterQuery toggles',
        (tester) async {
      final channel = _FakePhoneControlChannel(
        status: const LabsPhoneStatus(
          supported: true,
          enabled: true,
          a11yState: LabsA11yState.connected,
          overlayGranted: true,
          mode: LabsPhoneMode.auto,
          guideStyle: LabsGuideStyle.highlight,
          ttsEnabled: false,
          autoReturnAfterQuery: false,
        ),
      );
      addTearDown(channel.dispose);

      await _pumpHost(
        tester,
        channel: channel,
        home: const LabsPhoneSettingsPage(),
      );

      expect(find.text('基础与模式'), findsOneWidget);
      expect(find.text('全自动'), findsOneWidget);
      expect(find.text('轻量高亮'), findsOneWidget);

      // Switch mode: auto -> guide -> guide_readonly
      final modeRow = find.byKey(const ValueKey('labs-phone-mode-row'));
      await _scrollAndTap(tester, modeRow);
      await tester.pumpAndSettle();
      await tester.tap(
        find.byKey(const ValueKey('labs-phone-mode-option-guide')),
      );
      await tester.pumpAndSettle();
      expect(channel.status.mode, LabsPhoneMode.guide);
      expect(channel.savedModes, [LabsPhoneMode.guide]);
      expect(find.text('操作领航'), findsOneWidget);

      await _scrollAndTap(tester, modeRow);
      await tester.pumpAndSettle();
      await tester.tap(
        find.byKey(const ValueKey('labs-phone-mode-option-guide_readonly')),
      );
      await tester.pumpAndSettle();
      expect(channel.status.mode, LabsPhoneMode.guideReadonly);
      expect(channel.savedModes, [
        LabsPhoneMode.guide,
        LabsPhoneMode.guideReadonly,
      ]);
      expect(find.text('只读领航'), findsOneWidget);

      // Switch guide canvas style: highlight -> spotlight
      final styleRow = find.byKey(const ValueKey('labs-phone-guide-style-row'));
      await _scrollAndTap(tester, styleRow);
      await tester.pumpAndSettle();
      await tester.tap(
        find.byKey(const ValueKey('labs-phone-guide-style-option-spotlight')),
      );
      await tester.pumpAndSettle();
      expect(channel.status.guideStyle, LabsGuideStyle.spotlight);
      expect(find.text('聚光灯聚焦'), findsOneWidget);

      // Toggle offline TTS guidance: false -> true
      final ttsRow = find.byKey(const ValueKey('labs-phone-tts-toggle'));
      await _scrollAndTap(tester, ttsRow);
      await tester.pumpAndSettle();
      expect(channel.status.ttsEnabled, isTrue);
      expect(channel.savedSettings.last.ttsEnabled, isTrue);

      // Toggle autoReturnAfterQuery: false -> true
      final autoReturnRow =
          find.byKey(const ValueKey('labs-phone-auto-return-toggle'));
      await _scrollAndTap(tester, autoReturnRow);
      await tester.pumpAndSettle();
      expect(channel.status.autoReturnAfterQuery, isTrue);
      expect(channel.savedSettings.last.autoReturnAfterQuery, isTrue);
    });

    testWidgets(
        'opens App Picker backed by listInstalledApps with local search, checkbox toggle, and manual fallback',
        (tester) async {
      final channel = _FakePhoneControlChannel(
        status: const LabsPhoneStatus(
          supported: true,
          enabled: true,
          a11yState: LabsA11yState.connected,
          overlayGranted: true,
          policies: LabsPhonePolicies(
            autoDismissPopups: true,
            sensitivePackages: ['com.eg.android.AlipayGphone'],
          ),
        ),
      );
      addTearDown(channel.dispose);

      await _pumpHost(
        tester,
        channel: channel,
        home: const LabsPhoneSettingsPage(),
      );

      final autoDismissRow =
          find.byKey(const ValueKey('labs-phone-auto-dismiss-toggle'));
      await _scrollAndTap(tester, autoDismissRow);
      await tester.pumpAndSettle();
      expect(channel.status.policies.autoDismissPopups, isFalse);

      // Open blocked packages App Picker
      final blockedRow =
          find.byKey(const ValueKey('labs-phone-policy-blocked'));
      await _scrollAndTap(tester, blockedRow);
      await tester.pumpAndSettle();

      expect(channel.listInstalledAppsCalls, 1);
      expect(find.text('美团'), findsOneWidget);
      expect(find.text('com.sankuai.meituan'), findsOneWidget);
      expect(find.text('微信'), findsOneWidget);

      // Search locally narrows installed apps list
      await tester.enterText(
        find.byKey(const ValueKey('labs-phone-app-picker-search')),
        '美团',
      );
      await tester.pumpAndSettle();
      expect(
        find.byKey(const ValueKey('labs-phone-app-item-com.sankuai.meituan')),
        findsOneWidget,
      );
      expect(find.text('微信'), findsNothing);

      // Selecting installed app persists immediately
      await tester.tap(
        find.byKey(const ValueKey('labs-phone-app-item-com.sankuai.meituan')),
      );
      await tester.pumpAndSettle();
      expect(channel.status.policies.blockedPackages, ['com.sankuai.meituan']);

      // Tapping again unselects it
      await tester.tap(
        find.byKey(const ValueKey('labs-phone-app-item-com.sankuai.meituan')),
      );
      await tester.pumpAndSettle();
      expect(channel.status.policies.blockedPackages, isEmpty);

      // Fallback manual input validates invalid format and adds valid package
      final manualInput = find.byKey(const ValueKey('labs-phone-package-input'));
      await _scrollAndTap(tester, manualInput);
      await tester.enterText(manualInput, 'not a package');
      await _scrollAndTap(
        tester,
        find.byKey(const ValueKey('labs-phone-package-add-button')),
      );
      await tester.pumpAndSettle();
      expect(find.textContaining('包名格式无效'), findsOneWidget);

      await tester.enterText(manualInput, 'com.bank.example');
      await _scrollAndTap(
        tester,
        find.byKey(const ValueKey('labs-phone-package-add-button')),
      );
      await tester.pumpAndSettle();
      expect(channel.status.policies.blockedPackages, ['com.bank.example']);
      expect(find.text('com.bank.example'), findsOneWidget);

      // Remove manually added package
      await _scrollAndTap(
        tester,
        find.byKey(const ValueKey('labs-phone-remove-pkg-com.bank.example')),
      );
      await tester.pumpAndSettle();
      expect(channel.status.policies.blockedPackages, isEmpty);
    });

    testWidgets(
        'navigates to level-3 Advanced page for self-check diagnostics and ConfirmDialog-gated hard unlocks',
        (tester) async {
      final completer = Completer<LabsPhoneSelfCheckReport>();
      final channel = _FakePhoneControlChannel(
        status: const LabsPhoneStatus(
          supported: true,
          enabled: true,
          a11yState: LabsA11yState.connected,
          overlayGranted: true,
        ),
      )..pendingSelfCheck = completer;
      addTearDown(channel.dispose);

      await _pumpHost(
        tester,
        channel: channel,
        home: const LabsPhoneSettingsPage(),
      );

      // Hard unlocks and self-check are NOT cluttering level-2 page.
      expect(
        find.byKey(const ValueKey('labs-phone-self-check-button')),
        findsNothing,
      );
      expect(
        find.byKey(const ValueKey('labs-phone-unlock-system-settings')),
        findsNothing,
      );

      // Open level-3 Advanced Safety & Diagnostics subpage.
      final advEntry = find.byKey(const ValueKey('labs-phone-advanced-entry'));
      await _scrollAndTap(tester, advEntry);
      await tester.pumpAndSettle();

      expect(find.byType(LabsPhoneAdvancedSettingsPage), findsOneWidget);
      expect(find.text('高级安全与诊断'), findsOneWidget);

      // Run self-check diagnostics on level-3 subpage.
      final button = find.byKey(const ValueKey('labs-phone-self-check-button'));
      await _scrollAndTap(tester, button);
      await tester.pump();
      expect(channel.selfCheckCalls, 1);
      expect(find.text('正在自检'), findsOneWidget);

      completer.complete(
        const LabsPhoneSelfCheckReport(
          ok: false,
          checks: [
            LabsPhoneSelfCheckItem(
              id: 'a11y',
              title: '无障碍树',
              passed: true,
              detail: '节点读取正常',
            ),
            LabsPhoneSelfCheckItem(
              id: 'overlay',
              title: '悬浮窗',
              passed: false,
              detail: '未授予悬浮窗权限',
            ),
          ],
        ),
      );
      await tester.pumpAndSettle();

      expect(find.byKey(const ValueKey('labs-phone-self-check-report')),
          findsOneWidget);
      expect(find.text('存在异常'), findsOneWidget);
      expect(find.text('无障碍树'), findsOneWidget);
      expect(find.text('未授予悬浮窗权限'), findsOneWidget);

      // Hard unlocks require ConfirmDialog to enable.
      final sysToggle =
          find.byKey(const ValueKey('labs-phone-unlock-system-settings'));
      await _scrollAndTap(tester, sysToggle);
      await tester.pumpAndSettle();

      expect(find.text('确认解除系统设置页限制？'), findsOneWidget);
      await tester.tap(find.text('取消'));
      await tester.pumpAndSettle();
      expect(channel.status.policies.unlocks.systemSettings, isFalse);

      await tester.tap(sysToggle);
      await tester.pumpAndSettle();
      await tester.tap(find.text('确认解除'));
      await tester.pumpAndSettle();
      expect(channel.status.policies.unlocks.systemSettings, isTrue);

      // Disabling applies directly without confirmation dialog.
      await tester.tap(sysToggle);
      await tester.pumpAndSettle();
      expect(find.text('确认解除系统设置页限制？'), findsNothing);
      expect(channel.status.policies.unlocks.systemSettings, isFalse);

      // While a task is active, relaxing hard unlocks is locked and explained.
      channel.status = channel.status.copyWith(activeTask: true);
      channel.eventController.add({
        'status': {
          'supported': true,
          'enabled': true,
          'a11yState': 'connected',
          'overlayGranted': true,
          'activeTask': true,
          'foregroundPackage': 'com.sankuai.meituan',
          'policies': channel.status.policies.toMap(),
        },
      });
      await tester.pumpAndSettle();

      expect(find.textContaining('任务运行期间已锁定硬限制'), findsOneWidget);
      final switchWidget = tester.widget<AppCompactSwitch>(
        find.descendant(
          of: sysToggle,
          matching: find.byType(AppCompactSwitch),
        ),
      );
      expect(switchWidget.onChanged, isNull);

      // Navigate back to level-2 and stop active task via emergency stop button.
      Navigator.of(tester.element(find.byType(LabsPhoneAdvancedSettingsPage)))
          .pop();
      await tester.pumpAndSettle();

      final stopButton =
          find.byKey(const ValueKey('labs-phone-emergency-stop-button'));
      await _scrollAndTap(tester, stopButton);
      await tester.pumpAndSettle();
      expect(channel.stopCount, 1);
      expect(channel.status.activeTask, isFalse);
    });
  });
}
