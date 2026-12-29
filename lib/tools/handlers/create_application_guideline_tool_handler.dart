import '../../models/chat_message.dart';
import '../../models/tool/localized_tool_text.dart';
import '../../models/tool/tool_definition.dart';
import '../../models/tool/tool_result.dart';
import '../../services/application/application_ui_guide.dart';
import '../../services/application/capabilities.dart';
import '../../services/artifact/artifact_guideline_contract_builder.dart';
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
      'Read the mobile design guide, HTML, React, and Three.js authoring requirements, built-in UI patterns, and available SDK methods. You can batch this call with independent source lookups. Wait for the guide before the first create_application call. Reuse the guide for edits while current.';
  static const _chinese =
      '读取手机应用设计指南、HTML、React 和 Three.js 创作要求、内置样式与可用接口。可与独立的资料查证同批调用。首次调用 create_application 前须等待读取结果。修改时可复用仍然有效的指南。';

  @override
  ToolDefinition get definition => const ToolDefinition(
        name: 'create_application__guideline',
        title: 'Application Guideline',
        localizedTitle: LocalizedToolText(
          english: 'Application Guideline',
          chinese: '应用创作指南',
        ),
        descriptionForModel: _english,
        isConcurrencySafe: true,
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
            'For HTML, write the inner HTML of #artifact-root with inline CSS and plain JavaScript last. Three.js uses the same HTML source shape. Applications work offline without external requests, nested frames or browser storage. ${ApplicationUiGuide.review} ${ArtifactGuidelineContractBuilder.authoringNote}',
        'react': {
          'runtime': 'react',
          'authoring':
              'A single JSX file, up to 48 KiB. Import React and named hooks from react and {createRoot} from react-dom/client. Render into document.getElementById("artifact-root"). Keep styles with the component. Use these two static imports only. Use no exports or dynamic imports.',
          'revision':
              'Read and Edit the .jsx sourcePath to retain its data. Changes are compiled before saving. Use the same artifact SDK and mobile layout contract as HTML.',
        },
        'three': {
          'runtime': 'three',
          'authoring':
              'Use one responsively sized canvas, a reset button, and readable fallback content visible by default. In a plain script, access {THREE, mount} from window.artifact3d. Create a THREE.Scene and a camera, then call mount({canvas, scene, camera, resetButton, fallback, target}). The optional target is a THREE.Vector3. Pass actual elements for canvas, resetButton, and fallback. Keep geometry local. Use no external URLs, module imports, or animation loops.',
          'revision':
              'The host manages controls, drawing, and fallback visibility. Make the fallback convey the key spatial information before the first frame and if graphics are unavailable. Read and Edit the saved .html sourcePath to retain app data. The same artifact SDK and mobile layout contract apply.',
        },
        'host_markup_contract': ApplicationUiGuide.markup,
        'layout_constraints': ApplicationUiGuide.layout,
        'rendering_rules': [
          ...ApplicationUiGuide.rendering,
          'The sandbox blocks native form submission. Use buttons with type="button" and handle activation locally. For keyboard submission, handle Enter on the relevant input.',
          ArtifactIcons.guide,
          'Honor supplied content and requested starting values on first open. Never invent personal records. For persistence, await storage.get. Use initial state only for a missing key (null). Keep deliberately emptied data empty. On failure preserve work and offer retry. Await writes before showing success.',
          'Use device actions only on explicit taps. Handle cancellation and rejected Promises, including optional feedback. Put user and device text into the DOM via textContent. An ImageRef cannot be used as an image URL.',
          'To retain data, Read then Edit the existing sourcePath. Editing cannot add permissions. If new modules are necessary, explain that a new creation has separate data.',
        ],
        'sdk': ApplicationCapabilities.guide(modules),
      }),
    );
  }
}
