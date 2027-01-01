import 'package:flutter/material.dart';

import '../../models/chat/tool_workflow_step.dart';
import '../../models/chat_message.dart';
import '../../models/tool/tool_result.dart';
import '../../services/tool_ui_renderer_registry.dart';
import '../../services/workspace/workspace_display_path.dart';
import '../../theme/app_theme_spec.dart';
import '../../theme/app_spacing.dart';
import 'tool_activity_line.dart';

typedef CompactToolRowWorkflowMapper = CompactToolRowModel Function(
    List<ToolWorkflowStep> steps);
typedef CompactToolRowResultMapper = CompactToolRowModel Function(
  ToolResult result,
);

/// 紧凑工具行的语义状态。
///
/// 这里只保留"成功 / 警告 / 进行中"三档语义，颜色在 `CompactToolRow.build`
/// 时再通过当前 `AppThemeSpec` 解析，确保主题切换后所有 Compact 卡片
/// （Read / LS / Grep / Glob / guideline 等）的状态色都跟随主题。
enum CompactToolRowStatus {
  running,
  success,
  warning,
}

class CompactToolRowModel {
  const CompactToolRowModel({
    required this.actionLabel,
    required this.primaryText,
    required this.statusLabel,
    required this.status,
    this.isRunning = false,
    this.targetHint,
  });

  /// Low-noise verb that tells the user what kind of tool action happened.
  final String actionLabel;

  /// Core target text shown after the action label.
  final String primaryText;

  /// Optional readable label for a target that can be truncated on mobile.
  final String? targetHint;

  /// Compact state label shown on the right side of the row.
  final String statusLabel;

  /// 语义状态，由 widget 在 build 时映射到主题状态色 token。
  final CompactToolRowStatus status;

  /// Whether the row represents a running workflow item.
  final bool isRunning;
}

/// 把语义状态映射到当前主题的状态色 token。
Color compactToolRowStatusColor(
  BuildContext context,
  CompactToolRowStatus status,
) {
  final colors = Theme.of(context).extension<AppThemeSpec>()!;
  switch (status) {
    case CompactToolRowStatus.running:
      return colors.workflowRunning;
    case CompactToolRowStatus.success:
      return colors.workflowSuccess;
    case CompactToolRowStatus.warning:
      return colors.workflowWarning;
  }
}

class CompactToolRow extends StatelessWidget {
  const CompactToolRow({
    super.key,
    required this.model,
    required this.toolName,
  });

  final CompactToolRowModel model;

  /// Tool identity is independent of workspace path formatting.
  final String toolName;

  @override
  Widget build(BuildContext context) {
    final spacing = Theme.of(context).extension<AppSpacing>()!;
    return Padding(
      padding:
          EdgeInsets.symmetric(horizontal: spacing.sm, vertical: spacing.xs),
      child: ToolActivityLine(
        action: model.actionLabel,
        target: model.primaryText,
        targetHint: model.targetHint,
        toolName: toolName,
        status: model.statusLabel,
        statusColor: compactToolRowStatusColor(context, model.status),
        running: model.isRunning,
      ),
    );
  }
}

class CompactToolRowToolUiRenderer extends ToolUiRenderer {
  const CompactToolRowToolUiRenderer({
    required this.toolName,
    required this.workflowMapper,
    required this.resultMapper,
  });

  final String toolName;
  final CompactToolRowWorkflowMapper workflowMapper;
  final CompactToolRowResultMapper resultMapper;

  @override
  Widget? buildResult(
    BuildContext context, {
    required ToolResult result,
    required ChatMessage? sourceMessage,
  }) {
    return CompactToolRow(
        toolName: result.toolName, model: resultMapper(result));
  }

  @override
  Widget? buildWorkflowStep(
    BuildContext context, {
    required List<ToolWorkflowStep> steps,
    required ChatMessage? sourceMessage,
    required bool isExpanded,
    required VoidCallback? onTap,
  }) {
    return CompactToolRow(toolName: toolName, model: workflowMapper(steps));
  }

  @override
  bool supportsResult(String toolName) => toolName.trim() == this.toolName;

  @override
  bool supportsWorkflowStep(String toolName) =>
      toolName.trim() == this.toolName;
}

/// Compact row renderers for shared host-capability tools (on-demand location
/// and on-device vision). Summaries are sanitized so raw coordinates, full OCR
/// text, and untrusted barcode payloads never flood the timeline row.
const List<CompactToolRowToolUiRenderer> hostCapabilityCompactToolRenderers = [
  CompactToolRowToolUiRenderer(
    toolName: 'get_current_location',
    workflowMapper: buildGetCurrentLocationWorkflowRow,
    resultMapper: buildGetCurrentLocationResultRow,
  ),
  CompactToolRowToolUiRenderer(
    toolName: 'extract_image_text',
    workflowMapper: buildExtractImageTextWorkflowRow,
    resultMapper: buildExtractImageTextResultRow,
  ),
  CompactToolRowToolUiRenderer(
    toolName: 'scan_image_code',
    workflowMapper: buildScanImageCodeWorkflowRow,
    resultMapper: buildScanImageCodeResultRow,
  ),
];

