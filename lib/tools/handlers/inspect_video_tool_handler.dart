import '../../models/chat_message.dart';
import '../../models/tool/localized_tool_text.dart';
import '../../models/tool/tool_argument_property.dart';
import '../../models/tool/tool_argument_schema.dart';
import '../../models/tool/tool_definition.dart';
import '../../models/tool/tool_result.dart';
import '../../services/attachments/image_payload_normalizer.dart';
import '../../services/capabilities/host_capability.dart';
import '../../services/media/video_inspection_result_formatter.dart';
import '../../services/media/video_inspection_service.dart';
import '../../services/media/video_media_host_bridge.dart';
import '../core/tool_argument_resolution.dart';
import '../core/tool_execution_context.dart';
import '../core/tool_handler.dart';

/// Deferred agent tool for lightweight, two-stage local video inspection
/// (overview keyframes + optional audio transcript, and <=30s segment zoom-in).
class InspectVideoToolHandler extends ToolHandler {
  InspectVideoToolHandler({
    VideoMediaHostBridge? bridge,
    VideoAudioTranscriber? audioTranscriber,
    ImagePayloadNormalizer? overviewNormalizer,
    ImagePayloadNormalizer? segmentNormalizer,
    List<CapabilityProvider<NativeVideoMediaRequest, NativeVideoMediaResult>>
        extraProviders =
        const <CapabilityProvider<NativeVideoMediaRequest,
            NativeVideoMediaResult>>[],
  })  : _bridge = bridge,
        _audioTranscriber = audioTranscriber,
        _overviewNormalizer = overviewNormalizer,
        _segmentNormalizer = segmentNormalizer,
        _extraProviders = extraProviders;

  static const String toolName = 'inspect_video';

  final VideoMediaHostBridge? _bridge;
  final VideoAudioTranscriber? _audioTranscriber;
  final ImagePayloadNormalizer? _overviewNormalizer;
  final ImagePayloadNormalizer? _segmentNormalizer;
  final List<
      CapabilityProvider<NativeVideoMediaRequest,
          NativeVideoMediaResult>> _extraProviders;

