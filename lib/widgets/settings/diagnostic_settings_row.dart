import 'package:flutter/material.dart';

import '../../utils/diagnostics/diagnostic_upload.dart';
import '../shared/app_compact_switch.dart';
import 'settings_row.dart';

/// One optional privacy setting, available only on provisioned installations.
class DiagnosticSettingsRow extends StatefulWidget {
  const DiagnosticSettingsRow({required this.upload, super.key});

  /// The installation's durable consent state.
  final DiagnosticUpload upload;

  @override
  State<DiagnosticSettingsRow> createState() => _DiagnosticSettingsRowState();
}

class _DiagnosticSettingsRowState extends State<DiagnosticSettingsRow> {
  bool _saving = false;

  Future<void> _toggle(bool value) async {
    if (_saving) return;
    setState(() => _saving = true);
    try {
      await widget.upload.setEnabled(value);
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final upload = widget.upload;
    return ListenableBuilder(
      listenable: upload,
      builder: (context, _) {
        // Network retries are automatic. Only failures that require a privacy
        // decision should interrupt the user.
        final retryClose = upload.issue == UploadIssue.optOutFailed ||
            upload.issue == UploadIssue.cleanupFailed;
        final message = switch (upload.issue) {
          UploadIssue.optOutFailed => '关闭设置未保存，重启后可能恢复。请重试。',
          UploadIssue.cleanupFailed => '已关闭，部分本机记录未清除。请重试。',
          UploadIssue.localStorage when !upload.enabled => '设置未保存，请检查可用空间后重试。',
          _ => '分享脱敏信息，帮助排查问题。不含聊天内容、文件和密钥。',
        };
        return Column(mainAxisSize: MainAxisSize.min, children: [
          SettingsRow.toggle(
            title: '诊断日志',
            subtitle: message,
            leading: const Icon(Icons.monitor_heart_outlined),
            trailing: AppCompactSwitch(
              value: upload.enabled,
              onChanged: _saving || retryClose ? null : _toggle,
            ),
          ),
          if (retryClose)
            TextButton(
              onPressed: _saving ? null : () => _toggle(false),
              child: const Text('重试关闭并清空'),
            ),
        ]);
      },
    );
  }
}
