import 'dart:io';

import 'package:path/path.dart' as path;

import '../../models/chat_message.dart';
import '../../models/llm/image_generation_preferences.dart';
import '../../models/tool/localized_tool_text.dart';
import '../../models/tool/tool_argument_property.dart';
import '../../models/tool/tool_argument_schema.dart';
import '../../models/tool/tool_definition.dart';
import '../../services/attachments/image_payload_normalizer.dart';
import '../../services/image_generation_config_resolver.dart';
import '../../services/tool_executor.dart';
import '../../services/turn_delivery.dart';
import '../core/tool_argument_resolution.dart';
import '../core/tool_execution_context.dart';
import '../core/tool_handler.dart';

/// Handles text-to-image generation and reference-image editing through the
/// configured image provider.
class GenerateImageToolHandler extends ToolHandler {
  static const int maxReferenceImages = 4;
  static const int maxReferenceImageBytes = 8 * 1024 * 1024;

  GenerateImageToolHandler({
    required BaseImageGenerator imageGenerator,
    ImageGenerationRuntimeConfigResolver? resolveRuntimeConfig,
  })  : _imageGenerator = imageGenerator,
        _resolveRuntimeConfig = resolveRuntimeConfig;

  final BaseImageGenerator _imageGenerator;
  final ImageGenerationRuntimeConfigResolver? _resolveRuntimeConfig;

  @override
  ToolDefinition get definition => const ToolDefinition(
        name: 'generate_image',
        title: 'Generate Image',
        localizedTitle: LocalizedToolText(
          english: 'Generate Image',
          chinese: '生成图片',
        ),
        descriptionForModel:
            'Generate a new image from a text prompt or edit/refine existing images when the user explicitly asks for image creation, illustration, visual assets, cover art, mockups, image editing, style transfer, or multi-turn visual refinement. Provide reference_images (1 to 4 agent sandbox paths to user-uploaded images, workspace images, or previously generated images) to edit, restyle, or iteratively refine existing images. Use the configured quality by default. Set quality to high when the user explicitly requests high quality or print quality. Do not use this for image understanding or when the user only asks how to generate images.',
        localizedDescriptionForModel: LocalizedToolText(
          english:
              'Generate a new image from a text prompt or edit/refine existing images when the user explicitly asks for image creation, illustration, visual assets, cover art, mockups, image editing, style transfer, or multi-turn visual refinement. Provide reference_images (1 to 4 agent sandbox paths to user-uploaded images, workspace images, or previously generated images) to edit, restyle, or iteratively refine existing images. Use the configured quality by default. Set quality to high when the user explicitly requests high quality or print quality. Do not use this for image understanding or when the user only asks how to generate images.',
          chinese:
              '当用户明确要求生成图片、插图、视觉素材、封面、视觉稿，或基于已有图片进行编辑、风格迁移、局部修改或多轮视觉精修时使用。若需参考已有图片，可通过 reference_images 传入 1 至 4 个 agent 沙箱路径（用户上传图片、工作区图片或此前生成的图片）。默认使用配置的质量；用户明确要求高质量或印刷质量时可将 quality 设为 high。不要用于图片理解，也不要在用户只是询问如何生成图片时调用。',
        ),
        isConcurrencySafe: false,
        supportedPlatforms: [
          'android',
          'ios',
          'web',
          'macos',
          'windows',
          'linux',
        ],
        parameters: {
          'prompt': 'string',
          'size': 'string?',
          'quality': 'string?',
          'mode': 'string?',
          'reference_images': 'string[]?',
        },
        argumentSchema: ToolArgumentSchema(
          properties: {
            'final_delivery': finalDeliveryProperty,
            'prompt': ToolArgumentProperty.string(
              description:
                  'Detailed prompt describing the image to generate or the edits to apply to reference_images.',
              localizedDescription: LocalizedToolText(
                english:
                    'Detailed prompt describing the image to generate or the edits to apply to reference_images.',
                chinese: '描述要生成的图片或对 reference_images 应用的编辑指令的详细提示词。',
              ),
            ),
            'size': ToolArgumentProperty.string(
              description:
                  'Optional output size. Defaults to the configured size.',
              localizedDescription: LocalizedToolText(
                english:
                    'Optional output size. Defaults to the configured size.',
                chinese: '可选输出尺寸。默认使用配置值。',
              ),
            ),
            'quality': ToolArgumentProperty.string(
              description:
                  'Optional image quality. Defaults to the configured quality. Use high for explicitly requested high quality.',
              localizedDescription: LocalizedToolText(
                english:
                    'Optional image quality. Defaults to the configured quality. Use high for explicitly requested high quality.',
                chinese: '可选图片质量。默认使用配置值。',
              ),
            ),
            'mode': ToolArgumentProperty.string(
              description:
                  'Optional operation mode: "generate" for text-to-image or "edit" for reference-image editing/refinement. Defaults to "edit" when reference_images is provided, otherwise "generate".',
              localizedDescription: LocalizedToolText(
                english:
                    'Optional operation mode: "generate" for text-to-image or "edit" for reference-image editing/refinement. Defaults to "edit" when reference_images is provided, otherwise "generate".',
                chinese:
                    '可选操作模式："generate" 表示文生图，"edit" 表示基于参考图的图片编辑或精修。提供 reference_images 时默认为 "edit"，否则默认为 "generate"。',
              ),
              enumValues: ['generate', 'edit'],
            ),
            'reference_images': ToolArgumentProperty(
              type: 'array',
              description:
                  'Optional array of 1 to 4 agent sandbox paths to user-uploaded images, workspace images, or previously generated images for image editing, style transfer, or multi-turn refinement.',
              localizedDescription: LocalizedToolText(
                english:
                    'Optional array of 1 to 4 agent sandbox paths to user-uploaded images, workspace images, or previously generated images for image editing, style transfer, or multi-turn refinement.',
                chinese:
                    '可选 1 至 4 个参考图片的 agent 沙箱路径（用户上传图片、工作区图片或此前生成的图片），用于图片编辑、风格迁移或多轮精修。',
              ),
              items: ToolArgumentProperty.string(
                description:
                    'Agent sandbox path to a PNG, JPEG, or WebP reference image.',
                localizedDescription: LocalizedToolText(
                  english:
                      'Agent sandbox path to a PNG, JPEG, or WebP reference image.',
                  chinese: 'PNG、JPEG 或 WebP 参考图片的 agent 沙箱路径。',
                ),
              ),
              minItems: 1,
              maxItems: maxReferenceImages,
            ),
          },
          required: ['prompt'],
        ),
      );