  @override
  ToolDefinition get definition => const ToolDefinition(
        name: toolName,
        title: 'Inspect Video',
        localizedTitle: LocalizedToolText(
          english: 'Inspect Video',
          chinese: '查看视频',
        ),
        descriptionForModel:
            'Inspect a local sandbox video file (up to 50 MiB and 180s; .mp4, .mov, .m4v, .webm, .mkv) in two lightweight stages. '
            'First call action="overview" to get video metadata, evenly spaced keyframes (up to 6, default 4), and an optional audio transcript. '
            'Then call action="segment" with start_sec and end_sec (window <= 30s) to extract higher-resolution zoom-in frames (up to 4, default 3) for fine text or fast motion.',
        localizedDescriptionForModel: LocalizedToolText(
          english:
              'Inspect a local sandbox video file (up to 50 MiB and 180s; .mp4, .mov, .m4v, .webm, .mkv) in two lightweight stages. '
              'First call action="overview" to get video metadata, evenly spaced keyframes (up to 6, default 4), and an optional audio transcript. '
              'Then call action="segment" with start_sec and end_sec (window <= 30s) to extract higher-resolution zoom-in frames (up to 4, default 3) for fine text or fast motion.',
          chinese:
              '分两阶段轻量查看沙箱中的本地视频文件（上限 50 MiB、180 秒；支持 .mp4/.mov/.m4v/.webm/.mkv）。'
              '先调用 action="overview" 获取视频元数据、均匀抽帧关键帧（最多 6 帧，默认 4 帧）与可选音频转写。'
              '如需放大查看特定时刻的细小文字或快速变化，再调用 action="segment" 并指定 start_sec 和 end_sec（窗口不超过 30 秒）抽取更高清关键帧（最多 4 帧，默认 3 帧）。',
        ),
        isConcurrencySafe: true,
        canReadAlongsideQuestion: true,
        supportedPlatforms: ['android', 'ios', 'macos'],
        deferLoading: true,
        deferredCategory: 'media',
        searchKeywords: [
          'video',
          'mp4',
          'mov',
          'screen recording',
          'frames',
          'clip',
          'transcript',
          'audio',
          '视频',
          '录屏',
          '抽帧',
        ],
        argumentSchema: ToolArgumentSchema(
          properties: {
            'file_path': ToolArgumentProperty.string(
              description:
                  'Agent sandbox path (absolute or relative) to the video file.',
              localizedDescription: LocalizedToolText(
                english:
                    'Agent sandbox path (absolute or relative) to the video file.',
                chinese: '视频文件的 agent 沙箱绝对路径或相对路径。',
              ),
            ),
            'action': ToolArgumentProperty.string(
              description:
                  'Inspection mode: "overview" (default) for full-video keyframes and optional transcript, or "segment" for higher-resolution frames inside [start_sec, end_sec].',
              localizedDescription: LocalizedToolText(
                english:
                    'Inspection mode: "overview" (default) for full-video keyframes and optional transcript, or "segment" for higher-resolution frames inside [start_sec, end_sec].',
                chinese:
                    '查看模式："overview"（默认）获取全片关键帧和可选转写，"segment" 获取 [start_sec, end_sec] 内的高清放大帧。',
              ),
              enumValues: ['overview', 'segment'],
            ),
            'start_sec': ToolArgumentProperty(
              type: 'number',
              description:
                  'Segment start time in seconds (required when action="segment"; must be >= 0).',
              localizedDescription: LocalizedToolText(
                english:
                    'Segment start time in seconds (required when action="segment"; must be >= 0).',
                chinese: '片段起始秒数（action="segment" 时必填，需 >= 0）。',
              ),
            ),
            'end_sec': ToolArgumentProperty(
              type: 'number',
              description:
                  'Segment end time in seconds (required when action="segment"; must satisfy start_sec < end_sec and end_sec - start_sec <= 30).',
              localizedDescription: LocalizedToolText(
                english:
                    'Segment end time in seconds (required when action="segment"; must satisfy start_sec < end_sec and end_sec - start_sec <= 30).',
                chinese:
                    '片段结束秒数（action="segment" 时必填，需满足 start_sec < end_sec 且区间不超过 30 秒）。',
              ),
            ),
            'max_frames': ToolArgumentProperty.integer(
              description:
                  'Maximum keyframes to extract (1..6, default 4 for overview; 1..4, default 3 for segment).',
              localizedDescription: LocalizedToolText(
                english:
                    'Maximum keyframes to extract (1..6, default 4 for overview; 1..4, default 3 for segment).',
                chinese:
                    '最多抽取的关键帧数量（overview 为 1..6 默认 4；segment 为 1..4 默认 3）。',
              ),
            ),
            'include_transcript': ToolArgumentProperty(
              type: 'boolean',
              description:
                  'Whether to extract and transcribe audio when available (defaults to true for overview, false for segment).',
              localizedDescription: LocalizedToolText(
                english:
                    'Whether to extract and transcribe audio when available (defaults to true for overview, false for segment).',
                chinese:
                    '可用时是否提取并转写音频（overview 默认 true，segment 默认 false）。',
              ),
            ),
          },
          required: ['file_path'],
        ),
      );

