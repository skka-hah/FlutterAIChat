import 'package:flutter/foundation.dart';

/// Connection state of the Android AccessibilityService backing Labs phone control.
enum LabsA11yState {
  connected,
  enabledNotConnected,
  disabled;

  static LabsA11yState fromWire(Object? raw) {
    return switch (raw?.toString().trim()) {
      'connected' => LabsA11yState.connected,
      'enabled_not_connected' => LabsA11yState.enabledNotConnected,
      _ => LabsA11yState.disabled,
    };
  }

  String toWire() {
    return switch (this) {
      LabsA11yState.connected => 'connected',
      LabsA11yState.enabledNotConnected => 'enabled_not_connected',
      LabsA11yState.disabled => 'disabled',
    };
  }

  bool get isReady => this == LabsA11yState.connected;
}

/// Collaboration mode for the Android Labs Unified OS Co-Pilot.
enum LabsPhoneMode {
  auto,
  guide,
  guideReadonly;

  static LabsPhoneMode fromWire(Object? raw) {
    return switch (raw?.toString().trim().toLowerCase()) {
      'guide' => LabsPhoneMode.guide,
      'guide_readonly' => LabsPhoneMode.guideReadonly,
      _ => LabsPhoneMode.auto,
    };
  }

  String toWire() {
    return switch (this) {
      LabsPhoneMode.auto => 'auto',
      LabsPhoneMode.guide => 'guide',
      LabsPhoneMode.guideReadonly => 'guide_readonly',
    };
  }

  String get label => switch (this) {
        LabsPhoneMode.auto => '全自动',
        LabsPhoneMode.guide => '操作领航',
        LabsPhoneMode.guideReadonly => '只读领航',
      };

  String get shortLabel => switch (this) {
        LabsPhoneMode.auto => '全自动',
        LabsPhoneMode.guide => '操作领航',
        LabsPhoneMode.guideReadonly => '只读领航',
      };

  String get description => switch (this) {
        LabsPhoneMode.auto => '默认自动执行，高敏页自动切换指引或交由人工',
        LabsPhoneMode.guide => '默认画框领航，随时可一键「帮我点」或切回自动',
        LabsPhoneMode.guideReadonly => '彻底禁用点击与输入注入，纯读屏画框教学',
      };
}

/// Visual presentation style for the on-screen guide annotation canvas.
enum LabsGuideStyle {
  highlight,
  spotlight;

  static LabsGuideStyle fromWire(Object? raw) {
    return switch (raw?.toString().trim().toLowerCase()) {
      'spotlight' => LabsGuideStyle.spotlight,
      _ => LabsGuideStyle.highlight,
    };
  }

  String toWire() {
    return switch (this) {
      LabsGuideStyle.highlight => 'highlight',
      LabsGuideStyle.spotlight => 'spotlight',
    };
  }

  String get label => switch (this) {
        LabsGuideStyle.highlight => '轻量高亮',
        LabsGuideStyle.spotlight => '聚光灯聚焦',
      };

  String get description => switch (this) {
        LabsGuideStyle.highlight => '动态描边与脉冲波纹，不遮挡阅读',
        LabsGuideStyle.spotlight => '半透明压暗与镂空亮区，适合长辈教学',
      };
}

/// System settings destinations exposed by the Android Labs phone host.
enum LabsPhoneSettingsTarget {
  accessibility,
  overlay,
  battery,
  notifications;

  String toWire() {
    return switch (this) {
      LabsPhoneSettingsTarget.accessibility => 'accessibility',
      LabsPhoneSettingsTarget.overlay => 'overlay',
      LabsPhoneSettingsTarget.battery => 'battery',
      LabsPhoneSettingsTarget.notifications => 'notifications',
    };
  }
}

/// Explicit opt-in overrides for Android PhoneCore hard safety boundaries.
///
/// All fields default to `false` and require secondary confirmation to enable.
@immutable
class LabsPhoneUnlocks {
  const LabsPhoneUnlocks({
    this.systemSettings = false,
    this.sensitiveInputs = false,
    this.selfApp = false,
  });

