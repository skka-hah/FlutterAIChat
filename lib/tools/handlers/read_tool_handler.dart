import 'dart:convert';

import 'package:path/path.dart' as path;

import '../../models/chat/chat_attachment.dart';
import '../../models/chat_message.dart';
import '../../models/skill/skill_read_cursor.dart';
import '../../models/tool/tool_argument_property.dart';
import '../../models/tool/tool_argument_schema.dart';
import '../../models/tool/tool_definition.dart';
import '../../models/tool/localized_tool_text.dart';
import '../../models/tool/tool_result.dart';
import '../../services/attachments/image_payload_normalizer.dart';
import '../core/tool_argument_resolution.dart';
import '../core/tool_execution_context.dart';
import '../core/tool_handler.dart';

class ReadToolHandler extends ToolHandler {
  static const int _maxImageBytes = 8 * 1024 * 1024;
  @override
  ToolDefinition get definition => const ToolDefinition(
        name: 'Read',
        title: 'Read',
        localizedTitle: LocalizedToolText(chinese: '读取文件', english: 'Read'),
        descriptionForModel:
            'Use this when you already know the target file path and need to inspect file contents. Supports pagination with offset and limit. Usually locate files with LS, Glob, or Grep first, then use Read. Before Edit or Write on an existing file, usually Read first.',
        localizedDescriptionForModel: LocalizedToolText(
          english:
              'Use this when you already know the target file path and need to inspect file contents. Supports pagination with offset and limit. Usually locate files with LS, Glob, or Grep first, then use Read. Before Edit or Write on an existing file, usually Read first.',
          chinese:
              '当你已经知道目标文件路径，并且需要查看文件内容时使用。支持 offset 和 limit 分页。通常应先用 LS、Glob 或 Grep 定位文件，再用 Read 查看内容。对已有文件执行 Edit 或 Write 前，通常应先 Read。',
        ),
        isConcurrencySafe: true,
        canReadAlongsideQuestion: true,
        supportedPlatforms: ['android', 'ios', 'macos', 'windows', 'linux'],
        argumentSchema: ToolArgumentSchema(
          properties: {
            'file_path': ToolArgumentProperty.string(
              description: 'Agent absolute or relative file path to read.',
              localizedDescription: LocalizedToolText(
                english: 'Agent absolute or relative file path to read.',
                chinese: '要读取的 agent 绝对路径或相对文件路径。',
              ),
            ),
            'offset': ToolArgumentProperty.integer(
              description:
                  'Line offset to start reading from; 0 means the first line.',
              localizedDescription: LocalizedToolText(
                english:
                    'Line offset to start reading from; 0 means the first line.',
                chinese: '从第几行开始读取，0 表示文件第一行。',
              ),
            ),
            'limit': ToolArgumentProperty.integer(
              description: 'Maximum number of lines to return for pagination.',
              localizedDescription: LocalizedToolText(
                english: 'Maximum number of lines to return for pagination.',
                chinese: '最多返回多少行，用于分页读取。',
              ),
            ),
            SkillReadCursor.offsetArgument: ToolArgumentProperty.integer(
              description:
                  'For a Skill continuation, use the exact character offset supplied by the previous result.',
              localizedDescription: LocalizedToolText(
                english:
                    'For a Skill continuation, use the exact character offset supplied by the previous result.',
                chinese: '续读 Skill 时填写上一结果给出的字符偏移。',
              ),
            ),
            SkillReadCursor.hashArgument: ToolArgumentProperty.string(
              description:
                  'For a Skill continuation, copy the file hash supplied by the previous result.',
              localizedDescription: LocalizedToolText(
                english:
                    'For a Skill continuation, copy the file hash supplied by the previous result.',
                chinese: '续读 Skill 时填写上一结果给出的文件校验值。',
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
    final filePath = rawArguments['file_path'];
    if (filePath is! String || filePath.trim().isEmpty) {
      return ToolArgumentResolution.invalid(
        errorCode: 'invalid_file_path',
        errorSummary: 'Read failed: missing file_path',
      );
    }

    final offset = rawArguments['offset'];
    final limit = rawArguments['limit'];
    final characterOffset = rawArguments[SkillReadCursor.offsetArgument];
    final hash = rawArguments[SkillReadCursor.hashArgument];
    if ((characterOffset != null && characterOffset != 0) ||
        (hash != null && hash != '')) {
      final cursor = SkillReadCursor.tryFromJson({
        'file_path': filePath.trim(),
        SkillReadCursor.offsetArgument: characterOffset,
        SkillReadCursor.hashArgument: hash,
      });
      if (cursor == null) {
        return ToolArgumentResolution.invalid(
          errorCode: 'invalid_skill_read_cursor',
          errorSummary: 'Read failed: copy the Skill continuation arguments',
        );
      }
      return ToolArgumentResolution.valid(cursor.toJson());
    }
    return ToolArgumentResolution.valid({
      'file_path': filePath.trim(),
      'offset': offset is num ? offset.toInt().clamp(0, 1 << 31) : 0,
      if (limit is num) 'limit': limit.toInt().clamp(1, 5000),
    });
  }

  @override
  Future<ToolResult> execute(ToolExecutionContext context) async {
    final fileTools = context.hostAdapters.fileTools;
    if (fileTools == null) {
      return const ToolResult(
        toolName: 'Read',
        status: ToolExecutionStatus.failure,
        summary: 'Read failed: file tool adapters unavailable',
        errorMessage: 'unsupported_tool',
      );
    }

    final resolution = fileTools.pathPolicy.normalizeSandboxPath(
      context.arguments['file_path'] as String,
      cwd: context.cwd,
    );
    if (!resolution.isValid || resolution.relativePath == null) {
      return ToolResult(
        toolName: 'Read',
        status: ToolExecutionStatus.failure,
        summary: 'Read failed: invalid file path',
        errorMessage: resolution.errorCode ?? 'invalid_file_path',
      );
    }

    final filePath = resolution.agentPath!;
    if (!await fileTools.readAccess(context.currentTurnEvents)(filePath)) {
      return const ToolResult(
        toolName: 'Read',
        status: ToolExecutionStatus.failure,
        summary: 'Read failed: Skill file access unavailable',
        errorMessage: 'skill_file_access_denied',
      );
    }
    final cursor = SkillReadCursor.tryFromJson(context.arguments);
    if (cursor != null &&
        !(filePath.startsWith('/skills/') && filePath.endsWith('/SKILL.md'))) {
      return const ToolResult(
        toolName: 'Read',
        status: ToolExecutionStatus.failure,
        summary: 'Read failed: Skill continuation file required',
        errorMessage: 'invalid_skill_read_cursor',
      );
    }

    final file = fileTools.rootService.resolveFile(resolution.relativePath!);
    if (!file.existsSync()) {
      return ToolResult(
        toolName: 'Read',
        status: ToolExecutionStatus.failure,
        summary: 'Read failed: file not found',
        data: {
          'filePath': resolution.agentPath,
          'message':
              'Read failed: file not found\n实际文件路径：${resolution.agentPath}',
        },
        errorMessage: 'file_not_found',
      );
    }

    final guard = fileTools.sessionGuard;
    final version = guard.snapshotForStat(await file.stat());
    final bytes = await file.readAsBytes();
    if (version != guard.snapshotForStat(await file.stat())) {
      return const ToolResult(
        toolName: 'Read',
        status: ToolExecutionStatus.failure,
        summary: 'Read failed: file changed during read',
        errorMessage: 'stale_file_version',
      );
    }

    final extImageMime = _supportedImageMimeFromPath(filePath);
    final magicImageMime = ImagePayloadNormalizer.detectImageMimeType(bytes);
    if (extImageMime != null && magicImageMime == extImageMime) {
      if (bytes.length > _maxImageBytes) {
        return ToolResult(
          toolName: 'Read',
          status: ToolExecutionStatus.failure,
          summary: 'Read failed: image exceeds 8 MiB limit',
          errorMessage: 'image_too_large',
          data: {
            'filePath': filePath,
            'mimeType': extImageMime,
            'byteSize': bytes.length,
            'message': 'Read failed: image file exceeds the 8 MiB limit.',
          },
        );
      }
      final dimensions = ImagePayloadNormalizer.readImageDimensions(bytes);
      guard.markRead(filePath: filePath, version: version);
      final fileName = path.posix.basename(filePath);
      final attachment = ChatAttachment.image(
        localId:
            'read_${version.sizeBytes}_${version.modifiedAtMillis}_${filePath.hashCode.toUnsigned(32).toRadixString(16)}',
        fileName: fileName,
        mimeType: extImageMime,
        status: ChatAttachmentStatus.ready,
        byteSize: bytes.length,
        localPath: filePath,
        providerFileRefJson: dimensions == null
            ? null
            : <String, dynamic>{
                'width': dimensions.width,
                'height': dimensions.height,
              },
      );
      return ToolResult(
        toolName: 'Read',
        status: ToolExecutionStatus.success,
        summary: '已读取图片：$filePath',
        data: {
          'filePath': filePath,
          'message': '已读取图片：$filePath',
          'mimeType': extImageMime,
          'byteSize': bytes.length,
          if (dimensions != null) 'width': dimensions.width,
          if (dimensions != null) 'height': dimensions.height,
          'multimodalAttachments': [attachment.toJson()],
          'fileVersion': version.toJson(),
        },
      );
    }

    if (_looksBinary(bytes)) {
      return const ToolResult(
        toolName: 'Read',
        status: ToolExecutionStatus.failure,
        summary: 'Read failed: binary file is not supported',
        errorMessage: 'binary_file_not_supported',
      );
    }

    late final String text;
    try {
      text = utf8.decode(bytes);
    } on FormatException {
      return const ToolResult(
        toolName: 'Read',
        status: ToolExecutionStatus.failure,
        summary: 'Read failed: invalid UTF-8 content',
        errorMessage: 'invalid_utf8',
      );
    }

    if (cursor != null) {
      final offset = cursor.characterOffset;
      if (offset >= text.length ||
          !SkillReadCursor.isCharacterBoundary(text, offset) ||
          SkillReadCursor.hash(text) != cursor.contentHash) {
        return const ToolResult(
          toolName: 'Read',
          status: ToolExecutionStatus.failure,
          summary: 'Read failed: original Skill file has changed',
          errorMessage: 'stale_skill_read_cursor',
        );
      }
      final end = SkillReadCursor.endOffset(
          text, offset, SkillReadCursor.pageCharacters);
      guard.markRead(filePath: filePath, version: version);
      return ToolResult(
        toolName: 'Read',
        status: ToolExecutionStatus.success,
        summary: '已读取 Skill 指令分页',
        data: {
          'filePath': filePath,
          'content': text.substring(offset, end),
          'characterOffset': offset,
          if (end < text.length)
            SkillReadCursor.payloadKey: SkillReadCursor(
              filePath: filePath,
              characterOffset: end,
              contentHash: cursor.contentHash,
            ).toJson(),
        },
      );
    }

    final lines = const LineSplitter().convert(text);
    final offset = context.arguments['offset'] as int? ?? 0;
    final limit = context.arguments['limit'] as int?;
    final startIndex = offset.clamp(0, lines.length);
    final endIndex = limit == null
        ? lines.length
        : (startIndex + limit).clamp(0, lines.length);
    final selectedLines = lines.sublist(startIndex, endIndex);
    final budgetResult = fileTools.budgetService.apply(selectedLines);
    final formatted = fileTools.readFormatter.format(
      filePath: resolution.agentPath!,
      lines: budgetResult.lines,
      startLine: startIndex + 1,
      totalLines: lines.length,
      truncated: budgetResult.truncated || endIndex < lines.length,
    );

    guard.markRead(
      filePath: resolution.agentPath!,
      version: version,
    );

    return ToolResult(
      toolName: 'Read',
      status: ToolExecutionStatus.success,
      summary: '已读取文件：${resolution.agentPath}',
      data: {
        'filePath': resolution.agentPath,
        'message': '已读取文件：${resolution.agentPath}',
        ...formatted.toJson(),
        'fileVersion': version.toJson(),
      },
    );
  }

  String? _supportedImageMimeFromPath(String agentPath) {
    final ext = path.posix.extension(agentPath).toLowerCase();
    return switch (ext) {
      '.png' => 'image/png',
      '.jpg' || '.jpeg' => 'image/jpeg',
      '.webp' => 'image/webp',
      _ => null,
    };
  }

  bool _looksBinary(List<int> bytes) {
    for (final byte in bytes.take(512)) {
      if (byte == 0) {
        return true;
      }
    }
    return false;
  }
}