final RegExp _rawCoordPattern = RegExp(r'-?\d{1,3}\.\d{3,}');

/// Builds a sanitized compact workflow row for `get_current_location`.
CompactToolRowModel buildGetCurrentLocationWorkflowRow(
  List<ToolWorkflowStep> steps,
) {
  final latestStep = steps.isEmpty ? null : steps.last;
  final details = latestStep?.details ?? const <String, dynamic>{};
  final isCompleted = latestStep?.status == ToolWorkflowStepStatus.completed;
  final primaryText = isCompleted && _hasLocationOutcomeData(details)
      ? _formatLocationOutcomeSummary(details)
      : _formatLocationRequestSummary(details);
  return CompactToolRowModel(
    actionLabel: '定位',
    primaryText: primaryText,
    statusLabel:
        latestStep == null ? '已提议' : _compactStepStatusLabel(latestStep),
    status: _compactStepStatus(latestStep),
    isRunning: latestStep?.status == ToolWorkflowStepStatus.running,
  );
}

/// Builds a sanitized compact result row for `get_current_location`.
CompactToolRowModel buildGetCurrentLocationResultRow(ToolResult result) {
  final primaryText = result.status == ToolExecutionStatus.success
      ? _formatLocationOutcomeSummary(result.data)
      : _formatLocationFailureSummary(result.data, result.errorMessage);
  return CompactToolRowModel(
    actionLabel: '定位',
    primaryText: primaryText,
    statusLabel: result.statusLabel,
    status: _compactResultStatus(result),
    isRunning: false,
  );
}

/// Builds a sanitized compact workflow row for `extract_image_text`.
CompactToolRowModel buildExtractImageTextWorkflowRow(
  List<ToolWorkflowStep> steps,
) {
  final latestStep = steps.isEmpty ? null : steps.last;
  final details = latestStep?.details ?? const <String, dynamic>{};
  final rawPath = _readImagePath(details);
  final displayPath = _compactImageDisplayHint(rawPath);
  final isCompleted = latestStep?.status == ToolWorkflowStepStatus.completed;
  final primaryText = isCompleted && _hasVisionOutcomeData(details)
      ? _formatOcrOutcomeSummary(details)
      : _compactImageName(rawPath);
  return CompactToolRowModel(
    actionLabel: '识别文字',
    primaryText: primaryText,
    targetHint: displayPath,
    statusLabel:
        latestStep == null ? '已提议' : _compactStepStatusLabel(latestStep),
    status: _compactStepStatus(latestStep),
    isRunning: latestStep?.status == ToolWorkflowStepStatus.running,
  );
}

/// Builds a sanitized compact result row for `extract_image_text`.
CompactToolRowModel buildExtractImageTextResultRow(ToolResult result) {
  final rawPath = _readImagePath(result.data);
  final primaryText = result.status == ToolExecutionStatus.success
      ? _formatOcrOutcomeSummary(result.data)
      : _formatVisionFailureSummary(
          result.data,
          result.errorMessage,
          fallback: '端侧文字识别失败',
          unavailableLabel: '当前平台不支持端侧 OCR',
        );
  return CompactToolRowModel(
    actionLabel: '识别文字',
    primaryText: primaryText,
    targetHint: _compactImageDisplayHint(rawPath),
    statusLabel: result.statusLabel,
    status: _compactResultStatus(result),
    isRunning: false,
  );
}

/// Builds a sanitized compact workflow row for `scan_image_code`.
CompactToolRowModel buildScanImageCodeWorkflowRow(
  List<ToolWorkflowStep> steps,
) {
  final latestStep = steps.isEmpty ? null : steps.last;
  final details = latestStep?.details ?? const <String, dynamic>{};
  final rawPath = _readImagePath(details);
  final displayPath = _compactImageDisplayHint(rawPath);
  final isCompleted = latestStep?.status == ToolWorkflowStepStatus.completed;
  final primaryText = isCompleted && _hasVisionOutcomeData(details)
      ? _formatBarcodeOutcomeSummary(details)
      : _compactImageName(rawPath);
  return CompactToolRowModel(
    actionLabel: '识别条码',
    primaryText: primaryText,
    targetHint: displayPath,
    statusLabel:
        latestStep == null ? '已提议' : _compactStepStatusLabel(latestStep),
    status: _compactStepStatus(latestStep),
    isRunning: latestStep?.status == ToolWorkflowStepStatus.running,
  );
}

