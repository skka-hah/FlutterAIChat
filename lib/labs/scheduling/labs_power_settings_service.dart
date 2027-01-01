import 'package:flutter/services.dart';

/// Live Android Labs power & exact-alarm scheduling readiness snapshot.
class LabsPowerSettingsStatus {
  const LabsPowerSettingsStatus({
    required this.supported,
    this.ignoringBatteryOptimizations = false,
    this.canScheduleExactAlarms = false,
    this.useAlarmClock = false,
    this.oemLabel,
  });

  static const unsupported = LabsPowerSettingsStatus(supported: false);

  final bool supported;
  final bool ignoringBatteryOptimizations;
  final bool canScheduleExactAlarms;
  final bool useAlarmClock;
  final String? oemLabel;

  bool get isReady =>
      supported && ignoringBatteryOptimizations && canScheduleExactAlarms;

  factory LabsPowerSettingsStatus.fromMap(Map<Object?, Object?>? map) {
    if (map == null || map['supported'] != true) return unsupported;
    final rawOem = map['oemLabel'];
    return LabsPowerSettingsStatus(
      supported: true,
      ignoringBatteryOptimizations: map['ignoringBatteryOptimizations'] == true,
      canScheduleExactAlarms: map['canScheduleExactAlarms'] == true,
      useAlarmClock: map['useAlarmClock'] == true,
      oemLabel:
          rawOem is String && rawOem.trim().isNotEmpty ? rawOem.trim() : null,
    );
  }
}

/// Labs-only MethodChannel client for exact-alarm & battery whitelist settings.
class LabsPowerSettingsService {
  const LabsPowerSettingsService({
    MethodChannel channel = platformChannel,
  }) : _channel = channel;

  static const platformChannel = MethodChannel('ai_chat/labs_power_settings');

  final MethodChannel _channel;

  Future<LabsPowerSettingsStatus> getStatus() async {
    try {
      final raw =
          await _channel.invokeMapMethod<Object?, Object?>('getStatus');
      return LabsPowerSettingsStatus.fromMap(raw);
    } on MissingPluginException {
      return LabsPowerSettingsStatus.unsupported;
    } on PlatformException {
      return LabsPowerSettingsStatus.unsupported;
    }
  }

  Future<LabsPowerSettingsStatus> setUseAlarmClock(bool enabled) async {
    try {
      final raw = await _channel.invokeMapMethod<Object?, Object?>(
        'setUseAlarmClock',
        {'enabled': enabled},
      );
      return LabsPowerSettingsStatus.fromMap(raw);
    } on MissingPluginException {
      return LabsPowerSettingsStatus.unsupported;
    } on PlatformException {
      return getStatus();
    }
  }

  Future<bool> requestIgnoreBatteryOptimizations() async {
    try {
      return await _channel
              .invokeMethod<bool>('requestIgnoreBatteryOptimizations') ==
          true;
    } on MissingPluginException {
      return false;
    } on PlatformException {
      return false;
    }
  }

  Future<bool> openAutostartSettings() async {
    try {
      return await _channel.invokeMethod<bool>('openAutostartSettings') == true;
    } on MissingPluginException {
      return false;
    } on PlatformException {
      return false;
    }
  }
}
