import '../../models/chat_message.dart';
import '../../models/tool/localized_tool_text.dart';
import '../../models/tool/tool_definition.dart';
import '../../models/tool/tool_result.dart';
import '../../services/application/capabilities.dart';
import '../../services/artifact/artifact_guideline_contract_builder.dart';
import '../../services/artifact/artifact_host_style_builder.dart';
import '../../services/artifact/artifact_icons.dart';
import '../core/tool_argument_resolution.dart';
import '../core/tool_execution_context.dart';
import '../core/tool_handler.dart';
import 'artifact_icon_lookup.dart';

/// Returns the current mobile application authoring contract and SDK index.
class CreateApplicationGuidelineToolHandler extends ToolHandler {
  CreateApplicationGuidelineToolHandler({
    required Future<Set<String>> Function() availableModules,
  }) : _availableModules = availableModules;

  final Future<Set<String>> Function() _availableModules;

  static const _english =
      'Before the first create_application call, read the guide to building a full-screen app and check which features are available. Reuse the guide for edits while current.';
  static const _chinese =
      '首次调用 create_application 前，读取全屏应用创作指南，了解当前可用的功能。修改时可复用仍然有效的指南。';

  @override
  ToolDefinition get definition => const ToolDefinition(
        name: 'create_application__guideline',
        title: 'Application Guideline',
        localizedTitle: LocalizedToolText(
          english: 'Application Guideline',
          chinese: '应用创作指南',
        ),
        descriptionForModel: _english,
        localizedDescriptionForModel: LocalizedToolText(
          english: _english,
          chinese: _chinese,
        ),
        supportedPlatforms: ['android', 'ios'],
        argumentSchema: ArtifactIconLookup.schema,
      );

  @override
  Future<ToolArgumentResolution> normalizeArguments({
    required Map<String, dynamic> rawArguments,
    required String userMessage,
    required List<ChatMessage> history,
    required DateTime now,
  }) async =>
      ArtifactIconLookup.normalize(rawArguments);

  @override
  Future<ToolResult> execute(ToolExecutionContext context) async {
    final modules = await _availableModules();
    if (modules.isEmpty) {
      return ToolResult(
        toolName: definition.name,
        status: ToolExecutionStatus.failure,
        summary: '应用创建已禁用',
        errorMessage: 'tool_blocked',
      );
    }
    return ToolResult(
      toolName: definition.name,
      status: ToolExecutionStatus.success,
      summary: '已读取应用创作指南',
      data: ArtifactIconLookup.withMatches(context, {
        'usage':
            'For create_application write only the HTML inside #artifact-root, with inline CSS and plain JavaScript last. The host provides the page, title and exit. Work offline. No external requests, libraries, nested frames or browser storage. ${ArtifactGuidelineContractBuilder.authoringNote}',
        'layout_constraints': const [
          'Design for a full-screen phone, including narrow widths, the keyboard and vertical scrolling. Use the user’s language. Keep the primary task immediately usable. Label inputs and provide touch targets of at least ${ArtifactHostStyleBuilder.touchTarget} CSS px.',
          'Use host theme variables such as var(--app-artifact-page-bg), var(--app-artifact-surface), var(--app-artifact-text-primary), var(--app-artifact-accent) and var(--app-artifact-border-subtle). Respect reduced motion.',
        ],
        'rendering_rules': [
          ArtifactIcons.guide,
          'Await saved state on open before rendering or changing it. A failed read is not an empty collection. Await writes before showing success. Check the same render path with new and restored data.',
          'Trigger device actions only from explicit user choices. Keep work intact on cancellation or error and allow retry. Put user and device text into the DOM via textContent. An ImageRef cannot be used as an image URL.',
          'To retain data, Read then Edit the existing sourcePath. Editing cannot add permissions. If new modules are necessary, explain that a new creation has separate data.',
        ],
        'sdk': ApplicationCapabilities.guide(modules),
      }),
    );
  }
}