/// Builds a sanitized compact result row for `scan_image_code`.
CompactToolRowModel buildScanImageCodeResultRow(ToolResult result) {
  final rawPath = _readImagePath(result.data);
  final primaryText = result.status == ToolExecutionStatus.success
      ? _formatBarcodeOutcomeSummary(result.data)
      : _formatVisionFailureSummary(
          result.data,
          result.errorMessage,
          fallback: '端侧条码识别失败',
          unavailableLabel: '当前平台不支持端侧条码识别',
        );
  return CompactToolRowModel(
    actionLabel: '识别条码',
    primaryText: primaryText,
    targetHint: _compactImageDisplayHint(rawPath),
    statusLabel: result.statusLabel,
    status: _compactResultStatus(result),
    isRunning: false,
  );
}

bool _hasLocationOutcomeData(Map<String, dynamic> data) =>
    data.containsKey('effectivePrecision') || data.containsKey('adminArea');

String _formatLocationRequestSummary(Map<String, dynamic> details) {
  final precision =
      (details['precision'] ?? details['requestedPrecision'] ?? '')
          .toString()
          .trim()
          .toLowerCase();
  final precisionLabel = precision == 'precise' ? '精确位置' : '大致位置';
  final rawReason = (details['reason'] ?? '').toString().trim();
  final sanitizedReason = _sanitizeLocationReason(rawReason);
  if (sanitizedReason == null) {
    return precisionLabel;
  }
  return '$precisionLabel · $sanitizedReason';
}

String _formatLocationOutcomeSummary(Map<String, dynamic> data) {
  final effective = (data['effectivePrecision'] ??
          data['requestedPrecision'] ??
          data['precision'] ??
          '')
      .toString()
      .trim()
      .toLowerCase();
  final downgraded = data['downgradedToCoarse'] == true;
  final precisionLabel = downgraded
      ? '已降级为大致位置'
      : effective == 'precise'
          ? '精确位置'
          : '大致位置';
  final adminAreaLabel = _extractAdminAreaLabel(data['adminArea']);
  if (adminAreaLabel != null) {
    return '$adminAreaLabel · $precisionLabel';
  }
  return precisionLabel;
}

String _formatLocationFailureSummary(
  Map<String, dynamic> data,
  String? errorMessage,
) {
  final code = (data['status'] ?? data['reason'] ?? errorMessage ?? '')
      .toString()
      .trim()
      .toLowerCase();
  return switch (code) {
    'permission_denied' => '未获得定位权限',
    'permission_permanently_denied' => '定位权限已关闭',
    'location_services_disabled' || 'service_disabled' => '系统定位未开启',
    'timeout' => '获取定位超时',
    'cancelled' => '已取消定位',
    'busy' => '正在处理其他定位请求',
    'unavailable' || 'unsupported' => '当前平台不支持定位',
    _ => '获取当前位置失败',
  };
}

String? _extractAdminAreaLabel(Object? rawArea) {
  if (rawArea is! Map) {
    return null;
  }
  String? readField(String key) {
    final value = rawArea[key];
    if (value is! String) return null;
    final trimmed = value.trim();
    return trimmed.isEmpty ? null : trimmed;
  }

  final city = readField('city');
  final district = readField('district');
  final province = readField('province');
  final country = readField('country');
  final parts = <String>[
    if (city != null) city,
    if (district != null && district != city) district,
    if (city == null && province != null) province,
    if (city == null && province == null && country != null) country,
  ];
  return parts.isEmpty ? null : parts.join(' ');
}

String? _sanitizeLocationReason(String rawReason) {
  if (rawReason.isEmpty || _rawCoordPattern.hasMatch(rawReason)) {
    return null;
  }
  final singleLine = rawReason.replaceAll(RegExp(r'\s+'), ' ').trim();
  if (singleLine.isEmpty) {
    return null;
  }
  final runes = singleLine.runes;
  if (runes.length <= 24) {
    return singleLine;
  }
  return '${String.fromCharCodes(runes.take(24))}…';
}

bool _hasVisionOutcomeData(Map<String, dynamic> data) =>
    data.containsKey('status') ||
    data.containsKey('text') ||
    data.containsKey('format');

