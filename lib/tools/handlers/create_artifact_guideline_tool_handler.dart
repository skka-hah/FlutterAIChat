import '../../models/tool/localized_tool_text.dart';
import '../../models/tool/tool_argument_schema.dart';
import '../../models/tool/tool_definition.dart';
import '../../models/tool/tool_result.dart';
import '../../services/artifact/artifact_guideline_contract_builder.dart';
import '../../theme/app_theme_spec.dart';
import '../core/tool_argument_resolution.dart';
import '../core/tool_execution_context.dart';
import '../core/tool_handler.dart';

/// Supplies the same theme and mobile authoring rules used by the preview.
class CreateArtifactGuidelineToolHandler extends ToolHandler {
  CreateArtifactGuidelineToolHandler({
    required AppThemeSpec Function() activeThemeSpecProvider,
    ArtifactGuidelineContractBuilder? contractBuilder,
  })  : _activeThemeSpecProvider = activeThemeSpecProvider,
        _contractBuilder =
            contractBuilder ?? const ArtifactGuidelineContractBuilder();

  final AppThemeSpec Function() _activeThemeSpecProvider;
  final ArtifactGuidelineContractBuilder _contractBuilder;

  @override
  ToolDefinition get definition => const ToolDefinition(
        name: 'create_visualization__guideline',
        title: 'Artifact Guideline',
        localizedTitle: LocalizedToolText(
          english: 'Artifact Guideline',
          chinese: 'Artifact 规范说明',
        ),
        descriptionForModel: _englishDescription,
        supportedPlatforms: ['android', 'ios', 'macos'],
        argumentSchema: ToolArgumentSchema(properties: {}),
        localizedDescriptionForModel: LocalizedToolText(
          english: _englishDescription,
          chinese: _chineseDescription,
        ),
      );

  @override
  Future<ToolArgumentResolution> normalizeArguments({
    required Map<String, dynamic> rawArguments,
    required String userMessage,
    required List history,
    required DateTime now,
  }) async {
    return ToolArgumentResolution.valid(const <String, dynamic>{});
  }

  @override
  Future<ToolResult> execute(ToolExecutionContext context) async {
    final contract = _contractBuilder.build(spec: _activeThemeSpecProvider());
    return ToolResult(
      toolName: 'create_visualization__guideline',
      status: ToolExecutionStatus.success,
      summary: '已返回 artifact guideline',
      data: contract.toJson(),
    );
  }
}

const String _englishDescription = '''
Read the current host theme, mobile layout and rendering constraints.
This tool is the required prerequisite for the first version of each visual.
You can gather source material before or after this call. Apply its result as the required authoring contract for the next `create_visualization` call.
Source is always authored for placement inside the host-provided `#artifact-root`.
Reuse the result for edits unless it is missing or the theme changed.
''';

const String _chineseDescription = '''
读取当前宿主主题、手机布局和渲染约束。
每个可视化首次创建前都需读取此规范。可以在读取前后收集所需素材。
将结果作为下一次 `create_visualization` 的强制编写规范。
源码始终只包含放在宿主 `#artifact-root` 内的内容。
修改同一可视化时复用已有结果，除非规范缺失或主题已变。
''';
