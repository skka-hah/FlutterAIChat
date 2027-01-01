import 'dart:async';
import 'dart:io';

import 'package:answer_ui/answer_ui.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:share_plus/share_plus.dart';
import 'package:url_launcher/url_launcher.dart' as url_launcher;

import 'package:ai_chat/services/host/host_action_launcher.dart';
import 'package:ai_chat/widgets/answer_ui/answer_ui_markdown_bridge.dart';

void main() {
  Future<void> pumpTrigger(
    WidgetTester tester, {
    required HostAnswerUiActionPort port,
    required AnswerUiHostAction action,
  }) async {
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Builder(
            builder: (context) => ElevatedButton(
              onPressed: () => port.handleAction(context, action),
              child: const Text('Trigger'),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('Trigger'));
    await tester.pumpAndSettle();
  }

  testWidgets('AnswerUiOpenMapAction dispatches verified place to navigation',
      (tester) async {
    final launched = <Uri>[];
    final launcher = HostActionLauncher(
      platformOverride: TargetPlatform.android,
      isWebOverride: false,
      canLaunchUrl: (uri) async => uri.scheme == 'geo',
      launchUrl: (uri, {mode = url_launcher.LaunchMode.platformDefault}) async {
        launched.add(uri);
        return true;
      },
    );
    final port = HostAnswerUiActionPort(actionLauncher: launcher);

    await pumpTrigger(
      tester,
      port: port,
      action: const AnswerUiOpenMapAction(
        name: '西湖风景区',
        place: AnswerUiPlaceAsset(
          id: 'pl_1',
          name: '西湖风景区',
          lat: 30.259,
          lng: 120.148,
          coordSystem: AnswerUiCoordSystem.gcj02,
          address: '浙江省杭州市西湖区',
          verified: true,
        ),
        mode: AnswerUiNavigationMode.walking,
      ),
    );

    expect(launched, hasLength(1));
    expect(launched.single.scheme, 'geo');
    expect(launched.single.queryParameters['q'], contains('西湖风景区'));
  });

  testWidgets('AnswerUiOpenPlaceAction dispatches keyword search without coords',
      (tester) async {
    final launched = <Uri>[];
    final launcher = HostActionLauncher(
      platformOverride: TargetPlatform.iOS,
      isWebOverride: false,
      canLaunchUrl: (uri) async => uri.host == 'maps.apple.com',
      launchUrl: (uri, {mode = url_launcher.LaunchMode.platformDefault}) async {
        launched.add(uri);
        return true;
      },
    );
    final port = HostAnswerUiActionPort(actionLauncher: launcher);

    await pumpTrigger(
      tester,
      port: port,
      action: const AnswerUiOpenPlaceAction(
        name: '灵隐寺',
        address: '杭州市西湖区法云弄1号',
      ),
    );

    expect(launched, hasLength(1));
    expect(launched.single.host, 'maps.apple.com');
    expect(launched.single.queryParameters['q'], contains('灵隐寺'));
  });

  testWidgets('AnswerUiHostExternalAction dispatches tel, mailto, sms',
      (tester) async {
    final launched = <Uri>[];
    final launcher = HostActionLauncher(
      platformOverride: TargetPlatform.android,
      isWebOverride: false,
      canLaunchUrl: (_) async => true,
      launchUrl: (uri, {mode = url_launcher.LaunchMode.platformDefault}) async {
        launched.add(uri);
        return true;
      },
    );
    final port = HostAnswerUiActionPort(actionLauncher: launcher);

    await pumpTrigger(
      tester,
      port: port,
      action: AnswerUiHostExternalAction.sanitized(
        kind: AnswerUiExternalActionKind.tel,
        payload: {'phone': '+86 138-0013-8000'},
      ),
    );
    await pumpTrigger(
      tester,
      port: port,
      action: AnswerUiHostExternalAction.sanitized(
        kind: AnswerUiExternalActionKind.mailto,
        payload: {
          'to': 'team@example.com',
          'subject': '行程同步',
          'body': '明早九点出发',
        },
      ),
    );
    await pumpTrigger(
      tester,
      port: port,
      action: AnswerUiHostExternalAction.sanitized(
        kind: AnswerUiExternalActionKind.sms,
        payload: {'phone': '13800138000', 'body': '已到达门口'},
      ),
    );

    expect(launched.map((u) => u.scheme), ['tel', 'mailto', 'sms']);
  });

  testWidgets('AnswerUiHostExternalAction timer shows feedback when unsupported',
      (tester) async {
    final launcher = HostActionLauncher(
      platformOverride: TargetPlatform.iOS,
      isWebOverride: false,
    );
    final port = HostAnswerUiActionPort(actionLauncher: launcher);

    await pumpTrigger(
      tester,
      port: port,
      action: AnswerUiHostExternalAction.sanitized(
        kind: AnswerUiExternalActionKind.timer,
        payload: {'seconds': 300, 'label': '焖饭'},
      ),
    );

    expect(find.byType(SnackBar), findsOneWidget);
  });

  testWidgets('AnswerUiHostExternalAction timer invokes Android channel',
      (tester) async {
    const channel = MethodChannel('test/host_action_bridge_timer');
    final calls = <MethodCall>[];
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (call) async {
      calls.add(call);
      return {'status': 'launched', 'message': 'intent_launched'};
    });
    addTearDown(() {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, null);
    });

    final launcher = HostActionLauncher(
      platformOverride: TargetPlatform.android,
      isWebOverride: false,
      hostToolsChannel: channel,
    );
    final port = HostAnswerUiActionPort(actionLauncher: launcher);

    await pumpTrigger(
      tester,
      port: port,
      action: AnswerUiHostExternalAction.sanitized(
        kind: AnswerUiExternalActionKind.timer,
        payload: {'seconds': 600, 'label': '炖汤'},
      ),
    );

    expect(calls, hasLength(1));
    expect(calls.single.method, 'launchHostIntent');
    final args = calls.single.arguments as Map;
    expect(args['action'], 'set_timer');
    expect((args['arguments'] as Map)['lengthSeconds'], 600);
    expect((args['arguments'] as Map)['message'], '炖汤');
    expect(find.byType(SnackBar), findsNothing);
  });

  testWidgets('AnswerUiHostExternalAction calendarIcs exports valid event',
      (tester) async {
    final tempDir = Directory.systemTemp.createTempSync('ics_bridge_test_');
    addTearDown(() {
      if (tempDir.existsSync()) {
        tempDir.deleteSync(recursive: true);
      }
    });

    late BuildContext capturedContext;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Builder(
            builder: (context) {
              capturedContext = context;
              return const SizedBox.shrink();
            },
          ),
        ),
      ),
    );
    final content = await tester.runAsync(() async {
      final sharedContent = Completer<String>();
      final launcher = HostActionLauncher(
        platformOverride: TargetPlatform.iOS,
        isWebOverride: false,
        tempDirectoryProvider: () async => tempDir,
        shareIcsFile: ({
          required filePath,
          required fileName,
          subject,
          sharePositionOrigin,
        }) async {
          sharedContent.complete(File(filePath).readAsStringSync());
          return ShareResultStatus.success;
        },
      );
      final port = HostAnswerUiActionPort(actionLauncher: launcher);
      port.handleAction(
        capturedContext,
        AnswerUiHostExternalAction.sanitized(
          kind: AnswerUiExternalActionKind.calendarIcs,
          payload: {
            'title': '西湖晨跑',
            'startAt': '2027-01-02T07:30:00Z',
            'endAt': '2027-01-02T08:30:00Z',
            'location': '断桥残雪',
          },
        ),
      );
      return sharedContent.future.timeout(const Duration(seconds: 3));
    });
    await tester.pump();

    expect(content, contains('BEGIN:VCALENDAR'));
    expect(content, contains('SUMMARY:西湖晨跑'));
    expect(content, contains('LOCATION:断桥残雪'));
    expect(find.byType(SnackBar), findsNothing);
  });
}