  @override
  Future<ToolArgumentResolution> normalizeArguments({
    required Map<String, dynamic> rawArguments,
    required String userMessage,
    required List<ChatMessage> history,
    required DateTime now,
  }) async {
    final rawPath = rawArguments['file_path'];
    if (rawPath is! String || rawPath.trim().isEmpty) {
      return ToolArgumentResolution.invalid(
        errorCode: 'invalid_file_path',
        errorSummary: 'inspect_video failed: missing file_path',
      );
    }

    final rawAction = rawArguments['action'];
    final String actionName;
    if (rawAction == null ||
        (rawAction is String && rawAction.trim().isEmpty)) {
      actionName = VideoInspectionAction.overview.name;
    } else if (rawAction is String &&
        (rawAction.trim().toLowerCase() == 'overview' ||
            rawAction.trim().toLowerCase() == 'segment')) {
      actionName = rawAction.trim().toLowerCase();
    } else {
      return ToolArgumentResolution.invalid(
        errorCode: 'invalid_action',
        errorSummary:
            'inspect_video failed: action must be "overview" or "segment"',
      );
    }

    final isSegment = actionName == VideoInspectionAction.segment.name;
    double? startSec;
    double? endSec;
    if (isSegment) {
      startSec = _parseFiniteNumber(rawArguments['start_sec']);
      endSec = _parseFiniteNumber(rawArguments['end_sec']);
      if (startSec == null || endSec == null) {
        return ToolArgumentResolution.invalid(
          errorCode: 'missing_segment_bounds',
          errorSummary:
              'inspect_video failed: segment action requires start_sec and end_sec',
        );
      }
      if (startSec < 0 || endSec <= startSec) {
        return ToolArgumentResolution.invalid(
          errorCode: 'invalid_segment_range',
          errorSummary:
              'inspect_video failed: start_sec and end_sec must satisfy 0 <= start_sec < end_sec',
        );
      }
      if (endSec - startSec > VideoInspectionService.maxSegmentWindowSeconds) {
        return ToolArgumentResolution.invalid(
          errorCode: 'segment_window_too_long',
          errorSummary:
              'inspect_video failed: segment window cannot exceed 30 seconds',
        );
      }
    }

    int? maxFrames;
    final rawMaxFrames = rawArguments['max_frames'];
    if (rawMaxFrames != null) {
      if (rawMaxFrames is! num || !rawMaxFrames.isFinite) {
        return ToolArgumentResolution.invalid(
          errorCode: 'invalid_max_frames',
          errorSummary: 'inspect_video failed: max_frames must be an integer',
        );
      }
      final cap = isSegment
          ? VideoInspectionService.maxSegmentFrames
          : VideoInspectionService.maxOverviewFrames;
      maxFrames = rawMaxFrames.round().clamp(1, cap);
    }

    bool? includeTranscript;
    final rawIncludeTranscript = rawArguments['include_transcript'];
    if (rawIncludeTranscript is bool) {
      includeTranscript = rawIncludeTranscript;
    }

    return ToolArgumentResolution.valid(<String, dynamic>{
      'file_path': rawPath.trim(),
      'action': actionName,
      if (startSec != null) 'start_sec': startSec,
      if (endSec != null) 'end_sec': endSec,
      if (maxFrames != null) 'max_frames': maxFrames,
      'include_transcript': includeTranscript ?? !isSegment,
    });
  }

