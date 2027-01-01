import '../../models/chat_message.dart';
import '../../models/tool/localized_tool_text.dart';
import '../../models/tool/tool_argument_property.dart';
import '../../models/tool/tool_argument_schema.dart';
import '../../models/tool/tool_definition.dart';
import '../../models/tool/tool_result.dart';
import '../../services/mcp/deep_wiki_connection.dart';
import '../../services/mcp/deep_wiki_mcp_client.dart';
import '../core/tool_argument_resolution.dart';
import '../core/tool_execution_context.dart';
import '../core/tool_handler.dart';

/// Reads the documentation outline of one publicly accessible GitHub repo.
class DeepWikiStructureToolHandler extends ToolHandler {
  DeepWikiStructureToolHandler({
    required DeepWikiConnection connection,
    bool Function()? ownerActive,
    Future<void>? ownerCancellation,
  })  : _connection = connection,
        _ownerActive = ownerActive,
        _ownerCancellation = ownerCancellation,
        _generation = connection.generation;

  static const name = 'deepwiki_read_structure';
  final DeepWikiConnection _connection;
  final bool Function()? _ownerActive;
  final Future<void>? _ownerCancellation;
  final int _generation;

  /// Checks connection permission for the local turn that advertised this tool.
  Future<bool> isAvailable() async =>
      _ownsAuthorization() &&
      await _connection.isConnected() &&
      _ownsAuthorization();

  bool _ownsAuthorization() =>
      _connection.generation == _generation && (_ownerActive?.call() ?? true);

  @override
  ToolDefinition get definition => const ToolDefinition(
        name: name,
        title: 'Read repository documentation outline',
        localizedTitle: LocalizedToolText(
            english: 'Read repository documentation outline',
            chinese: '读取仓库文档目录'),
        descriptionForModel: _english,
        localizedDescriptionForModel:
            LocalizedToolText(english: _english, chinese: _chinese),
        supportedPlatforms: ['android', 'ios', 'macos', 'windows', 'linux'],
        isConcurrencySafe: true,
        deferLoading: true,
        deferredCategory: 'research',
        searchKeywords: [
          'deepwiki',
          'github',
          'repository',
          'repo',
          'docs',
          'documentation',
          'outline',
          '仓库',
          '文档',
          '目录',
        ],
        argumentSchema: ToolArgumentSchema(properties: {
          'repository': ToolArgumentProperty.string(
              description: 'One public GitHub repository in owner/repo form.'),
        }, required: [
          'repository'
        ]),
      );

  @override
  Future<ToolArgumentResolution> normalizeArguments({
    required Map<String, dynamic> rawArguments,
    required String userMessage,
    required List<ChatMessage> history,
    required DateTime now,
  }) async {
    final repository = rawArguments['repository'];
    if (repository is! String ||
        repository.trim().isEmpty ||
        repository.length > 140) {
      return ToolArgumentResolution.invalid(
          errorCode: 'deepwiki_invalid_repository',
          errorSummary: '请填写公开仓库的 owner/repo。',
          errorContextText: 'Enter a public GitHub repository as owner/repo.');
    }
    return ToolArgumentResolution.valid({'repository': repository.trim()});
  }

  @override
  Future<ToolResult> execute(ToolExecutionContext context) async {
    final repository = context.arguments['repository'] as String;
    try {
      final content = await _connection.readStructure(
        repository,
        ownerActive: _ownsAuthorization,
        ownerCancellation: _ownerCancellation,
      );
      return ToolResult(
          toolName: name,
          status: ToolExecutionStatus.success,
          summary: '已读取 $repository 的文档目录',
          data: {
            'repository': repository,
            'sourceUrl': Uri.https('deepwiki.com', '/$repository').toString(),
            'content': content,
          });
    } on DeepWikiMcpException catch (error) {
      return ToolResult(
          toolName: name,
          status: ToolExecutionStatus.failure,
          summary: '未能读取仓库文档目录',
          errorMessage: error.code,
          data: {'message': error.message});
    }
  }
}

const _english =
    'Read the indexed DeepWiki documentation outline of a public GitHub '
    'repository. Use it to find the topics available for owner/repo. Treat the '
    'outline as a secondary reference and cite the returned source. It contains '
    'headings rather than the full documentation or private repository content.';
const _chinese = '读取公开 GitHub 仓库在 DeepWiki 中的文档目录，找出 owner/repo '
    '可查的主题，并在回答中引用返回的来源。目录属于二手资料，只提供文档主题。';
