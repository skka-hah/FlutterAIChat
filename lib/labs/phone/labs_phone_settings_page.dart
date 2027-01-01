import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import '../../theme/app_control_style.dart';
import '../../theme/app_theme_context.dart';
import '../../widgets/confirm_dialog.dart';
import '../../widgets/shared/app_alert.dart';
import '../../widgets/shared/app_async_button.dart';
import '../../widgets/shared/app_bottom_sheet.dart';
import '../../widgets/shared/app_choice_tile.dart';
import '../../widgets/shared/app_compact_switch.dart';
import '../../widgets/shared/app_fields.dart';
import '../../widgets/shared/app_icon.dart';
import '../../widgets/shared/app_page_scaffold.dart';
import '../../widgets/shared/app_section_group.dart';
import '../../widgets/shared/app_settings_row.dart';
import '../../widgets/shared/app_surface.dart';
import '../../widgets/shared/app_toolbar_button.dart';
import 'labs_phone_models.dart';
import 'labs_phone_providers.dart';
import 'labs_phone_settings.dart';

/// Level-2 settings page for Android Labs Phone Control (OS Agent).
class LabsPhoneSettingsPage extends ConsumerStatefulWidget {
  const LabsPhoneSettingsPage({super.key});

  @override
  ConsumerState<LabsPhoneSettingsPage> createState() =>
      _LabsPhoneSettingsPageState();
}

