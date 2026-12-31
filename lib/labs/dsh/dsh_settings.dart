import 'package:ai_chat/theme/app_control_style.dart';
import 'package:ai_chat/theme/app_theme_context.dart';
import 'package:ai_chat/widgets/animations/action_mark.dart';
import 'package:ai_chat/widgets/settings/settings_activity.dart';
import 'package:ai_chat/widgets/shared/app_bottom_sheet.dart';
import 'package:ai_chat/widgets/shared/app_compact_switch.dart';
import 'package:ai_chat/widgets/shared/app_fields.dart';
import 'package:ai_chat/widgets/shared/app_icon.dart';
import 'package:ai_chat/widgets/shared/app_section_group.dart';
import 'package:ai_chat/widgets/shared/app_settings_row.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import 'dsh_connection_providers.dart';
import 'dsh_settings_controller.dart';

part 'dsh_connection_panel.dart';

/// Labs' permanent overview. The management sheet never owns the connection.
class DshSettings extends ConsumerWidget {
  const DshSettings({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final status = ref.watch(_statusProvider);
    final useDsh = status.verified && ref.watch(dshDefaultForNewChatsProvider);
    final gap = context.appThemeSpec.core.spacing;
    final showWorking = status.working && ModalRoute.isCurrentOf(context) == true;
    return AppSectionGroup(
      title: 'Agent 后端',
      children: [
        AppSettingsRow(
          key: const ValueKey('agent-backend-settings'),
          title: '新对话默认使用',
          description: status.summary,
          trailing: Row(
            mainAxisSize: MainAxisSize.min,
            spacing: gap.xs,
            children: [
              if (showWorking) _working,
              Flexible(
                child: Text(
                  useDsh ? 'DSH' : '本地 Agent',
                  style: context.uiText(AppTextRole.caption,
                      color: context.appThemeSpec.secondaryText),
                ),
              ),
            ],
          ),
          onTap: () => showAppBottomSheet<void>(
            context: context,
            title: 'Agent 后端',
            mode: AppBottomSheetMode.adaptive,
            body: const _ManagementSheet(),
          ),
        ),
      ],
    );
  }
}

const _working = RepaintBoundary(
    key: ValueKey('dsh-settings-progress'),
    child: ActionMark(glyph: ActionGlyph.process, running: true));

final _statusProvider = Provider((ref) {
  final connection = ref.watch(dshDebugConnectionProvider);
  return _Status(
    connection,
    ref.watch(dshAndroidHostStatusProvider),
    connection == null ? null : ref.watch(dshConnectionVerificationProvider),
    ref.watch(dshSettingsControllerProvider),
    ref.watch(dshVerifiedProvider),
    ref.watch(dshHostExitedProvider),
  );
});

/// Resolve one label and one progress indicator for an operation, even when
/// the management sheet is dismissed while the Android host is starting.
class _Status {
  const _Status(this.connection, this.host, this.verification, this.action,
      this.verified, this.exited);
  final DshDebugConnection? connection;
  final AsyncValue<DshHostStatus> host;
  final AsyncValue<void>? verification;
  final DshSettingsAction action;

  bool get embedded => connection?.isEmbedded == true;
  final bool verified;
  final bool exited;
  bool get verifying => verification?.isLoading == true;
  bool get working => action.pending || verifying || host.isLoading;
  String? get hostIssue => host.isLoading
      ? '正在检查端内 DSH'
      : switch (host.valueOrNull) {
          DshHostStatus.ready => null,
          DshHostStatus.missing => '此安装包未包含端内 DSH',
          DshHostStatus.unsupported => '此设备不支持端内 DSH',
          DshHostStatus.invalid => '端内 DSH 文件校验失败',
          null => '无法检查端内 DSH',
        };

  String? get actionMessage => switch (action) {
        DshSettingsAction.starting => '正在启动端内 DSH',
        DshSettingsAction.stopping => '正在停止端内 DSH',
        DshSettingsAction.saving => '正在保存密钥',
        DshSettingsAction.startFailed => '端内 DSH 启动失败，请重试',
        DshSettingsAction.stopFailed => '端内 DSH 停止失败，请重试',
        DshSettingsAction.saveFailed => '密钥保存失败，请重试',
        DshSettingsAction.idle => null,
      };

  String get verificationLabel => verifying
      ? '正在验证'
      : verified
          ? '已验证'
          : '验证失败';

  String get summary {
    if (actionMessage != null) return actionMessage!;
    if (connection == null) {
      return exited ? '端内 DSH 已退出，请重新启动' : hostIssue ?? 'DSH 未连接';
    }
    final origin = embedded
        ? connection!.usedFallback
            ? '端内 DSH · 已回退版本'
            : '端内 DSH'
        : '远端 DSH · ${connection!.origin.host}';
    return '$origin · $verificationLabel';
  }
}
