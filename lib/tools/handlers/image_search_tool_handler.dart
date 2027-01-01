import '../../models/chat_message.dart';
import '../../models/tool/localized_tool_text.dart';
import '../../models/tool/tool_argument_property.dart';
import '../../models/tool/tool_argument_schema.dart';
import '../../models/tool/tool_definition.dart';
import '../../services/tool_executor.dart';
import '../../services/web_search_images.dart';
import '../core/tool_argument_resolution.dart';
import '../core/tool_execution_context.dart';
import '../core/tool_handler.dart';

/// Finds existing photos independently of factual research. Only descriptions
/// and opaque references are projected to the planner, never image bytes.
class ImageSearchToolHandler extends ToolHandler {
  ImageSearchToolHandler({required WebSearcher webSearcher})
      : _search = webSearcher;

  final WebSearcher _search;

  static const _description =
      'Find existing photos of one specific subject for an illustrated answer. '
      'Use when seeing the subject helps the reader recognize, compare or choose. '
      'Use a focused visual query. Independent searches can run together. '
      'Returns up to three candidate photoIds with descriptions and source domains for the answer or HTML in this turn. '
      'Use only relevant matches. If none fit, continue without a photo.';

  @override
  ToolDefinition get definition => const ToolDefinition(
        name: 'image_search',
        title: 'Image Search',
        localizedTitle:
            LocalizedToolText(english: 'Image Search', chinese: '搜索图片'),
        descriptionForModel: _description,
        localizedDescriptionForModel: LocalizedToolText(
          english: _description,
          chinese:
              '为图文回答查找一个具体对象的现有照片。当看到实物有助于辨认、比较或选择时使用。搜索词聚焦画面主体，独立检索可并行。返回至多三张候选图的 photoId、描述和来源域名，供本轮正文或 HTML 使用。只选匹配的照片，没有合适的就省略。',
        ),
        isConcurrencySafe: true,
        supportedPlatforms: [
          'android',
          'ios',
          'web',
          'macos',
          'windows',
          'linux',
        ],
        parameters: {'query': 'string'},
        argumentSchema: ToolArgumentSchema(
          properties: {
            'query': ToolArgumentProperty.string(
              description:
                  'Subject name, distinguishing features or viewpoint.',
              localizedDescription: LocalizedToolText(
                english: 'Subject name, distinguishing features or viewpoint.',
                chinese: '画面主体名称、辨识特征或拍摄角度。',
              ),
            ),
          },
          required: ['query'],
        ),
      );

  @override
  Future<ToolArgumentResolution> normalizeArguments({
    required Map<String, dynamic> rawArguments,
    required String userMessage,
    required List<ChatMessage> history,
    required DateTime now,
  }) async {
    final query = rawArguments['query'];
    if (query is! String || query.trim().isEmpty) {
      return ToolArgumentResolution.invalid(
        errorCode: 'invalid_query',
        errorSummary: '搜索图片失败，缺少有效查询词',
      );
    }
    return ToolArgumentResolution.valid({'query': query.trim()});
  }

  @override
  Future<ToolResult> execute(ToolExecutionContext context) async {
    final query = context.arguments['query'] as String;
    final result = await _search(query: query, includeImages: true);
    final success = result.status == ToolExecutionStatus.success;
    final images =
        normalizeWebSearchImages(success ? result.data['images'] : null);
    return ToolResult(
      toolName: definition.name,
      status: result.status,
      summary: !success
          ? '搜索图片失败'
          : images.isEmpty
              ? '未找到可用图片'
              : '找到 ${images.length} 张候选图片',
      data: {
        'query': query,
        if (result.data['provider'] is String)
          'provider': result.data['provider'],
        if (success) 'images': images,
        if (!success)
          'reason':
              result.data['reason'] ?? result.errorMessage ?? 'search_failed',
      },
      errorMessage: result.errorMessage,
    );
  }
}