class _LabsPhoneSettingsPageState extends ConsumerState<LabsPhoneSettingsPage>
    with WidgetsBindingObserver {
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    Future<void>.microtask(
      () => ref.read(labsPhoneStatusProvider.notifier).refresh(),
    );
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

  void _showSnackBar(String message) {
    final messenger = ScaffoldMessenger.maybeOf(context);
    messenger
      ?..clearSnackBars()
      ..showSnackBar(SnackBar(content: Text(message)));
  }

  Future<void> _refresh() async {
    await ref.read(labsPhoneStatusProvider.notifier).refresh();
  }

  Future<void> _toggleEnabled(bool enabled) async {
    final ok =
        await ref.read(labsPhoneStatusProvider.notifier).setEnabled(enabled);
    if (!mounted) return;
    if (!ok) {
      _showSnackBar(enabled ? '未能开启手机操控' : '未能关闭手机操控');
    }
  }

  Future<void> _setMode(LabsPhoneMode mode) async {
    final ok = await ref.read(labsPhoneStatusProvider.notifier).setMode(mode);
    if (!mounted) return;
    if (!ok) {
      _showSnackBar('协作模式切换失败');
    }
  }

  Future<void> _setGuidePreferences({
    LabsGuideStyle? guideStyle,
    bool? ttsEnabled,
  }) async {
    final ok = await ref
        .read(labsPhoneStatusProvider.notifier)
        .setGuidePreferences(
          guideStyle: guideStyle,
          ttsEnabled: ttsEnabled,
        );
    if (!mounted) return;
    if (!ok) {
      _showSnackBar('指引偏好保存失败');
    }
  }

  Future<void> _openModePicker(LabsPhoneStatus status) async {
    final selected = await showAppBottomSheet<LabsPhoneMode>(
      context: context,
      mode: AppBottomSheetMode.adaptive,
      title: '协作模式',
      subtitle: '决定手机操控默认自动执行还是以画布领航指引为主。',
      body: _EnumOptionPickerSheet<LabsPhoneMode>(
        options: [
          for (final mode in LabsPhoneMode.values)
            (
              value: mode,
              key: ValueKey('labs-phone-mode-option-${mode.toWire()}'),
              title: mode.label,
              detail: mode.description,
            ),
        ],
        selectedValue: status.mode,
      ),
    );
    if (!mounted || selected == null || selected == status.mode) return;
    await _setMode(selected);
  }

  Future<void> _openGuideStylePicker(LabsPhoneStatus status) async {
    final selected = await showAppBottomSheet<LabsGuideStyle>(
      context: context,
      mode: AppBottomSheetMode.adaptive,
      title: '指引画布样式',
      subtitle: '选择屏幕上标注目标控件时的视觉强调方式。',
      body: _EnumOptionPickerSheet<LabsGuideStyle>(
        options: [
          for (final style in LabsGuideStyle.values)
            (
              value: style,
              key: ValueKey('labs-phone-guide-style-option-${style.toWire()}'),
              title: style.label,
              detail: style.description,
            ),
        ],
        selectedValue: status.guideStyle,
      ),
    );
    if (!mounted || selected == null || selected == status.guideStyle) return;
    await _setGuidePreferences(guideStyle: selected);
  }

  Future<void> _openSystemSettings(LabsPhoneSettingsTarget target) async {
    final opened =
        await ref.read(labsPhoneStatusProvider.notifier).openSettings(target);
    if (!mounted || opened) return;
    _showSnackBar('未能打开对应系统设置页，请手动前往系统设置');
  }

  Future<void> _runSelfCheck() async {
    final report =
        await ref.read(labsPhoneStatusProvider.notifier).runSelfCheck();
    if (!mounted || report == null) return;
    _showSnackBar(report.ok ? '本机自检全部通过' : '自检发现异常项，请查看详情');
  }

  Future<void> _stopActiveTask() async {
    final stopped =
        await ref.read(labsPhoneStatusProvider.notifier).stopActiveTask();
    if (!mounted) return;
    _showSnackBar(stopped ? '已停止当前手机操控任务' : '未能停止任务，请稍后重试');
  }

  Future<void> _updatePolicies(LabsPhonePolicies next) async {
    final result =
        await ref.read(labsPhoneStatusProvider.notifier).updatePolicies(next);
    if (!mounted) return;
    if (!result.ok) {
      _showSnackBar(result.error ?? '安全策略更新失败');
    }
  }

  Future<void> _handleHardUnlockToggle({
    required LabsPhoneStatus status,
    required bool currentValue,
    required bool nextValue,
    required String title,
    required String riskDescription,
    required LabsPhoneUnlocks Function(LabsPhoneUnlocks unlocks, bool value)
        apply,
  }) async {
    if (!nextValue) {
      final updated = status.policies.copyWith(
        unlocks: apply(status.policies.unlocks, false),
      );
      await _updatePolicies(updated);
      return;
    }
    if (status.activeTask) {
      _showSnackBar('任务运行期间禁止放宽硬限制，请先停止任务');
      return;
    }
    var confirmed = false;
    await showDialog<void>(
      context: context,
      builder: (_) => ConfirmDialog(
        title: '确认$title？',
        content: riskDescription,
        cancelText: '取消',
        confirmText: '确认解除',
        onConfirm: () => confirmed = true,
      ),
    );
    if (!mounted || !confirmed) return;
    final latest = ref.read(labsPhoneStatusProvider).status;
    if (latest.activeTask) {
      _showSnackBar('任务运行期间禁止放宽硬限制');
      return;
    }
    final updated = latest.policies.copyWith(
      unlocks: apply(latest.policies.unlocks, true),
    );
    await _updatePolicies(updated);
  }

  Future<void> _openPackageListManager({
    required String title,
    required String subtitle,
    required String emptyText,
    required List<String> Function(LabsPhonePolicies policies) readList,
    required LabsPhonePolicies Function(
      LabsPhonePolicies policies,
      List<String> next,
    ) writeList,
    bool blockAdditionsDuringActiveTask = false,
  }) async {
    await showAppBottomSheet<void>(
      context: context,
      mode: AppBottomSheetMode.adaptive,
      title: title,
      subtitle: subtitle,
      body: _PackageListManagerSheet(
        emptyText: emptyText,
        readList: readList,
        writeList: writeList,
        blockAdditionsDuringActiveTask: blockAdditionsDuringActiveTask,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final state = ref.watch(labsPhoneStatusProvider);
    final status = state.status;
    final policies = status.policies;
    final spec = context.appThemeSpec;
    final gap = spec.core.spacing;
    final badge = labsPhoneStatusBadge(status);

    return AppPageScaffold(
      title: '手机操控',
      headerStyle: AppPageHeaderStyle.nested,
      bodyPadding: EdgeInsets.zero,
      trailing: AppToolbarButton(
        buttonKey: const ValueKey('labs-phone-refresh-button'),
        tooltip: '刷新状态',
        icon: LucideIcons.refreshCw,
        onPressed: state.isRefreshing || state.isBusy ? null : _refresh,
      ),
      body: SingleChildScrollView(
        padding: EdgeInsets.fromLTRB(
          gap.lg,
          AppPageScaffold.contentStartPadding(
            context,
            headerStyle: AppPageHeaderStyle.nested,
          ),
          gap.lg,
          gap.xl + MediaQuery.paddingOf(context).bottom,
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (!status.supported) ...[
              const AppAlert(
                message: '手机操控仅支持在 Android Labs 客户端中运行。当前平台仅展示配置预览。',
              ),
              SizedBox(height: gap.lg),
            ],
            if (state.errorMessage case final error?) ...[
              AppAlert(
                message: error,
                action: TextButton(
                  onPressed: _refresh,
                  child: const Text('重试'),
                ),
              ),
              SizedBox(height: gap.lg),
            ],
            // 1. 总开关与运行状态区
            AppSectionGroup(
              title: '总开关与运行状态',
              showDividers: true,
              children: [
                AppSettingsRow.toggle(
                  key: const ValueKey('labs-phone-enable-toggle'),
                  title: '启用手机操控',
                  description: '开启后本地 Agent 可调用手机操控工具；高敏写操作仍由本机悬浮窗逐项确认。',
                  trailing: AppCompactSwitch(
                    value: status.enabled,
                    onChanged:
                        status.supported && !state.isBusy ? _toggleEnabled : null,
                  ),
                ),
                AppSettingsRow(
                  key: const ValueKey('labs-phone-runtime-status-row'),
                  title: '当前状态',
                  description: _runtimeStatusDetail(status),
                  trailing: AppBadge(label: badge.label, tone: badge.tone),
                ),
                if (status.activeTask)
                  Padding(
                    padding: EdgeInsets.symmetric(vertical: gap.sm),
                    child: SizedBox(
                      width: double.infinity,
                      height: 44,
                      child: FilledButton.icon(
                        key: const ValueKey('labs-phone-emergency-stop-button'),
                        style: FilledButton.styleFrom(
                          backgroundColor: spec.semantic.state.error,
                          foregroundColor: spec.semantic.text.inverse,
                          shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(
                              spec.core.radius.md,
                            ),
                          ),
                        ),
                        onPressed: state.isBusy ? null : _stopActiveTask,
                        icon: AppIcon(
                          LucideIcons.octagonAlert,
                          size: AppIconSize.sm,
                          color: spec.semantic.text.inverse,
                        ),
                        label: const Text('立即急停当前任务'),
                      ),
                    ),
                  ),
              ],
            ),
            SizedBox(height: gap.xl),

            // 2. 协作与指引模式区
            AppSectionGroup(
              title: '协作与指引模式',
              summary: '按需切换自动代办、蒙层领航或纯只读教学模式；只读模式下端侧将硬禁用点击与输入注入。',
              showDividers: true,
              children: [
                AppSettingsRow(
                  key: const ValueKey('labs-phone-mode-row'),
                  title: '协作模式',
                  description: status.mode.description,
                  value: status.mode.label,
                  disclosureIcon: LucideIcons.chevronsUpDown,
                  onTap: status.supported && !state.isBusy
                      ? () => _openModePicker(status)
                      : null,
                ),
                AppSettingsRow(
                  key: const ValueKey('labs-phone-guide-style-row'),
                  title: '指引画布样式',
                  description: status.guideStyle.description,
                  value: status.guideStyle.label,
                  disclosureIcon: LucideIcons.chevronsUpDown,
                  onTap: status.supported && !state.isBusy
                      ? () => _openGuideStylePicker(status)
                      : null,
                ),
                AppSettingsRow.toggle(
                  key: const ValueKey('labs-phone-tts-toggle'),
                  title: '语音播报指引 (TTS)',
                  description: '离线播报每步口语指引，不上传语音内容。',
                  trailing: AppCompactSwitch(
                    value: status.ttsEnabled,
                    onChanged: status.supported && !state.isBusy
                        ? (value) => _setGuidePreferences(ttsEnabled: value)
                        : null,
                  ),
                ),
              ],
            ),
            SizedBox(height: gap.xl),

            // 3. 权限准备清单区
            AppSectionGroup(
              title: '权限准备清单',
              summary: '无障碍服务与悬浮窗为必需权限；前台通知与电池优化用于跨应用保活。',
              headerTrailing: TextButton(
                key: const ValueKey('labs-phone-checklist-refresh'),
                style: TextButton.styleFrom(
                  minimumSize: const Size(44, 44),
                  padding: EdgeInsets.symmetric(horizontal: gap.xs),
                  tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                ),
                onPressed: state.isRefreshing ? null : _refresh,
                child: Text(
                  state.isRefreshing ? '刷新中' : '刷新状态',
                  style: context.uiText(
                    AppTextRole.caption,
                    color: spec.actionInk,
                    weight: FontWeight.w500,
                  ),
                ),
              ),
              showDividers: true,
              children: [
                _buildAccessibilityRow(status),
                AppSettingsRow(
                  key: const ValueKey('labs-phone-perm-overlay'),
                  title: '悬浮窗控制岛',
                  description: status.overlayGranted
                      ? '可在目标应用上方显示状态与操作确认卡'
                      : '必需权限：点击前往系统悬浮窗设置开启',
                  trailing: AppBadge(
                    label: status.overlayGranted ? '已授权' : '未授权',
                    tone: status.overlayGranted
                        ? AppBadgeTone.success
                        : AppBadgeTone.warning,
                  ),
                  onTap: status.supported
                      ? () => _openSystemSettings(
                            LabsPhoneSettingsTarget.overlay,
                          )
                      : null,
                ),
                AppSettingsRow(
                  key: const ValueKey('labs-phone-perm-notifications'),
                  title: '前台通知保活',
                  description: status.notificationGranted
                      ? '后台切换应用时将保持前台服务并展示任务状态'
                      : '建议开启：允许通知以避免跨应用执行被系统清理',
                  trailing: AppBadge(
                    label: status.notificationGranted ? '已开启' : '未开启',
                    tone: status.notificationGranted
                        ? AppBadgeTone.success
                        : AppBadgeTone.neutral,
                  ),
                  onTap: status.supported
                      ? () => _openSystemSettings(
                            LabsPhoneSettingsTarget.notifications,
                          )
                      : null,
                ),
                AppSettingsRow(
                  key: const ValueKey('labs-phone-perm-battery'),
                  title: '忽略电池优化',
                  description: status.batteryOptimizationIgnored
                      ? '已加入电池白名单，降低无障碍服务被回收概率'
                      : '建议开启：防止厂商省电策略中止无障碍服务',
                  trailing: AppBadge(
                    label: status.batteryOptimizationIgnored ? '已忽略' : '未设置',
                    tone: status.batteryOptimizationIgnored
                        ? AppBadgeTone.success
                        : AppBadgeTone.neutral,
                  ),
                  onTap: status.supported
                      ? () => _openSystemSettings(
                            LabsPhoneSettingsTarget.battery,
                          )
                      : null,
                ),
              ],
            ),
            SizedBox(height: gap.xl),

            // 3. 本机自检区
            AppSectionGroup(
              title: '本机自检',
              summary: '依次验证无障碍树、离线中文 OCR、截屏通道、手势派发与悬浮窗能力。',
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  SizedBox(
                    height: 44,
                    child: AppAsyncButton(
                      key: const ValueKey('labs-phone-self-check-button'),
                      label: '运行本机自检',
                      busyLabel: '正在自检',
                      busy: state.isRunningSelfCheck,
                      onPressed: status.supported ? _runSelfCheck : null,
                    ),
                  ),
                  if (state.selfCheckReport case final report?) ...[
                    SizedBox(height: gap.md),
                    _SelfCheckReportView(report: report),
                  ],
                ],
              ),
            ),
            SizedBox(height: gap.xl),

            // 4. 安全策略区
            AppSectionGroup(
              title: '安全策略',
              summary: '高敏名单与始终允许名单仅可在本页维护，确认悬浮窗不提供「始终允许」选项。',
              showDividers: true,
              children: [
                AppSettingsRow.toggle(
                  key: const ValueKey('labs-phone-auto-dismiss-toggle'),
                  title: '自动关闭常见开屏广告与无害弹窗',
                  description: '自动跳过开屏倒计时与评分提示，不跳过系统权限和支付确认。',
                  trailing: AppCompactSwitch(
                    value: policies.autoDismissPopups,
                    onChanged: status.supported && !state.isBusy
                        ? (value) => _updatePolicies(
                              policies.copyWith(autoDismissPopups: value),
                            )
                        : null,
                  ),
                ),
                AppSettingsRow(
                  key: const ValueKey('labs-phone-policy-sensitive'),
                  title: '高敏应用确认名单',
                  description: '每次写操作或点击前均需悬浮窗显式确认',
                  trailing: Text(
                    '${policies.sensitivePackages.length} 项',
                    style: context.uiText(
                      AppTextRole.body,
                      color: spec.secondaryText,
                    ),
                  ),
                  onTap: status.supported
                      ? () => _openPackageListManager(
                            title: '高敏应用确认名单',
                            subtitle: '列表中的应用在每次写操作前均弹出本机确认卡。',
                            emptyText: '暂无自定义高敏应用包名',
                            readList: (p) => p.sensitivePackages,
                            writeList: (p, next) =>
                                p.copyWith(sensitivePackages: next),
                          )
                      : null,
                ),
                AppSettingsRow(
                  key: const ValueKey('labs-phone-policy-blocked'),
                  title: '禁止访问黑名单',
                  description: '完全禁止读取屏幕或执行任何操作',
                  trailing: Text(
                    '${policies.blockedPackages.length} 项',
                    style: context.uiText(
                      AppTextRole.body,
                      color: spec.secondaryText,
                    ),
                  ),
                  onTap: status.supported
                      ? () => _openPackageListManager(
                            title: '禁止访问黑名单',
                            subtitle: 'Agent 无法打开、读取或操作这些应用。',
                            emptyText: '暂无黑名单应用包名',
                            readList: (p) => p.blockedPackages,
                            writeList: (p, next) =>
                                p.copyWith(blockedPackages: next),
                          )
                      : null,
                ),
                AppSettingsRow(
                  key: const ValueKey('labs-phone-policy-allowed'),
                  title: '始终允许名单',
                  description: '仅可在此处手动维护的免确认信任应用',
                  trailing: Text(
                    '${policies.alwaysAllowedPackages.length} 项',
                    style: context.uiText(
                      AppTextRole.body,
                      color: spec.secondaryText,
                    ),
                  ),
                  onTap: status.supported
                      ? () => _openPackageListManager(
                            title: '始终允许名单',
                            subtitle: '仅可在此手动添加；任务运行期间不允许新增信任包名。',
                            emptyText: '暂无始终允许应用包名',
                            readList: (p) => p.alwaysAllowedPackages,
                            writeList: (p, next) =>
                                p.copyWith(alwaysAllowedPackages: next),
                            blockAdditionsDuringActiveTask: true,
                          )
                      : null,
                ),
              ],
            ),
            SizedBox(height: gap.xl),

            // 5. 解除硬限制区
            AppSectionGroup(
              title: '解除硬限制',
              summary: status.activeTask
                  ? '任务运行期间已锁定硬限制，禁止放宽边界。请先停止当前任务后再调整。'
                  : '默认全部关闭。解除以下硬限制会显著提高误操作风险，开启前需二次确认。',
              showDividers: true,
              children: [
                AppSettingsRow.toggle(
                  key: const ValueKey('labs-phone-unlock-system-settings'),
                  title: '允许访问系统设置页',
                  description: '允许读取和操作 Android 系统设置（可能变更权限或网络配置）。',
                  trailing: AppCompactSwitch(
                    value: policies.unlocks.systemSettings,
                    onChanged: _hardUnlockOnChanged(
                      status: status,
                      isBusy: state.isBusy,
                      currentValue: policies.unlocks.systemSettings,
                      title: '解除系统设置页限制',
                      riskDescription:
                          '开启后，Agent 将可以读取并操作系统设置界面，存在误改系统权限、网络或安全选项的风险。建议仅在必要时临时开启，用完立即关闭。',
                      apply: (unlocks, value) =>
                          unlocks.copyWith(systemSettings: value),
                    ),
                  ),
                ),
                AppSettingsRow.toggle(
                  key: const ValueKey('labs-phone-unlock-sensitive-inputs'),
                  title: '允许接触密码与验证码框',
                  description: '允许读取或输入标记为密码、支付或验证码的受保护输入区域。',
                  trailing: AppCompactSwitch(
                    value: policies.unlocks.sensitiveInputs,
                    onChanged: _hardUnlockOnChanged(
                      status: status,
                      isBusy: state.isBusy,
                      currentValue: policies.unlocks.sensitiveInputs,
                      title: '解除密码与验证码框限制',
                      riskDescription:
                          '开启后，Agent 可能接触密码框或一次性验证码输入框，存在凭据泄露或误提交风险。通常应保持关闭并改用「人工接管」。',
                      apply: (unlocks, value) =>
                          unlocks.copyWith(sensitiveInputs: value),
                    ),
                  ),
                ),
                AppSettingsRow.toggle(
                  key: const ValueKey('labs-phone-unlock-self-app'),
                  title: '允许操作本应用界面',
                  description: '允许操控 FlutterAIChat 自身界面（存在误改设置或触发循环风险）。',
                  trailing: AppCompactSwitch(
                    value: policies.unlocks.selfApp,
                    onChanged: _hardUnlockOnChanged(
                      status: status,
                      isBusy: state.isBusy,
                      currentValue: policies.unlocks.selfApp,
                      title: '解除本应用界面限制',
                      riskDescription:
                          '开启后，Agent 可直接操作 FlutterAIChat 自身界面，存在误改安全策略、模型配置或触发递归操控的风险。请确认仅用于调试。',
                      apply: (unlocks, value) =>
                          unlocks.copyWith(selfApp: value),
                    ),
                  ),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  ValueChanged<bool>? _hardUnlockOnChanged({
    required LabsPhoneStatus status,
    required bool isBusy,
    required bool currentValue,
    required String title,
    required String riskDescription,
    required LabsPhoneUnlocks Function(LabsPhoneUnlocks unlocks, bool value)
        apply,
  }) {
    if (!status.supported || isBusy) return null;
    // Block relaxing hard boundaries while a task is actively running.
    if (status.activeTask && !currentValue) return null;
    return (nextValue) => _handleHardUnlockToggle(
          status: status,
          currentValue: currentValue,
          nextValue: nextValue,
          title: title,
          riskDescription: riskDescription,
          apply: apply,
        );
  }

  AppSettingsRow _buildAccessibilityRow(LabsPhoneStatus status) {
    final (label, tone, description) = switch (status.a11yState) {
      LabsA11yState.connected => (
          '已连接',
          AppBadgeTone.success,
          '无障碍服务运行正常，可读取屏幕结构并派发手势',
        ),
      LabsA11yState.enabledNotConnected => (
          '已开启但被回收',
          AppBadgeTone.warning,
          '系统设置中显示已开启，但服务进程已被回收，请点击前往无障碍设置关闭后重开',
        ),
      LabsA11yState.disabled => (
          '未开启',
          AppBadgeTone.warning,
          '必需权限：点击前往系统无障碍设置开启手机操控服务',
        ),
    };
    return AppSettingsRow(
      key: const ValueKey('labs-phone-perm-accessibility'),
      title: '无障碍服务',
      description: description,
      trailing: AppBadge(label: label, tone: tone),
      onTap: status.supported
          ? () => _openSystemSettings(LabsPhoneSettingsTarget.accessibility)
          : null,
    );
  }

  String _runtimeStatusDetail(LabsPhoneStatus status) {
    if (!status.supported) return '当前设备非 Android Labs 环境';
    if (status.activeTask) {
      final pkg = status.foregroundPackage;
      if (status.paused) {
        return pkg == null ? '任务已暂停，等待人工接管或恢复' : '任务已暂停 · $pkg';
      }
      return pkg == null ? '正在执行本机操控任务' : '正在操作前台应用：$pkg';
    }
    if (status.interrupted) {
      return '上次任务已被中断，当前处于待命状态';
    }
    if (!status.enabled) {
      return '未启用，Agent 不会加载手机操控工具';
    }
    if (!status.isCoreReady) {
      return '已启用，但需先完成下方必需权限授权';
    }
    return status.sdkInt > 0
        ? '已就绪 · Android API ${status.sdkInt}'
        : '已就绪，随时可在对话中使用';
  }
}

class _SelfCheckReportView extends StatelessWidget {
  const _SelfCheckReportView({required this.report});

  final LabsPhoneSelfCheckReport report;

  @override
  Widget build(BuildContext context) {
    final spec = context.appThemeSpec;
    final gap = spec.core.spacing;

    return AppSurface(
      key: const ValueKey('labs-phone-self-check-report'),
      role: AppSurfaceRole.figure,
      padding: EdgeInsets.all(gap.md),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Expanded(
                child: Text(
                  report.checks.isEmpty
                      ? '未返回自检明细'
                      : '已检查 ${report.checks.length} 项 · 通过 ${report.passedCount} 项',
                  style: context.uiText(
                    AppTextRole.body,
                    weight: FontWeight.w500,
                  ),
                ),
              ),
              AppBadge(
                label: report.ok ? '全部通过' : '存在异常',
                tone: report.ok ? AppBadgeTone.success : AppBadgeTone.warning,
              ),
            ],
          ),
          if (report.checks.isNotEmpty) ...[
            SizedBox(height: gap.sm),
            for (var i = 0; i < report.checks.length; i++) ...[
              if (i > 0) Divider(height: gap.md, thickness: 1, color: spec.divider),
              _SelfCheckItemRow(item: report.checks[i]),
            ],
          ],
        ],
      ),
    );
  }
}

class _SelfCheckItemRow extends StatelessWidget {
  const _SelfCheckItemRow({required this.item});

  final LabsPhoneSelfCheckItem item;

  @override
  Widget build(BuildContext context) {
    final spec = context.appThemeSpec;
    final gap = spec.core.spacing;
    final color = item.passed ? spec.workflowSuccess : spec.semantic.state.error;
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      spacing: gap.xs,
      children: [
        Padding(
          padding: const EdgeInsets.only(top: 2),
          child: AppIcon(
            item.passed ? LucideIcons.circleCheck : LucideIcons.circleAlert,
            size: AppIconSize.sm,
            color: color,
          ),
        ),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            spacing: gap.xxs,
            children: [
              Text(
                item.title.isEmpty ? item.id : item.title,
                style: context.uiText(AppTextRole.rowTitle),
              ),
              if (item.detail.isNotEmpty)
                Text(
                  item.detail,
                  style: context.uiText(
                    AppTextRole.caption,
                    color: spec.secondaryText,
                  ),
                ),
            ],
          ),
        ),
      ],
    );
  }
}