  @override
  Future<ToolArgumentResolution> normalizeArguments({
    required Map<String, dynamic> rawArguments,
    required String userMessage,
    required List<ChatMessage> history,
    required DateTime now,
  }) async {
    final prompt = rawArguments['prompt'];
    if (prompt is! String || prompt.trim().isEmpty) {
      return ToolArgumentResolution.invalid(
        errorCode: 'invalid_prompt',
        errorSummary: '生成图片失败：缺少有效提示词',
      );
    }

    final rawMode = rawArguments['mode'];
    String? requestedMode;
    if (rawMode != null) {
      if (rawMode is! String) {
        return ToolArgumentResolution.invalid(
          errorCode: 'invalid_mode',
          errorSummary: '生成图片失败：mode 必须为 generate 或 edit',
        );
      }
      final trimmedMode = rawMode.trim().toLowerCase();
      if (trimmedMode != 'generate' && trimmedMode != 'edit') {
        return ToolArgumentResolution.invalid(
          errorCode: 'invalid_mode',
          errorSummary: '生成图片失败：mode 必须为 generate 或 edit',
        );
      }
      requestedMode = trimmedMode;
    }

    final rawReferenceImages = rawArguments['reference_images'];
    final referenceImages = <String>[];
    if (rawReferenceImages != null) {
      if (rawReferenceImages is! List || rawReferenceImages.isEmpty) {
        return ToolArgumentResolution.invalid(
          errorCode: 'invalid_reference_images',
          errorSummary: '编辑图片失败：reference_images 必须为 1 至 4 个非空路径',
        );
      }
      for (final item in rawReferenceImages) {
        if (item is! String || item.trim().isEmpty) {
          return ToolArgumentResolution.invalid(
            errorCode: 'invalid_reference_images',
            errorSummary: '编辑图片失败：reference_images 包含无效路径',
          );
        }
        referenceImages.add(item.trim());
      }
    }

    final resolvedMode =
        requestedMode ?? (referenceImages.isNotEmpty ? 'edit' : 'generate');
    if (resolvedMode == 'edit' && referenceImages.isEmpty) {
      return ToolArgumentResolution.invalid(
        errorCode: 'invalid_reference_images',
        errorSummary: '编辑图片失败：edit 模式必须提供 reference_images',
      );
    }
    if (resolvedMode == 'generate' && referenceImages.isNotEmpty) {
      return ToolArgumentResolution.invalid(
        errorCode: 'invalid_reference_images',
        errorSummary: '生成图片失败：generate 模式不能同时传入 reference_images',
      );
    }

    final runtimeConfig = await _resolveRuntimeConfig?.call();
    if (runtimeConfig == null) {
      return ToolArgumentResolution.invalid(
        errorCode: 'image_generation_not_configured',
        errorSummary: '请先配置生图模型',
      );
    }
    final requestedModel = _readOptionalString(rawArguments['model']);
    if (requestedModel != null && requestedModel != runtimeConfig.model) {
      return ToolArgumentResolution.invalid(
        errorCode: 'image_model_mismatch',
        errorSummary: '图片模型与已配置的生图模型不一致',
      );
    }
    final resolvedModel = runtimeConfig.model;
    final resolvedQuality = _readOptionalString(rawArguments['quality']) ??
        runtimeConfig.qualityDefault;
    final resolvedProvider = runtimeConfig.providerId;
    final size =
        _readOptionalString(rawArguments['size']) ?? runtimeConfig.sizeDefault;
    final features = runtimeConfig.features;
    if (referenceImages.isNotEmpty) {
      if (features?.editing == false) {
        return ToolArgumentResolution.invalid(
          errorCode: 'image_editing_not_supported',
          errorSummary: '当前生图模型不支持基于参考图的图片编辑',
        );
      }
      final declaredMax = features?.referenceImages;
      if (declaredMax != null && referenceImages.length > declaredMax) {
        return ToolArgumentResolution.invalid(
          errorCode: 'too_many_reference_images',
          errorSummary: '当前生图模型最多支持 $declaredMax 张参考图片',
        );
      }
      if (referenceImages.length > maxReferenceImages) {
        return ToolArgumentResolution.invalid(
          errorCode: 'too_many_reference_images',
          errorSummary: '单次最多支持 $maxReferenceImages 张参考图片',
        );
      }
    }
    if (features?.qualities?.contains(resolvedQuality) == false) {
      return ToolArgumentResolution.invalid(
          errorCode: 'invalid_image_quality', errorSummary: '当前模型不支持此图片质量');
    }
    if ((runtimeConfig.formatDefault != null &&
            features?.formats?.contains(runtimeConfig.formatDefault) ==
                false) ||
        (runtimeConfig.backgroundDefault != null &&
            features?.backgrounds?.contains(runtimeConfig.backgroundDefault) ==
                false)) {
      return ToolArgumentResolution.invalid(
          errorCode: 'invalid_image_format', errorSummary: '当前模型不支持配置的格式或背景');
    }
    if (size != 'auto' &&
        features?.sizes != null &&
        !features!.sizes!.contains(size) &&
        !(features.flexibleSizes == true && _validFlexibleSize(size))) {
      return ToolArgumentResolution.invalid(
          errorCode: 'invalid_image_size', errorSummary: '当前模型不支持此图片尺寸');
    }
    if (!ImageGenerationPreferences.allowsFormatAndBackground(
        runtimeConfig.formatDefault, runtimeConfig.backgroundDefault)) {
      return ToolArgumentResolution.invalid(
          errorCode: 'invalid_image_format', errorSummary: '透明背景需要 PNG 或 WebP');
    }
    return ToolArgumentResolution.valid({
      'prompt': prompt.trim(),
      'model': resolvedModel,
      'size': size,
      'mode': resolvedMode,
      if (referenceImages.isNotEmpty) 'reference_images': referenceImages,
      if (runtimeConfig.formatDefault != null)
        'format': runtimeConfig.formatDefault,
      if (runtimeConfig.backgroundDefault != null)
        'background': runtimeConfig.backgroundDefault,
      'quality': resolvedQuality,
      'provider': resolvedProvider,
    });
  }

