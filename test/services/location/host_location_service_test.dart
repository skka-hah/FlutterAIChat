import 'dart:async';

import 'package:ai_chat/services/location/geo_coord_transform.dart';
import 'package:ai_chat/services/location/host_location_service.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  final messenger =
      TestWidgetsFlutterBinding.ensureInitialized().defaultBinaryMessenger;
  const channel = MethodChannel(HostLocationService.channelName);

  tearDown(() {
    messenger.setMockMethodCallHandler(channel, null);
  });

  group('HostLocationService', () {
    test('reads permission state without prompting and degrades missing plugin',
        () async {
      final service = HostLocationService();
      expect(
        await service.getPermissionState(),
        LocationPermissionState.unsupported,
      );

      messenger.setMockMethodCallHandler(channel, (call) async {
        expect(call.method, HostLocationService.permissionStateMethod);
        return <String, Object?>{'status': 'granted_coarse'};
      });
      expect(
        await service.getPermissionState(),
        LocationPermissionState.grantedCoarse,
      );
    });

    test('truncates coarse coordinates in Dart as a secondary privacy safeguard',
        () async {
      MethodCall? received;
      messenger.setMockMethodCallHandler(channel, (call) async {
        received = call;
        return <String, Object?>{
          'status': 'ok',
          'requestId': 'loc_test_1',
          // Even if native accidentally returned precise coordinates:
          'latitude': 31.239876,
          'longitude': 121.479123,
          'coordSystem': 'wgs84',
          'accuracyMeters': 12.0,
          'effectivePrecision': 'precise',
          'capturedAt': '2027-01-01T02:45:00.000Z',
          'stale': false,
          'adminArea': <String, Object?>{
            'countryCode': 'CN',
            'country': '中国',
            'province': '上海市',
            'city': '上海市',
            'district': '黄浦区',
          },
        };
      });

      final service = HostLocationService(requestIdGenerator: () => 'loc_test_1');
      final outcome = await service.getCurrentLocation(
        precision: LocationPrecision.coarse,
        allowPermissionPrompt: false,
      );

      expect(received?.method, HostLocationService.getCurrentLocationMethod);
      expect(received?.arguments, {
        'requestId': 'loc_test_1',
        'precision': 'coarse',
        'timeoutMillis': 10000,
        'allowPermissionPrompt': false,
        'includeAdminArea': true,
      });
      expect(outcome.isOk, isTrue);
      final snapshot = outcome.snapshot!;
      expect(snapshot.latitude, 31.23);
      expect(snapshot.longitude, 121.47);
      expect(snapshot.coordSystem, GeoCoordSystem.wgs84);
      expect(snapshot.effectivePrecision, LocationPrecision.coarse);
      expect(snapshot.accuracyMeters, greaterThanOrEqualTo(1000.0));
      expect(snapshot.adminArea?.city, '上海市');
      expect(snapshot.adminArea?.district, '黄浦区');
    });

    test('preserves precise coordinates when requested and granted precise',
        () async {
      messenger.setMockMethodCallHandler(channel, (_) async {
        return <String, Object?>{
          'status': 'ok',
          'latitude': 31.230416,
          'longitude': 121.473701,
          'coordSystem': 'wgs84',
          'accuracyMeters': 14.5,
          'effectivePrecision': 'precise',
          'capturedAt': '2027-01-01T02:45:00.000Z',
        };
      });

      final service = HostLocationService();
      final outcome = await service.getCurrentLocation(
        precision: LocationPrecision.precise,
      );

      expect(outcome.isOk, isTrue);
      expect(outcome.snapshot!.latitude, 31.230416);
      expect(outcome.snapshot!.longitude, 121.473701);
      expect(outcome.snapshot!.effectivePrecision, LocationPrecision.precise);
      expect(outcome.snapshot!.accuracyMeters, 14.5);
    });

    test('normalizes all host status codes and PlatformException errors',
        () async {
      final service = HostLocationService();
      final cases = <String, LocationReadStatus>{
        'permission_denied': LocationReadStatus.permissionDenied,
        'permission_permanently_denied':
            LocationReadStatus.permissionPermanentlyDenied,
        'service_disabled': LocationReadStatus.locationServicesDisabled,
        'location_services_disabled':
            LocationReadStatus.locationServicesDisabled,
        'timeout': LocationReadStatus.timeout,
        'cancelled': LocationReadStatus.cancelled,
        'busy': LocationReadStatus.busy,
        'unsupported': LocationReadStatus.unavailable,
        'unavailable': LocationReadStatus.unavailable,
        'unexpected_error': LocationReadStatus.failed,
      };

      for (final entry in cases.entries) {
        messenger.setMockMethodCallHandler(channel, (_) async {
          return <String, Object?>{
            'status': entry.key,
            'message': 'msg_${entry.key}',
          };
        });
        final outcome = await service.getCurrentLocation();
        expect(outcome.status, entry.value, reason: 'wire=${entry.key}');
        expect(outcome.snapshot, isNull);
      }

      // MissingPluginException -> unavailable.
      messenger.setMockMethodCallHandler(channel, null);
      final missing = await service.getCurrentLocation();
      expect(missing.status, LocationReadStatus.unavailable);

      // PlatformException normalization.
      messenger.setMockMethodCallHandler(channel, (_) async {
        throw PlatformException(
          code: 'location_services_disabled',
          message: 'GPS off',
        );
      });
      final platformDisabled = await service.getCurrentLocation();
      expect(
        platformDisabled.status,
        LocationReadStatus.locationServicesDisabled,
      );
    });

    test('cancels native request via cancelTrigger and discards late reply',
        () async {
      final nativeReply = Completer<Map<String, Object?>>();
      final cancelledIds = <String>[];
      messenger.setMockMethodCallHandler(channel, (call) async {
        if (call.method == HostLocationService.getCurrentLocationMethod) {
          return nativeReply.future;
        }
        if (call.method == HostLocationService.cancelLocationRequestMethod) {
          cancelledIds.add((call.arguments as Map)['requestId'] as String);
          return <String, Object?>{'cancelled': true};
        }
        return null;
      });

      final cancel = Completer<void>();
      final service = HostLocationService(requestIdGenerator: () => 'loc_cancel');
      final future = service.getCurrentLocation(cancelTrigger: cancel.future);

      cancel.complete();
      final outcome = await future;
      expect(outcome.status, LocationReadStatus.cancelled);
      expect(cancelledIds, ['loc_cancel']);

      // Late native completion must be silently ignored and not throw.
      nativeReply.complete(<String, Object?>{
        'status': 'ok',
        'latitude': 39.9042,
        'longitude': 116.4074,
      });
      await Future<void>.delayed(Duration.zero);
    });

    test('enforces ownership check before and after native response', () async {
      var ownerActive = false;
      var nativeInvoked = false;
      messenger.setMockMethodCallHandler(channel, (_) async {
        nativeInvoked = true;
        return <String, Object?>{
          'status': 'ok',
          'latitude': 39.9042,
          'longitude': 116.4074,
        };
      });

      final service = HostLocationService();
      final preCancelled = await service.getCurrentLocation(
        isOwnerActive: () => ownerActive,
      );
      expect(preCancelled.status, LocationReadStatus.cancelled);
      expect(nativeInvoked, isFalse);

      // Owner becomes inactive while request is in flight.
      ownerActive = true;
      final gate = Completer<Map<String, Object?>>();
      messenger.setMockMethodCallHandler(channel, (_) => gate.future);
      final inFlight = service.getCurrentLocation(
        isOwnerActive: () => ownerActive,
      );
      ownerActive = false;
      gate.complete(<String, Object?>{
        'status': 'ok',
        'latitude': 39.9042,
        'longitude': 116.4074,
      });
      final postCancelled = await inFlight;
      expect(postCancelled.status, LocationReadStatus.cancelled);
      expect(postCancelled.snapshot, isNull);
    });

    test('guards concurrent interactive requests with busy status', () async {
      final gate = Completer<Map<String, Object?>>();
      messenger.setMockMethodCallHandler(channel, (_) => gate.future);

      final service = HostLocationService();
      final first = service.getCurrentLocation(allowPermissionPrompt: true);
      final second = await service.getCurrentLocation(
        allowPermissionPrompt: true,
      );
      expect(second.status, LocationReadStatus.busy);

      gate.complete(<String, Object?>{
        'status': 'ok',
        'latitude': 31.23,
        'longitude': 121.47,
      });
      final firstOutcome = await first;
      expect(firstOutcome.isOk, isTrue);
    });
  });
}
