import 'dart:io';
import 'dart:typed_data';

import 'package:path/path.dart' as p;

import '../../models/chat_message.dart';
import '../../models/tool/localized_tool_text.dart';
import '../../models/tool/tool_argument_property.dart';
import '../../models/tool/tool_argument_schema.dart';
import '../../models/tool/tool_definition.dart';
import '../../models/tool/tool_result.dart';
import '../../services/vision/host_vision_service.dart';
import '../core/tool_argument_resolution.dart';
import '../core/tool_execution_context.dart';
import '../core/tool_handler.dart';

/// Offline read-only Agent tool that runs on-device OCR on a workspace image.
class ExtractImageTextToolHandler extends ToolHandler {
  static const String toolName = 'extract_image_text';
  static const int defaultMaxChars = 8000;
  static const int minMaxChars = 200;
  static const int maxMaxChars = 24000;

  static const Set<String> _allowedExtensions = {
    '.jpg',
    '.jpeg',
    '.png',
    '.webp',
  };

  static final RegExp _windowsDrivePattern = RegExp(r'^[a-zA-Z]:');
  static final RegExp _workspacePrefixPattern =
      RegExp(r'^/workspaces/([^/]+)(?:/.*)?$');

  static const String _englishDescription =
      'Use this offline read-only tool to extract readable text from an image '
      'stored inside the current workspace (such as persisted or generated '
      'conversation image attachments) using on-device OCR. Supports JPG, PNG, '
      'and WebP images up to 16 MiB. Never fabricate text if no readable text '
      'is detected.';

  static const String _chineseDescription =
      '离线只读工具，用于通过端侧 OCR 识别当前工作区内图片（如会话已持久化或生成的图片附件）中的可读文字。'
      '支持 16 MiB 以内的 JPG、PNG、WebP 图片。若未识别到文字，严禁编造内容。';

  ExtractImageTextToolHandler({
    HostVisionService? visionService,
  }) : _visionService = visionService ?? HostVisionService();

  final HostVisionService _visionService;

  @override
  ToolDefinition get definition => const ToolDefinition(
        name: toolName,
        title: 'Extract Image Text',
        localizedTitle: LocalizedToolText(
          english: 'Extract Image Text',
          chinese: '识别图片文字',
        ),
        descriptionForModel: _englishDescription,
        localizedDescriptionForModel: LocalizedToolText(
          english: _englishDescription,
          chinese: _chineseDescription,
        ),
        requiresConfirmation: false,
        isConcurrencySafe: true,
        canReadAlongsideQuestion: true,
        supportedPlatforms: ['android', 'ios'],
        argumentSchema: ToolArgumentSchema(
          properties: {
            'image_path': ToolArgumentProperty.string(
              description:
                  'Agent sandbox path to an image inside the current workspace (e.g. /workspaces/<wsId>/attachments/persisted/...).',
              localizedDescription: LocalizedToolText(
                english:
                    'Agent sandbox path to an image inside the current workspace (e.g. /workspaces/<wsId>/attachments/persisted/...).',
                chinese:
                    '当前工作区内的图片 Agent 沙盒路径（例如 /workspaces/<wsId>/attachments/persisted/...）。',
              ),
            ),
            'max_chars': ToolArgumentProperty.integer(
              description:
                  'Optional maximum characters to return (200 to 24000, default 8000).',
              localizedDescription: LocalizedToolText(
                english:
                    'Optional maximum characters to return (200 to 24000, default 8000).',
                chinese: '可选最大返回字符数（200 到 24000，默认 8000）。',
              ),
            ),
          },
          required: ['image_path'],
        ),
      );

  @override
  Future<ToolArgumentResolution> normalizeArguments({
    required Map<String, dynamic> rawArguments,
    required String userMessage,
    required List<ChatMessage> history,
    required DateTime now,
  }) async {
    final rawPath = rawArguments['image_path'];
    if (rawPath is! String || rawPath.trim().isEmpty) {
      return ToolArgumentResolution.invalid(
        errorCode: 'invalid_image_path',
        errorSummary: '识别图片文字失败：缺少有效的 image_path',
      );
    }

    var normalizedMaxChars = defaultMaxChars;
    final rawMaxChars = rawArguments['max_chars'];
    if (rawMaxChars != null) {
      if (rawMaxChars is! num ||
          !rawMaxChars.isFinite ||
          rawMaxChars != rawMaxChars.truncate()) {
        return ToolArgumentResolution.invalid(
          errorCode: 'invalid_max_chars',
          errorSummary: '识别图片文字失败：max_chars 必须是有效整数',
        );
      }
      final intValue = rawMaxChars.toInt();
      if (intValue < 1) {
        return ToolArgumentResolution.invalid(
          errorCode: 'invalid_max_chars',
          errorSummary: '识别图片文字失败：max_chars 必须大于 0',
        );
      }
      normalizedMaxChars = intValue.clamp(minMaxChars, maxMaxChars);
    }

    return ToolArgumentResolution.valid({
      'image_path': rawPath.trim(),
      'max_chars': normalizedMaxChars,
    });
  }

