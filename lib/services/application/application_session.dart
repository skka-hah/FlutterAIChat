import 'dart:convert';
import 'dart:math';

import 'package:flutter/services.dart';

import '../../models/artifact/application_display.dart';
import 'application_store.dart';
import 'capabilities.dart';

/// A single foreground document. The page cannot choose the conversation,
/// persisted instance, native channel, or the policy used to authorize it.
class ApplicationSession {
  ApplicationSession({
    required this.groupId,
    required this.instanceId,
    required Set<String> modules,
    required this.store,
    required this.active,
    required this.blocked,
    required this.confirm,
    required this.perform,
    required this.onStatus,
    this.onError,
    this.onInspectResult,
  }) : modules = ApplicationCapabilities.declared(modules);

  final int groupId;
  final String instanceId;
  final Set<String> modules;
  final ApplicationStore store;
  final bool Function() active;
  final Future<Set<String>> Function() blocked;
  final Future<bool> Function(String method, Map<String, dynamic> args) confirm;
  final Future<Object?> Function(String method, Map<String, dynamic> args)
      perform;
  final void Function(String status) onStatus;
  final void Function(ApplicationRuntimeError error)? onError;
  final void Function(String requestId, Map<String, dynamic> report)?
      onInspectResult;

  /// Per-load secret shared only with the outer host and its reply function.
  final String token = base64Url.encode(_randomBytes());
  static List<int> _randomBytes() {
    final random = Random.secure();
    return List.generate(24, (_) => random.nextInt(256));
  }

  int _lastId = 0;
  int _inFlight = 0;
  bool _deviceBusy = false;
  bool _disposed = false;
  DateTime? _lastTap;
  DateTime? _lastGesture;
  bool get _active => !_disposed && active();

  /// Restrict feedback to a recent user interaction in the native surface.
  void userGesture() {
    if (_active && !_deviceBusy) _lastGesture = DateTime.now();
  }

  void dispose() => _disposed = true;

  /// Reject malformed envelopes before dispatch. Replies contain only JSON
  /// values or stable error codes, never native paths or platform diagnostics.
  Future<Map<String, Object?>?> receive(String raw) async {
    if (_disposed || raw.length > 4500000) return null;
    final Object? envelope;
    try {
      envelope = jsonDecode(raw);
    } on FormatException {
      return null;
    }
    if (envelope is! Map || envelope['session'] != token) return null;
    final request = envelope['request'];
    if (request is! Map<Object?, Object?>) return null;
    final event = request['event'];
    if (event == 'ready' ||
        event == 'error' ||
        event == 'threeReady' ||
        event == 'threeFallback') {
      if (event == 'error') {
        if (raw.length > 2048) return null;
        onError?.call(ApplicationRuntimeError.fromWire(request));
      }
      onStatus(event as String);
      return null;
    }
    if (event == 'inspectResult') {
      if (raw.length > 65536) return null;
      final requestId = request['requestId'];
      final report = request['report'];
      if (requestId is String &&
          requestId.isNotEmpty &&
          report is Map<Object?, Object?>) {
        onInspectResult?.call(requestId, Map<String, dynamic>.from(report));
      }
      return null;
    }
    final id = request['id'];
    final method = request['method'];
    final args = request['args'];
    if (id is! int || id <= _lastId || method is! String || args is! List) {
      return null;
    }
    _lastId = id;
    if (!_active) return {'id': id, 'error': 'unavailable'};
    if (_inFlight >= 16) return {'id': id, 'error': 'busy'};
    _inFlight++;
    try {
      _authorize(method, await blocked());
      final value = await _execute(method, _parse(method, args));
      if (_disposed) return null;
      if (!_active) return {'id': id, 'error': 'unavailable'};
      // A picker or recognition request may outlive its policy grant.
      final denied = await blocked();
      if (_disposed) return null;
      _authorize(method, denied);
      return {'id': id, 'result': value};
    } on PlatformException catch (error) {
      const known = {
        'invalid_argument',
        'unavailable',
        'busy',
        'not_found',
        'denied',
        'quota_exceeded'
      };
      return {
        'id': id,
        'error': known.contains(error.code) ? error.code : 'failed'
      };
    } catch (_) {
      return {'id': id, 'error': 'failed'};
    } finally {
      _inFlight--;
    }
  }

  void _authorize(String method, Set<String> denied) {
    final enabled = ApplicationCapabilities.enabled(modules, denied);
    if (!_active ||
        !ApplicationCapabilities.methods(enabled).contains(method)) {
      throw PlatformException(code: 'denied');
    }
  }

  static Map<String, dynamic> _parse(String method, List<dynamic> args) {
    switch ((method, args)) {
      case ('storage.get' || 'storage.remove', [final String key]):
        return {'key': key};
      case ('storage.set', [final String key, final value]):
        return {'key': key, 'value': value};
      case ('ocr.read', [final String image]) when image.length < 128:
        return {'image': image};
      case (
          'photo.capture' ||
              'photo.pick' ||
              'haptics.tap' ||
              'haptics.selection' ||
              'scan.code',
          []
        ):
        return {};
      case ('haptics.impact', []):
        return {'style': 'light'};
      case ('haptics.impact', [final String style])
          when const ['light', 'medium', 'heavy'].contains(style):
        return {'style': style};
      case ('haptics.notification', [final String type])
          when const ['success', 'warning', 'error'].contains(type):
        return {'type': type};
      case ('scan.code', [final Map options]) when options.isEmpty:
        return {};
      case ('scan.code', [final Map options])
          when options.length == 1 &&
              const ['gallery', 'camera'].contains(options['source']):
        return {'source': options['source']};
      case ('chat.attach', [final Map body]) when body.length == 1:
        return _text(body['text']);
      case ('clipboard.writeText' || 'share.text', [final String text]):
        return _text(text);
      default:
        throw PlatformException(code: 'invalid_argument');
    }
  }

  static Map<String, dynamic> _text(Object? text) {
    if (text is! String || !ApplicationCapabilities.isValidText(text)) {
      throw PlatformException(code: 'invalid_argument');
    }
    return {'text': text};
  }

  Future<Object?> _execute(String method, Map<String, dynamic> args) async {
    if (method.startsWith('storage.')) {
      return store.invoke(groupId, instanceId, method, args,
          active: () => _active);
    }
    // Feedback can accompany the same tap as a picker or confirmation.
    // It neither claims the device prompt slot nor consumes the gesture.
    if (method.startsWith('haptics.')) {
      final now = DateTime.now();
      final cooldownMs =
          (method == 'haptics.impact' || method == 'haptics.selection')
              ? 80
              : 250;
      if (_deviceBusy ||
          _lastGesture == null ||
          now.difference(_lastGesture!) > const Duration(seconds: 5) ||
          (_lastTap != null &&
              now.difference(_lastTap!).inMilliseconds < cooldownMs)) {
        return null;
      }
      _lastTap = now;
      return perform(method, args);
    }
    if (_deviceBusy) throw PlatformException(code: 'busy');
    _deviceBusy = true;
    try {
      if (method != 'ocr.read') {
        // A page load or timer cannot open a phone prompt. OCR only consumes
        // opaque references already selected in this session.
        final gesture = _lastGesture;
        _lastGesture = null;
        if (gesture == null ||
            DateTime.now().difference(gesture) > const Duration(seconds: 5)) {
          throw PlatformException(code: 'denied');
        }
        if (!await confirm(method, args)) return null;
        _authorize(method, await blocked());
      }
      return await perform(method, args);
    } finally {
      _deviceBusy = false;
    }
  }
}