  @override
  Future<ToolResult> execute(ToolExecutionContext context) async {
    if (context.isCancellationRequested?.call() == true) {
      return const ToolResult(
        toolName: 'generate_image',
        status: ToolExecutionStatus.failure,
        summary: '生成图片已取消',
        data: {'reason': 'cancelled'},
        errorMessage: 'cancelled',
      );
    }
    final rawReferenceImages = context.arguments['reference_images'];
    final referenceInputs = <ReferenceImageInput>[];
    if (rawReferenceImages is List && rawReferenceImages.isNotEmpty) {
      if (rawReferenceImages.length > maxReferenceImages) {
        return _referenceFailure(
          code: 'too_many_reference_images',
          summary: '编辑图片失败：单次最多支持 $maxReferenceImages 张参考图片',
        );
      }
      final loaded = await _loadReferenceImages(
        rawPaths: rawReferenceImages,
        context: context,
      );
      if (loaded.failure != null) {
        return loaded.failure!;
      }
      referenceInputs.addAll(loaded.images);
    }

    if (context.isCancellationRequested?.call() == true) {
      return const ToolResult(
        toolName: 'generate_image',
        status: ToolExecutionStatus.failure,
        summary: '生成图片已取消',
        data: {'reason': 'cancelled'},
        errorMessage: 'cancelled',
      );
    }

    final generator = _imageGenerator;
    if (generator is ImageGenerator) {
      return generator(
        prompt: context.arguments['prompt'] as String,
        model: context.arguments['model'] as String?,
        size: context.arguments['size'] as String,
        quality: context.arguments['quality'] as String?,
        format: context.arguments['format'] as String?,
        background: context.arguments['background'] as String?,
        provider: context.arguments['provider'] as String?,
        apiKey: context.arguments['apiKey'] as String?,
        baseUrl: context.arguments['baseUrl'] as String?,
        referenceImages: referenceInputs,
      );
    }
    if (referenceInputs.isNotEmpty) {
      return const ToolResult(
        toolName: 'generate_image',
        status: ToolExecutionStatus.failure,
        summary: '编辑图片失败：当前生图适配器不支持参考图片',
        data: {'reason': 'image_editing_not_supported'},
        errorMessage: 'image_editing_not_supported',
      );
    }
    return generator(
      prompt: context.arguments['prompt'] as String,
      model: context.arguments['model'] as String?,
      size: context.arguments['size'] as String,
      quality: context.arguments['quality'] as String?,
      format: context.arguments['format'] as String?,
      background: context.arguments['background'] as String?,
      provider: context.arguments['provider'] as String?,
      apiKey: context.arguments['apiKey'] as String?,
      baseUrl: context.arguments['baseUrl'] as String?,
    );
  }