  @override
  Future<ToolResult> execute(ToolExecutionContext context) async {
    if (context.isCancellationRequested?.call() == true) {
      return const ToolResult.notExecutedAfterStop(toolName: toolName);
    }
    final fileTools = context.hostAdapters.fileTools;
    if (fileTools == null) {
      return const ToolResult(
        toolName: toolName,
        status: ToolExecutionStatus.failure,
        summary: '识别图片文字失败：文件适配器不可用',
        errorMessage: 'unsupported_tool',
      );
    }

    final rawImagePath = context.arguments['image_path'];
    if (rawImagePath is! String || rawImagePath.trim().isEmpty) {
      return const ToolResult(
        toolName: toolName,
        status: ToolExecutionStatus.failure,
        summary: '识别图片文字失败：图片路径无效',
        errorMessage: 'invalid_image_path',
      );
    }

    final rawMaxChars = context.arguments['max_chars'];
    final maxChars = (rawMaxChars is int ? rawMaxChars : defaultMaxChars)
        .clamp(minMaxChars, maxMaxChars);

    final loaded = await _loadWorkspaceImage(
      rawImagePath: rawImagePath.trim(),
      context: context,
    );
    if (loaded.failure != null) {
      return loaded.failure!;
    }
    if (context.isCancellationRequested?.call() == true) {
      return const ToolResult.notExecutedAfterStop(toolName: toolName);
    }

    final agentPath = loaded.agentPath!;
    try {
      final ocr = await _visionService.recognizeText(loaded.bytes!);
      if (context.isCancellationRequested?.call() == true) {
        return const ToolResult.notExecutedAfterStop(toolName: toolName);
      }

      final truncated = ocr.text.length > maxChars;
      var end = ocr.text.length.clamp(0, maxChars);
      if (end > 0 && (ocr.text.codeUnitAt(end - 1) & 0xfc00) == 0xd800) {
        end--;
      }
      final clippedText = truncated ? ocr.text.substring(0, end) : ocr.text;
      final clippedLines = truncated
          ? (clippedText.isEmpty ? const <String>[] : clippedText.split('\n'))
          : ocr.lines;

      return ToolResult(
        toolName: toolName,
        status: ToolExecutionStatus.success,
        summary: truncated ? '已识别图片文字（已截断）' : '已识别图片文字',
        data: {
          'status': 'ok',
          'imagePath': agentPath,
          'text': clippedText,
          'lines': clippedLines,
          'lineCount': clippedLines.length,
          'truncated': truncated,
          'source': 'on_device_ocr',
        },
      );
    } on HostVisionException catch (error) {
      if (error.code == HostVisionErrorCode.notFound) {
        return ToolResult(
          toolName: toolName,
          status: ToolExecutionStatus.success,
          summary: '未在图片中识别到可读文字',
          data: {
            'status': 'not_found',
            'imagePath': agentPath,
            'text': '',
            'lines': const <String>[],
            'lineCount': 0,
            'truncated': false,
            'source': 'on_device_ocr',
            'message':
                'No readable text was detected in the image by on-device OCR. Do not fabricate text.',
          },
        );
      }
      return _visionFailure(agentPath: agentPath, code: error.code);
    }
  }

  ToolResult _visionFailure({
    required String agentPath,
    required HostVisionErrorCode code,
  }) {
    final (errorMessage, summary, status) = switch (code) {
      HostVisionErrorCode.unavailable => (
          'vision_unavailable',
          '当前平台不支持端侧图片文字识别',
          'unavailable',
        ),
      HostVisionErrorCode.tooLarge => (
          'image_too_large',
          '图片体积超过 16 MiB 限制',
          'failed',
        ),
      HostVisionErrorCode.invalidArgument => (
          'unsupported_image_format',
          '无法解码该图片文件',
          'failed',
        ),
      HostVisionErrorCode.busy ||
      HostVisionErrorCode.failed ||
      HostVisionErrorCode.notFound =>
        (
          'vision_failed',
          '端侧图片文字识别失败',
          'failed',
        ),
    };
    return ToolResult(
      toolName: toolName,
      status: ToolExecutionStatus.failure,
      summary: summary,
      errorMessage: errorMessage,
      data: {
        'status': status,
        'imagePath': agentPath,
        'reason': errorMessage,
      },
    );
  }