  /// Allows inspecting or operating Android system settings screens.
  final bool systemSettings;

  /// Allows touching password, payment, or OTP/verification input fields.
  final bool sensitiveInputs;

  /// Allows operating FlutterAIChat's own application UI.
  final bool selfApp;

  bool get hasAny => systemSettings || sensitiveInputs || selfApp;

  factory LabsPhoneUnlocks.fromMap(Map<Object?, Object?>? raw) {
    if (raw == null) return const LabsPhoneUnlocks();
    final map = normalizeStringKeyMap(raw);
    return LabsPhoneUnlocks(
      systemSettings: _asBool(
        map['systemPages'] ??
            map['systemSettings'] ??
            map['allowSystemSettings'],
      ),
      sensitiveInputs: _asBool(
        map['secretFields'] ??
            map['sensitiveInputs'] ??
            map['passwordAndOtp'] ??
            map['allowPasswordOrOtp'] ??
            map['allowSensitiveInputs'],
      ),
      selfApp: _asBool(
        map['ownApp'] ?? map['selfApp'] ?? map['allowSelfApp'],
      ),
    );
  }

  Map<String, dynamic> toMap() => {
        'systemPages': systemSettings,
        'secretFields': sensitiveInputs,
        'ownApp': selfApp,
      };

  LabsPhoneUnlocks copyWith({
    bool? systemSettings,
    bool? sensitiveInputs,
    bool? selfApp,
  }) {
    return LabsPhoneUnlocks(
      systemSettings: systemSettings ?? this.systemSettings,
      sensitiveInputs: sensitiveInputs ?? this.sensitiveInputs,
      selfApp: selfApp ?? this.selfApp,
    );
  }

  @override
  bool operator ==(Object other) {
    return other is LabsPhoneUnlocks &&
        other.systemSettings == systemSettings &&
        other.sensitiveInputs == sensitiveInputs &&
        other.selfApp == selfApp;
  }

  @override
  int get hashCode => Object.hash(systemSettings, sensitiveInputs, selfApp);
}

/// User-managed safety policies synchronized with the Android Labs host.
@immutable
class LabsPhonePolicies {
  const LabsPhonePolicies({
    this.autoDismissPopups = true,
    this.sensitivePackages = const <String>[],
    this.blockedPackages = const <String>[],
    this.alwaysAllowedPackages = const <String>[],
    this.unlocks = const LabsPhoneUnlocks(),
  });

  /// Automatically dismiss harmless splash ads / rating prompts during tasks.
  final bool autoDismissPopups;

  /// High-sensitivity apps that require explicit overlay confirmation on every write.
  final List<String> sensitivePackages;

  /// Package denylist completely blocked from screen inspection and actions.
  final List<String> blockedPackages;

  /// Package allowlist managed strictly in settings (never from confirm overlays).
  final List<String> alwaysAllowedPackages;

  /// Hard boundary unlock toggles (all disabled by default).
  final LabsPhoneUnlocks unlocks;

  factory LabsPhonePolicies.fromMap(Map<Object?, Object?>? raw) {
    if (raw == null) return const LabsPhonePolicies();
    final map = normalizeStringKeyMap(raw);
    final rawUnlocks = map['unlocks'];
    return LabsPhonePolicies(
      autoDismissPopups: _asBool(
        map['autoDismissEnabled'] ??
            map['autoDismissPopups'] ??
            map['autoDismissSafePopups'],
        defaultValue: true,
      ),
      sensitivePackages: _asStringList(
        map['confirmEveryWritePackages'] ??
            map['sensitivePackages'] ??
            map['highRiskPackages'],
      ),
      blockedPackages: _asStringList(
        map['denyPackages'] ??
            map['blockedPackages'] ??
            map['denylistPackages'],
      ),
      alwaysAllowedPackages: _asStringList(
        map['alwaysAllowPackages'] ??
            map['alwaysAllowedPackages'] ??
            map['allowlistPackages'],
      ),
      unlocks: rawUnlocks is Map
          ? LabsPhoneUnlocks.fromMap(rawUnlocks)
          : LabsPhoneUnlocks.fromMap(map),
    );
  }