  Future<({List<ReferenceImageInput> images, ToolResult? failure})>
      _loadReferenceImages({
    required List<dynamic> rawPaths,
    required ToolExecutionContext context,
  }) async {
    final fileTools = context.hostAdapters.fileTools;
    if (fileTools == null) {
      return (
        images: const <ReferenceImageInput>[],
        failure: const ToolResult(
          toolName: 'generate_image',
          status: ToolExecutionStatus.failure,
          summary: '编辑图片失败：文件沙箱适配器不可用',
          data: {'reason': 'unsupported_tool'},
          errorMessage: 'unsupported_tool',
        ),
      );
    }

    final readAccess = fileTools.readAccess(context.currentTurnEvents);
    final String canonicalRoot;
    try {
      await fileTools.rootService.ensureReady();
      canonicalRoot =
          await fileTools.rootService.rootDirectory.resolveSymbolicLinks();
    } on FileSystemException {
      return (
        images: const <ReferenceImageInput>[],
        failure: const ToolResult(
          toolName: 'generate_image',
          status: ToolExecutionStatus.failure,
          summary: '编辑图片失败：无法校验工作区沙箱根目录',
          data: {'reason': 'invalid_reference_image_path'},
          errorMessage: 'invalid_reference_image_path',
        ),
      );
    }

    final loaded = <ReferenceImageInput>[];
    for (final raw in rawPaths) {
      if (raw is! String || raw.trim().isEmpty) {
        return (
          images: const <ReferenceImageInput>[],
          failure: _referenceFailure(
            code: 'invalid_reference_image_path',
            summary: '编辑图片失败：参考图片路径无效',
          ),
        );
      }

      final resolution = fileTools.pathPolicy.normalizeSandboxPath(
        raw,
        cwd: context.cwd,
      );
      if (!resolution.isValid ||
          resolution.agentPath == null ||
          resolution.relativePath == null) {
        return (
          images: const <ReferenceImageInput>[],
          failure: _referenceFailure(
            code: 'invalid_reference_image_path',
            summary: '编辑图片失败：参考图片路径超出工作区沙箱',
          ),
        );
      }

      final agentPath = resolution.agentPath!;
      if (!await readAccess(agentPath)) {
        return (
          images: const <ReferenceImageInput>[],
          failure: _referenceFailure(
            code: 'invalid_reference_image_path',
            summary: '编辑图片失败：无权访问该参考图片路径',
            agentPath: agentPath,
          ),
        );
      }

      final file = fileTools.rootService.resolveFile(resolution.relativePath!);
      final entityType =
          await FileSystemEntity.type(file.path, followLinks: false);
      if (entityType == FileSystemEntityType.notFound) {
        return (
          images: const <ReferenceImageInput>[],
          failure: _referenceFailure(
            code: 'reference_image_not_found',
            summary: '编辑图片失败：找不到参考图片',
            agentPath: agentPath,
          ),
        );
      }
      if (entityType != FileSystemEntityType.file) {
        return (
          images: const <ReferenceImageInput>[],
          failure: _referenceFailure(
            code: 'invalid_reference_image_path',
            summary: '编辑图片失败：参考图片路径不是常规文件',
            agentPath: agentPath,
          ),
        );
      }

      final String canonicalFile;
      try {
        canonicalFile = await file.resolveSymbolicLinks();
      } on FileSystemException {
        return (
          images: const <ReferenceImageInput>[],
          failure: _referenceFailure(
            code: 'invalid_reference_image_path',
            summary: '编辑图片失败：参考图片路径无法解析',
            agentPath: agentPath,
          ),
        );
      }
      if (!(path.equals(canonicalFile, canonicalRoot) ||
          path.isWithin(canonicalRoot, canonicalFile))) {
        return (
          images: const <ReferenceImageInput>[],
          failure: _referenceFailure(
            code: 'invalid_reference_image_path',
            summary: '编辑图片失败：参考图片符号链接超出工作区沙箱',
            agentPath: agentPath,
          ),
        );
      }

      final resolvedFile = File(canonicalFile);
      final stat = await resolvedFile.stat();
      if (stat.size > maxReferenceImageBytes) {
        return (
          images: const <ReferenceImageInput>[],
          failure: _referenceFailure(
            code: 'reference_image_too_large',
            summary: '编辑图片失败：参考图片超过 8 MiB 限制',
            agentPath: agentPath,
            byteSize: stat.size,
          ),
        );
      }

      final bytes = await resolvedFile.readAsBytes();
      if (bytes.length > maxReferenceImageBytes) {
        return (
          images: const <ReferenceImageInput>[],
          failure: _referenceFailure(
            code: 'reference_image_too_large',
            summary: '编辑图片失败：参考图片超过 8 MiB 限制',
            agentPath: agentPath,
            byteSize: bytes.length,
          ),
        );
      }

      final detectedMime = ImagePayloadNormalizer.detectImageMimeType(bytes);
      if (detectedMime == null ||
          !ImagePayloadNormalizer.supportedMimeTypes.contains(detectedMime)) {
        return (
          images: const <ReferenceImageInput>[],
          failure: _referenceFailure(
            code: 'unsupported_reference_image',
            summary: '编辑图片失败：参考图片仅支持 PNG、JPEG 或 WebP 格式',
            agentPath: agentPath,
          ),
        );
      }

      final fileName = path.posix.basename(agentPath);
      loaded.add(
        ReferenceImageInput(
          bytes: bytes,
          mimeType: detectedMime,
          fileName: fileName.isEmpty ? 'reference.png' : fileName,
          agentPath: agentPath,
        ),
      );
    }

    return (images: loaded, failure: null);
  }

