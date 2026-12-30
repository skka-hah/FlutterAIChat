enum ToolExecutionStatus {
  success,
  failure,
}

/// What the host actually verified, independently of the tool call lifecycle.
enum ExternalActionOutcome {
  opened('已打开'),
  calendarOpened('已打开日历'),
  copied('已复制'),
  shareInitiated('已发起'),
  cancelled('已取消'),
  created('已创建'),
  unconfirmed('未确认'),
  failed('失败');

  const ExternalActionOutcome(this.label);

  /// Compact badge for the outcome in chat.
  final String label;
}

/// Tool results carry one compact UI summary plus structured result data.
/// Planner-visible semantics must be projected from `data` via transcript
/// replay instead of reading summary text directly.
class ToolResult {
  /// Stable runtime tool name, used for UI rendering, analytics, and
  /// downstream routing decisions after execution completes.
  final String toolName;

  /// Coarse execution outcome consumed by orchestration and presentation
  /// layers to distinguish success paths from failure paths.
  final ToolExecutionStatus status;

  /// Compact user-facing summary shown in the transcript timeline and cards.
  /// This field is only for UI/presentation surfaces.
  final String summary;

  /// Structured tool payload for machine consumption, such as file metadata,
  /// search hits, identifiers, or other typed execution details.
  final Map<String, dynamic> data;

  /// Optional execution policy label captured at execution time when the tool
  /// result needs to remember whether it was auto-run, confirmed, or blocked.
  final String? executionPolicy;

  /// Snapshotted access decision and related policy metadata used by UI and
  /// debugging surfaces to explain why a tool was or was not allowed to run.
  final Map<String, dynamic>? toolAccess;

  /// Stable machine-readable failure code. This should be short and suitable
  /// for retries, branching logic, and error presentation decisions.
  final String? errorMessage;

  /// Provider-native tool call id used to pair this result back to the
  /// originating assistant tool_call during continuation requests.
  final String? providerCallId;

  const ToolResult({
    required this.toolName,
    required this.status,
    String? summary,
    Map<String, dynamic>? data,
    this.executionPolicy,
    this.toolAccess,
    this.errorMessage,
    this.providerCallId,
  })  : summary = summary ?? '',
        data = data ?? const {};

  /// The host returned no evidence. Execution may have already had an effect.
  const ToolResult.missing({required String toolName})
      : this(
          toolName: toolName,
          status: ToolExecutionStatus.failure,
          summary: '未收到工具执行结果',
          errorMessage: 'tool_execution_failed',
          data: const {'outcome': 'unconfirmed'},
        );

  /// The owning execution stopped before this operation took effect.
  const ToolResult.notExecutedAfterStop({required String toolName})
      : this(
          toolName: toolName,
          status: ToolExecutionStatus.failure,
          summary: '已停止，工具未执行',
          errorMessage: 'tool_not_executed',
          data: const {'reason': 'turn_cancelled'},
        );

  /// The planner proposed this call, but the executor stopped before it ran.
  bool get isSkipped => errorMessage == 'tool_not_executed';

  /// Whether this result belongs to an external-action tool family.
  bool get isOutcomeTool {
    switch (toolName.trim()) {
      case 'create_reminder':
      case 'create_calendar_event':
      case 'share_result':
      case 'Write':
      case 'Edit':
      case 'Delete':
        return true;
      default:
        return false;
    }
  }

  /// Whether the failure should be promoted to a richer exception card.
  bool get shouldShowExceptionCard {
    if (status != ToolExecutionStatus.failure ||
        isSkipped ||
        errorMessage == 'tool_cancelled') {
      return false;
    }

    if (isOutcomeTool) {
      return true;
    }

    switch ((errorMessage ?? '').trim()) {
      case 'missing_api_key':
      case 'invalid_due_at':
      case 'invalid_start_at':
      case 'invalid_end_at':
      case 'share_unavailable':
      case 'share_failed':
      case 'unsupported_tool':
      case 'tool_blocked':
        return true;
      default:
        return false;
    }
  }

  /// Identifier returned by a host that actually saved a reminder or event.
  String? get createdItemId {
    final id = switch (toolName.trim()) {
      'create_reminder' => data['reminderId'],
      'create_calendar_event' => data['eventId'],
      _ => null,
    };
    if (id is! String && id is! int) return null;
    final value = id.toString().trim();
    return value.isEmpty ? null : value;
  }

