import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../theme/app_control_style.dart';
import '../../theme/app_theme_context.dart';
import '../../widgets/shared/app_section_group.dart';
import '../../widgets/shared/app_settings_row.dart';
import '../../widgets/shared/app_surface.dart';
import 'labs_phone_models.dart';
import 'labs_phone_providers.dart';
import 'labs_phone_settings_page.dart';

/// Labs settings overview section for Android OS Agent Phone Control.
class LabsPhoneSettings extends ConsumerStatefulWidget {
  const LabsPhoneSettings({super.key});

  @override
  ConsumerState<LabsPhoneSettings> createState() => _LabsPhoneSettingsState();
}

class _LabsPhoneSettingsState extends ConsumerState<LabsPhoneSettings>
    with WidgetsBindingObserver {
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      unawaited(ref.read(labsPhoneStatusProvider.notifier).refresh());
    }
  }

  Future<void> _openDetailPage() async {
    await Navigator.of(context).push<void>(
      MaterialPageRoute(
        builder: (_) => const LabsPhoneSettingsPage(),
      ),
    );
    if (!mounted) return;
    unawaited(ref.read(labsPhoneStatusProvider.notifier).refresh());
  }

  Future<void> _stopActiveTask() async {
    final stopped =
        await ref.read(labsPhoneStatusProvider.notifier).stopActiveTask();
    if (!mounted) return;
    final messenger = ScaffoldMessenger.maybeOf(context);
    messenger
      ?..clearSnackBars()
      ..showSnackBar(
        SnackBar(
          content: Text(stopped ? '已停止当前手机操控任务' : '未能停止任务，请稍后重试'),
        ),
      );
  }

  @override
  Widget build(BuildContext context) {
    final state = ref.watch(labsPhoneStatusProvider);
    final status = state.status;
    final spec = context.appThemeSpec;
    final badge = labsPhoneStatusBadge(status);

    return AppSectionGroup(
      title: '手机操控 (OS Agent)',
      showDividers: status.activeTask,
      children: [
        AppSettingsRow(
          key: const ValueKey('labs-phone-settings-entry'),
          title: '手机操控',
          description: labsPhoneStatusSummary(status),
          trailing: AppBadge(label: badge.label, tone: badge.tone),
          onTap: _openDetailPage,
        ),
        if (status.activeTask)
          AppSettingsRow(
            key: const ValueKey('labs-phone-inline-stop-row'),
            title: status.paused ? '任务已暂停' : '正在执行本机任务',
            description: status.foregroundPackage == null
                ? '可随时立即中止操作并收回控制权'
                : '当前前台：${status.foregroundPackage}',
            trailing: FilledButton(
              key: const ValueKey('labs-phone-inline-stop-button'),
              style: FilledButton.styleFrom(
                backgroundColor: spec.semantic.state.error,
                foregroundColor: spec.semantic.text.inverse,
                minimumSize: const Size(0, 44),
                padding: EdgeInsets.symmetric(
                  horizontal: spec.core.spacing.md,
                ),
                textStyle: context.uiText(
                  AppTextRole.body,
                  weight: FontWeight.w500,
                ),
              ),
              onPressed: state.isBusy ? null : _stopActiveTask,
              child: const Text('急停'),
            ),
          ),
      ],
    );
  }
}

/// Resolves the concise status badge label and semantic tone for [status].
({String label, AppBadgeTone tone}) labsPhoneStatusBadge(
  LabsPhoneStatus status,
) {
  if (status.activeTask) {
    return (
      label: status.paused ? '已暂停' : '执行中',
      tone: AppBadgeTone.active,
    );
  }
  if (!status.supported) {
    return (label: '已关闭', tone: AppBadgeTone.neutral);
  }
  if (!status.enabled) {
    return (label: '已关闭', tone: AppBadgeTone.neutral);
  }
  if (status.isCoreReady) {
    return (
      label: '${status.mode.shortLabel} · 已就绪',
      tone: AppBadgeTone.success,
    );
  }
  return (label: '需授权', tone: AppBadgeTone.warning);
}

/// Resolves the concise single-line summary for [status].
String labsPhoneStatusSummary(LabsPhoneStatus status) {
  if (status.activeTask) {
    if (status.paused) {
      return '等待人工接管或恢复执行';
    }
    if (status.foregroundPackage != null) {
      return '正在操作 ${status.foregroundPackage}';
    }
    return '正在执行本机操控任务';
  }
  if (!status.supported) {
    return '仅支持 Android Labs 客户端';
  }
  if (!status.enabled) {
    return '关闭中，开启后可协助跨应用操作或领航指引';
  }
  if (status.a11yState == LabsA11yState.enabledNotConnected) {
    return '无障碍服务已被系统回收，请重新开启';
  }
  if (!status.isCoreReady) {
    if (!status.a11yState.isReady && !status.overlayGranted) {
      return '需开启无障碍服务与悬浮窗权限';
    }
    if (!status.a11yState.isReady) {
      return '需开启系统无障碍服务';
    }
    return '需授予悬浮窗控制岛权限';
  }
  if (!status.isFullyReady) {
    return '${status.mode.label} · 核心权限已就绪，建议补齐保活项';
  }
  return '${status.mode.label} · 无障碍与悬浮窗已就绪';
}