  Map<String, dynamic> toMap() => {
        'autoDismissEnabled': autoDismissPopups,
        'confirmEveryWritePackages':
            List<String>.unmodifiable(sensitivePackages),
        'denyPackages': List<String>.unmodifiable(blockedPackages),
        'alwaysAllowEnabled': alwaysAllowedPackages.isNotEmpty,
        'alwaysAllowPackages': List<String>.unmodifiable(alwaysAllowedPackages),
        'unlocks': unlocks.toMap(),
      };

  LabsPhonePolicies copyWith({
    bool? autoDismissPopups,
    List<String>? sensitivePackages,
    List<String>? blockedPackages,
    List<String>? alwaysAllowedPackages,
    LabsPhoneUnlocks? unlocks,
  }) {
    return LabsPhonePolicies(
      autoDismissPopups: autoDismissPopups ?? this.autoDismissPopups,
      sensitivePackages: sensitivePackages ?? this.sensitivePackages,
      blockedPackages: blockedPackages ?? this.blockedPackages,
      alwaysAllowedPackages:
          alwaysAllowedPackages ?? this.alwaysAllowedPackages,
      unlocks: unlocks ?? this.unlocks,
    );
  }

  @override
  bool operator ==(Object other) {
    return other is LabsPhonePolicies &&
        other.autoDismissPopups == autoDismissPopups &&
        listEquals(other.sensitivePackages, sensitivePackages) &&
        listEquals(other.blockedPackages, blockedPackages) &&
        listEquals(other.alwaysAllowedPackages, alwaysAllowedPackages) &&
        other.unlocks == unlocks;
  }

  @override
  int get hashCode => Object.hash(
        autoDismissPopups,
        Object.hashAll(sensitivePackages),
        Object.hashAll(blockedPackages),
        Object.hashAll(alwaysAllowedPackages),
        unlocks,
      );
}

/// Launchable installed Android app returned by `listInstalledApps`.
@immutable
class LabsInstalledApp {
  const LabsInstalledApp({
    required this.label,
    required this.packageName,
  });

  final String label;
  final String packageName;

  factory LabsInstalledApp.fromMap(Map<Object?, Object?> raw) {
    final map = normalizeStringKeyMap(raw);
    final pkg = (map['packageName'] ?? map['package'] ?? '').toString().trim();
    final rawLabel = (map['label'] ?? map['appName'] ?? '').toString().trim();
    return LabsInstalledApp(
      label: rawLabel.isEmpty ? pkg : rawLabel,
      packageName: pkg,
    );
  }

  @override
  bool operator ==(Object other) {
    return other is LabsInstalledApp &&
        other.label == label &&
        other.packageName == packageName;
  }

  @override
  int get hashCode => Object.hash(label, packageName);
}

/// Live snapshot of the Android Labs OS Agent host state.
@immutable
class LabsPhoneStatus {
  const LabsPhoneStatus({
    this.supported = true,
    this.enabled = false,
    this.a11yState = LabsA11yState.disabled,
    this.overlayGranted = false,
    this.notificationGranted = false,
    this.batteryOptimizationIgnored = false,
    this.sdkInt = 0,
    this.activeTask = false,
    this.paused = false,
    this.interrupted = false,
    this.foregroundPackage,
    this.mode = LabsPhoneMode.auto,
    this.guideStyle = LabsGuideStyle.highlight,
    this.ttsEnabled = false,
    this.autoReturnAfterQuery = false,
    this.policies = const LabsPhonePolicies(),
  });

