import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:ui';

import 'package:flutter/services.dart';
import 'package:image_picker/image_picker.dart';
import 'package:path/path.dart' as p;
import 'package:share_plus/share_plus.dart';

import '../vision/host_vision_service.dart';
import 'capabilities.dart';

/// Device operations for one open application, after the host has authorized
/// each request. Photo IDs only resolve inside this instance.
class DeviceActions {
  DeviceActions({
    ImagePicker? picker,
    HostVisionService? visionService,
  })  : _picker = picker ?? ImagePicker(),
        _visionService = visionService ?? HostVisionService();

  // Clipboard.setData uses an optional platform channel that silently ignores
  // missing methods. Require a native acknowledgement without reading back.
  static final _clipboard = MethodChannel(
      SystemChannels.platform.name, SystemChannels.platform.codec);
  static const _maxBytes = HostVisionService.maxImageBytes;
  final ImagePicker _picker;
  final HostVisionService _visionService;
  final _random = Random.secure();
  final _images = <String, Uint8List>{};
  bool _disposed = false;
  bool _busy = false;

  /// Returns null on cancellation. Plugin messages and file paths stay native.
  Future<Object?> invoke(String method, Map<String, dynamic> args) async {
    if (_disposed || !ApplicationCapabilities.platformSupported) {
      throw PlatformException(code: 'unavailable');
    }
    // The platform can acknowledge a tap while a picker is opening. A late
    // feedback reply must never release another operation's exclusive slot.
    final exclusive = !method.startsWith('haptics.');
    if (exclusive && _busy) throw PlatformException(code: 'busy');
    if (exclusive) _busy = true;
    try {
      final result = await _perform(method, args);
      return _disposed ? null : result;
    } on HostVisionException catch (error) {
      final code = switch (error.code) {
        HostVisionErrorCode.invalidArgument ||
        HostVisionErrorCode.tooLarge =>
          'invalid_argument',
        HostVisionErrorCode.notFound => 'not_found',
        HostVisionErrorCode.unavailable => 'unavailable',
        HostVisionErrorCode.busy => 'busy',
        HostVisionErrorCode.failed => 'failed',
      };
      throw PlatformException(code: code);
    } on MissingPluginException {
      throw PlatformException(code: 'unavailable');
    } on PlatformException catch (error) {
      final code = switch (error.code) {
        'camera_access_denied' ||
        'camera_access_restricted' ||
        'photo_access_denied' ||
        'photo_access_restricted' ||
        'denied' =>
          'denied',
        'invalid_source' ||
        'no_available_camera' ||
        'unavailable' =>
          'unavailable',
        'already_active' || 'multiple_request' || 'busy' => 'busy',
        'invalid_argument' || 'not_found' => error.code,
        _ => 'failed',
      };
      throw PlatformException(code: code);
    } on Exception {
      throw PlatformException(code: 'failed');
    } finally {
      if (exclusive) _busy = false;
    }
  }

