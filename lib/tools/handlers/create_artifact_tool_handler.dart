import '../../services/turn_delivery.dart';
import '../../models/artifact/artifact_record.dart';
import '../../models/artifact/artifact_type.dart';
import '../../models/tool/localized_tool_text.dart';
import '../../models/tool/tool_argument_property.dart';
import '../../models/tool/tool_argument_schema.dart';
import '../../models/tool/tool_definition.dart';
import '../../models/tool/tool_result.dart';
import '../../repositories/artifact_repository.dart';
import '../../services/artifact/artifact_file_storage_service.dart';
import '../../services/artifact/artifact_source_sanitizer.dart';
import '../../services/artifact/artifact_search_photos.dart';
import '../core/tool_argument_resolution.dart';
import '../core/tool_execution_context.dart';
import '../core/tool_handler.dart';

/// Publishes a self-contained visual within a chat answer.
class CreateArtifactToolHandler extends ToolHandler {
  CreateArtifactToolHandler({
    required ArtifactRepository artifactRepository,
    required ArtifactFileStorageService fileStorageService,
    ArtifactSourceSanitizer? sanitizer,
  })  : _artifactRepository = artifactRepository,
        _fileStorageService = fileStorageService,
        _sanitizer = sanitizer ?? const ArtifactSourceSanitizer();

  static const _sourceTypes = ['html', 'svg'];
  static const _idRule =
      'Stable kebab-case identifier, 1–40 characters using a–z, 0–9 and hyphens.';
  static const _typeRule =
      'Use svg for a standalone static SVG. Use html for mixed content, inline SVG, Canvas or scripts.';

  final ArtifactRepository _artifactRepository;
  final ArtifactFileStorageService _fileStorageService;
  final ArtifactSourceSanitizer _sanitizer;

  @override
  ToolDefinition get definition => const ToolDefinition(
        name: 'create_visualization',
        title: 'Create Artifact',
        localizedTitle: LocalizedToolText(
          english: 'Create Artifact',
          chinese: '创建可视化产物',
        ),
        descriptionForModel: _englishArtifactDescription,
        localizedDescriptionForModel: LocalizedToolText(
          english: _englishArtifactDescription,
          chinese: _chineseArtifactDescription,
        ),
        supportedPlatforms: ['android', 'ios', 'macos'],
        argumentSchema: ToolArgumentSchema(
          properties: {
            'id': ToolArgumentProperty.string(
              description: _idRule,
              localizedDescription: LocalizedToolText(
                english: _idRule,
                chinese: '稳定的 kebab-case 标识，限 1 至 40 个小写英文字母、数字或连字符。',
              ),
            ),
            'type': ToolArgumentProperty.string(
              description: _typeRule,
              enumValues: _sourceTypes,
              localizedDescription: LocalizedToolText(
                english: _typeRule,
                chinese: '独立静态 SVG 使用 svg。混合内容、内联 SVG、Canvas 或脚本使用 html。',
              ),
            ),
            'title': ToolArgumentProperty.string(
              description:
                  'Short title displayed by the host above the visual.',
              localizedDescription: LocalizedToolText(
                english: 'Short title displayed by the host above the visual.',
                chinese: '宿主在图上方显示的简短标题。',
              ),
            ),
            'final_delivery': finalDeliveryProperty,
            'source': ToolArgumentProperty.string(
              description:
                  'Fragment inside #artifact-root. Start with visible markup. Put any HTML scripts last.',
              localizedDescription: LocalizedToolText(
                english:
                    'Fragment inside #artifact-root. Start with visible markup. Put any HTML scripts last.',
                chinese: '放入 #artifact-root 的片段。先写可见内容。HTML 如需脚本，放在最后。',
              ),
            ),
          },
          required: ['id', 'type', 'title', 'source'],
        ),
      );

  @override
  Future<ToolArgumentResolution> normalizeArguments({
    required Map<String, dynamic> rawArguments,
    required String userMessage,
    required List history,
    required DateTime now,
  }) async {
    final id = rawArguments['id'];
    final type = rawArguments['type'];
    final title = rawArguments['title'];
    final source = rawArguments['source'];

    if (id is! String || !RegExp(r'^[a-z0-9-]{1,40}$').hasMatch(id.trim())) {
      return ToolArgumentResolution.invalid(
        errorCode: 'invalid_artifact_id',
        errorSummary: 'create_visualization failed: invalid id',
        errorContextText:
            'Retry create_visualization with id, type, title and source. Invalid id. $_idRule',
      );
    }
    if (type is! String || !_sourceTypes.contains(type)) {
      return ToolArgumentResolution.invalid(
        errorCode: 'invalid_artifact_type',
        errorSummary: 'create_visualization failed: invalid type',
        errorContextText:
            'Retry create_visualization with id, type, title and source. Invalid type. $_typeRule',
      );
    }
    if (title is! String || title.trim().isEmpty) {
      return ToolArgumentResolution.invalid(
        errorCode: 'invalid_artifact_title',
        errorSummary: 'create_visualization failed: invalid title',
        errorContextText:
            'Retry create_visualization with id, type, title and source. Invalid title. Provide a nonempty title.',
      );
    }
    if (source is! String || source.trim().isEmpty) {
      return ToolArgumentResolution.invalid(
        errorCode: 'invalid_artifact_source',
        errorSummary: 'create_visualization failed: invalid source',
        errorContextText:
            'Retry create_visualization with id, type, title and source. Invalid source. Provide a nonempty source fragment.',
      );
    }

    return ToolArgumentResolution.valid({
      'id': id.trim(),
      'type': type,
      'title': title.trim(),
      'source': source,
    });
  }