  Future<_LoadedWorkspaceImage> _loadWorkspaceImage({
    required String rawImagePath,
    required ToolExecutionContext context,
  }) async {
    if (rawImagePath.startsWith('file://') ||
        _windowsDrivePattern.hasMatch(rawImagePath)) {
      return const _LoadedWorkspaceImage.failure(
        ToolResult(
          toolName: toolName,
          status: ToolExecutionStatus.failure,
          summary: '识别图片文字失败：图片路径无效',
          errorMessage: 'invalid_image_path',
        ),
      );
    }

    final fileTools = context.hostAdapters.fileTools!;
    final resolution = fileTools.pathPolicy.normalizeSandboxPath(
      rawImagePath,
      cwd: context.cwd,
    );
    if (!resolution.isValid ||
        resolution.agentPath == null ||
        resolution.relativePath == null) {
      final isEscape = resolution.errorCode == 'path_outside_sandbox';
      return _LoadedWorkspaceImage.failure(
        ToolResult(
          toolName: toolName,
          status: ToolExecutionStatus.failure,
          summary: isEscape ? '识别图片文字失败：路径超出当前工作区' : '识别图片文字失败：图片路径无效',
          errorMessage:
              isEscape ? 'path_outside_workspace' : 'invalid_image_path',
        ),
      );
    }

    final agentPath = _normalizeAgentPath(resolution.agentPath!);
    final workspaceRoot = _resolveWorkspaceRoot(context);
    if (workspaceRoot == null ||
        _isProtectedArea(agentPath) ||
        !agentPath.startsWith('$workspaceRoot/')) {
      return _LoadedWorkspaceImage.failure(
        ToolResult(
          toolName: toolName,
          status: ToolExecutionStatus.failure,
          summary: '识别图片文字失败：仅允许读取当前工作区内的图片',
          errorMessage: 'path_outside_workspace',
          data: {
            'status': 'failed',
            'imagePath': agentPath,
            'reason': 'path_outside_workspace',
          },
        ),
      );
    }

    final ext = p.posix.extension(agentPath).toLowerCase();
    if (!_allowedExtensions.contains(ext)) {
      return _LoadedWorkspaceImage.failure(
        ToolResult(
          toolName: toolName,
          status: ToolExecutionStatus.failure,
          summary: '识别图片文字失败：不支持的图片格式',
          errorMessage: 'unsupported_image_format',
          data: {
            'status': 'failed',
            'imagePath': agentPath,
            'reason': 'unsupported_image_format',
          },
        ),
      );
    }

    final file = fileTools.rootService.resolveFile(resolution.relativePath!);
    final stat = await file.stat();
    if (stat.type == FileSystemEntityType.notFound) {
      return _LoadedWorkspaceImage.failure(
        ToolResult(
          toolName: toolName,
          status: ToolExecutionStatus.failure,
          summary: '识别图片文字失败：图片文件不存在',
          errorMessage: 'file_not_found',
          data: {
            'status': 'failed',
            'imagePath': agentPath,
            'reason': 'file_not_found',
          },
        ),
      );
    }
    if (stat.type != FileSystemEntityType.file) {
      return _LoadedWorkspaceImage.failure(
        ToolResult(
          toolName: toolName,
          status: ToolExecutionStatus.failure,
          summary: '识别图片文字失败：目标路径不是图片文件',
          errorMessage: 'unsupported_image_format',
          data: {
            'status': 'failed',
            'imagePath': agentPath,
            'reason': 'unsupported_image_format',
          },
        ),
      );
    }

    try {
      final canonicalRoot =
          await Directory(fileTools.rootService.rootPath).resolveSymbolicLinks();
      final canonicalFile = await file.resolveSymbolicLinks();
      if (!p.isWithin(canonicalRoot, canonicalFile)) {
        return _LoadedWorkspaceImage.failure(
          ToolResult(
            toolName: toolName,
            status: ToolExecutionStatus.failure,
            summary: '识别图片文字失败：路径超出当前工作区',
            errorMessage: 'path_outside_workspace',
            data: {
              'status': 'failed',
              'imagePath': agentPath,
              'reason': 'path_outside_workspace',
            },
          ),
        );
      }
    } on FileSystemException {
      return _LoadedWorkspaceImage.failure(
        ToolResult(
          toolName: toolName,
          status: ToolExecutionStatus.failure,
          summary: '识别图片文字失败：图片文件不存在',
          errorMessage: 'file_not_found',
          data: {
            'status': 'failed',
            'imagePath': agentPath,
            'reason': 'file_not_found',
          },
        ),
      );
    }

    if (stat.size <= 0) {
      return _LoadedWorkspaceImage.failure(
        ToolResult(
          toolName: toolName,
          status: ToolExecutionStatus.failure,
          summary: '识别图片文字失败：不支持的图片格式',
          errorMessage: 'unsupported_image_format',
          data: {
            'status': 'failed',
            'imagePath': agentPath,
            'reason': 'unsupported_image_format',
          },
        ),
      );
    }
    if (stat.size > HostVisionService.maxImageBytes) {
      return _LoadedWorkspaceImage.failure(
        ToolResult(
          toolName: toolName,
          status: ToolExecutionStatus.failure,
          summary: '识别图片文字失败：图片体积超过 16 MiB 限制',
          errorMessage: 'image_too_large',
          data: {
            'status': 'failed',
            'imagePath': agentPath,
            'reason': 'image_too_large',
          },
        ),
      );
    }

    final Uint8List bytes;
    try {
      bytes = await file.readAsBytes();
    } on FileSystemException {
      return _LoadedWorkspaceImage.failure(
        ToolResult(
          toolName: toolName,
          status: ToolExecutionStatus.failure,
          summary: '识别图片文字失败：无法读取图片文件',
          errorMessage: 'vision_failed',
          data: {
            'status': 'failed',
            'imagePath': agentPath,
            'reason': 'vision_failed',
          },
        ),
      );
    }

    if (bytes.length > HostVisionService.maxImageBytes) {
      return _LoadedWorkspaceImage.failure(
        ToolResult(
          toolName: toolName,
          status: ToolExecutionStatus.failure,
          summary: '识别图片文字失败：图片体积超过 16 MiB 限制',
          errorMessage: 'image_too_large',
          data: {
            'status': 'failed',
            'imagePath': agentPath,
            'reason': 'image_too_large',
          },
        ),
      );
    }
    if (!_hasSupportedImageSignature(bytes)) {
      return _LoadedWorkspaceImage.failure(
        ToolResult(
          toolName: toolName,
          status: ToolExecutionStatus.failure,
          summary: '识别图片文字失败：不支持的图片格式',
          errorMessage: 'unsupported_image_format',
          data: {
            'status': 'failed',
            'imagePath': agentPath,
            'reason': 'unsupported_image_format',
          },
        ),
      );
    }

    return _LoadedWorkspaceImage.success(agentPath: agentPath, bytes: bytes);
  }

