import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import 'labs_phone_models.dart';

/// Platform bridge contract for the Android Labs Phone Control host.
abstract class LabsPhoneChannel {
  Future<LabsPhoneStatus> getStatus();

  Future<LabsPhoneStatus> setEnabled(bool enabled);

  Future<LabsPhoneStatus> setMode(LabsPhoneMode mode);

  Future<LabsPhoneStatus> setGuidePreferences({
    LabsGuideStyle? guideStyle,
    bool? ttsEnabled,
    bool? autoReturnAfterQuery,
  });

  Future<LabsPhoneStatus> updateSettings({
    LabsGuideStyle? guideStyle,
    bool? ttsEnabled,
    bool? autoReturnAfterQuery,
  });

  Future<List<LabsInstalledApp>> listInstalledApps({String? query});

  Future<bool> clearGuide();

  Future<LabsPhonePolicyUpdateResult> setPolicies(LabsPhonePolicies policies);

  Future<bool> openSettings(LabsPhoneSettingsTarget target);

  Future<LabsPhoneSelfCheckReport> runSelfCheck();

  Future<LabsPhoneToolResponse> executeTool({
    required String tool,
    required Map<String, dynamic> arguments,
    required String sessionId,
    required String runId,
    required String callId,
  });

  Future<bool> endRun({
    required String sessionId,
    required String runId,
    bool cancelled = false,
  });

  Future<bool> stopActiveTask();

  Future<bool> resumeHandoff();

  Future<bool> submitInterjection(String text);

  Stream<Map<String, dynamic>> events();
}

/// MethodChannel / EventChannel implementation for Android Labs.
///
/// Gracefully returns unsupported/disabled responses on non-Android platforms
/// or when the native plugin is unavailable so tests and non-Android builds
/// never crash.
class MethodChannelLabsPhoneChannel implements LabsPhoneChannel {
  MethodChannelLabsPhoneChannel({
    MethodChannel? methodChannel,
    EventChannel? eventChannel,
    bool? isSupportedPlatform,
  })  : _methodChannel =
            methodChannel ?? const MethodChannel(methodChannelName),
        _eventChannel = eventChannel ?? const EventChannel(eventChannelName),
        _isSupportedPlatform = isSupportedPlatform ??
            (!kIsWeb && defaultTargetPlatform == TargetPlatform.android);

  static const String methodChannelName = 'ai_chat/labs_phone_control';
  static const String eventChannelName = 'ai_chat/labs_phone_events';

  final MethodChannel _methodChannel;
  final EventChannel _eventChannel;
  final bool _isSupportedPlatform;

  @override
  Future<LabsPhoneStatus> getStatus() async {
    if (!_isSupportedPlatform) {
      return const LabsPhoneStatus.unsupported();
    }
    try {
      final raw = await _methodChannel.invokeMethod<Object?>('getStatus');
      if (raw is Map<Object?, Object?>) {
        return LabsPhoneStatus.fromMap(raw);
      }
      return const LabsPhoneStatus.unsupported();
    } on MissingPluginException {
      return const LabsPhoneStatus.unsupported();
    } on PlatformException {
      return const LabsPhoneStatus(supported: true, enabled: false);
    }
  }

  @override
  Future<LabsPhoneStatus> setEnabled(bool enabled) async {
    if (!_isSupportedPlatform) {
      return const LabsPhoneStatus.unsupported();
    }
    try {
      final raw = await _methodChannel.invokeMethod<Object?>(
        'setEnabled',
        {'enabled': enabled},
      );
      if (raw is Map<Object?, Object?>) {
        return LabsPhoneStatus.fromMap(raw);
      }
      return const LabsPhoneStatus.unsupported();
    } on MissingPluginException {
      return const LabsPhoneStatus.unsupported();
    }
  }

  @override
  Future<LabsPhoneStatus> setMode(LabsPhoneMode mode) async {
    if (!_isSupportedPlatform) {
      return const LabsPhoneStatus.unsupported();
    }
    try {
      final raw = await _methodChannel.invokeMethod<Object?>(
        'setMode',
        {'mode': mode.toWire()},
      );
      if (raw is Map<Object?, Object?>) {
        return LabsPhoneStatus.fromMap(raw);
      }
      return const LabsPhoneStatus.unsupported();
    } on MissingPluginException {
      return const LabsPhoneStatus.unsupported();
    }
  }