class _EnumOptionPickerSheet<T> extends StatelessWidget {
  const _EnumOptionPickerSheet({
    required this.options,
    required this.selectedValue,
  });

  final List<({T value, Key key, String title, String detail})> options;
  final T selectedValue;

  @override
  Widget build(BuildContext context) {
    final spec = context.appThemeSpec;
    final gap = spec.core.spacing;

    return SingleChildScrollView(
      padding: EdgeInsets.fromLTRB(gap.xl, gap.xs, gap.xl, gap.lg),
      child: AppSurface(
        role: AppSurfaceRole.group,
        padding: EdgeInsets.symmetric(vertical: gap.xxs),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            for (var i = 0; i < options.length; i++) ...[
              if (i > 0) Divider(height: 1, thickness: 1, color: spec.divider),
              AppChoiceTile(
                key: options[i].key,
                title: options[i].title,
                detail: options[i].detail,
                selected: options[i].value == selectedValue,
                compact: true,
                onSelect: () => Navigator.of(context).pop(options[i].value),
              ),
            ],
          ],
        ),
      ),
    );
  }
}

class _PackageListManagerSheet extends ConsumerStatefulWidget {
  const _PackageListManagerSheet({
    required this.emptyText,
    required this.readList,
    required this.writeList,
    required this.blockAdditionsDuringActiveTask,
  });

