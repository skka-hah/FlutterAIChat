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
import '../../widgets/shared/app_press_feedback.dart';
import '../../widgets/shared/app_section_group.dart';
import '../../widgets/shared/app_settings_row.dart';
import '../../widgets/shared/app_surface.dart';
import '../../widgets/shared/app_toolbar_button.dart';
import 'labs_phone_models.dart';
import 'labs_phone_providers.dart';

/// Level-2 settings page for Android Labs Phone Control (OS Co-Pilot).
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
      _showSnackBar('运行模式切换失败');
    }
  }

  Future<void> _updateSettings({
    LabsGuideStyle? guideStyle,
    bool? ttsEnabled,
    bool? autoReturnAfterQuery,
  }) async {
    final ok = await ref.read(labsPhoneStatusProvider.notifier).updateSettings(
          guideStyle: guideStyle,
          ttsEnabled: ttsEnabled,
          autoReturnAfterQuery: autoReturnAfterQuery,
        );
    if (!mounted) return;
    if (!ok) {
      _showSnackBar('偏好设置保存失败');
    }
  }

  Future<void> _openModePicker(LabsPhoneStatus status) async {
    final selected = await showAppBottomSheet<LabsPhoneMode>(
      context: context,
      mode: AppBottomSheetMode.adaptive,
      title: '运行模式',
      subtitle: '决定手机操控默认全自动执行，还是通过屏幕画框领航指引。',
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
      title: '领航视觉样式',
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
    await _updateSettings(guideStyle: selected);
  }

  Future<void> _openSystemSettings(LabsPhoneSettingsTarget target) async {
    final opened =
        await ref.read(labsPhoneStatusProvider.notifier).openSettings(target);
    if (!mounted || opened) return;
    _showSnackBar('未能打开对应系统设置页，请手动前往系统设置');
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

  Future<void> _openAppPickerSheet({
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
      body: _AppPickerPackageSheet(
        emptyText: emptyText,
        readList: readList,
        writeList: writeList,
        blockAdditionsDuringActiveTask: blockAdditionsDuringActiveTask,
      ),
    );
  }

  Future<void> _openAdvancedPage() async {
    await Navigator.of(context).push<void>(
      MaterialPageRoute(
        builder: (_) => const LabsPhoneAdvancedSettingsPage(),
      ),
    );
    if (!mounted) return;
    unawaited(ref.read(labsPhoneStatusProvider.notifier).refresh());
  }

  @override
  Widget build(BuildContext context) {
    final state = ref.watch(labsPhoneStatusProvider);
    final status = state.status;
    final spec = context.appThemeSpec;
    final gap = spec.core.spacing;

    final showFullControls = status.enabled || status.activeTask;
    final promotePermissions =
        showFullControls && status.supported && !status.isCoreReady;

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
            if (!showFullControls) ...[
              _buildCollapsedMasterSection(context, state, status),
            ] else if (promotePermissions) ...[
              _buildPermissionsSection(
                context,
                state,
                status,
                promoted: true,
              ),
              SizedBox(height: gap.xl),
              _buildBasicAndModeSection(context, state, status),
              SizedBox(height: gap.xl),
              _buildSecurityAndAdvancedSection(context, state, status),
            ] else ...[
              _buildBasicAndModeSection(context, state, status),
              SizedBox(height: gap.xl),
              _buildPermissionsSection(
                context,
                state,
                status,
                promoted: false,
              ),
              SizedBox(height: gap.xl),
              _buildSecurityAndAdvancedSection(context, state, status),
            ],
          ],
        ),
      ),
    );
  }

  Widget _buildCollapsedMasterSection(
    BuildContext context,
    LabsPhoneState state,
    LabsPhoneStatus status,
  ) {
    return AppSectionGroup(
      key: const ValueKey('labs-phone-collapsed-section'),
      title: '基础与模式',
      summary: '关闭时不加载手机操控工具，也不占用对话上下文。开启后可协助跨应用操作或通过屏幕领航一步步指引。',
      children: [
        AppSettingsRow.toggle(
          key: const ValueKey('labs-phone-enable-toggle'),
          title: '启用手机操控',
          description: '本地 Agent 仅在你发起请求时运行，高敏写操作仍需悬浮窗人工确认。',
          trailing: AppCompactSwitch(
            value: status.enabled,
            onChanged: status.supported && !state.isBusy ? _toggleEnabled : null,
          ),
        ),
      ],
    );
  }

  Widget _buildBasicAndModeSection(
    BuildContext context,
    LabsPhoneState state,
    LabsPhoneStatus status,
  ) {
    final spec = context.appThemeSpec;
    final gap = spec.core.spacing;

    return AppSectionGroup(
      key: const ValueKey('labs-phone-basic-mode-section'),
      title: '基础与模式',
      summary: status.activeTask
          ? _activeTaskBannerText(status)
          : '配置运行模式、领航视觉与语音体验。只读领航模式下端侧将硬禁用点击与输入注入。',
      showDividers: true,
      children: [
        AppSettingsRow.toggle(
          key: const ValueKey('labs-phone-enable-toggle'),
          title: '启用手机操控',
          description: '开启后本地 Agent 可调用手机操控工具，高敏写操作由悬浮窗逐项确认。',
          trailing: AppCompactSwitch(
            value: status.enabled,
            onChanged: status.supported && !state.isBusy ? _toggleEnabled : null,
          ),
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
                    borderRadius: BorderRadius.circular(spec.core.radius.md),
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
        AppSettingsRow(
          key: const ValueKey('labs-phone-mode-row'),
          title: '运行模式',
          description: status.mode.description,
          trailing: Text(
            status.mode.label,
            style: context.uiText(
              AppTextRole.body,
              color: spec.secondaryText,
            ),
          ),
          disclosureIcon: LucideIcons.chevronsUpDown,
          onTap: status.supported && !state.isBusy
              ? () => _openModePicker(status)
              : null,
        ),
        AppSettingsRow(
          key: const ValueKey('labs-phone-guide-style-row'),
          title: '领航视觉样式',
          description: status.guideStyle.description,
          trailing: Text(
            status.guideStyle.label,
            style: context.uiText(
              AppTextRole.body,
              color: spec.secondaryText,
            ),
          ),
          disclosureIcon: LucideIcons.chevronsUpDown,
          onTap: status.supported && !state.isBusy
              ? () => _openGuideStylePicker(status)
              : null,
        ),
        AppSettingsRow.toggle(
          key: const ValueKey('labs-phone-tts-toggle'),
          title: '语音播报',
          description: '离线播报每步领航口语提示，不上传语音内容。',
          trailing: AppCompactSwitch(
            value: status.ttsEnabled,
            onChanged: status.supported && !state.isBusy
                ? (value) => _updateSettings(ttsEnabled: value)
                : null,
          ),
        ),
        AppSettingsRow.toggle(
          key: const ValueKey('labs-phone-auto-return-toggle'),
          title: '查询完成后自动返回聊天',
          description: '读取信息类任务结束时自动切回对话页，免去手动切换。',
          trailing: AppCompactSwitch(
            value: status.autoReturnAfterQuery,
            onChanged: status.supported && !state.isBusy
                ? (value) => _updateSettings(autoReturnAfterQuery: value)
                : null,
          ),
        ),
      ],
    );
  }

  Widget _buildPermissionsSection(
    BuildContext context,
    LabsPhoneState state,
    LabsPhoneStatus status, {
    required bool promoted,
  }) {
    final spec = context.appThemeSpec;
    final gap = spec.core.spacing;

    final sectionTitle = promoted ? '权限准备' : '权限状态';
    final sectionSummary = promoted
        ? '需先完成无障碍服务与悬浮窗授权，手机操控才能读取屏幕并展示安全确认卡。'
        : '无障碍服务与悬浮窗为必需权限；通知与电池白名单有助于跨应用稳定运行。';

    return AppSectionGroup(
      key: const ValueKey('labs-phone-permissions-section'),
      title: sectionTitle,
      summary: sectionSummary,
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
        if (promoted && !status.a11yState.isReady)
          Padding(
            padding: EdgeInsets.symmetric(vertical: gap.sm),
            child: AppSurface(
              key: const ValueKey('labs-phone-oem-restricted-hint'),
              role: AppSurfaceRole.figure,
              padding: EdgeInsets.all(gap.md),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                spacing: gap.xs,
                children: [
                  Padding(
                    padding: const EdgeInsets.only(top: 2),
                    child: AppIcon(
                      LucideIcons.info,
                      size: AppIconSize.sm,
                      color: spec.semantic.state.warning,
                    ),
                  ),
                  Expanded(
                    child: Text(
                      'Android 13 及以上机型若提示「受限设置」导致无障碍开关置灰，请先前往系统「应用信息 → 右上角更多 → 允许受限设置」，再返回开启无障碍服务。',
                      style: context.uiText(
                        AppTextRole.caption,
                        color: spec.primaryText,
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        _buildAccessibilityRow(status),
        AppSettingsRow(
          key: const ValueKey('labs-phone-perm-overlay'),
          title: '悬浮窗',
          description: status.overlayGranted
              ? '可在目标应用上方显示领航画布与高敏确认卡'
              : '必需权限：点击前往系统设置允许「显示在其他应用上层」',
          trailing: AppBadge(
            label: status.overlayGranted ? '已授权' : '未授权',
            tone: status.overlayGranted
                ? AppBadgeTone.success
                : AppBadgeTone.warning,
          ),
          onTap: status.supported
              ? () => _openSystemSettings(LabsPhoneSettingsTarget.overlay)
              : null,
        ),
        AppSettingsRow(
          key: const ValueKey('labs-phone-perm-notifications'),
          title: '通知权限',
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
              ? () =>
                  _openSystemSettings(LabsPhoneSettingsTarget.notifications)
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
              ? () => _openSystemSettings(LabsPhoneSettingsTarget.battery)
              : null,
        ),
      ],
    );
  }

  Widget _buildSecurityAndAdvancedSection(
    BuildContext context,
    LabsPhoneState state,
    LabsPhoneStatus status,
  ) {
    final spec = context.appThemeSpec;
    final policies = status.policies;
    final unlockCount = (policies.unlocks.systemSettings ? 1 : 0) +
        (policies.unlocks.sensitiveInputs ? 1 : 0) +
        (policies.unlocks.selfApp ? 1 : 0);

    return AppSectionGroup(
      key: const ValueKey('labs-phone-security-advanced-section'),
      title: '安全与高级',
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
              ? () => _openAppPickerSheet(
                    title: '高敏应用确认名单',
                    subtitle: '勾选的应用在每次写操作前均弹出本机确认卡。',
                    emptyText: '暂无自定义高敏应用',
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
              ? () => _openAppPickerSheet(
                    title: '禁止访问黑名单',
                    subtitle: '勾选的应用将被完全隔离，Agent 无法读取或操作。',
                    emptyText: '暂无黑名单应用',
                    readList: (p) => p.blockedPackages,
                    writeList: (p, next) => p.copyWith(blockedPackages: next),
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
              ? () => _openAppPickerSheet(
                    title: '始终允许名单',
                    subtitle: '仅可在此手动维护；任务运行期间不允许新增信任应用。',
                    emptyText: '暂无始终允许应用',
                    readList: (p) => p.alwaysAllowedPackages,
                    writeList: (p, next) =>
                        p.copyWith(alwaysAllowedPackages: next),
                    blockAdditionsDuringActiveTask: true,
                  )
              : null,
        ),
        AppSettingsRow(
          key: const ValueKey('labs-phone-advanced-entry'),
          title: '高级安全与诊断',
          description: '本机能力自检、系统设置与敏感写入硬限制开关',
          trailing: Text(
            unlockCount > 0 ? '已解除 $unlockCount 项' : '自检与硬限制',
            style: context.uiText(
              AppTextRole.body,
              color: unlockCount > 0
                  ? spec.semantic.state.warning
                  : spec.secondaryText,
            ),
          ),
          onTap: _openAdvancedPage,
        ),
      ],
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
          '系统显示已开启但进程被回收，请点击前往无障碍设置关闭后重开',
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

  String _activeTaskBannerText(LabsPhoneStatus status) {
    final pkg = status.foregroundPackage;
    if (status.paused) {
      return pkg == null ? '任务已暂停，等待人工接管或恢复' : '任务已暂停 · $pkg';
    }
    return pkg == null ? '正在执行本机操控任务，可随时点击急停' : '正在操作 $pkg，可随时点击急停';
  }
}

/// Level-3 subpage housing Self-Check diagnostics and Hard Boundary Unlocks.
class LabsPhoneAdvancedSettingsPage extends ConsumerStatefulWidget {
  const LabsPhoneAdvancedSettingsPage({super.key});

  @override
  ConsumerState<LabsPhoneAdvancedSettingsPage> createState() =>
      _LabsPhoneAdvancedSettingsPageState();
}

class _LabsPhoneAdvancedSettingsPageState
    extends ConsumerState<LabsPhoneAdvancedSettingsPage> {
  void _showSnackBar(String message) {
    final messenger = ScaffoldMessenger.maybeOf(context);
    messenger
      ?..clearSnackBars()
      ..showSnackBar(SnackBar(content: Text(message)));
  }

  Future<void> _runSelfCheck() async {
    final report =
        await ref.read(labsPhoneStatusProvider.notifier).runSelfCheck();
    if (!mounted || report == null) return;
    _showSnackBar(report.ok ? '本机自检全部通过' : '自检发现异常项，请查看详情');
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
    if (status.activeTask && !currentValue) return null;
    return (nextValue) => _handleHardUnlockToggle(
          status: status,
          nextValue: nextValue,
          title: title,
          riskDescription: riskDescription,
          apply: apply,
        );
  }

  @override
  Widget build(BuildContext context) {
    final state = ref.watch(labsPhoneStatusProvider);
    final status = state.status;
    final policies = status.policies;
    final spec = context.appThemeSpec;
    final gap = spec.core.spacing;

    return AppPageScaffold(
      title: '高级安全与诊断',
      headerStyle: AppPageHeaderStyle.nested,
      bodyPadding: EdgeInsets.zero,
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
            AppSectionGroup(
              key: const ValueKey('labs-phone-self-check-section'),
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
            AppSectionGroup(
              key: const ValueKey('labs-phone-hard-unlocks-section'),
              title: '硬安全边界解除',
              summary: status.activeTask
                  ? '任务运行期间已锁定硬限制，禁止放宽边界。请先停止当前任务后再调整。'
                  : '默认全部关闭。解除以下硬限制会显著提高误操作风险，开启前需二次确认。',
              showDividers: true,
              children: [
                AppSettingsRow.toggle(
                  key: const ValueKey('labs-phone-unlock-system-settings'),
                  title: '允许进入系统设置',
                  description: '允许读取和操作 Android 系统设置页（可能变更权限或网络配置）。',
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
                  title: '允许敏感写入',
                  description: '允许读取或输入密码框、支付与验证码受保护输入区域。',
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
              if (i > 0)
                Divider(height: gap.md, thickness: 1, color: spec.divider),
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

class _AppPickerPackageSheet extends ConsumerStatefulWidget {
  const _AppPickerPackageSheet({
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
  ConsumerState<_AppPickerPackageSheet> createState() =>
      _AppPickerPackageSheetState();
}

class _AppPickerPackageSheetState
    extends ConsumerState<_AppPickerPackageSheet> {
  static final _packagePattern = RegExp(
    r'^[a-zA-Z][a-zA-Z0-9_]*(\.[a-zA-Z][a-zA-Z0-9_]*)+$',
  );

  final _searchController = TextEditingController();
  final _manualController = TextEditingController();
  List<LabsInstalledApp> _installedApps = const <LabsInstalledApp>[];
  bool _loadingApps = true;
  String _query = '';
  String? _inputError;
  String? _submitError;
  bool _saving = false;

  @override
  void initState() {
    super.initState();
    unawaited(_loadInstalledApps());
  }

  @override
  void dispose() {
    _searchController.dispose();
    _manualController.dispose();
    super.dispose();
  }

  Future<void> _loadInstalledApps() async {
    try {
      final apps =
          await ref.read(labsPhoneChannelProvider).listInstalledApps();
      if (!mounted) return;
      final sorted = List<LabsInstalledApp>.from(apps)
        ..sort((a, b) => a.label.toLowerCase().compareTo(b.label.toLowerCase()));
      setState(() {
        _installedApps = sorted;
        _loadingApps = false;
      });
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _installedApps = const <LabsInstalledApp>[];
        _loadingApps = false;
      });
    }
  }

  Future<void> _togglePackage(String pkg, bool currentlySelected) async {
    if (currentlySelected) {
      await _removePackage(pkg);
      return;
    }
    final status = ref.read(labsPhoneStatusProvider).status;
    if (widget.blockAdditionsDuringActiveTask && status.activeTask) {
      setState(() => _submitError = '任务运行期间不允许放宽始终允许名单');
      return;
    }
    final current = widget.readList(status.policies);
    if (current.contains(pkg)) return;

    setState(() {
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
      if (!result.ok) {
        _submitError = result.error ?? '保存失败，请重试';
      }
    });
  }

  Future<void> _addManualPackage() async {
    final pkg = _manualController.text.trim();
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
        _manualController.clear();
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
    final selectedPackages = widget.readList(status.policies);
    final selectedSet = selectedPackages.toSet();
    final spec = context.appThemeSpec;
    final gap = spec.core.spacing;
    final additionsLocked =
        widget.blockAdditionsDuringActiveTask && status.activeTask;

    final normalizedQuery = _query.trim().toLowerCase();
    final filteredApps = normalizedQuery.isEmpty
        ? _installedApps
        : _installedApps
            .where(
              (app) =>
                  app.label.toLowerCase().contains(normalizedQuery) ||
                  app.packageName.toLowerCase().contains(normalizedQuery),
            )
            .toList(growable: false);

    final installedPkgSet =
        _installedApps.map((app) => app.packageName).toSet();
    final manualOnlySelected = selectedPackages
        .where((pkg) => !installedPkgSet.contains(pkg))
        .toList(growable: false);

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
            const AppAlert(message: '当前有任务正在运行，禁止新增始终允许应用。'),
            SizedBox(height: gap.sm),
          ],
          // Local search bar for installed apps
          TextFormField(
            key: const ValueKey('labs-phone-app-picker-search'),
            controller: _searchController,
            style: context.uiText(AppTextRole.body),
            textInputAction: TextInputAction.search,
            onChanged: (value) => setState(() => _query = value),
            decoration: InputDecoration(
              hintText: '搜索应用名称或包名',
              prefixIcon: Padding(
                padding: EdgeInsets.symmetric(horizontal: gap.sm),
                child: AppIcon(
                  LucideIcons.search,
                  size: AppIconSize.sm,
                  color: spec.secondaryText,
                ),
              ),
              prefixIconConstraints: const BoxConstraints(
                minWidth: 36,
                minHeight: 36,
              ),
              suffixIcon: _query.isNotEmpty
                  ? IconButton(
                      key: const ValueKey('labs-phone-app-picker-clear-search'),
                      tooltip: '清空搜索',
                      constraints: const BoxConstraints(
                        minWidth: 44,
                        minHeight: 44,
                      ),
                      onPressed: () {
                        _searchController.clear();
                        setState(() => _query = '');
                      },
                      icon: AppIcon(
                        LucideIcons.x,
                        size: AppIconSize.sm,
                        color: spec.secondaryText,
                      ),
                    )
                  : null,
            ),
          ),
          SizedBox(height: gap.md),

          // Installed apps selectable list
          if (_loadingApps)
            Padding(
              padding: EdgeInsets.symmetric(vertical: gap.lg),
              child: Center(
                child: Text(
                  '正在读取已安装应用…',
                  style: context.uiText(
                    AppTextRole.caption,
                    color: spec.secondaryText,
                  ),
                ),
              ),
            )
          else if (filteredApps.isNotEmpty)
            AppSurface(
              key: const ValueKey('labs-phone-app-picker-list'),
              role: AppSurfaceRole.group,
              padding: EdgeInsets.symmetric(vertical: gap.xxs),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  for (var i = 0; i < filteredApps.length; i++) ...[
                    if (i > 0)
                      Divider(height: 1, thickness: 1, color: spec.divider),
                    _InstalledAppPickerRow(
                      key: ValueKey(
                        'labs-phone-app-item-${filteredApps[i].packageName}',
                      ),
                      app: filteredApps[i],
                      selected:
                          selectedSet.contains(filteredApps[i].packageName),
                      enabled: !_saving &&
                          !(additionsLocked &&
                              !selectedSet
                                  .contains(filteredApps[i].packageName)),
                      onTap: () => _togglePackage(
                        filteredApps[i].packageName,
                        selectedSet.contains(filteredApps[i].packageName),
                      ),
                    ),
                  ],
                ],
              ),
            )
          else if (_installedApps.isNotEmpty && normalizedQuery.isNotEmpty)
            Padding(
              padding: EdgeInsets.symmetric(vertical: gap.md),
              child: Text(
                '未找到匹配「${_query.trim()}」的已安装应用',
                style: context.uiText(
                  AppTextRole.caption,
                  color: spec.secondaryText,
                ),
              ),
            ),

          if (manualOnlySelected.isNotEmpty) ...[
            SizedBox(height: gap.md),
            Text(
              '已添加包名',
              style: context.uiText(
                AppTextRole.caption,
                color: spec.secondaryText,
                weight: FontWeight.w500,
              ),
            ),
            SizedBox(height: gap.xs),
            AppSurface(
              role: AppSurfaceRole.group,
              padding: EdgeInsets.symmetric(horizontal: gap.md),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  for (var i = 0; i < manualOnlySelected.length; i++) ...[
                    if (i > 0)
                      Divider(height: 1, thickness: 1, color: spec.divider),
                    Row(
                      children: [
                        Expanded(
                          child: Padding(
                            padding: EdgeInsets.symmetric(vertical: gap.sm),
                            child: Text(
                              manualOnlySelected[i],
                              style: context.uiText(AppTextRole.body),
                            ),
                          ),
                        ),
                        IconButton(
                          key: ValueKey(
                            'labs-phone-remove-pkg-${manualOnlySelected[i]}',
                          ),
                          tooltip: '移除 ${manualOnlySelected[i]}',
                          constraints: const BoxConstraints(
                            minWidth: 44,
                            minHeight: 44,
                          ),
                          onPressed: _saving
                              ? null
                              : () => _removePackage(manualOnlySelected[i]),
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
          ] else if (!_loadingApps &&
              _installedApps.isEmpty &&
              selectedPackages.isEmpty) ...[
            Padding(
              padding: EdgeInsets.symmetric(vertical: gap.sm),
              child: Text(
                widget.emptyText,
                style: context.uiText(
                  AppTextRole.caption,
                  color: spec.secondaryText,
                ),
              ),
            ),
          ],

          SizedBox(height: gap.lg),
          // Fallback manual package entry
          AppTextInputField(
            inputKey: const ValueKey('labs-phone-package-input'),
            label: '手动添加包名',
            hintText: '例如 com.sankuai.meituan',
            controller: _manualController,
            enabled: !_saving && !additionsLocked,
            errorText: _inputError,
            textInputAction: TextInputAction.done,
            onChanged: (_) {
              if (_inputError != null) {
                setState(() => _inputError = null);
              }
            },
            onFieldSubmitted: (_) => _addManualPackage(),
          ),
          SizedBox(height: gap.sm),
          SizedBox(
            height: 44,
            child: FilledButton(
              key: const ValueKey('labs-phone-package-add-button'),
              onPressed: _saving || additionsLocked ? null : _addManualPackage,
              child: Text(_saving ? '保存中' : '添加包名'),
            ),
          ),
        ],
      ),
    );
  }
}

class _InstalledAppPickerRow extends StatelessWidget {
  const _InstalledAppPickerRow({
    super.key,
    required this.app,
    required this.selected,
    required this.enabled,
    required this.onTap,
  });

  final LabsInstalledApp app;
  final bool selected;
  final bool enabled;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final spec = context.appThemeSpec;
    final gap = spec.core.spacing;
    final radius = BorderRadius.circular(spec.core.radius.md);

    return Semantics(
      checked: selected,
      enabled: enabled,
      button: true,
      child: AppPressFeedback(
        enabled: enabled,
        pressedScale: 1,
        shape: RoundedRectangleBorder(borderRadius: radius),
        child: Material(
          type: MaterialType.transparency,
          child: InkWell(
            onTap: enabled ? onTap : null,
            borderRadius: radius,
            highlightColor: Colors.transparent,
            child: ConstrainedBox(
              constraints: const BoxConstraints(minHeight: 52),
              child: Padding(
                padding: EdgeInsets.symmetric(
                  horizontal: gap.md,
                  vertical: gap.sm,
                ),
                child: Row(
                  spacing: gap.sm,
                  children: [
                    AppIcon(
                      selected ? LucideIcons.squareCheck : LucideIcons.square,
                      size: AppIconSize.md,
                      color: selected
                          ? spec.semantic.interaction.focus
                          : spec.secondaryText,
                    ),
                    Expanded(
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        crossAxisAlignment: CrossAxisAlignment.start,
                        spacing: gap.xxs,
                        children: [
                          Text(
                            app.label,
                            style: context.uiText(AppTextRole.rowTitle),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                          ),
                          Text(
                            app.packageName,
                            style: context.uiText(
                              AppTextRole.caption,
                              color: spec.secondaryText,
                            ),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
