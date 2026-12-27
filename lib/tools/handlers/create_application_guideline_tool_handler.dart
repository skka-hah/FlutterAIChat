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
            'Write only the inner HTML of #artifact-root. Start with the working interface. Reuse the UI patterns above. Use CSS only for what is unique to the task, then plain JavaScript last. Work offline without external requests, libraries, nested frames or browser storage. ${ArtifactGuidelineContractBuilder.authoringNote}',
        'host_markup_contract': '''
<!-- Already on screen: native back button and application title. Host supplies page background, font, ${ArtifactHostStyleBuilder.applicationInset}px insets and this wrapper. -->
<main id="artifact-root"><!-- your fragment here --></main>
Optional built-in patterns, also available for dynamic content. No CSS needed:
<div class="app-empty"><p>…</p><button data-variant="primary">…</button></div>
<div class="app-row"><span class="app-meta">…</span><button data-variant="quiet">…</button></div>
<div class="app-list">
  <details class="app-detail">
    <summary><span>…<small class="app-meta">…</small></span></summary>
    <div class="app-actions"><button data-variant="quiet">…</button></div>
  </details>
</div>
Tap the content to reveal secondary actions. Native details supplies the chevron and behavior.
''',
        'layout_constraints': const [
          ArtifactGuidelineContractBuilder.compositionGuide,
          'Use the user’s language and requested style. Design the returning user’s screen first. Show the actual work immediately. No marketing header, tutorial, invented metrics or unrequested features. Give text the reading width. Let graphics communicate real state or illustrate the subject.',
          'For repeated items keep just the frequent action visible by default. Put occasional and destructive actions behind disclosure. Open editors on demand. Check first use, saved content, editing and recovery. In empty states offer the first action once.',
          'Use inline UI or <dialog> with showModal() and close(). Sandbox blocks alert(), confirm() and prompt().',
          'Use var(--app-artifact-text-primary), --app-artifact-text-secondary, --app-artifact-surface, --app-artifact-border-subtle and --app-artifact-chart-1 through -5. Pair --app-artifact-action with --app-artifact-on-action. Check contrast, 320px widths, long text and keyboard. Label fields. Targets ≥${ArtifactHostStyleBuilder.touchTarget}px. Respect reduced motion.',
        ],
        'rendering_rules': [
          ArtifactIcons.guide,
          ArtifactGuidelineContractBuilder.controlGuide,
          'Await saved state on open before rendering or changing it. A failed read is not an empty collection. Await writes before showing success. Keep the main task available after restoring data.',
          'Trigger device actions only from explicit user choices. Keep work intact on cancellation or error and allow retry. Put user and device text into the DOM via textContent. An ImageRef cannot be used as an image URL.',
          'To retain data, Read then Edit the existing sourcePath. Editing cannot add permissions. If new modules are necessary, explain that a new creation has separate data.',
        ],
        'sdk': ApplicationCapabilities.guide(modules),
      }),
    );
  }
}
