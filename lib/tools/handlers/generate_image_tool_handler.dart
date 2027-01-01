import '../../services/turn_delivery.dart';
import '../../models/chat_message.dart';
import '../../models/llm/image_generation_preferences.dart';
import '../../models/tool/localized_tool_text.dart';
import '../../models/tool/tool_argument_property.dart';
import '../../models/tool/tool_argument_schema.dart';
import '../../models/tool/tool_definition.dart';
import '../../services/image_generation_config_resolver.dart';
import '../../services/tool_executor.dart';
import '../core/tool_argument_resolution.dart';
import '../core/tool_execution_context.dart';
import '../core/tool_handler.dart';

/// Handles text-to-image generation through the configured image provider.
class GenerateImageToolHandler extends ToolHandler {
  GenerateImageToolHandler({
    required ImageGenerator imageGenerator,
    ImageGenerationRuntimeConfigResolver? resolveRuntimeConfig,
  })  : _imageGenerator = imageGenerator,
        _resolveRuntimeConfig = resolveRuntimeConfig;

  final ImageGenerator _imageGenerator;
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
            'Generate a new image from a text prompt when the user explicitly asks for image creation, illustration, visual assets, cover art, mockups, or other generated visual output. Use the configured quality by default. Set quality to high when the user explicitly requests high quality or print quality. Do not use this for image understanding or when the user only asks how to generate images.',
        localizedDescriptionForModel: LocalizedToolText(
          english:
              'Generate a new image from a text prompt when the user explicitly asks for image creation, illustration, visual assets, cover art, mockups, or other generated visual output. Use the configured quality by default. Set quality to high when the user explicitly requests high quality or print quality. Do not use this for image understanding or when the user only asks how to generate images.',
          chinese:
              '当用户明确要求生成图片、插图、视觉素材、封面、视觉稿或其他图片输出时使用。默认使用配置的质量。用户明确要求高质量或印刷质量时可将 quality 设为 high。不要用于图片理解，也不要在用户只是询问如何生成图片时调用。',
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
        },
        argumentSchema: ToolArgumentSchema(
          properties: {
            'final_delivery': finalDeliveryProperty,
            'prompt': ToolArgumentProperty.string(
              description: 'Detailed prompt describing the image to generate.',
              localizedDescription: LocalizedToolText(
                english: 'Detailed prompt describing the image to generate.',
                chinese: '描述要生成图片的详细提示词。',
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
      if (runtimeConfig.formatDefault != null)
        'format': runtimeConfig.formatDefault,
      if (runtimeConfig.backgroundDefault != null)
        'background': runtimeConfig.backgroundDefault,
      'quality': resolvedQuality,
      'provider': resolvedProvider,
    });
  }

  @override
  Future<ToolResult> execute(ToolExecutionContext context) {
    return _imageGenerator(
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
