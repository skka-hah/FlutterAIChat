import '../../models/chat_message.dart';
import '../../models/tool/localized_tool_text.dart';
import '../../models/tool/tool_argument_property.dart';
import '../../models/tool/tool_argument_schema.dart';
import '../../models/tool/tool_definition.dart';
import '../../models/tool/tool_result.dart';
import '../../services/location/host_location_service.dart';
import '../core/tool_argument_resolution.dart';
import '../core/tool_execution_context.dart';
import '../core/tool_handler.dart';

/// Handles validation, normalization, and execution for `get_current_location`.
///
/// Location fixes are strictly ephemeral (`ephemeral: true`) and must never be
/// stored in long-term memory or persistent conversation summaries.
class GetCurrentLocationToolHandler extends ToolHandler {
  static const String toolName = 'get_current_location';
  static const int maxReasonRunes = 80;

  GetCurrentLocationToolHandler({
    required CurrentLocationReader locationReader,
  }) : _locationReader = locationReader;

  final CurrentLocationReader _locationReader;

  static const String _englishDescription =
      'Use this tool to obtain the user\'s current location on demand when '
      'answering nearby place, weather, or route-from-here requests. '
      'Prefer precision="coarse" (default, city/area level) for weather, city '
      'guides, or broad regional queries; request precision="precise" only when '
      'nearby walking distance or exact origin routing requires it. Provide a '
      'concise reason shown in the confirmation prompt. Returned coordinates '
      'are ephemeral for the current turn only—never store them in long-term '
      'memory or fabricate a location if permission is denied or unavailable.';

  static const String _chineseDescription =
      '按需获取用户当前位置的工具，适用于查询附近地点、本地天气或从当前位置出发的路线规划。'
      '查天气、城市攻略或大范围区域推荐时默认使用 precision="coarse"（城市/区域级）；'
      '仅在周边步行门店或精确出发导航确实需要时才使用 precision="precise"。'
      '可提供简短的 reason 说明定位用途以展示在确认卡片中。'
      '返回的位置仅限本轮临时使用，严禁写入长期记忆；若权限被拒或定位不可用，严禁编造坐标或城市。';

  @override
  ToolDefinition get definition => const ToolDefinition(
        name: toolName,
        title: 'Get Current Location',
        localizedTitle: LocalizedToolText(
          english: 'Get Current Location',
          chinese: '获取当前位置',
        ),
        descriptionForModel: _englishDescription,
        localizedDescriptionForModel: LocalizedToolText(
          english: _englishDescription,
          chinese: _chineseDescription,
        ),
        parameters: {
          'precision': 'string?',
          'reason': 'string?',
          'includeAdminArea': 'bool?',
        },
        argumentSchema: ToolArgumentSchema(
          properties: {
            'precision': ToolArgumentProperty.string(
              enumValues: ['coarse', 'precise'],
              description:
                  'Requested location precision: "coarse" (default, city/area level truncated to ~1 km) or "precise" (high-accuracy GPS/fused fix when needed for walking or exact origin routing).',
              localizedDescription: LocalizedToolText(
                english:
                    'Requested location precision: "coarse" (default, city/area level truncated to ~1 km) or "precise" (high-accuracy GPS/fused fix when needed for walking or exact origin routing).',
                chinese:
                    '请求定位精度："coarse"（默认，城市/区域级，坐标截断至约 1 公里粒度）或 "precise"（高精度，仅用于周边步行或精确出发导航）。',
              ),
            ),
            'reason': ToolArgumentProperty.string(
              description:
                  'Optional concise explanation (up to 80 characters) of why the current location is needed, shown to the user before confirming.',
              localizedDescription: LocalizedToolText(
                english:
                    'Optional concise explanation (up to 80 characters) of why the current location is needed, shown to the user before confirming.',
                chinese: '可选的简短定位用途说明（最多 80 字），会展示给用户确认。',
              ),
            ),
            'includeAdminArea': ToolArgumentProperty(
              type: 'boolean',
              description:
                  'Whether to include reverse-geocoded city/district names when available. Defaults to true.',
              localizedDescription: LocalizedToolText(
                english:
                    'Whether to include reverse-geocoded city/district names when available. Defaults to true.',
                chinese: '是否在可用时附带省市区反向地理编码信息，默认 true。',
              ),
            ),
          },
          required: [],
        ),
        supportedPlatforms: ['android', 'ios'],
        requiresConfirmation: true,
        requiresBoundApproval: true,
        isConcurrencySafe: false,
      );