  Future<Object?> _perform(String method, Map<String, dynamic> args) async {
    switch (method) {
      case 'photo.capture':
      case 'photo.pick':
        if (args.isNotEmpty) throw PlatformException(code: 'invalid_argument');
        final image = await _pick(method == 'photo.capture'
            ? ImageSource.camera
            : ImageSource.gallery);
        if (image == null || _disposed) return null;
        var total = image.length;
        for (final bytes in _images.values) {
          total += bytes.length;
        }
        while (_images.length >= 4 || total > _maxBytes) {
          total -= _images.remove(_images.keys.first)!.length;
        }
        final id =
            base64Url.encode(List.generate(18, (_) => _random.nextInt(256)));
        _images[id] = image;
        return id;
      case 'ocr.read':
        final image = _images[args['image']];
        if (args.length != 1 || image == null) {
          throw PlatformException(code: 'invalid_argument');
        }
        final ocrResult = await _visionService.recognizeText(image);
        return {'text': ocrResult.text, 'lines': ocrResult.lines};
      case 'scan.code':
        final source = switch (args['source']) {
          null when args.isEmpty => ImageSource.camera,
          'camera' when args.length == 1 => ImageSource.camera,
          'gallery' when args.length == 1 => ImageSource.gallery,
          _ => throw PlatformException(code: 'invalid_argument'),
        };
        final image = await _pick(source);
        if (image == null || _disposed) return null;
        final code = await _visionService.scanCode(image);
        return {'value': code.value, 'format': code.format};
      case 'haptics.tap':
        if (args.isNotEmpty) throw PlatformException(code: 'invalid_argument');
        await HapticFeedback.lightImpact();
        return null;
      case 'haptics.impact':
        final style = args['style'];
        if (args.isEmpty || (args.length == 1 && style == 'light')) {
          await HapticFeedback.lightImpact();
        } else if (args.length == 1 && style == 'medium') {
          await HapticFeedback.mediumImpact();
        } else if (args.length == 1 && style == 'heavy') {
          await HapticFeedback.heavyImpact();
        } else {
          throw PlatformException(code: 'invalid_argument');
        }
        return null;
      case 'haptics.selection':
        if (args.isNotEmpty) throw PlatformException(code: 'invalid_argument');
        await HapticFeedback.selectionClick();
        return null;
      case 'haptics.notification':
        final type = args['type'];
        if (args.length != 1) {
          throw PlatformException(code: 'invalid_argument');
        }
        switch (type) {
          case 'success':
            await HapticFeedback.lightImpact();
          case 'warning':
            await HapticFeedback.mediumImpact();
          case 'error':
            await HapticFeedback.heavyImpact();
          default:
            throw PlatformException(code: 'invalid_argument');
        }
        return null;
      case 'clipboard.writeText':
      case 'share.text':
        final text = args['text'];
        if (args.length != 1 ||
            text is! String ||
            !ApplicationCapabilities.isValidText(text)) {
          throw PlatformException(code: 'invalid_argument');
        }
        if (method == 'clipboard.writeText') {
          await _clipboard
              .invokeMethod<void>('Clipboard.setData', {'text': text});
          return true;
        }
        // iPad needs an anchor inside the presenting view.
        final view = PlatformDispatcher.instance.implicitView;
        final size = view == null
            ? const Size(2, 2)
            : view.physicalSize / view.devicePixelRatio;
        final result = await SharePlus.instance.share(ShareParams(
          text: text,
          sharePositionOrigin: Rect.fromCenter(
              center: size.center(Offset.zero), width: 1, height: 1),
        ));
        return switch (result.status) {
          ShareResultStatus.success => 'opened',
          ShareResultStatus.dismissed => null,
          ShareResultStatus.unavailable =>
            throw PlatformException(code: 'unavailable'),
        };
      default:
        throw PlatformException(code: 'unavailable');
    }
  }

  Future<Uint8List?> _pick(ImageSource source) async {
    // Keep the original encoded bytes. The native decoder downsamples before
    // allocating pixels, avoiding a second resized copy in the picker cache.
    final file =
        await _picker.pickImage(source: source, requestFullMetadata: false);
    if (file == null) return null;
    try {
      if (_disposed) return null;
      final length = await file.length();
      if (length < 1 || length > _maxBytes) {
        throw PlatformException(code: 'failed');
      }
      final bytes = await file.readAsBytes();
      if (bytes.length != length) throw PlatformException(code: 'failed');
      return bytes;
    } finally {
      // Mobile image_picker creates a private temporary copy for each pick.
      // Never delete a path outside the OS temporary directory.
      if (p.isWithin(Directory.systemTemp.path, file.path)) {
        try {
          await File(file.path).delete();
        } on FileSystemException {
          // The OS may already have evicted the cache entry.
        }
      }
    }
  }

  /// Forget all images and discard outstanding picker or recognition replies.
  void dispose() {
    _disposed = true;
    _images.clear();
  }
}