  const LabsPhoneStatus.unsupported()
      : supported = false,
        enabled = false,
        a11yState = LabsA11yState.disabled,
        overlayGranted = false,
        notificationGranted = false,
        batteryOptimizationIgnored = false,
        sdkInt = 0,
        activeTask = false,
        paused = false,
        interrupted = false,
        foregroundPackage = null,
        mode = LabsPhoneMode.auto,
        guideStyle = LabsGuideStyle.highlight,
        ttsEnabled = false,
        autoReturnAfterQuery = false,
        policies = const LabsPhonePolicies();

  final bool supported;
  final bool enabled;
  final LabsA11yState a11yState;
  final bool overlayGranted;
  final bool notificationGranted;
  final bool batteryOptimizationIgnored;
  final int sdkInt;
  final bool activeTask;
  final bool paused;
  final bool interrupted;
  final String? foregroundPackage;
  final LabsPhoneMode mode;
  final LabsGuideStyle guideStyle;
  final bool ttsEnabled;
  final bool autoReturnAfterQuery;
  final LabsPhonePolicies policies;

  /// Core permissions required to observe screens and present safety overlays.
  bool get isCoreReady =>
      supported && a11yState == LabsA11yState.connected && overlayGranted;

  /// All four recommended checklist items are granted.
  bool get isFullyReady =>
      isCoreReady && notificationGranted && batteryOptimizationIgnored;

  /// Feature is enabled on a supported device, but core permissions are missing.
  bool get needsPermissions => supported && enabled && !isCoreReady;

  int get missingPermissionCount {
    var count = 0;
    if (!a11yState.isReady) count++;
    if (!overlayGranted) count++;
    if (!notificationGranted) count++;
    if (!batteryOptimizationIgnored) count++;
    return count;
  }

  factory LabsPhoneStatus.fromMap(Map<Object?, Object?> raw) {
    final map = normalizeStringKeyMap(raw);
    final rawPolicies = map['policies'];
    final rawForeground = map['foregroundPackage']?.toString().trim();
    return LabsPhoneStatus(
      supported: _asBool(map['supported'], defaultValue: true),
      enabled: _asBool(map['enabled']),
      a11yState: LabsA11yState.fromWire(map['a11yState']),
      overlayGranted: _asBool(map['overlayGranted']),
      notificationGranted: _asBool(map['notificationGranted']),
      batteryOptimizationIgnored: _asBool(map['batteryOptimizationIgnored']),
      sdkInt: _asInt(map['sdkInt']),
      activeTask: _asBool(map['activeTask']),
      paused: _asBool(map['paused']),
      interrupted: _asBool(map['interrupted']),
      foregroundPackage:
          rawForeground == null || rawForeground.isEmpty ? null : rawForeground,
      mode: LabsPhoneMode.fromWire(map['mode']),
      guideStyle: LabsGuideStyle.fromWire(map['guideStyle']),
      ttsEnabled: _asBool(map['ttsEnabled']),
      autoReturnAfterQuery: _asBool(
        map['autoReturnAfterQuery'] ??
            (rawPolicies is Map ? rawPolicies['autoReturnAfterQuery'] : null),
      ),
      policies: rawPolicies is Map
          ? LabsPhonePolicies.fromMap(rawPolicies)
          : const LabsPhonePolicies(),
    );
  }

  LabsPhoneStatus copyWith({
    bool? supported,
    bool? enabled,
    LabsA11yState? a11yState,
    bool? overlayGranted,
    bool? notificationGranted,
    bool? batteryOptimizationIgnored,
    int? sdkInt,
    bool? activeTask,
    bool? paused,
    bool? interrupted,
    String? foregroundPackage,
    bool clearForegroundPackage = false,
    LabsPhoneMode? mode,
    LabsGuideStyle? guideStyle,
    bool? ttsEnabled,
    bool? autoReturnAfterQuery,
    LabsPhonePolicies? policies,
  }) {
    return LabsPhoneStatus(
      supported: supported ?? this.supported,
      enabled: enabled ?? this.enabled,
      a11yState: a11yState ?? this.a11yState,
      overlayGranted: overlayGranted ?? this.overlayGranted,
      notificationGranted: notificationGranted ?? this.notificationGranted,
      batteryOptimizationIgnored:
          batteryOptimizationIgnored ?? this.batteryOptimizationIgnored,
      sdkInt: sdkInt ?? this.sdkInt,
      activeTask: activeTask ?? this.activeTask,
      paused: paused ?? this.paused,
      interrupted: interrupted ?? this.interrupted,
      foregroundPackage: clearForegroundPackage
          ? null
          : (foregroundPackage ?? this.foregroundPackage),
      mode: mode ?? this.mode,
      guideStyle: guideStyle ?? this.guideStyle,
      ttsEnabled: ttsEnabled ?? this.ttsEnabled,
      autoReturnAfterQuery: autoReturnAfterQuery ?? this.autoReturnAfterQuery,
      policies: policies ?? this.policies,
    );
  }

