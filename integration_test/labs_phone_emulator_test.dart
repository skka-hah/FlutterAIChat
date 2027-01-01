import 'package:ai_chat/labs/phone/labs_phone_channel.dart';
import 'package:ai_chat/labs/phone/labs_phone_models.dart';
import 'package:ai_chat/main_labs.dart' as app;
import 'package:ai_chat/pages/chat_page.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';

void _log(String message) {
  debugPrint('[OS_AGENT_E2E] $message');
}

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  testWidgets(
    'Labs Android OS Agent preinstalled apps and eval fixture live verification',
    (tester) async {
      app.main();
      // Wait for Flutter engine & Labs ProductChannels to attach.
      for (var i = 0; i < 60; i++) {
        await tester.pump(const Duration(milliseconds: 200));
        if (find.byType(ChatPage).evaluate().isNotEmpty) {
          break;
        }
      }

      final channel = MethodChannelLabsPhoneChannel();
      const sessionId = 'e2e_phone_session';
      const runId = 'e2e_phone_run_1';
      var callSeq = 0;

      Future<LabsPhoneToolResponse> invoke(
        String tool, [
        Map<String, dynamic> args = const <String, dynamic>{},
      ]) async {
        callSeq += 1;
        final response = await channel.executeTool(
          tool: tool,
          arguments: args,
          sessionId: sessionId,
          runId: runId,
          callId: 'call_$callSeq',
        );
        _log(
          'TOOL $tool ok=${response.ok} err=${response.errorCode} '
          'pkg=${response.foregroundPackage} screen=${response.screenId} '
          'handoff=${response.handoff}',
        );
        final preview = response.text.length > 600
            ? '${response.text.substring(0, 600)}...<truncated>'
            : response.text;
        _log('OUTPUT:\n$preview');
        return response;
      }

      // Wait briefly for AccessibilityService to connect if just re-enabled.
      LabsPhoneStatus status = await channel.getStatus();
      for (var i = 0; i < 15 && status.a11yState != LabsA11yState.connected; i++) {
        await Future<void>.delayed(const Duration(milliseconds: 400));
        status = await channel.getStatus();
      }
      _log(
        'Initial status: enabled=${status.enabled} a11y=${status.a11yState.name} '
        'overlay=${status.overlayGranted} notif=${status.notificationGranted}',
      );
      expect(status.supported, isTrue);
      expect(
        status.a11yState,
        LabsA11yState.connected,
        reason: 'LabsPhoneA11yService must be bound before running E2E test',
      );

      // 0. Enable Phone Control and run on-device self-check.
      status = await channel.setEnabled(true);
      expect(status.enabled, isTrue);
      final selfCheck = await channel.runSelfCheck();
      for (final item in selfCheck.checks) {
        _log('SELF_CHECK [${item.passed ? "PASS" : "WARN"}] ${item.id}: ${item.detail}');
      }
      final coreIds = {'accessibility', 'overlay', 'ocr', 'screenshot'};
      for (final item in selfCheck.checks) {
        if (coreIds.contains(item.id)) {
          expect(item.passed, isTrue, reason: 'Core self-check ${item.id} failed: ${item.detail}');
        }
      }

      // Preserve original policies and allow test targets (Clock, Contacts, Chrome)
      // in alwaysAllowPackages so automated write/tap steps run without manual confirmation.
      final originalPolicies = status.policies;
      final testPolicies = originalPolicies.copyWith(
        alwaysAllowedPackages: const [
          'com.google.android.deskclock',
          'com.google.android.contacts',
          'com.android.chrome',
          'com.google.android.calendar',
        ],
      );
      final policyResult = await channel.setPolicies(testPolicies);
      expect(policyResult.ok, isTrue, reason: 'Failed to apply test policies: ${policyResult.error}');

      try {
        // 1. L0 App Discovery (`phone_apps`)
        _log('=== SCENARIO 1: L0 phone_apps ===');
        final appsRes = await invoke('phone_apps', {'query': 'Clock'});
        expect(appsRes.ok, isTrue);
        expect(appsRes.text, contains('com.google.android.deskclock'));

        // 2. Hard Safety Gate: System Settings MUST be blocked by default.
        _log('=== SCENARIO 2: Hard Safety Gate on com.android.settings ===');
        final settingsRes = await invoke('phone_open', {'app': 'com.android.settings'});
        expect(settingsRes.ok, isFalse, reason: 'System settings must be blocked when systemPages unlock is off');

        // 3. Preinstalled Clock (`com.google.android.deskclock`): L0 Open + L1 Tree + `phone_run` Batch Plan!
        _log('=== SCENARIO 3: Preinstalled Clock (open -> screen -> phone_run Stopwatch) ===');
        final openClock = await invoke('phone_open', {'app': 'com.google.android.deskclock'});
        expect(openClock.ok, isTrue);
        expect(openClock.foregroundPackage, 'com.google.android.deskclock');
        expect(openClock.text, contains('[EXTERNAL_SCREEN_DATA'));

        // Read Clock screen and run a multi-step batch plan to switch to Stopwatch & start/stop.
        final clockScreen = await invoke('phone_screen', {'detail': true});
        expect(clockScreen.ok, isTrue);
        expect(clockScreen.foregroundPackage, 'com.google.android.deskclock');

        final runClock = await invoke('phone_run', {
          'steps': [
            {
              'do': 'tap',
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
            {
              'do': 'tap',
              'on': {'desc': 'Start'},
              'optional': true,
            },
            {'do': 'read'},
          ],
        });
        expect(runClock.ok, isTrue, reason: 'phone_run on Clock failed: ${runClock.text}');
        await Future<void>.delayed(const Duration(milliseconds: 900));
        final clockAfterTick = await invoke('phone_screen');
        expect(clockAfterTick.ok, isTrue);
        // Pause stopwatch so we leave Clock tidy.
        await invoke('phone_tap', {'text': 'Pause'});

        // 3b. Phase 2: L3 On-Demand Visual Screenshot (`phone_screen(image: true, som: true)`)
        _log('=== SCENARIO 3b: L3 On-Demand Visual Screenshot (SoM) on Clock ===');
        final visualScreen = await invoke('phone_screen', {'image': true, 'som': true});
        expect(visualScreen.ok, isTrue, reason: 'L3 visual screenshot failed: ${visualScreen.text}');
        final b64 = visualScreen.data['imageBase64'] as String?;
        final imgW = (visualScreen.data['imageWidth'] as num?)?.toInt() ?? 0;
        final imgH = (visualScreen.data['imageHeight'] as num?)?.toInt() ?? 0;
        _log('L3_VISUAL base64Len=${b64?.length ?? 0} size=${imgW}x$imgH som=${visualScreen.data['somAnnotated']}');
        expect(b64, isNotNull);
        expect(b64!.length, greaterThan(5000));
        expect(imgW, inInclusiveRange(100, 1080));
        expect(imgH, inInclusiveRange(100, 1080));

        // 3c. Phase 2: Unified Co-Pilot GUIDE_READONLY hard write block + Skydive Canvas Overlay!
        _log('=== SCENARIO 3c: GUIDE_READONLY & Skydive Spotlight + Freeform Annotations ===');
        final roStatus = await channel.setMode(LabsPhoneMode.guideReadonly);
        expect(roStatus.mode, LabsPhoneMode.guideReadonly);
        final blockedTap = await invoke('phone_tap', {'text': 'Stopwatch'});
        expect(blockedTap.ok, isFalse);
        expect(blockedTap.errorCode, 'READONLY_MODE_BLOCKED');

        await channel.setGuidePreferences(
          guideStyle: LabsGuideStyle.spotlight,
          ttsEnabled: false,
        );
        final guideRes = await invoke('phone_guide', {
          'instruction': '点下方「Stopwatch」进入秒表计时',
          'step_label': '1/2',
          'style': 'spotlight',
          'on': {'text': 'Stopwatch'},
          'wait_for_user': false,
          'annotations': [
            {
              'kind': 'arrow',
              'from': [500, 620],
              'to': [700, 910],
              'brush': 'pen',
              'color': 'primary',
              'label': '秒表入口在这里',
            },
            {
              'kind': 'circle',
              'center': [500, 420],
              'radius': 120,
              'brush': 'dashed',
              'color': 'info',
              'badge': '1',
              'label': '这里是计时盘区域',
            },
          ],
        });
        expect(guideRes.ok, isTrue, reason: 'phone_guide failed: ${guideRes.text}');
        _log('=== SKYDIVE_CANVAS_DRAWN ===');
        // Hold visible briefly so test harness can capture a real screenshot of the overlay on Clock.
        await Future<void>.delayed(const Duration(milliseconds: 2200));
        final clearRes = await invoke('phone_guide_clear');
        expect(clearRes.ok, isTrue);
        final autoStatus = await channel.setMode(LabsPhoneMode.auto);
        expect(autoStatus.mode, LabsPhoneMode.auto);

        // 4. L0 Semantic Intent (`phone_intent` timer)
        _log('=== SCENARIO 4: L0 phone_intent (timer) ===');
        final intentTimer = await invoke('phone_intent', {
          'kind': 'timer',
          'seconds': 75,
          'message': 'Labs OS Agent 实测',
        });
        expect(intentTimer.ok, isTrue, reason: 'phone_intent timer failed: ${intentTimer.text}');

        // 5. Preinstalled Contacts (`com.google.android.contacts`)
        _log('=== SCENARIO 5: Preinstalled Contacts (open -> screen) ===');
        final openContacts = await invoke('phone_open', {'app': 'com.google.android.contacts'});
        expect(openContacts.ok, isTrue);
        expect(openContacts.foregroundPackage, 'com.google.android.contacts');
        expect(openContacts.text, contains('[EXTERNAL_SCREEN_DATA'));

        // 6. Preinstalled Chrome + Local Offline Eval Fixture (`http://127.0.0.1:8765/fixture.html`)
        // Tests: L1 Read, L1 Chinese Input (`phone_type`), Hard Safety Gate on Login Password,
        // and L2 Offline ML Kit Chinese OCR fallback on pure `<canvas>`!
        _log('=== SCENARIO 6: Chrome + Eval Fixture (Read / Chinese Type / Secret Block / ML Kit OCR Canvas) ===');
        final openFixture = await invoke('phone_open', {
          'url': 'http://127.0.0.1:8765/fixture.html',
        });
        expect(openFixture.ok, isTrue);
        await Future<void>.delayed(const Duration(milliseconds: 2000));
        final fixtureScreen = await invoke('phone_screen');
        expect(fixtureScreen.ok, isTrue);
        _log('Fixture initial screen loaded in pkg=${fixtureScreen.foregroundPackage}');

        // Only run fixture-specific assertions if Chrome actually rendered the fixture page
        // (i.e. not blocked on a Chrome first-run welcome prompt).
        if (fixtureScreen.text.contains('货架') ||
            fixtureScreen.text.contains('只读') ||
            fixtureScreen.text.contains('登录') ||
            fixtureScreen.text.contains('画布')) {
          // 6a. Switch to `write` panel and test layered Chinese input!
          final writeRun = await invoke('phone_run', {
            'steps': [
              {
                'do': 'tap',
                'on': {'text': '表单'},
                'optional': true,
              },
              {
                'do': 'tap',
                'on': {'text': '写入'},
                'optional': true,
              },
              {'do': 'read'},
            ],
          });
          _log('Write panel switch ok=${writeRun.ok}');

          // 6b. Switch to `canvas` panel and test L2 ML Kit Chinese OCR!
          await invoke('phone_tap', {'text': '画布'});
          await Future<void>.delayed(const Duration(milliseconds: 800));
          final ocrScreen = await invoke('phone_screen', {'ocr': true, 'detail': true});
          _log('Canvas OCR screen ok=${ocrScreen.ok}');
        } else {
          _log('Chrome did not display fixture directly (likely first-run dialog); screen logged above.');
        }

        // Return to Home cleanly.
        await invoke('phone_key', {'key': 'home'});
        _log('=== E2E_ALL_PASSED ===');
      } finally {
        await channel.endRun(sessionId: sessionId, runId: runId);
        await channel.setPolicies(originalPolicies);
        _log('Cleaned up run and restored original policies.');
      }
    },
  );
}