  /// Derive the same evidence level on live and replayed tool results.
  /// Dismissal and clipboard fallback both finish the call without completing
  /// the user's original request.
  ExternalActionOutcome? get externalActionOutcome {
    if (isSkipped) return null;
    final name = toolName.trim();
    if (name != 'create_reminder' &&
        name != 'create_calendar_event' &&
        name != 'share_result') {
      return null;
    }
    if (errorMessage == 'tool_cancelled') {
      return ExternalActionOutcome.cancelled;
    }
    if (data['outcome'] == 'unconfirmed') {
      return ExternalActionOutcome.unconfirmed;
    }
    if (status == ToolExecutionStatus.failure) {
      return ExternalActionOutcome.failed;
    }
    if (name == 'share_result') {
      return switch (data['shareStatus']) {
        'success' => ExternalActionOutcome.shareInitiated,
        'dismissed' => ExternalActionOutcome.cancelled,
        'unavailable' => ExternalActionOutcome.failed,
        _ => ExternalActionOutcome.unconfirmed,
      };
    }
    if (data['launchMode'] == 'clipboard_fallback' ||
        data['fallbackAction'] == 'clipboard') {
      return ExternalActionOutcome.copied;
    }
    if (data['launchStatus'] == 'launched') {
      return data['launchMode'] == 'calendar_fallback'
          ? ExternalActionOutcome.calendarOpened
          : ExternalActionOutcome.opened;
    }
    if (data['launchStatus'] == 'failed' ||
        data['launchStatus'] == 'unavailable') {
      return ExternalActionOutcome.failed;
    }
    return createdItemId != null
        ? ExternalActionOutcome.created
        : ExternalActionOutcome.unconfirmed;
  }

  /// Compact localized status label for tool result surfaces.
  String get statusLabel {
    if (isSkipped) return '未执行';
    if (errorMessage == 'tool_cancelled') return '已取消';
    return externalActionOutcome?.label ??
        (status == ToolExecutionStatus.success ? '完成' : '失败');
  }

  /// Backward-compatible alias for callers that still expect legacy naming.
  String get displayText => summary;

  /// Backward-compatible alias for callers that still refer to structured
  /// result data as `payload`.
  Map<String, dynamic> get payload => data;

  /// Resolves the effective execution policy, preferring the runtime snapshot
  /// because it reflects the final policy state visible to the user.
  String? get resolvedExecutionPolicy {
    final snapshotPolicy = toolAccess?['executionPolicy'];
    if (snapshotPolicy is String && snapshotPolicy.trim().isNotEmpty) {
      return snapshotPolicy.trim();
    }
    if (executionPolicy == null || executionPolicy!.trim().isEmpty) {
      return null;
    }
    return executionPolicy!.trim();
  }

  Map<String, dynamic> toJson() {
    return {
      'toolName': toolName,
      'status': status.name,
      'summary': summary,
      'data': data,
      if (resolvedExecutionPolicy != null && toolAccess == null)
        'executionPolicy': resolvedExecutionPolicy,
      if (toolAccess != null) 'toolAccess': toolAccess,
      'errorMessage': errorMessage,
      if ((providerCallId ?? '').trim().isNotEmpty)
        'providerCallId': providerCallId!.trim(),
    };
  }

  factory ToolResult.fromJson(Map<String, dynamic> json) {
    return ToolResult(
      toolName: json['toolName'] as String? ?? '',
      status: json['status'] == ToolExecutionStatus.success.name
          ? ToolExecutionStatus.success
          : ToolExecutionStatus.failure,
      summary: json['summary'] as String? ?? '',
      data: json['data'] is Map<String, dynamic>
          ? json['data'] as Map<String, dynamic>
          : json['data'] is Map
              ? Map<String, dynamic>.from(json['data'] as Map<dynamic, dynamic>)
              : const {},
      executionPolicy: json['executionPolicy'] as String? ??
          (json['toolAccess'] is Map
              ? (Map<String, dynamic>.from(json['toolAccess']
                  as Map<dynamic, dynamic>))['executionPolicy'] as String?
              : null),
      toolAccess: json['toolAccess'] is Map<String, dynamic>
          ? json['toolAccess'] as Map<String, dynamic>
          : json['toolAccess'] is Map
              ? Map<String, dynamic>.from(
                  json['toolAccess'] as Map<dynamic, dynamic>)
              : null,
      errorMessage: json['errorMessage'] as String?,
      providerCallId: (json['providerCallId'] as String?)?.trim(),
    );
  }
}