String _formatOcrOutcomeSummary(Map<String, dynamic> data) {
  final status = (data['status'] ?? '').toString().trim().toLowerCase();
  if (status == 'not_found') {
    return '未识别到文字';
  }
  final rawText = (data['text'] ?? '').toString().trim();
  final charCount = rawText.runes.length;
  if (charCount == 0) {
    return '未识别到文字';
  }
  final rawLineCount = data['lineCount'];
  final lineCount = rawLineCount is int
      ? rawLineCount
      : data['lines'] is List
          ? (data['lines'] as List).length
          : 0;
  final truncated = data['truncated'] == true;
  final buffer = StringBuffer('识别 $charCount 字');
  if (lineCount > 1) {
    buffer.write(' · $lineCount 行');
  }
  if (truncated) {
    buffer.write('（已截断）');
  }
  return buffer.toString();
}

String _formatBarcodeOutcomeSummary(Map<String, dynamic> data) {
  final status = (data['status'] ?? '').toString().trim().toLowerCase();
  if (status == 'not_found') {
    return '未识别到二维码或条码';
  }
  final formatLabel = _formatBarcodeLabel((data['format'] ?? '').toString());
  final value = (data['value'] ?? '').toString();
  final valueLength = value.runes.length;
  if (valueLength > 0) {
    return '$formatLabel · $valueLength 字符';
  }
  return '已识别$formatLabel';
}

String _formatBarcodeLabel(String rawFormat) {
  final trimmed = rawFormat.trim();
  if (trimmed.isEmpty) {
    return '条码';
  }
  final normalized = trimmed.toLowerCase().replaceAll(RegExp(r'[\s_-]+'), '');
  return switch (normalized) {
    'qr' || 'qrcode' => '二维码',
    'ean13' => 'EAN-13',
    'ean8' => 'EAN-8',
    'upca' => 'UPC-A',
    'upce' => 'UPC-E',
    'code128' => 'CODE128',
    'code39' => 'CODE39',
    'code93' => 'CODE93',
    'pdf417' => 'PDF417',
    'datamatrix' => 'Data Matrix',
    'aztec' => 'Aztec',
    'itf' => 'ITF',
    _ => trimmed.toUpperCase(),
  };
}

String _formatVisionFailureSummary(
  Map<String, dynamic> data,
  String? errorMessage, {
  required String fallback,
  required String unavailableLabel,
}) {
  final code = (data['reason'] ?? errorMessage ?? data['status'] ?? '')
      .toString()
      .trim()
      .toLowerCase();
  return switch (code) {
    'vision_unavailable' || 'unavailable' => unavailableLabel,
    'image_too_large' => '图片超过 16 MiB 限制',
    'unsupported_image_format' => '不支持的图片格式',
    'file_not_found' => '图片文件不存在',
    'path_outside_workspace' => '图片超出当前工作区',
    'invalid_image_path' => '图片路径无效',
    'turn_cancelled' || 'tool_not_executed' => '已停止，未执行识别',
    _ => fallback,
  };
}

String _readImagePath(Map<String, dynamic> data) =>
    (data['imagePath'] ?? data['image_path'] ?? '').toString().trim();

String? _compactImageDisplayHint(String rawPath) {
  if (rawPath.isEmpty) {
    return null;
  }
  final display = workspaceDisplayPath(rawPath).trim();
  return display.isEmpty ? null : display;
}

String _compactImageName(String rawPath) {
  if (rawPath.isEmpty) {
    return '图片';
  }
  final normalized =
      workspaceDisplayPath(rawPath).trim().replaceAll('\\', '/');
  final segments = normalized
      .split('/')
      .where((segment) => segment.trim().isNotEmpty)
      .toList();
  return segments.isEmpty ? '图片' : segments.last;
}

String _compactStepStatusLabel(ToolWorkflowStep step) {
  switch (step.status) {
    case ToolWorkflowStepStatus.awaitingConfirmation:
      return '待确认';
    case ToolWorkflowStepStatus.running:
      return '执行中';
    case ToolWorkflowStepStatus.completed:
      return '完成';
    case ToolWorkflowStepStatus.failed:
      return '失败';
    case ToolWorkflowStepStatus.cancelled:
      return '已取消';
    case ToolWorkflowStepStatus.proposed:
      return '已提议';
  }
}

CompactToolRowStatus _compactStepStatus(ToolWorkflowStep? step) {
  switch (step?.status) {
    case ToolWorkflowStepStatus.completed:
      return CompactToolRowStatus.success;
    case ToolWorkflowStepStatus.failed:
    case ToolWorkflowStepStatus.cancelled:
      return CompactToolRowStatus.warning;
    case ToolWorkflowStepStatus.awaitingConfirmation:
    case ToolWorkflowStepStatus.running:
    case ToolWorkflowStepStatus.proposed:
    case null:
      return CompactToolRowStatus.running;
  }
}

CompactToolRowStatus _compactResultStatus(ToolResult result) {
  return result.status == ToolExecutionStatus.success
      ? CompactToolRowStatus.success
      : CompactToolRowStatus.warning;
}
