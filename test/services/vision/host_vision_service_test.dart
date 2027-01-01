import 'dart:async';

import 'package:ai_chat/services/vision/host_vision_service.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  final messenger =
      TestWidgetsFlutterBinding.ensureInitialized().defaultBinaryMessenger;
  const channel = HostVisionService.defaultChannel;
  final sampleBytes = Uint8List.fromList([0xFF, 0xD8, 0xFF, 0xE0]);

  Matcher visionError(HostVisionErrorCode code) =>
      throwsA(isA<HostVisionException>()
          .having((e) => e.code, 'code', code)
          .having((e) => e.message, 'message', isNull));

  setUp(() {
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
  });

  tearDown(() {
    messenger.setMockMethodCallHandler(channel, null);
    debugDefaultTargetPlatformOverride = null;
  });

  group('HostVisionService', () {
    test('detects platform support and rejects unsupported platforms early',
        () async {
      var nativeInvoked = false;
      messenger.setMockMethodCallHandler(channel, (_) async {
        nativeInvoked = true;
        return ['ignored'];
      });

      final service = HostVisionService();

      debugDefaultTargetPlatformOverride = TargetPlatform.android;
      expect(HostVisionService.platformSupported, isTrue);
      expect(service.isSupported, isTrue);

      debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
      expect(HostVisionService.platformSupported, isTrue);
      expect(service.isSupported, isTrue);

      for (final platform in [
        TargetPlatform.macOS,
        TargetPlatform.linux,
        TargetPlatform.windows,
      ]) {
        debugDefaultTargetPlatformOverride = platform;
        expect(HostVisionService.platformSupported, isFalse);
        expect(service.isSupported, isFalse);
        await expectLater(
          service.recognizeText(sampleBytes),
          visionError(HostVisionErrorCode.unavailable),
        );
        await expectLater(
          service.scanCode(sampleBytes),
          visionError(HostVisionErrorCode.unavailable),
        );
      }

      expect(nativeInvoked, isFalse);
    });

    test('enforces non-empty and 16 MiB payload bounds before channel call',
        () async {
      final calls = <MethodCall>[];
      messenger.setMockMethodCallHandler(channel, (call) async {
        calls.add(call);
        return ['ok'];
      });

      final service = HostVisionService();
      await expectLater(
        service.recognizeText(Uint8List(0)),
        visionError(HostVisionErrorCode.invalidArgument),
      );
      await expectLater(
        service.scanCode(Uint8List(0)),
        visionError(HostVisionErrorCode.invalidArgument),
      );
      await expectLater(
        service.recognizeText(Uint8List(HostVisionService.maxImageBytes + 1)),
        visionError(HostVisionErrorCode.tooLarge),
      );
      await expectLater(
        service.scanCode(Uint8List(HostVisionService.maxImageBytes + 1)),
        visionError(HostVisionErrorCode.tooLarge),
      );
      expect(calls, isEmpty);

      final exactLimit = Uint8List(HostVisionService.maxImageBytes);
      final result = await service.recognizeText(exactLimit);
      expect(result.text, 'ok');
      expect(result.lines, ['ok']);
      expect(calls, hasLength(1));
      expect(calls.single.method, 'ocr.read');
      expect(calls.single.arguments, isA<Uint8List>());
    });

    test('recognizeText normalizes lines, empty responses, and native errors',
        () async {
      final service = HostVisionService();

      messenger.setMockMethodCallHandler(channel, (call) async {
        expect(call.method, 'ocr.read');
        expect(call.arguments, sampleBytes);
        return ['第一行', '', 'Second line'];
      });
      final ocr = await service.recognizeText(sampleBytes);
      expect(ocr.lines, ['第一行', 'Second line']);
      expect(ocr.text, '第一行\nSecond line');

      messenger.setMockMethodCallHandler(channel, (_) async => <String>['']);
      await expectLater(
        service.recognizeText(sampleBytes),
        visionError(HostVisionErrorCode.notFound),
      );

      messenger.setMockMethodCallHandler(channel, (_) async => null);
      await expectLater(
        service.recognizeText(sampleBytes),
        visionError(HostVisionErrorCode.notFound),
      );

      messenger.setMockMethodCallHandler(channel, (_) async => 'malformed');
      await expectLater(
        service.recognizeText(sampleBytes),
        visionError(HostVisionErrorCode.failed),
      );

      messenger.setMockMethodCallHandler(channel, (_) async => [123]);
      await expectLater(
        service.recognizeText(sampleBytes),
        visionError(HostVisionErrorCode.failed),
      );
    });

    test('scanCode extracts only value and format and rejects malformed replies',
        () async {
      final service = HostVisionService();

      messenger.setMockMethodCallHandler(channel, (call) async {
        expect(call.method, 'scan.code');
        expect(call.arguments, sampleBytes);
        return {
          'value': 'https://example.org/ticket/42',
          'format': 'qr',
          'hostPath': '/private/path/ignored.jpg',
        };
      });
      final code = await service.scanCode(sampleBytes);
      expect(code.value, 'https://example.org/ticket/42');
      expect(code.format, 'qr');

      for (final badReply in [
        null,
        'not-a-map',
        {'value': '', 'format': 'qr'},
        {'value': 'abc', 'format': ''},
        {'value': 'abc'},
      ]) {
        messenger.setMockMethodCallHandler(channel, (_) async => badReply);
        await expectLater(
          service.scanCode(sampleBytes),
          visionError(HostVisionErrorCode.failed),
        );
      }
    });

    test('normalizes platform and missing plugin errors without leaking details',
        () async {
      final service = HostVisionService();

      messenger.setMockMethodCallHandler(channel, null);
      await expectLater(
        service.recognizeText(sampleBytes),
        visionError(HostVisionErrorCode.unavailable),
      );

      for (final (nativeCode, expected) in [
        ('invalid_argument', HostVisionErrorCode.invalidArgument),
        ('too_large', HostVisionErrorCode.tooLarge),
        ('not_found', HostVisionErrorCode.notFound),
        ('unavailable', HostVisionErrorCode.unavailable),
        ('busy', HostVisionErrorCode.busy),
        ('unexpected_native_code', HostVisionErrorCode.failed),
      ]) {
        messenger.setMockMethodCallHandler(channel, (_) async {
          throw PlatformException(
            code: nativeCode,
            message: '/private/host/file.png',
            details: {'secret': 'token'},
          );
        });
        await expectLater(
          service.scanCode(sampleBytes),
          visionError(expected),
        );
      }
    });

    test('serializes concurrent calls in FIFO order and recovers after errors',
        () async {
      final firstEntered = Completer<void>();
      final firstRelease = Completer<Object?>();
      final secondEntered = Completer<void>();
      final secondRelease = Completer<Object?>();
      final thirdEntered = Completer<void>();
      final thirdRelease = Completer<Object?>();
      final order = <String>[];
      var callIndex = 0;

      messenger.setMockMethodCallHandler(channel, (call) {
        callIndex++;
        order.add('start:$callIndex:${call.method}');
        if (callIndex == 1) {
          firstEntered.complete();
          return firstRelease.future;
        }
        if (callIndex == 2) {
          secondEntered.complete();
          return secondRelease.future;
        }
        thirdEntered.complete();
        return thirdRelease.future;
      });

      final service = HostVisionService();
      final f1 = service.recognizeText(sampleBytes);
      final f2 = service.scanCode(sampleBytes);
      final f3 = service.recognizeText(sampleBytes);

      await firstEntered.future;
      expect(secondEntered.isCompleted, isFalse);
      expect(thirdEntered.isCompleted, isFalse);
      expect(order, ['start:1:ocr.read']);

      firstRelease.completeError(PlatformException(code: 'not_found'));
      await expectLater(f1, visionError(HostVisionErrorCode.notFound));

      await secondEntered.future;
      expect(thirdEntered.isCompleted, isFalse);
      expect(order, ['start:1:ocr.read', 'start:2:scan.code']);

      secondRelease.complete({'value': 'ABC-123', 'format': 'code128'});
      final code = await f2;
      expect(code.value, 'ABC-123');
      expect(code.format, 'code128');

      await thirdEntered.future;
      thirdRelease.complete(['Third done']);
      final ocr = await f3;
      expect(ocr.text, 'Third done');
      expect(order, [
        'start:1:ocr.read',
        'start:2:scan.code',
        'start:3:ocr.read',
      ]);
    });

    test('rejects overlapping calls with busy when serialization is disabled',
        () async {
      final entered = Completer<void>();
      final release = Completer<Object?>();
      messenger.setMockMethodCallHandler(channel, (_) {
        entered.complete();
        return release.future;
      });

      final service = HostVisionService(serializeRequests: false);
      final pending = service.recognizeText(sampleBytes);
      await entered.future;

      await expectLater(
        service.scanCode(sampleBytes),
        visionError(HostVisionErrorCode.busy),
      );

      release.complete(['done']);
      expect((await pending).text, 'done');
    });
  });
}