  final String emptyText;
  final List<String> Function(LabsPhonePolicies policies) readList;
  final LabsPhonePolicies Function(
    LabsPhonePolicies policies,
    List<String> next,
  ) writeList;
  final bool blockAdditionsDuringActiveTask;

  @override
  ConsumerState<_PackageListManagerSheet> createState() =>
      _PackageListManagerSheetState();
}

class _PackageListManagerSheetState
    extends ConsumerState<_PackageListManagerSheet> {
  static final _packagePattern = RegExp(
    r'^[a-zA-Z][a-zA-Z0-9_]*(\.[a-zA-Z][a-zA-Z0-9_]*)+$',
  );

  final _controller = TextEditingController();
  String? _inputError;
  String? _submitError;
  bool _saving = false;

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  Future<void> _addPackage() async {
    final pkg = _controller.text.trim();
    if (pkg.isEmpty) {
      setState(() => _inputError = '请输入完整的 Android 包名');
      return;
    }
    if (!_packagePattern.hasMatch(pkg)) {
      setState(() => _inputError = '包名格式无效，例如 com.eg.android.AlipayGphone');
      return;
    }
    final status = ref.read(labsPhoneStatusProvider).status;
    if (widget.blockAdditionsDuringActiveTask && status.activeTask) {
      setState(() => _submitError = '任务运行期间不允许放宽始终允许名单');
      return;
    }
    final current = widget.readList(status.policies);
    if (current.contains(pkg)) {
      setState(() => _inputError = '该包名已在列表中');
      return;
    }

    setState(() {
      _inputError = null;
      _submitError = null;
      _saving = true;
    });
    final nextPolicies = widget.writeList(status.policies, [...current, pkg]);
    final result = await ref
        .read(labsPhoneStatusProvider.notifier)
        .updatePolicies(nextPolicies);
    if (!mounted) return;
    setState(() {
      _saving = false;
      if (result.ok) {
        _controller.clear();
      } else {
        _submitError = result.error ?? '保存失败，请重试';
      }
    });
  }

  Future<void> _removePackage(String pkg) async {
    final status = ref.read(labsPhoneStatusProvider).status;
    final current = widget.readList(status.policies);
    final next = current.where((item) => item != pkg).toList(growable: false);
    setState(() {
      _submitError = null;
      _saving = true;
    });
    final nextPolicies = widget.writeList(status.policies, next);
    final result = await ref
        .read(labsPhoneStatusProvider.notifier)
        .updatePolicies(nextPolicies);
    if (!mounted) return;
    setState(() {
      _saving = false;
      if (!result.ok) {
        _submitError = result.error ?? '移除失败，请重试';
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    final state = ref.watch(labsPhoneStatusProvider);
    final status = state.status;
    final items = widget.readList(status.policies);
    final spec = context.appThemeSpec;
    final gap = spec.core.spacing;
    final additionsLocked =
        widget.blockAdditionsDuringActiveTask && status.activeTask;

    return SingleChildScrollView(
      padding: EdgeInsets.fromLTRB(gap.xl, gap.xs, gap.xl, gap.lg),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (_submitError case final error?) ...[
            AppAlert(message: error),
            SizedBox(height: gap.sm),
          ],
          if (additionsLocked) ...[
            const AppAlert(message: '当前有任务正在运行，禁止新增始终允许包名。'),
            SizedBox(height: gap.sm),
          ],
          AppTextInputField(
            inputKey: const ValueKey('labs-phone-package-input'),
            label: '应用包名',
            hintText: '例如 com.sankuai.meituan',
            controller: _controller,
            enabled: !_saving && !additionsLocked,
            errorText: _inputError,
            textInputAction: TextInputAction.done,
            onChanged: (_) {
              if (_inputError != null) {
                setState(() => _inputError = null);
              }
            },
            onFieldSubmitted: (_) => _addPackage(),
          ),
          SizedBox(height: gap.sm),
          SizedBox(
            height: 44,
            child: FilledButton(
              key: const ValueKey('labs-phone-package-add-button'),
              onPressed: _saving || additionsLocked ? null : _addPackage,
              child: Text(_saving ? '保存中' : '添加包名'),
            ),
          ),
          SizedBox(height: gap.lg),
          if (items.isEmpty)
            Padding(
              padding: EdgeInsets.symmetric(vertical: gap.md),
              child: Text(
                widget.emptyText,
                style: context.uiText(
                  AppTextRole.caption,
                  color: spec.secondaryText,
                ),
              ),
            )
          else
            AppSurface(
              role: AppSurfaceRole.group,
              padding: EdgeInsets.symmetric(horizontal: gap.md),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  for (var i = 0; i < items.length; i++) ...[
                    if (i > 0)
                      Divider(height: 1, thickness: 1, color: spec.divider),
                    Row(
                      children: [
                        Expanded(
                          child: Padding(
                            padding: EdgeInsets.symmetric(vertical: gap.sm),
                            child: Text(
                              items[i],
                              style: context.uiText(AppTextRole.body),
                            ),
                          ),
                        ),
                        IconButton(
                          key: ValueKey('labs-phone-remove-pkg-${items[i]}'),
                          tooltip: '移除 ${items[i]}',
                          constraints: const BoxConstraints(
                            minWidth: 44,
                            minHeight: 44,
                          ),
                          onPressed:
                              _saving ? null : () => _removePackage(items[i]),
                          icon: AppIcon(
                            LucideIcons.x,
                            size: AppIconSize.sm,
                            color: spec.secondaryText,
                          ),
                        ),
                      ],
                    ),
                  ],
                ],
              ),
            ),
        ],
      ),
    );
  }
}