  @override
  Future<ToolArgumentResolution> normalizeArguments({
    required Map<String, dynamic> rawArguments,
    required String userMessage,
    required List<ChatMessage> history,
    required DateTime now,
  }) async {
    final rawPrecision = rawArguments['precision'];
    LocationPrecision precision = LocationPrecision.coarse;
    if (rawPrecision != null) {
      if (rawPrecision is! String) {
        return ToolArgumentResolution.invalid(
          errorCode: 'invalid_precision',
          errorSummary: '获取当前位置失败：定位精度参数无效',
        );
      }
      final parsed = LocationPrecision.tryParse(rawPrecision);
      if (parsed == null) {
        return ToolArgumentResolution.invalid(
          errorCode: 'invalid_precision',
          errorSummary: '获取当前位置失败：precision 仅支持 coarse 或 precise',
          errorContextText:
              'precision must be either "coarse" or "precise".',
        );
      }
      precision = parsed;
    }

    final rawReason = rawArguments['reason'];
    String? normalizedReason;
    if (rawReason != null) {
      if (rawReason is! String) {
        return ToolArgumentResolution.invalid(
          errorCode: 'invalid_reason',
          errorSummary: '获取当前位置失败：定位原因格式无效',
        );
      }
      final cleaned =
          rawReason.replaceAll(RegExp(r'[\r\n\t]+'), ' ').trim();
      if (cleaned.isNotEmpty) {
        normalizedReason = _truncateRunes(cleaned, maxReasonRunes);
      }
    }

    final rawIncludeAdminArea = rawArguments['includeAdminArea'];
    var includeAdminArea = true;
    if (rawIncludeAdminArea != null) {
      if (rawIncludeAdminArea is! bool) {
        return ToolArgumentResolution.invalid(
          errorCode: 'invalid_include_admin_area',
          errorSummary: '获取当前位置失败：includeAdminArea 必须为布尔值',
        );
      }
      includeAdminArea = rawIncludeAdminArea;
    }

    return ToolArgumentResolution.valid({
      'precision': precision.wireValue,
      if (normalizedReason != null) 'reason': normalizedReason,
      'includeAdminArea': includeAdminArea,
    });
  }

  @override
  Future<ToolResult> execute(ToolExecutionContext context) async {
    if (context.isCancellationRequested?.call() == true) {
      return const ToolResult(
        toolName: toolName,
        status: ToolExecutionStatus.failure,
        summary: '已取消获取当前位置',
        errorMessage: 'cancelled',
        data: {
          'status': 'cancelled',
          'reason': 'cancelled',
          'ephemeral': true,
        },
      );
    }

    final requestedPrecision = LocationPrecision.tryParse(
          context.arguments['precision'] as String?,
        ) ??
        LocationPrecision.coarse;
    final includeAdminArea = context.arguments['includeAdminArea'] != false;
    final reason = context.arguments['reason'] is String &&
            (context.arguments['reason'] as String).trim().isNotEmpty
        ? (context.arguments['reason'] as String).trim()
        : null;

    final outcome = await _locationReader(
      precision: requestedPrecision,
      allowPermissionPrompt: true,
      includeAdminArea: includeAdminArea,
      isOwnerActive: () => !(context.isCancellationRequested?.call() ?? false),
    );

    if (outcome.isOk) {
      final snapshot = outcome.snapshot!;
      final downgraded = requestedPrecision == LocationPrecision.precise &&
          snapshot.effectivePrecision == LocationPrecision.coarse;
      final placeLabel = _formatAdminAreaLabel(snapshot.adminArea);
      final precisionNote =
          snapshot.effectivePrecision == LocationPrecision.coarse
              ? '大致位置'
              : '精确位置';
      final summary = placeLabel != null
          ? '已获取当前$precisionNote：$placeLabel'
          : '已获取当前$precisionNote';

      return ToolResult(
        toolName: toolName,
        status: ToolExecutionStatus.success,
        summary: summary,
        data: {
          'status': LocationReadStatus.ok.wireValue,
          'ephemeral': true,
          'requestedPrecision': requestedPrecision.wireValue,
          'effectivePrecision': snapshot.effectivePrecision.wireValue,
          'downgradedToCoarse': downgraded,
          'latitude': snapshot.latitude,
          'longitude': snapshot.longitude,
          'coordSystem': snapshot.coordSystem.wireValue,
          if (snapshot.accuracyMeters != null)
            'accuracyMeters': snapshot.accuracyMeters,
          'capturedAt': snapshot.capturedAt.toUtc().toIso8601String(),
          'stale': snapshot.stale,
          if (snapshot.adminArea != null && !snapshot.adminArea!.isEmpty)
            'adminArea': snapshot.adminArea!.toJson(),
          if (reason != null) 'reason': reason,
          'privacyNotice':
              'Ephemeral location valid for this turn only. Do not save to long-term memory or persistent summaries.',
        },
      );
    }

    return _buildFailureResult(
      outcome: outcome,
      requestedPrecision: requestedPrecision,
      reason: reason,
    );
  }

