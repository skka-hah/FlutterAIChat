import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../widgets/shared/app_compact_switch.dart';
import '../../widgets/shared/app_section_group.dart';
import '../../widgets/shared/app_settings_row.dart';
import '../../widgets/shared/app_surface.dart';
import 'labs_power_settings_service.dart';

final labsPowerSettingsServiceProvider = Provider<LabsPowerSettingsService>(
  (ref) => const LabsPowerSettingsService(),
);

/// Labs-only settings group exposing aggressive exact-alarm & battery controls.
///
/// Never imported by Standard (`lib/main.dart`).
class LabsSchedulingSettings extends ConsumerStatefulWidget {
  const LabsSchedulingSettings({super.key});

  @override
  ConsumerState<LabsSchedulingSettings> createState() =>
      _LabsSchedulingSettingsState();
}

class _LabsSchedulingSettingsState extends ConsumerState<LabsSchedulingSettings>
    with WidgetsBindingObserver {
  LabsPowerSettingsStatus? _status;
  bool _busy = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    unawaited(_refresh());
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      unawaited(_refresh());
    }
  }

  Future<void> _refresh() async {
    final next = await ref.read(labsPowerSettingsServiceProvider).getStatus();
    if (!mounted) return;
    setState(() => _status = next);
  }

  Future<void> _toggleAlarmClock(bool enabled) async {
    if (_busy) return;
    setState(() => _busy = true);
    try {
      final updated = await ref
          .read(labsPowerSettingsServiceProvider)
          .setUseAlarmClock(enabled);
      if (mounted) setState(() => _status = updated);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _requestBatteryWhitelist() async {
    if (_busy) return;
    setState(() => _busy = true);
    try {
      await ref
          .read(labsPowerSettingsServiceProvider)
          .requestIgnoreBatteryOptimizations();
      if (mounted) await _refresh();
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _openAutostart() async {
    if (_busy) return;
    setState(() => _busy = true);
    try {
      await ref.read(labsPowerSettingsServiceProvider).openAutostartSettings();
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final status = _status;
    if (status == null || !status.supported) return const SizedBox.shrink();

    final oemSuffix =
        status.oemLabel == null ? '' : '（${status.oemLabel}）';
    return AppSectionGroup(
      key: const ValueKey('labs-scheduling-settings'),
      title: '定时防漏保活（Labs）',
      children: [
        AppSettingsRow(
          key: const ValueKey('labs-exact-alarm-row'),
          title: '精确闹钟与执行期前台保护',
          description: status.canScheduleExactAlarms
              ? '已启用精确唤醒与短时前台服务，降低休眠与杀后台漏跑。'
              : '系统暂未允许精确闹钟，将在兼容窗口内执行。',
          trailing: AppBadge(
            label: status.canScheduleExactAlarms ? '已就绪' : '受限',
            tone: status.canScheduleExactAlarms
                ? AppBadgeTone.success
                : AppBadgeTone.warning,
          ),
        ),
        AppSettingsRow.toggle(
          key: const ValueKey('labs-alarm-clock-toggle'),
          title: '闹钟级强唤醒',
          description: '穿透国产 ROM 深度冻结，计划等待期间状态栏会显示闹钟图标。',
          trailing: AppCompactSwitch(
            value: status.useAlarmClock,
            onChanged: _busy ? null : _toggleAlarmClock,
          ),
        ),
        AppSettingsRow(
          key: const ValueKey('labs-battery-whitelist-row'),
          title: '电池优化白名单',
          description: status.ignoringBatteryOptimizations
              ? '已不受系统省电限流影响。'
              : '点此允许后台无限制运行，减少锁屏漏跑。',
          trailing: AppBadge(
            label: status.ignoringBatteryOptimizations ? '已加入' : '去开启',
            tone: status.ignoringBatteryOptimizations
                ? AppBadgeTone.success
                : AppBadgeTone.warning,
          ),
          onTap: _busy ? null : _requestBatteryWhitelist,
        ),
        AppSettingsRow(
          key: const ValueKey('labs-autostart-row'),
          title: '自启动与后台保护设置$oemSuffix',
          description: '跳转到系统应用管理或自启动页面，确保重启后仍可自动续排。',
          onTap: _busy ? null : _openAutostart,
        ),
      ],
    );
  }
}
