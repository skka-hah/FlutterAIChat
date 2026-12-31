import 'dart:async';
import 'dart:io';

import 'package:ai_chat/services/application/device_actions.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image_picker/image_picker.dart';

void main() {
  final messenger =
      TestWidgetsFlutterBinding.ensureInitialized().defaultBinaryMessenger;
  const vision = MethodChannel('ai_chat/application_vision');
  const share = MethodChannel('dev.fluttercommunity.plus/share');
  final bytes = Uint8List.fromList([1, 2, 3]);
  late _Picker picker;
  late DeviceActions device;

  Matcher failure(String code) => throwsA(isA<PlatformException>()
      .having((e) => e.code, 'code', code)
      .having((e) => e.message, 'message', isNull)
      .having((e) => e.details, 'details', isNull));

  setUp(() {
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    picker = _Picker()..pick = () async => XFile.fromData(bytes);
    device = DeviceActions(picker: picker);
  });

  tearDown(() {
    device.dispose();
    for (final channel in [vision, share, SystemChannels.platform]) {
      messenger.setMockMethodCallHandler(channel, null);
    }
    debugDefaultTargetPlatformOverride = null;
  });

  test('OCR only accepts IDs from this application and passes bytes locally',
      () async {
    final temp = await Directory.systemTemp.createTemp();
    addTearDown(() => temp.delete(recursive: true));
    final file = await File('${temp.path}/private.jpg').writeAsBytes(bytes);
    picker.pick = () async => XFile(file.path);
    final id = await device.invoke('photo.capture', {});
    expect(id, isA<String>());
    expect(id, isNot(contains('private.jpg')));
    expect(await file.exists(), isFalse);
    expect(picker.sources, [ImageSource.camera]);

    final other = DeviceActions(picker: picker);
    addTearDown(other.dispose);
    await expectLater(
        other.invoke('ocr.read', {'image': id}), failure('invalid_argument'));
    await expectLater(device.invoke('ocr.read', {'image': file.path}),
        failure('invalid_argument'));
    messenger.setMockMethodCallHandler(vision, (call) async {
      expect(call.method, 'ocr.read');
      expect(call.arguments, bytes);
      return ['第一行', 'Line 2'];
    });
    expect(await device.invoke('ocr.read', {'image': id}), {
      'text': '第一行\nLine 2',
      'lines': ['第一行', 'Line 2'],
    });
  });

  test('limits both the number of IDs and total retained bytes', () async {
    final first = await device.invoke('photo.pick', {});
    for (var i = 0; i < 4; i++) {
      expect(await device.invoke('photo.pick', {}), isNot(first));
    }
    await expectLater(device.invoke('ocr.read', {'image': first}),
        failure('invalid_argument'));
    picker.pick = () async => XFile.fromData(Uint8List(9 * 1024 * 1024));
    final large = await device.invoke('photo.pick', {});
    await device.invoke('photo.pick', {});
    await expectLater(device.invoke('ocr.read', {'image': large}),
        failure('invalid_argument'));
    picker.pick = () async => XFile.fromData(Uint8List(16 * 1024 * 1024 + 1));
    await expectLater(device.invoke('photo.pick', {}), failure('failed'));
  });

  test('scan picks one image, returns plain data and never launches a URL',
      () async {
    messenger.setMockMethodCallHandler(vision, (call) async {
      expect(call.method, 'scan.code');
      expect(call.arguments, bytes);
      return {
        'value': 'https://example.org',
        'format': 'qr',
        'private': 'ignored'
      };
    });
    for (final args in [
      <String, dynamic>{},
      {'source': 'gallery'}
    ]) {
      expect(await device.invoke('scan.code', args),
          {'value': 'https://example.org', 'format': 'qr'});
    }
    await expectLater(device.invoke('scan.code', {'source': 'path'}),
        failure('invalid_argument'));
    expect(picker.sources, [ImageSource.camera, ImageSource.gallery]);
  });

  test('distinguishes cancellation, denial, missing hardware and no match',
      () async {
    picker.pick = () async => null;
    expect(await device.invoke('photo.pick', {}), isNull);
    expect(await device.invoke('scan.code', {}), isNull);
    for (final (native, exposed) in [
      ('photo_access_restricted', 'denied'),
      ('camera_access_denied', 'denied'),
      ('no_available_camera', 'unavailable'),
      ('create_error', 'failed'),
    ]) {
      picker.pick = () async => throw PlatformException(
          code: native,
          message: 'private.jpg',
          details: {'location': 'private'});
      await expectLater(device.invoke('photo.capture', {}), failure(exposed));
    }
    picker.pick = () async => XFile.fromData(bytes);
    messenger.setMockMethodCallHandler(
        vision,
        (_) async =>
            throw PlatformException(code: 'not_found', details: 'redacted'));
    await expectLater(device.invoke('scan.code', {}), failure('not_found'));
  });

  test('pending tap feedback neither blocks nor unlocks a picker', () async {
    final feedback = Completer<Object?>();
    final entered = Completer<void>();
    messenger.setMockMethodCallHandler(SystemChannels.platform, (call) {
      entered.complete();
      return feedback.future;
    });
    final tap = device.invoke('haptics.tap', {});
    await entered.future;
    final selection = Completer<XFile?>();
    picker.pick = () => selection.future;
    final pending = device.invoke('photo.pick', {});
    expect(picker.sources, [ImageSource.gallery]);
    feedback.complete(null);
    await tap;
    await expectLater(device.invoke('photo.capture', {}), failure('busy'));
    selection.complete(null);
    expect(await pending, isNull);
  });

  test('blocks overlapping pickers and ignores a selection after disposal',
      () async {
    final selected = Completer<XFile?>();
    picker.pick = () => selected.future;
    final pending = device.invoke('scan.code', {});
    await expectLater(device.invoke('photo.pick', {}), failure('busy'));
    device.dispose();
    selected.complete(XFile.fromData(bytes));
    expect(await pending, isNull);
    await expectLater(
        device.invoke('photo.capture', {}), failure('unavailable'));
    expect(picker.sources, [ImageSource.camera]);
  });

  test('disposal drops OCR results already in flight', () async {
    final id = await device.invoke('photo.pick', {});
    final started = Completer<void>();
    final reply = Completer<List<String>>();
    messenger.setMockMethodCallHandler(vision, (call) async {
      started.complete();
      return reply.future;
    });
    final pending = device.invoke('ocr.read', {'image': id});
    await started.future;
    device.dispose();
    reply.complete(['private result']);
    expect(await pending, isNull);
  });

  test('copy only writes the original text and waits for the platform reply',
      () async {
    const text = '  line one\n第二行\n';
    final calls = <MethodCall>[];
    final started = Completer<void>();
    final written = Completer<void>();
    messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
      calls.add(call);
      started.complete();
      await written.future;
      return null;
    });
    messenger.setMockMethodCallHandler(share, (call) async {
      calls.add(call);
      return '';
    });
    final copy = device.invoke('clipboard.writeText', {'text': text});
    await started.future;
    await expectLater(
        device.invoke('share.text', {'text': text}), failure('busy'));
    written.complete();
    expect(await copy, isTrue);
    await expectLater(
        device.invoke('clipboard.readText', {}), failure('unavailable'));
    expect(calls.single.method, 'Clipboard.setData');
    expect(calls.single.arguments, {'text': text});
  });

  test('copy fails closed on invalid input or missing and failed native writes',
      () async {
    debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
    const method = 'clipboard.writeText';
    const args = {'text': '原文'};
    var count = 0;
    messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
      count++;
      if (count == 1) throw MissingPluginException();
      throw PlatformException(code: 'native', message: 'private');
    });
    await expectLater(device.invoke(method, {'text': 'x' * 24001}),
        failure('invalid_argument'));
    await expectLater(device.invoke(method, {...args, 'extra': true}),
        failure('invalid_argument'));
    await expectLater(device.invoke(method, args), failure('unavailable'));
    await expectLater(device.invoke(method, args), failure('failed'));
    debugDefaultTargetPlatformOverride = TargetPlatform.linux;
    await expectLater(device.invoke(method, args), failure('unavailable'));
    expect(count, 2);
  });

  test('only shares confirmed text and withholds the selected destination',
      () async {
    debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
    var reply = 'private.destination';
    var count = 0;
    messenger.setMockMethodCallHandler(share, (call) async {
      count++;
      expect(call.method, 'share');
      final args = call.arguments as Map;
      expect(args['text'], '原文');
      expect(args['originWidth'], greaterThan(0));
      expect(args['originHeight'], greaterThan(0));
      expect(args.containsKey('paths'), isFalse);
      return reply;
    });
    const args = {'text': '原文'};
    expect(await device.invoke('share.text', args), 'opened');
    reply = '';
    expect(await device.invoke('share.text', args), isNull);
    await expectLater(device.invoke('share.text', {...args, 'files': []}),
        failure('invalid_argument'));
    reply = 'dev.fluttercommunity.plus/share/unavailable';
    await expectLater(
        device.invoke('share.text', args), failure('unavailable'));
    expect(count, 3);
  });

  test('limits haptics to light impact on supported platforms', () async {
    final calls = <MethodCall>[];
    messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
      calls.add(call);
      return null;
    });
    await device.invoke('haptics.tap', {});
    debugDefaultTargetPlatformOverride = TargetPlatform.linux;
    await expectLater(device.invoke('haptics.tap', {}), failure('unavailable'));
    expect(calls.single.method, 'HapticFeedback.vibrate');
    expect(calls.single.arguments, 'HapticFeedbackType.lightImpact');
  });

  test('dispatches impact, selection and notification haptics with validation',
      () async {
    final calls = <MethodCall>[];
    messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
      calls.add(call);
      return null;
    });

    await device.invoke('haptics.impact', {});
    await device.invoke('haptics.impact', {'style': 'light'});
    await device.invoke('haptics.impact', {'style': 'medium'});
    await device.invoke('haptics.impact', {'style': 'heavy'});
    await device.invoke('haptics.selection', {});
    await device.invoke('haptics.notification', {'type': 'success'});
    await device.invoke('haptics.notification', {'type': 'warning'});
    await device.invoke('haptics.notification', {'type': 'error'});

    expect(
      calls.map((c) => c.arguments).toList(),
      [
        'HapticFeedbackType.lightImpact',
        'HapticFeedbackType.lightImpact',
        'HapticFeedbackType.mediumImpact',
        'HapticFeedbackType.heavyImpact',
        'HapticFeedbackType.selectionClick',
        'HapticFeedbackType.lightImpact',
        'HapticFeedbackType.mediumImpact',
        'HapticFeedbackType.heavyImpact',
      ],
    );

    for (final (method, args) in [
      ('haptics.impact', {'style': 'extreme'}),
      ('haptics.impact', {'style': 'light', 'extra': true}),
      ('haptics.selection', {'extra': true}),
      ('haptics.notification', <String, dynamic>{}),
      ('haptics.notification', {'type': 'info'}),
    ]) {
      await expectLater(
        device.invoke(method, args),
        failure('invalid_argument'),
        reason: '$method $args',
      );
    }
  });

  test('rich haptics stay non-exclusive during an active picker', () async {
    final selection = Completer<XFile?>();
    picker.pick = () => selection.future;
    final calls = <MethodCall>[];
    messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
      calls.add(call);
      return null;
    });

    final pending = device.invoke('photo.pick', {});
    await device.invoke('haptics.impact', {'style': 'medium'});
    await device.invoke('haptics.selection', {});
    await device.invoke('haptics.notification', {'type': 'success'});
    expect(calls, hasLength(3));
    await expectLater(device.invoke('photo.capture', {}), failure('busy'));
    selection.complete(null);
    expect(await pending, isNull);
  });
}

class _Picker extends ImagePicker {
  final sources = <ImageSource>[];
  late Future<XFile?> Function() pick;

  @override
  Future<XFile?> pickImage({
    required ImageSource source,
    double? maxWidth,
    double? maxHeight,
    int? imageQuality,
    CameraDevice preferredCameraDevice = CameraDevice.rear,
    bool requestFullMetadata = true,
  }) {
    expect(requestFullMetadata, isFalse);
    sources.add(source);
    return pick();
  }
}