  ToolResult _buildFailureResult({
    required LocationReadOutcome outcome,
    required LocationPrecision requestedPrecision,
    required String? reason,
  }) {
    final (summary, guidance) = switch (outcome.status) {
      LocationReadStatus.permissionDenied => (
          '未获得定位权限，无法获取当前位置',
          'Location permission was denied. Ask the user to share their city or place manually and do not fabricate coordinates.',
        ),
      LocationReadStatus.permissionPermanentlyDenied => (
          '定位权限已被永久拒绝，请在系统设置中开启后重试',
          'Location permission is permanently denied. Suggest enabling location permission in system settings or asking the user for their city/place manually. Do not fabricate coordinates.',
        ),
      LocationReadStatus.locationServicesDisabled => (
          '系统定位服务未开启，请开启后重试或直接提供地点',
          'Device location services are disabled. Inform the user and ask for their city or address manually without fabricating coordinates.',
        ),
      LocationReadStatus.timeout => (
          '获取当前位置超时，可稍后重试或直接告知所在地点',
          'Location request timed out. Suggest retrying with coarse precision or asking the user for their location manually. Do not fabricate coordinates.',
        ),
      LocationReadStatus.cancelled => (
          '已取消获取当前位置',
          'Location request was cancelled.',
        ),
      LocationReadStatus.busy => (
          '正在进行另一项定位请求，请稍后重试',
          'Another location request is already in progress. Try again shortly.',
        ),
      LocationReadStatus.unavailable => (
          '当前平台或设备暂不支持获取定位',
          'Host location is unavailable on this platform. Ask the user for their city or address manually and do not fabricate coordinates.',
        ),
      LocationReadStatus.failed || LocationReadStatus.ok => (
          '获取当前位置失败',
          'Failed to obtain current location. Inform the user and do not fabricate coordinates.',
        ),
    };

    return ToolResult(
      toolName: toolName,
      status: ToolExecutionStatus.failure,
      summary: summary,
      errorMessage: outcome.status.wireValue,
      data: {
        'status': outcome.status.wireValue,
        'reason': outcome.status.wireValue,
        'ephemeral': true,
        'requestedPrecision': requestedPrecision.wireValue,
        if (reason != null) 'requestReason': reason,
        'message': outcome.message ?? guidance,
      },
    );
  }

  static String? _formatAdminAreaLabel(LocationAdminArea? area) {
    if (area == null || area.isEmpty) {
      return null;
    }
    final parts = <String>[
      if (area.city != null) area.city!,
      if (area.district != null && area.district != area.city) area.district!,
      if (area.city == null && area.province != null) area.province!,
      if (area.city == null && area.province == null && area.country != null)
        area.country!,
    ];
    return parts.isEmpty ? null : parts.join(' ');
  }

  static String _truncateRunes(String value, int maxRunes) {
    final runes = value.runes;
    if (runes.length <= maxRunes) {
      return value;
    }
    return String.fromCharCodes(runes.take(maxRunes));
  }
}