  @override
  Future<ToolResult> execute(ToolExecutionContext context) async {
    final artifactId = context.arguments['id'] as String;
    final type =
        ArtifactTypeX.fromWireValue(context.arguments['type'] as String);
    final title = context.arguments['title'] as String;
    final source = context.arguments['source'] as String;

    final resolved = type == ArtifactType.html
        ? resolveSearchPhotos(source, context.currentTurnEvents)
        : source;
    final sanitized = _sanitizer.sanitize(resolved);
    if (!sanitized.isValid) {
      return ToolResult(
        toolName: 'create_visualization',
        status: ToolExecutionStatus.failure,
        summary: '创建 artifact 失败',
        data: {
          'artifactId': artifactId,
          'reason': sanitized.errorCode ?? 'invalid_source',
          if (sanitized.correction != null) 'message': sanitized.correction,
        },
        errorMessage: sanitized.errorCode ?? 'invalid_source',
      );
    }

    final transition = context.workspace?.isDefault == true
        ? await context.hostAdapters.workspace
            ?.ensureWorkspaceForLongLivedOutput(
            context.groupId,
          )
        : null;
    final created = await _fileStorageService.saveArtifactSource(
      groupId: context.groupId,
      artifactId: artifactId,
      title: title,
      type: type,
      source: sanitized.sanitizedSource,
      warnings: sanitized.warnings,
    );

    await _artifactRepository.upsertRecord(
      ArtifactRecord(
        artifactId: artifactId,
        groupId: context.groupId,
        title: title,
        type: type,
        sourcePath: created.sourcePath,
        originTurnId: 0,
        createdAt: context.now,
        lastUpdatedAt: context.now,
      ),
    );

    return ToolResult(
      toolName: 'create_visualization',
      status: ToolExecutionStatus.success,
      summary: '已创建 artifact：$artifactId',
      data: {
        ...created.toJson(),
        if (transition != null) 'workspaceId': transition.workspace.workspaceId,
        if ((transition?.reminderMessage ?? '').isNotEmpty)
          'workspaceChangeReminder': transition!.reminderMessage,
        'message': '已创建 artifact：$artifactId\nsourcePath：${created.sourcePath}',
      },
    );
  }
}

const String _englishArtifactDescription = '''
Publish a self-contained SVG or HTML visual inline in the reply when the native components lack the required drawing, layout or interaction capabilities. Match the user's language and purpose. Make the explanation visible at first glance.

<authoring_protocol>
- Read `create_visualization__guideline` and gather any needed material before creating a new visual. Treat the latest guideline result as the required authoring contract.
- Emit id, type, title, then source. Write only the fragment inside the host-provided `#artifact-root`. Omit the document wrapper, site chrome and repeated title.
</authoring_protocol>

<preflight_checklist>
- Verify that the content fits the available width and lets the conversation handle vertical scrolling. Let the content determine height.
- Reference host `--app-artifact-*` variables for all colors without redefining them or hardcoding values.
</preflight_checklist>

<technical_constraints>
- The host previews complete HTML elements and SVG layers as they arrive. Use the host defaults or close a minimal <style> first, write visible markup immediately and place any <script> blocks last. Include the initial SVG content before scripts run.
- Use inline SVG, Canvas, CSS and vanilla JavaScript. Reference only matching photoId values returned by image_search or fetch_webpage in this turn. No external scripts, remote CSS or API requests.
</technical_constraints>
''';

const String _chineseArtifactDescription = '''
当原生组件缺少所需的绘图、排版或交互能力时，在回复中嵌入自包含的 SVG 或 HTML。沿用用户的语言，围绕用户的目的安排画面，让人一眼看懂重点。

<authoring_protocol>
- 首次创建前，先读取 `create_visualization__guideline` 并收集所需素材。将最近一次结果作为本次调用的强制编写规范。
- 依次输出 id、type、title、source。只编写放入宿主 `#artifact-root` 的片段，省去文档外壳、站点外框和重复标题。
</authoring_protocol>

<preflight_checklist>
- 检查内容是否适应可用宽度，高度随内容自然变化，纵向滚动交给聊天列表。
- 所有颜色都引用宿主 `--app-artifact-*` 变量，不重新定义变量或硬编码色值。
</preflight_checklist>

<technical_constraints>
- 宿主会逐步预览已闭合的 HTML 元素和 SVG 图层。沿用宿主样式或先闭合极短的 <style>，立即写出可见内容，把所有 <script> 放到最后。脚本执行前就写完整 SVG 初始内容。
- 使用内联 SVG、Canvas、CSS 和原生 JavaScript。照片只引用本轮 image_search 或 fetch_webpage 返回且内容匹配的 photoId。不要使用外部脚本、远程 CSS 或 API 请求。
</technical_constraints>
''';