  @override
  Future<LabsPhoneStatus> setGuidePreferences({
    LabsGuideStyle? guideStyle,
    bool? ttsEnabled,
    bool? autoReturnAfterQuery,
  }) async {
    if (!_isSupportedPlatform) {
      return const LabsPhoneStatus.unsupported();
    }
    final payload = <String, Object?>{
      if (guideStyle != null) 'guideStyle': guideStyle.toWire(),
      if (ttsEnabled != null) 'ttsEnabled': ttsEnabled,
      if (autoReturnAfterQuery != null)
        'autoReturnAfterQuery': autoReturnAfterQuery,
    };
    try {
      final raw = await _methodChannel.invokeMethod<Object?>(
        'setGuidePreferences',
        payload,
      );
      if (raw is Map<Object?, Object?>) {
        return LabsPhoneStatus.fromMap(raw);
      }
      return const LabsPhoneStatus.unsupported();
    } on MissingPluginException {
      return const LabsPhoneStatus.unsupported();
    }
  }

  @override
  Future<LabsPhoneStatus> updateSettings({
    LabsGuideStyle? guideStyle,
    bool? ttsEnabled,
    bool? autoReturnAfterQuery,
  }) async {
    if (!_isSupportedPlatform) {
      return const LabsPhoneStatus.unsupported();
    }
    final payload = <String, Object?>{
      if (guideStyle != null) 'guideStyle': guideStyle.toWire(),
      if (ttsEnabled != null) 'ttsEnabled': ttsEnabled,
      if (autoReturnAfterQuery != null)
        'autoReturnAfterQuery': autoReturnAfterQuery,
    };
    try {
      final raw = await _methodChannel.invokeMethod<Object?>(
        'updateSettings',
        payload,
      );
      if (raw is Map<Object?, Object?>) {
        return LabsPhoneStatus.fromMap(raw);
      }
      return const LabsPhoneStatus.unsupported();
    } on MissingPluginException {
      return setGuidePreferences(
        guideStyle: guideStyle,
        ttsEnabled: ttsEnabled,
        autoReturnAfterQuery: autoReturnAfterQuery,
      );
    }
  }

  @override
  Future<List<LabsInstalledApp>> listInstalledApps({String? query}) async {
    if (!_isSupportedPlatform) {
      return const <LabsInstalledApp>[];
    }
    try {
      final raw = await _methodChannel.invokeMethod<Object?>(
        'listInstalledApps',
        {
          if (query != null && query.trim().isNotEmpty) 'query': query.trim(),
        },
      );
      if (raw is List) {
        return raw
            .whereType<Map<Object?, Object?>>()
            .map(LabsInstalledApp.fromMap)
            .where((app) => app.packageName.isNotEmpty)
            .toList(growable: false);
      }
      if (raw is Map<Object?, Object?>) {
        final nested = raw['apps'];
        if (nested is List) {
          return nested
              .whereType<Map<Object?, Object?>>()
              .map(LabsInstalledApp.fromMap)
              .where((app) => app.packageName.isNotEmpty)
              .toList(growable: false);
        }
      }
      return const <LabsInstalledApp>[];
    } on MissingPluginException {
      return const <LabsInstalledApp>[];
    } on PlatformException {
      return const <LabsInstalledApp>[];
    }
  }

  @override
  Future<bool> clearGuide() async {
    if (!_isSupportedPlatform) {
      return false;
    }
    try {
      final result = await _methodChannel.invokeMethod<bool>(
        'clearGuide',
        const <String, Object?>{},
      );
      return result ?? false;
    } on MissingPluginException {
      return false;
    } on PlatformException {
      return false;
    }
  }

  @override
  Future<LabsPhonePolicyUpdateResult> setPolicies(
    LabsPhonePolicies policies,
  ) async {
    if (!_isSupportedPlatform) {
      return const LabsPhonePolicyUpdateResult(
        ok: false,
        error: 'unsupported_platform',
      );
    }
    try {
      final raw = await _methodChannel.invokeMethod<Object?>(
        'setPolicies',
        {'policies': policies.toMap()},
      );
      if (raw is Map<Object?, Object?>) {
        return LabsPhonePolicyUpdateResult.fromMap(raw);
      }
      return const LabsPhonePolicyUpdateResult(
        ok: false,
        error: 'invalid_response',
      );
    } on MissingPluginException {
      return const LabsPhonePolicyUpdateResult(
        ok: false,
        error: 'unsupported_platform',
      );
    } on PlatformException catch (error) {
      return LabsPhonePolicyUpdateResult(
        ok: false,
        error: error.message ?? error.code,
      );
    }
  }

  @override
  Future<bool> openSettings(LabsPhoneSettingsTarget target) async {
    if (!_isSupportedPlatform) {
      return false;
    }
    try {
      final result = await _methodChannel.invokeMethod<bool>(
        'openSettings',
        {'target': target.toWire()},
      );
      return result ?? false;
    } on MissingPluginException {
      return false;
    } on PlatformException {
      return false;
    }
  }