  @override
  Future<ToolResult> execute(ToolExecutionContext context) async {
    final fileTools = context.hostAdapters.fileTools;
    if (fileTools == null) {
      return const ToolResult(
        toolName: toolName,
        status: ToolExecutionStatus.failure,
        summary: 'inspect_video failed: file tool adapters unavailable',
        errorMessage: 'unsupported_tool',
      );
    }

    final filePathArg = context.arguments['file_path'] as String? ?? '';
    final pathResolution = fileTools.pathPolicy.normalizeSandboxPath(
      filePathArg,
      cwd: context.cwd,
    );
    if (!pathResolution.isValid || pathResolution.agentPath == null) {
      return ToolResult(
        toolName: toolName,
        status: ToolExecutionStatus.failure,
        summary: 'inspect_video failed: invalid file path',
        errorMessage: pathResolution.errorCode ?? 'invalid_file_path',
      );
    }

    if (!await fileTools
        .readAccess(context.currentTurnEvents)(pathResolution.agentPath!)) {
      return const ToolResult(
        toolName: toolName,
        status: ToolExecutionStatus.failure,
        summary: 'inspect_video failed: Skill file access unavailable',
        errorMessage: 'skill_file_access_denied',
      );
    }

    final actionName = context.arguments['action'] as String? ?? 'overview';
    final action = actionName == 'segment'
        ? VideoInspectionAction.segment
        : VideoInspectionAction.overview;

    final service = VideoInspectionService(
      rootService: fileTools.rootService,
      pathPolicy: fileTools.pathPolicy,
      bridge: _bridge,
      extraProviders: _extraProviders,
      audioTranscriber: _audioTranscriber,
      overviewNormalizer: _overviewNormalizer,
      segmentNormalizer: _segmentNormalizer,
    );

    final outcome = await service.inspect(
      VideoInspectionRequest(
        filePath: filePathArg,
        cwd: context.cwd,
        action: action,
        startSec: (context.arguments['start_sec'] as num?)?.toDouble(),
        endSec: (context.arguments['end_sec'] as num?)?.toDouble(),
        maxFrames: context.arguments['max_frames'] as int?,
        includeTranscript: context.arguments['include_transcript'] as bool?,
      ),
      isCancelled: context.isCancellationRequested,
    );

    if (!outcome.ok || outcome.data == null) {
      return ToolResult(
        toolName: toolName,
        status: ToolExecutionStatus.failure,
        summary: '查看视频失败：${outcome.errorCode ?? 'video_inspection_failed'}',
        errorMessage: outcome.errorCode ?? 'video_inspection_failed',
        data: <String, dynamic>{
          'filePath': pathResolution.agentPath,
          'action': action.name,
          'reason': outcome.errorCode ?? 'video_inspection_failed',
          if (outcome.message != null) 'message': outcome.message,
        },
      );
    }

    final success = outcome.data!;
    final payload = <String, dynamic>{
      'filePath': success.agentPath,
      'action': success.action.name,
      'durationMs': success.probe.durationMs,
      'durationSec':
          double.parse(success.probe.durationSec.toStringAsFixed(2)),
      'width': success.probe.width,
      'height': success.probe.height,
      'hasAudio': success.probe.hasAudio,
      'mimeType': success.probe.mimeType,
      'byteSize': success.probe.byteSize,
      'backend': success.backendKind.name,
      if (success.segmentStartSec != null)
        'segmentStartSec': success.segmentStartSec,
      if (success.segmentEndSec != null) 'segmentEndSec': success.segmentEndSec,
      'frames': [for (final f in success.frames) f.toJson()],
      if (success.transcript != null) 'transcript': success.transcript,
      'transcriptTruncated': success.transcriptTruncated,
      if (success.transcriptNote != null)
        'transcriptNote': success.transcriptNote,
      if (success.warnings.isNotEmpty) 'warnings': success.warnings,
      'multimodalAttachments': [
        for (final attachment in success.attachments) attachment.toJson(),
      ],
    };

    final formattedContent = VideoInspectionResultFormatter.formatData(payload);
    if (formattedContent != null) {
      payload['content'] = formattedContent;
    }

    final frameCount = success.frames.length;
    final summary = success.action == VideoInspectionAction.segment
        ? '已查看视频片段：${success.agentPath}'
            '（${success.segmentStartSec!.toStringAsFixed(1)}s-'
            '${success.segmentEndSec!.toStringAsFixed(1)}s，$frameCount 帧）'
        : '已查看视频概览：${success.agentPath}（$frameCount 帧）';

    return ToolResult(
      toolName: toolName,
      status: ToolExecutionStatus.success,
      summary: summary,
      data: payload,
    );
  }

  static double? _parseFiniteNumber(Object? value) {
    if (value is num && value.isFinite) {
      return value.toDouble();
    }
    return null;
  }
}
