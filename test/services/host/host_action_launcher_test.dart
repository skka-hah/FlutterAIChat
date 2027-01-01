import 'dart:convert';
import 'dart:io';

import 'package:ai_chat/services/host/host_action_launcher.dart';
import 'package:ai_chat/services/location/geo_coord_transform.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:share_plus/share_plus.dart';
import 'package:url_launcher/url_launcher.dart' show LaunchMode;

void main() {
  final messenger =
      TestWidgetsFlutterBinding.ensureInitialized().defaultBinaryMessenger;
  const hostToolsChannel = MethodChannel(HostActionLauncher.hostToolsChannelName);

  tearDown(() {
    messenger.setMockMethodCallHandler(hostToolsChannel, null);
  });

  group('HostActionLauncher map navigation & coordinate transforms', () {
    const shanghaiWgs = GeoCoordinate(
      latitude: 31.230416,
      longitude: 121.473701,
      coordSystem: GeoCoordSystem.wgs84,
    );
    const sanFranciscoWgs = GeoCoordinate(
      latitude: 37.774929,
      longitude: -122.419416,
      coordSystem: GeoCoordSystem.wgs84,
    );

    test('converts WGS-84 to GCJ-02 for AMap and BD-09 for Baidu', () {
      final expectedGcj = shanghaiWgs.convertTo(GeoCoordSystem.gcj02);
      final amapAndroid = HostActionLauncher.buildMapUri(
        provider: ExternalMapProvider.amap,
        platform: TargetPlatform.android,
        isNavigation: true,
        label: '人民广场',
        coordinate: shanghaiWgs,
        mode: MapNavigationMode.walking,
      );
      expect(amapAndroid.scheme, 'androidamap');
      expect(amapAndroid.queryParameters['dlat'], expectedGcj.latitude.toStringAsFixed(6));
      expect(amapAndroid.queryParameters['dlon'], expectedGcj.longitude.toStringAsFixed(6));
      expect(amapAndroid.queryParameters['t'], '2');

      final amapIos = HostActionLauncher.buildMapUri(
        provider: ExternalMapProvider.amap,
        platform: TargetPlatform.iOS,
        isNavigation: true,
        label: '人民广场',
        coordinate: shanghaiWgs,
        mode: MapNavigationMode.transit,
      );
      expect(amapIos.scheme, 'iosamap');
      expect(amapIos.queryParameters['t'], '1');

      final expectedBd = shanghaiWgs.convertTo(GeoCoordSystem.bd09);
      final baidu = HostActionLauncher.buildMapUri(
        provider: ExternalMapProvider.baidu,
        platform: TargetPlatform.android,
        isNavigation: true,
        label: '人民广场',
        coordinate: shanghaiWgs,
        mode: MapNavigationMode.cycling,
      );
      expect(baidu.scheme, 'baidumap');
      expect(baidu.queryParameters['coord_type'], 'bd09ll');
      expect(baidu.queryParameters['mode'], 'riding');
      expect(
        baidu.queryParameters['destination'],
        contains(
          '${expectedBd.latitude.toStringAsFixed(6)},${expectedBd.longitude.toStringAsFixed(6)}',
        ),
      );
    });

    test('adapts Apple Maps, Google Maps, and webFallback by mainland China geofence',
        () {
      final expectedGcj = shanghaiWgs.convertTo(GeoCoordSystem.gcj02);
      final appleMainland = HostActionLauncher.buildMapUri(
        provider: ExternalMapProvider.appleMaps,
        platform: TargetPlatform.iOS,
        isNavigation: true,
        label: '人民广场',
        coordinate: shanghaiWgs,
        mode: MapNavigationMode.walking,
      );
      expect(appleMainland.host, 'maps.apple.com');
      expect(
        appleMainland.queryParameters['daddr'],
        '${expectedGcj.latitude.toStringAsFixed(6)},${expectedGcj.longitude.toStringAsFixed(6)}',
      );
      expect(appleMainland.queryParameters['dirflg'], 'w');

      final appleOverseas = HostActionLauncher.buildMapUri(
        provider: ExternalMapProvider.appleMaps,
        platform: TargetPlatform.iOS,
        isNavigation: true,
        label: 'Golden Gate',
        coordinate: sanFranciscoWgs,
      );
      expect(
        appleOverseas.queryParameters['daddr'],
        '${sanFranciscoWgs.latitude.toStringAsFixed(6)},${sanFranciscoWgs.longitude.toStringAsFixed(6)}',
      );

      final googleOverseasAndroid = HostActionLauncher.buildMapUri(
        provider: ExternalMapProvider.googleMaps,
        platform: TargetPlatform.android,
        isNavigation: true,
        coordinate: sanFranciscoWgs,
        mode: MapNavigationMode.driving,
      );
      expect(googleOverseasAndroid.host, 'www.google.com');
      expect(
        googleOverseasAndroid.queryParameters['destination'],
        '${sanFranciscoWgs.latitude.toStringAsFixed(6)},${sanFranciscoWgs.longitude.toStringAsFixed(6)}',
      );

      final webMainland = HostActionLauncher.buildMapUri(
        provider: ExternalMapProvider.webFallback,
        platform: TargetPlatform.android,
        isNavigation: true,
        label: '人民广场',
        coordinate: shanghaiWgs,
      );
      expect(webMainland.host, 'uri.amap.com');

      final webOverseas = HostActionLauncher.buildMapUri(
        provider: ExternalMapProvider.webFallback,
        platform: TargetPlatform.android,
        isNavigation: true,
        label: 'San Francisco',
        coordinate: sanFranciscoWgs,
      );
      expect(webOverseas.host, 'www.openstreetmap.org');
    });

    test('constructs keyword search URIs when coordinates are omitted', () {
      final amapSearch = HostActionLauncher.buildMapUri(
        provider: ExternalMapProvider.amap,
        platform: TargetPlatform.android,
        isNavigation: false,
        label: '西湖断桥',
        address: '杭州市西湖区',
      );
      expect(amapSearch.scheme, 'androidamap');
      expect(amapSearch.queryParameters['keywords'], '西湖断桥 杭州市西湖区');

      final geoSearch = HostActionLauncher.buildMapUri(
        provider: ExternalMapProvider.systemGeo,
        platform: TargetPlatform.android,
        isNavigation: false,
        label: '虹桥火车站',
      );
      expect(geoSearch.scheme, 'geo');
      expect(geoSearch.path, '0,0');
      expect(geoSearch.queryParameters['q'], '虹桥火车站');
    });

    test('falls back cleanly when preferred native map app is not installed',
        () async {
      final attemptedUris = <Uri>[];
      final launcher = HostActionLauncher(
        platformOverride: TargetPlatform.android,
        isWebOverride: false,
        canLaunchUrl: (uri) async {
          if (uri.scheme == 'androidamap' || uri.scheme == 'geo') {
            return false;
          }
          return true;
        },
        launchUrl: (uri, {mode = LaunchMode.externalApplication}) async {
          attemptedUris.add(uri);
          return uri.scheme == 'https';
        },
      );

      final result = await launcher.openMapNavigation(
        label: '人民广场',
        coordinate: shanghaiWgs,
        preferredProvider: ExternalMapProvider.amap,
      );

      expect(result.status, HostActionStatus.launched);
      expect(result.usedProvider, ExternalMapProvider.webFallback);
      expect(attemptedUris, hasLength(1));
      expect(attemptedUris.single.host, 'uri.amap.com');
    });

    test('rejects invalid coordinates and empty map targets', () async {
      final launcher = HostActionLauncher(
        canLaunchUrl: (_) async => true,
        launchUrl: (_, {mode = LaunchMode.externalApplication}) async => true,
      );

      final badCoord = await launcher.openMapNavigation(
        label: 'Bad',
        coordinate: const GeoCoordinate(latitude: 120, longitude: 10),
      );
      expect(badCoord.status, HostActionStatus.invalidInput);

      final emptyTarget = await launcher.openMapPlace(label: '   ');
      expect(emptyTarget.status, HostActionStatus.invalidInput);
    });
  });

  group('HostActionLauncher communication links', () {
    test('sanitizes and validates phone numbers for tel: and sms:', () async {
      final launched = <Uri>[];
      final launcher = HostActionLauncher(
        canLaunchUrl: (_) async => true,
        launchUrl: (uri, {mode = LaunchMode.externalApplication}) async {
          launched.add(uri);
          return true;
        },
      );

      final dialOk = await launcher.openPhoneDialer('+86 (021) 1234-5678');
      expect(dialOk.status, HostActionStatus.launched);
      expect(launched.last.toString(), 'tel:+8602112345678');

      final dialBad = await launcher.openPhoneDialer('123;evil=1');
      expect(dialBad.status, HostActionStatus.invalidInput);
      final dialTooShort = await launcher.openPhoneDialer('12');
      expect(dialTooShort.status, HostActionStatus.invalidInput);

      final smsOk = await launcher.openSmsComposer(
        phone: '138-0013-8000',
        body: '我已出发 10分钟到',
      );
      expect(smsOk.status, HostActionStatus.launched);
      expect(launched.last.scheme, 'sms');
      expect(launched.last.path, '13800138000');
      expect(launched.last.query, contains('body='));
      expect(launched.last.query, isNot(contains('+')));
    });

    test('validates mailto recipients and encodes subject/body with %20',
        () async {
      final launched = <Uri>[];
      final launcher = HostActionLauncher(
        canLaunchUrl: (_) async => true,
        launchUrl: (uri, {mode = LaunchMode.externalApplication}) async {
          launched.add(uri);
          return true;
        },
      );

      final mailOk = await launcher.openEmailComposer(
        to: 'team@example.com',
        subject: 'Trip Plan\nUpdate',
        body: 'See you tomorrow!',
      );
      expect(mailOk.status, HostActionStatus.launched);
      expect(launched.last.scheme, 'mailto');
      expect(launched.last.path, 'team@example.com');
      expect(launched.last.query, contains('subject=Trip%20Plan%20Update'));
      expect(launched.last.query, contains('body=See%20you%20tomorrow!'));

      final mailInject = await launcher.openEmailComposer(
        to: 'a@b.com\r\nbcc:evil@x.com',
      );
      expect(mailInject.status, HostActionStatus.invalidInput);
    });
  });

  group('HostActionLauncher countdown timer', () {
    test('invokes Android host_tools set_timer with skipUi=false', () async {
      MethodCall? received;
      messenger.setMockMethodCallHandler(hostToolsChannel, (call) async {
        received = call;
        return <String, Object?>{'status': 'launched', 'message': 'intent_launched'};
      });

      final launcher = HostActionLauncher(
        platformOverride: TargetPlatform.android,
        isWebOverride: false,
      );
      final result = await launcher.setCountdownTimer(
        seconds: 300,
        label: '泡茶',
      );

      expect(result.status, HostActionStatus.launched);
      expect(received?.method, 'launchHostIntent');
      expect(received?.arguments, {
        'action': 'set_timer',
        'arguments': {
          'lengthSeconds': 300,
          'message': '泡茶',
          'skipUi': false,
        },
      });
    });

    test('returns unsupported on iOS and rejects invalid durations', () async {
      final iosLauncher = HostActionLauncher(
        platformOverride: TargetPlatform.iOS,
        isWebOverride: false,
      );
      final iosResult = await iosLauncher.setCountdownTimer(seconds: 60);
      expect(iosResult.status, HostActionStatus.unsupported);
      expect(iosResult.errorCode, 'ios_timer_unsupported');

      final badDuration = await iosLauncher.setCountdownTimer(seconds: 0);
      expect(badDuration.status, HostActionStatus.invalidInput);
      final tooLong = await iosLauncher.setCountdownTimer(seconds: 90000);
      expect(tooLong.status, HostActionStatus.invalidInput);
    });
  });

  group('HostActionLauncher RFC 5545 .ics export', () {
    test('builds valid multi-event .ics with escaping, UTC/TZID, and 75-octet folding',
        () {
      final ics = HostActionLauncher.buildIcsContent(
        [
          IcsCalendarEvent(
            title: '产品评审, 阶段;1\\最终版',
            startAt: DateTime.utc(2027, 1, 2, 9, 0),
            endAt: DateTime.utc(2027, 1, 2, 10, 30),
            location: '上海市, 黄浦区; 3楼',
            description: '第一行\n第二行: 很长很长很长很长很长很长很长很长很长很长很长很长很长很长很长的内容用于触发折叠',
          ),
          IcsCalendarEvent(
            title: '西湖徒步',
            startAt: DateTime(2027, 1, 3, 8, 30),
            endAt: DateTime(2027, 1, 3, 12, 0),
            timeZoneId: 'Asia/Shanghai',
          ),
        ],
        now: DateTime.utc(2027, 1, 1, 0, 0),
      );

      expect(ics, contains('BEGIN:VCALENDAR\r\n'));
      expect(ics, contains('END:VCALENDAR\r\n'));
      expect('BEGIN:VEVENT'.allMatches(ics), hasLength(2));
      expect(ics, contains(r'SUMMARY:产品评审\, 阶段\;1\\最终版'));
      expect(ics, contains('DTSTART:20270102T090000Z'));
      expect(ics, contains('DTEND:20270102T103000Z'));
      expect(ics, contains('DTSTART;TZID=Asia/Shanghai:20270103T083000'));
      expect(ics, contains('DTEND;TZID=Asia/Shanghai:20270103T120000'));
      expect(ics, contains(r'第一行\n第二行'));
      // Every physical line in UTF-8 must be <= 75 octets per RFC 5545.
      for (final line in ics.split('\r\n')) {
        expect(utf8.encode(line).length, lessThanOrEqualTo(75));
      }
    });

    test('writes temporary .ics file, shares it, and always cleans up afterwards',
        () async {
      final tempDir = Directory.systemTemp.createTempSync('ics-export-test-');
      addTearDown(() => tempDir.deleteSync(recursive: true));

      String? capturedPath;
      String? capturedContent;
      final launcher = HostActionLauncher(
        platformOverride: TargetPlatform.android,
        isWebOverride: false,
        tempDirectoryProvider: () async => tempDir,
        shareIcsFile: ({
          required filePath,
          required fileName,
          subject,
          sharePositionOrigin,
        }) async {
          capturedPath = filePath;
          final file = File(filePath);
          expect(file.existsSync(), isTrue);
          capturedContent = file.readAsStringSync();
          return ShareResultStatus.success;
        },
      );

      final result = await launcher.shareIcsEvents([
        IcsCalendarEvent(
          title: '杭州行程',
          startAt: DateTime.utc(2027, 1, 2, 1, 0),
        ),
      ]);

      expect(result.status, HostActionStatus.launched);
      expect(capturedPath, isNotNull);
      expect(capturedContent, contains('SUMMARY:杭州行程'));
      // Temp file must be deleted after sharing completes.
      expect(File(capturedPath!).existsSync(), isFalse);

      // Dismissed share returns cancelled and still cleans up temp file.
      String? dismissedPath;
      final cancelLauncher = HostActionLauncher(
        platformOverride: TargetPlatform.android,
        isWebOverride: false,
        tempDirectoryProvider: () async => tempDir,
        shareIcsFile: ({
          required filePath,
          required fileName,
          subject,
          sharePositionOrigin,
        }) async {
          dismissedPath = filePath;
          return ShareResultStatus.dismissed;
        },
      );
      final cancelResult = await cancelLauncher.shareIcsEvents([
        IcsCalendarEvent(
          title: '取消测试',
          startAt: DateTime.utc(2027, 1, 2, 1, 0),
        ),
      ]);
      expect(cancelResult.status, HostActionStatus.cancelled);
      expect(File(dismissedPath!).existsSync(), isFalse);
    });
  });
}