  @override
  Future<LabsPhoneSelfCheckReport> runSelfCheck() async {
    if (!_isSupportedPlatform) {
      return const LabsPhoneSelfCheckReport(
        ok: false,
        checks: <LabsPhoneSelfCheckItem>[],
      );
    }
    try {
      final raw = await _methodChannel.invokeMethod<Object?>(
        'runSelfCheck',
        const <String, Object?>{},
      );
      if (raw is Map<Object?, Object?>) {
        return LabsPhoneSelfCheckReport.fromMap(raw);
      }
      return const LabsPhoneSelfCheckReport(
        ok: false,
        checks: <LabsPhoneSelfCheckItem>[],
      );
    } on MissingPluginException {
      return const LabsPhoneSelfCheckReport(
        ok: false,
        checks: <LabsPhoneSelfCheckItem>[],
      );
    } on PlatformException catch (error) {
      return LabsPhoneSelfCheckReport(
        ok: false,
        checks: [
          LabsPhoneSelfCheckItem(
            id: 'host',
            title: '本机通道',
            passed: false,
            detail: error.message ?? error.code,
          ),
        ],
      );
    }
  }

  @override
  Future<LabsPhoneToolResponse> executeTool({
    required String tool,
    required Map<String, dynamic> arguments,
    required String sessionId,
    required String runId,
    required String callId,
  }) async {
    if (!_isSupportedPlatform) {
      return const LabsPhoneToolResponse(
        ok: false,
        text: 'Phone control is only supported on the Android Labs host.',
        errorCode: 'unsupported_platform',
      );
    }
    try {
      final raw = await _methodChannel.invokeMethod<Object?>(
        'executeTool',
        {
          'tool': tool,
          'arguments': arguments,
          'caller': {
            'sessionId': sessionId,
            'runId': runId,
            'callId': callId,
          },
        },
      );
      if (raw is Map<Object?, Object?>) {
        return LabsPhoneToolResponse.fromMap(raw);
      }
      return const LabsPhoneToolResponse(
        ok: false,
        text: 'Invalid response from Android phone control host.',
        errorCode: 'invalid_host_response',
      );
    } on MissingPluginException {
      return const LabsPhoneToolResponse(
        ok: false,
        text: 'Android phone control host is unavailable.',
        errorCode: 'unsupported_platform',
      );
    } on PlatformException catch (error) {
      return LabsPhoneToolResponse(
        ok: false,
        text: error.message ?? 'Phone control execution failed (${error.code}).',
        errorCode: error.code,
      );
    }
  }

  @override
  Future<bool> endRun({
    required String sessionId,
    required String runId,
    bool cancelled = false,
  }) async {
    if (!_isSupportedPlatform) {
      return false;
    }
    try {
      final result = await _methodChannel.invokeMethod<bool>(
        'endRun',
        {
          'sessionId': sessionId,
          'runId': runId,
          'cancelled': cancelled,
        },
      );
      return result ?? false;
    } on MissingPluginException {
      return false;
    } on PlatformException {
      return false;
    }
  }

  @override
  Future<bool> stopActiveTask() async {
    if (!_isSupportedPlatform) {
      return false;
    }
    try {
      final result = await _methodChannel.invokeMethod<bool>(
        'stopActiveTask',
        const <String, Object?>{},
      );
      return result ?? false;
    } on MissingPluginException {
      return false;
    } on PlatformException {
      return false;
    }
  }

  @override
  Future<bool> resumeHandoff() async {
    if (!_isSupportedPlatform) {
      return false;
    }
    try {
      final result = await _methodChannel.invokeMethod<bool>(
        'resumeHandoff',
        const <String, Object?>{},
      );
      return result ?? false;
    } on MissingPluginException {
      return false;
    } on PlatformException {
      return false;
    }
  }

  @override
  Future<bool> submitInterjection(String text) async {
    if (!_isSupportedPlatform) {
      return false;
    }
    try {
      final result = await _methodChannel.invokeMethod<bool>(
        'submitInterjection',
        {'text': text},
      );
      return result ?? false;
    } on MissingPluginException {
      return false;
    } on PlatformException {
      return false;
    }
  }

  @override
  Stream<Map<String, dynamic>> events() {
    if (!_isSupportedPlatform) {
      return const Stream<Map<String, dynamic>>.empty();
    }
    final controller = StreamController<Map<String, dynamic>>();
    StreamSubscription<dynamic>? subscription;
    controller.onListen = () {
      try {
        subscription = _eventChannel.receiveBroadcastStream().listen(
          (event) {
            if (event is Map<Object?, Object?>) {
              controller.add(normalizeStringKeyMap(event));
            }
          },
          onError: (Object error, StackTrace stackTrace) {
            if (error is MissingPluginException) {
              controller.close();
              return;
            }
            // Keep the stream resilient; callers refresh on lifecycle resume.
          },
          onDone: controller.close,
        );
      } on MissingPluginException {
        controller.close();
      }
    };
    controller.onCancel = () async {
      await subscription?.cancel();
      subscription = null;
    };
    return controller.stream;
  }
}