  @override
  bool operator ==(Object other) {
    return other is LabsPhoneStatus &&
        other.supported == supported &&
        other.enabled == enabled &&
        other.a11yState == a11yState &&
        other.overlayGranted == overlayGranted &&
        other.notificationGranted == notificationGranted &&
        other.batteryOptimizationIgnored == batteryOptimizationIgnored &&
        other.sdkInt == sdkInt &&
        other.activeTask == activeTask &&
        other.paused == paused &&
        other.interrupted == interrupted &&
        other.foregroundPackage == foregroundPackage &&
        other.mode == mode &&
        other.guideStyle == guideStyle &&
        other.ttsEnabled == ttsEnabled &&
        other.autoReturnAfterQuery == autoReturnAfterQuery &&
        other.policies == policies;
  }

  @override
  int get hashCode => Object.hash(
        supported,
        enabled,
        a11yState,
        overlayGranted,
        notificationGranted,
        batteryOptimizationIgnored,
        sdkInt,
        activeTask,
        paused,
        interrupted,
        foregroundPackage,
        mode,
        guideStyle,
        ttsEnabled,
        autoReturnAfterQuery,
        policies,
      );
}

/// Result returned by `setPolicies` on the Android Labs host.
@immutable
class LabsPhonePolicyUpdateResult {
  const LabsPhonePolicyUpdateResult({
    required this.ok,
    this.status,
    this.error,
  });

  final bool ok;
  final LabsPhoneStatus? status;
  final String? error;

  factory LabsPhonePolicyUpdateResult.fromMap(Map<Object?, Object?> raw) {
    final map = normalizeStringKeyMap(raw);
    final rawStatus = map['status'];
    final rawError = map['error']?.toString().trim();
    return LabsPhonePolicyUpdateResult(
      ok: _asBool(map['ok']),
      status: rawStatus is Map ? LabsPhoneStatus.fromMap(rawStatus) : null,
      error: rawError == null || rawError.isEmpty ? null : rawError,
    );
  }
}

/// One diagnostic check item from `runSelfCheck`.
@immutable
class LabsPhoneSelfCheckItem {
  const LabsPhoneSelfCheckItem({
    required this.id,
    required this.title,
    required this.passed,
    required this.detail,
  });

  final String id;
  final String title;
  final bool passed;
  final String detail;

  factory LabsPhoneSelfCheckItem.fromMap(Map<Object?, Object?> raw) {
    final map = normalizeStringKeyMap(raw);
    return LabsPhoneSelfCheckItem(
      id: map['id']?.toString().trim() ?? '',
      title: map['title']?.toString().trim() ?? '',
      passed: _asBool(map['passed']),
      detail: map['detail']?.toString().trim() ?? '',
    );
  }

  @override
  bool operator ==(Object other) {
    return other is LabsPhoneSelfCheckItem &&
        other.id == id &&
        other.title == title &&
        other.passed == passed &&
        other.detail == detail;
  }

  @override
  int get hashCode => Object.hash(id, title, passed, detail);
}

/// Aggregated report returned by `runSelfCheck`.
@immutable
class LabsPhoneSelfCheckReport {
  const LabsPhoneSelfCheckReport({
    required this.ok,
    required this.checks,
    this.checkedAt,
  });