  String? _resolveWorkspaceRoot(ToolExecutionContext context) {
    final workspace = context.workspace;
    if (workspace != null) {
      final root = _normalizeAgentPath(workspace.fileRoot);
      return root.startsWith('/workspaces/') ? root : null;
    }
    final normalizedCwd = _normalizeAgentPath(context.cwd);
    final match = _workspacePrefixPattern.firstMatch(normalizedCwd);
    if (match == null) return null;
    return '/workspaces/${match.group(1)}';
  }

  bool _isProtectedArea(String agentPath) {
    final lower = agentPath.toLowerCase();
    return lower == '/memories' ||
        lower.startsWith('/memories/') ||
        lower == '/skills' ||
        lower.startsWith('/skills/');
  }

  String _normalizeAgentPath(String value) {
    final trimmed = value.trim().replaceAll('\\', '/');
    if (trimmed.isEmpty) return '/';
    final withRoot = trimmed.startsWith('/') ? trimmed : '/$trimmed';
    return withRoot.length > 1 && withRoot.endsWith('/')
        ? withRoot.substring(0, withRoot.length - 1)
        : withRoot;
  }

  bool _hasSupportedImageSignature(Uint8List bytes) {
    // JPEG: FF D8 FF
    if (bytes.length >= 3 &&
        bytes[0] == 0xFF &&
        bytes[1] == 0xD8 &&
        bytes[2] == 0xFF) {
      return true;
    }
    // PNG: 89 50 4E 47 0D 0A 1A 0A
    if (bytes.length >= 8 &&
        bytes[0] == 0x89 &&
        bytes[1] == 0x50 &&
        bytes[2] == 0x4E &&
        bytes[3] == 0x47 &&
        bytes[4] == 0x0D &&
        bytes[5] == 0x0A &&
        bytes[6] == 0x1A &&
        bytes[7] == 0x0A) {
      return true;
    }
    // WebP: RIFF....WEBP
    if (bytes.length >= 12 &&
        bytes[0] == 0x52 &&
        bytes[1] == 0x49 &&
        bytes[2] == 0x46 &&
        bytes[3] == 0x46 &&
        bytes[8] == 0x57 &&
        bytes[9] == 0x45 &&
        bytes[10] == 0x42 &&
        bytes[11] == 0x50) {
      return true;
    }
    return false;
  }
}

class _LoadedWorkspaceImage {
  const _LoadedWorkspaceImage.success({
    required this.agentPath,
    required this.bytes,
  }) : failure = null;

  const _LoadedWorkspaceImage.failure(this.failure)
      : agentPath = null,
        bytes = null;

  final String? agentPath;
  final Uint8List? bytes;
  final ToolResult? failure;
}