  ToolResult _referenceFailure({
    required String code,
    required String summary,
    String? agentPath,
    int? byteSize,
  }) {
    return ToolResult(
      toolName: 'generate_image',
      status: ToolExecutionStatus.failure,
      summary: summary,
      data: {
        'reason': code,
        if (agentPath != null) 'filePath': agentPath,
        if (byteSize != null) 'byteSize': byteSize,
      },
      errorMessage: code,
    );
  }

  bool _validFlexibleSize(String size) {
    final match = RegExp(r'^(\d+)x(\d+)$').firstMatch(size);
    if (match == null) return false;
    final width = int.tryParse(match[1]!);
    final height = int.tryParse(match[2]!);
    if (width == null || height == null || width <= 0 || height <= 0) {
      return false;
    }
    final smaller = width < height ? width : height;
    final larger = width > height ? width : height;
    return width % 16 == 0 &&
        height % 16 == 0 &&
        larger <= 3840 &&
        larger <= smaller * 3 &&
        width * height >= 655360 &&
        width * height <= 8294400;
  }

  String? _readOptionalString(dynamic value) {
    if (value is! String) {
      return null;
    }
    final trimmed = value.trim();
    return trimmed.isEmpty ? null : trimmed;
  }
}

typedef ImageGenerationRuntimeConfigResolver
    = Future<ImageGenerationRuntimeConfig?> Function();