  final bool ok;
  final List<LabsPhoneSelfCheckItem> checks;
  final DateTime? checkedAt;

  int get passedCount => checks.where((item) => item.passed).length;

  factory LabsPhoneSelfCheckReport.fromMap(
    Map<Object?, Object?> raw, {
    DateTime? checkedAt,
  }) {
    final map = normalizeStringKeyMap(raw);
    final rawChecks = map['checks'];
    final items = rawChecks is List
        ? rawChecks
            .whereType<Map<Object?, Object?>>()
            .map(LabsPhoneSelfCheckItem.fromMap)
            .toList(growable: false)
        : const <LabsPhoneSelfCheckItem>[];
    return LabsPhoneSelfCheckReport(
      ok: _asBool(map['ok']),
      checks: items,
      checkedAt: checkedAt ?? DateTime.now(),
    );
  }
}

/// Structured response from `executeTool` on the Android Labs host.
@immutable
class LabsPhoneToolResponse {
  const LabsPhoneToolResponse({
    required this.ok,
    required this.text,
    this.data = const <String, dynamic>{},
    this.errorCode,
    this.handoff = false,
    this.screenId,
    this.foregroundPackage,
  });

  final bool ok;
  final String text;
  final Map<String, dynamic> data;
  final String? errorCode;
  final bool handoff;
  final String? screenId;
  final String? foregroundPackage;

  factory LabsPhoneToolResponse.fromMap(Map<Object?, Object?> raw) {
    final map = normalizeStringKeyMap(raw);
    final rawData = map['data'];
    final rawErrorCode = map['errorCode']?.toString().trim();
    final rawScreenId = map['screenId']?.toString().trim();
    final rawForeground = map['foregroundPackage']?.toString().trim();
    return LabsPhoneToolResponse(
      ok: _asBool(map['ok']),
      text: map['text']?.toString() ?? '',
      data: rawData is Map
          ? normalizeStringKeyMap(rawData)
          : const <String, dynamic>{},
      errorCode:
          rawErrorCode == null || rawErrorCode.isEmpty ? null : rawErrorCode,
      handoff: _asBool(map['handoff']),
      screenId: rawScreenId == null || rawScreenId.isEmpty ? null : rawScreenId,
      foregroundPackage:
          rawForeground == null || rawForeground.isEmpty ? null : rawForeground,
    );
  }
}

/// Deeply normalizes platform-channel maps into `Map<String, dynamic>`.
Map<String, dynamic> normalizeStringKeyMap(Map<Object?, Object?> raw) {
  final result = <String, dynamic>{};
  for (final entry in raw.entries) {
    final key = entry.key?.toString();
    if (key == null) continue;
    result[key] = _normalizeValue(entry.value);
  }
  return result;
}

dynamic _normalizeValue(Object? value) {
  if (value is Map<Object?, Object?>) {
    return normalizeStringKeyMap(value);
  }
  if (value is List<Object?>) {
    return value.map(_normalizeValue).toList(growable: false);
  }
  return value;
}

bool _asBool(Object? value, {bool defaultValue = false}) {
  if (value is bool) return value;
  if (value is num) return value != 0;
  if (value is String) {
    final lower = value.trim().toLowerCase();
    if (lower == 'true' || lower == '1') return true;
    if (lower == 'false' || lower == '0') return false;
  }
  return defaultValue;
}

int _asInt(Object? value, {int defaultValue = 0}) {
  if (value is int) return value;
  if (value is num) return value.toInt();
  if (value is String) return int.tryParse(value.trim()) ?? defaultValue;
  return defaultValue;
}

List<String> _asStringList(Object? value) {
  if (value is! List) return const <String>[];
  final seen = <String>{};
  final result = <String>[];
  for (final item in value) {
    final text = item?.toString().trim();
    if (text != null && text.isNotEmpty && seen.add(text)) {
      result.add(text);
    }
  }
  return List<String>.unmodifiable(result);
}
