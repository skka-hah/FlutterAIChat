import 'package:flutter/material.dart';

import '../../theme/app_control_style.dart';
import '../../theme/app_theme_context.dart';
import '../../utils/diagnostics/diagnostic_upload.dart';
import '../shared/app_bottom_sheet.dart';
import '../shared/app_compact_switch.dart';
import 'settings_row.dart';

/// Consent and delivery status, available only on a provisioned installation.
class DiagnosticSettingsRow extends StatelessWidget {
  const DiagnosticSettingsRow({required this.upload, super.key});

  /// Process-wide diagnostics outbox.
  final DiagnosticUpload upload;

  @override
  Widget build(BuildContext context) => ListenableBuilder(
        listenable: upload,
        builder: (context, _) => SettingsRow(
          title: '诊断日志',
          leading: const Icon(Icons.monitor_heart_outlined),
          trailing: Text(
            upload.issue != null
                ? '请检查'
                : upload.enabled
                    ? '上传中'
                    : '已关闭',
            style:
                context.uiType(13, color: context.appThemeSpec.secondaryText),
          ),
          onTap: () => showAppBottomSheet<void>(
            context: context,
            title: '诊断日志',
            mode: AppBottomSheetMode.adaptive,
            body: _UploadOptions(upload: upload),
          ),
        ),
      );
}

class _UploadOptions extends StatefulWidget {
  const _UploadOptions({required this.upload});
  final DiagnosticUpload upload;

  @override
  State<_UploadOptions> createState() => _UploadOptionsState();
}

class _UploadOptionsState extends State<_UploadOptions> {
  bool _saving = false;
  bool _sending = false;

  Future<void> _toggle(bool value) async {
    setState(() => _saving = true);
    await widget.upload.setEnabled(value);
    if (mounted) setState(() => _saving = false);
  }

  Future<void> _flush() async {
    setState(() => _sending = true);
    await widget.upload.flush();
    if (mounted) setState(() => _sending = false);
  }

  @override
  Widget build(BuildContext context) {
    final upload = widget.upload;
    final spacing = context.appThemeSpec.core.spacing;
    return ListenableBuilder(
      listenable: upload,
      builder: (context, _) {
        final last = upload.lastSuccess;
        final problem = switch (upload.issue) {
          UploadIssue.localStorage => '本机存储异常，请检查可用空间。',
          UploadIssue.optOutFailed => '上传已暂停，关闭设置未能保存。请重试，否则重启后可能继续上传。',
          UploadIssue.cleanupFailed => '已停止上传，清空本机待传记录失败。请重试。',
          UploadIssue.credentials => '写入凭据失效，请重新配置后重启应用。',
          UploadIssue.temporarilyUnavailable => '暂时无法上传，稍后将自动重试。',
          null => null,
        };
        return SingleChildScrollView(
          padding: EdgeInsets.symmetric(
              horizontal: spacing.lg, vertical: spacing.sm),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              SettingsRow.toggle(
                title: '持续上传脱敏日志',
                leading: const Icon(Icons.cloud_upload_outlined),
                trailing: AppCompactSwitch(
                    value: upload.enabled, onChanged: _saving ? null : _toggle),
              ),
              Text(
                  '开启后，所有新日志的事件类型、会话编号、用量和耗时将发送到 Axiom 美国东部，保留 30 天。聊天内容、文件、密钥和设备标识不会上传。',
                  style: context.uiType(14)),
              SizedBox(height: spacing.sm),
              Text('关闭会清空待传记录，云端记录到期删除。', style: context.captionStyle),
              if (problem != null) ...[
                SizedBox(height: spacing.md),
                Semantics(
                    liveRegion: true,
                    child: Text(problem, style: context.uiType(14))),
                if (upload.issue == UploadIssue.optOutFailed ||
                    upload.issue == UploadIssue.cleanupFailed)
                  TextButton(
                      onPressed: _saving ? null : () => _toggle(false),
                      child: const Text('重试关闭并清空')),
              ],
              if (upload.enabled) ...[
                SizedBox(height: spacing.md),
                Text(
                    [
                      '待上传 ${upload.pending} 条',
                      if (last != null)
                        '上次成功 ${TimeOfDay.fromDateTime(last).format(context)}',
                      if (upload.discarded > 0) '本次启动丢弃 ${upload.discarded} 条',
                    ].join(' · '),
                    style: context.captionStyle),
                if (upload.pending > 0)
                  TextButton(
                      onPressed: _sending ? null : _flush,
                      child: Text(_sending ? '正在上传…' : '立即上传')),
              ],
              SizedBox(height: spacing.lg),
            ],
          ),
        );
      },
    );
  }
}
