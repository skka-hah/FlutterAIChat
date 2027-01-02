import 'dart:convert';
import 'dart:math';

import '../../models/artifact/application_display.dart';
import '../../models/artifact/application_runtime.dart';
import '../../models/artifact/artifact_type.dart';
import '../../models/chat_message.dart';
import '../../models/tool/localized_tool_text.dart';
import '../../models/tool/tool_argument_property.dart';
import '../../models/tool/tool_argument_schema.dart';
import '../../models/tool/tool_definition.dart';
import '../../models/tool/tool_result.dart';
import '../../services/application/application_source_path.dart';
import '../../services/application/capabilities.dart';
import '../core/tool_argument_resolution.dart';
import '../core/tool_execution_context.dart';
import '../core/tool_handler.dart';
import 'artifact_source_publisher.dart';

/// Creates an independently launchable application without executing it.
class CreateApplicationToolHandler extends ToolHandler {
  CreateApplicationToolHandler({
    required ArtifactSourcePublisher publisher,
    required Future<Set<String>> Function() availableModules,
  })  : _publisher = publisher,
        _availableModules = availableModules;

  final ArtifactSourcePublisher _publisher;
  final Future<Set<String>> Function() _availableModules;

  @override
  ToolDefinition get definition => const ToolDefinition(
        name: 'create_application',
        title: 'Create Application',
        localizedTitle: LocalizedToolText(
          english: 'Create Application',
          chinese: '创建应用',
        ),
        descriptionForModel: _english,
        localizedDescriptionForModel: LocalizedToolText(
          english: _english,
          chinese: _chinese,
        ),
        supportedPlatforms: ['android', 'ios'],
        argumentSchema: ToolArgumentSchema(
          properties: {
            'id': ArtifactSourcePublisher.idProperty,
            'title': ToolArgumentProperty.string(
              description:
                  'Short name shown on the entry and native title bar.',
              localizedDescription: LocalizedToolText(
                english: 'Short name shown on the entry and native title bar.',
                chinese: '应用入口和原生导航栏显示的简短名称。',
              ),
            ),
            'description': ToolArgumentProperty.string(
              description: 'Optional one-line purpose for the user.',
              localizedDescription: LocalizedToolText(
                english: 'Optional one-line purpose for the user.',
                chinese: '可选，用一句话说明用途。',
              ),
            ),
            'uses': ToolArgumentProperty(
              type: 'array',
              description:
                  'Declare each module you call as artifact.<module>.<method>. [] enables only storage and haptics.',
              localizedDescription: LocalizedToolText(
                english:
                    'Declare each module you call as artifact.<module>.<method>. [] enables only storage and haptics.',
                chinese:
                    '逐一声明 artifact.<模块>.<方法> 中用到的模块。[] 仅能使用 storage 和 haptics。',
              ),
              items: ToolArgumentProperty.string(
                enumValues: ApplicationCapabilities.moduleNames,
                description:
                    'Available module name from create_application__guideline.',
                localizedDescription: LocalizedToolText(
                  english:
                      'Available module name from create_application__guideline.',
                  chinese: 'create_application__guideline 中可用的模块名。',
                ),
              ),
            ),
            'replaces_source_path': ToolArgumentProperty.string(
              description:
                  'Optional exact sourcePath of an application in this conversation that this new independent instance explicitly replaces. Omit for a separate app. Edit the existing source to preserve its data.',
              localizedDescription: LocalizedToolText(
                english:
                    'Optional exact sourcePath of an application in this conversation that this new independent instance explicitly replaces. Omit for a separate app. Edit the existing source to preserve its data.',
                chinese: '可选，明确由新实例替代的本对话应用的完整 sourcePath。独立应用省略。保留数据时编辑原源码。',
              ),
            ),
            'runtime': ToolArgumentProperty.string(
              enumValues: _runtimes,
              description: _runtimeDescription,
              localizedDescription: LocalizedToolText(
                english: _runtimeDescription,
                chinese:
                    '可选创作运行时，默认 html。React 交互界面与 2D 游戏用 react，纯 HTML 3D 场景用 three，Three.js 画面搭配 React HUD/菜单用 react-three。',
              ),
            ),
            'display': ToolArgumentProperty.string(
              enumValues: _displays,
              description: _displayDescription,
              localizedDescription: LocalizedToolText(
                english: _displayDescription,
                chinese:
                    '可选展示形态，默认 utility（带原生标题栏和边距）。游戏、3D 场景、画布模拟和全屏富交互应用请选 immersive。',
              ),
            ),
            'orientation': ToolArgumentProperty.string(
              enumValues: _orientations,
              description: _orientationDescription,
              localizedDescription: LocalizedToolText(
                english: _orientationDescription,
                chinese: '可选首选屏幕方向，默认 auto。可按需设为 portrait 或 landscape。',
              ),
            ),
            'files': ToolArgumentProperty(
              type: 'object',
              additionalProperties: true,
              description: _filesDescription,
              localizedDescription: LocalizedToolText(
                english: _filesDescription,
                chinese:
                    '可选伴随模块映射（仅限 react 或 react-three），键为相对路径（如 engine.js、components/Hud.jsx、style.css、levels.json），值为源码字符串；最多 16 个文件且总计不超过 384 KiB。',
              ),
            ),
            'source': ToolArgumentProperty.string(
              description: _source,
              localizedDescription: LocalizedToolText(
                english: _source,
                chinese:
                    'html 或 three 填写 #artifact-root 内的 HTML，react 或 react-three 填写入口 JSX（可导入 files 中的相对模块）。沿用指南的主题和控件。',
              ),
            ),
          },
          required: ['id', 'title', 'uses', 'source'],
        ),
      );

  @override
  Future<ToolArgumentResolution> normalizeArguments({
    required Map<String, dynamic> rawArguments,
    required String userMessage,
    required List<ChatMessage> history,
    required DateTime now,
  }) async {
    ToolArgumentResolution invalid(String field, String advice) =>
        ToolArgumentResolution.invalid(
          errorCode: 'invalid_application_$field',
          errorSummary: '创建应用失败，参数 $field 无效',
          errorContextText:
              'Retry create_application with a valid $field. $advice',
        );

    final id = rawArguments['id'];
    final title = rawArguments['title'];
    final description = rawArguments['description'];
    final uses = rawArguments['uses'];
    final source = rawArguments['source'];
    final runtime = rawArguments['runtime'];
    final display = rawArguments['display'];
    final orientation = rawArguments['orientation'];
    final rawFiles = rawArguments['files'];

    if (id is! String || !ArtifactSourcePublisher.validId(id)) {
      return invalid('id', ArtifactSourcePublisher.idRule);
    }
    if (title is! String || title.trim().isEmpty) {
      return invalid('title', 'Provide a short nonempty title.');
    }
    if (description != null && description is! String) {
      return invalid('description', 'Provide a string or omit description.');
    }
    if (uses is! List ||
        !uses.every(ApplicationCapabilities.modules.contains)) {
      return invalid('uses',
          'Provide an array of module names from create_application__guideline, or [].');
    }
    if (source is! String || source.trim().isEmpty) {
      return invalid('source',
          'Provide HTML or a JSX entry file for the selected runtime.');
    }
    if (runtime != null && !_runtimes.contains(runtime)) {
      return invalid('runtime', 'Choose html, react, three, or react-three.');
    }
    if (display != null && ApplicationDisplayMode.tryParse(display) == null) {
      return invalid('display', 'Choose utility or immersive.');
    }
    if (orientation != null &&
        ApplicationOrientation.tryParse(orientation) == null) {
      return invalid('orientation', 'Choose auto, portrait, or landscape.');
    }

    final normalizedFiles = <String, String>{};
    if (rawFiles != null) {
      if (rawFiles is! Map) {
        return invalid('files',
            'Provide a JSON object mapping relative .js/.jsx/.css/.json paths to source strings.');
      }
      if (rawFiles.isNotEmpty) {
        final effectiveRuntime = runtime ?? 'html';
        if (effectiveRuntime != 'react' && effectiveRuntime != 'react-three') {
          return invalid('files',
              'Companion files are only supported for react or react-three runtimes.');
        }
        if (rawFiles.length > ArtifactSourcePublisher.maxCompanionFiles) {
          return invalid('files',
              'Provide at most ${ArtifactSourcePublisher.maxCompanionFiles} companion module files.');
        }
        var totalBytes = 0;
        final seenLower = <String>{};
        for (final entry in rawFiles.entries) {
          final key = entry.key;
          final value = entry.value;
          if (key is! String || value is! String) {
            return invalid('files',
                'Every companion file entry must map a relative path string to a source string.');
          }
          final normalized = normalizeApplicationModulePath(key);
          if (normalized == null || !seenLower.add(normalized.toLowerCase())) {
            return invalid('files',
                'Invalid or duplicate companion module path "$key". Use clean relative .js, .jsx, .css, or .json paths.');
          }
          totalBytes += utf8.encode(value).length;
          if (totalBytes > ArtifactSourcePublisher.maxCompanionTotalBytes) {
            return invalid(
                'files', 'Companion module files exceed 384 KiB total.');
          }
          normalizedFiles[normalized] = value;
        }
      }
    }

    final replaces = rawArguments['replaces_source_path'];
    if (replaces != null && replaces is! String) {
      return invalid('replaces_source_path',
          'Provide an exact existing sourcePath or omit it.');
    }
    final replacementPath = (replaces as String?)?.trim();

    return ToolArgumentResolution.valid({
      'id': id.trim(),
      if (replacementPath != null && replacementPath.isNotEmpty)
        'replaces_source_path': replacementPath,
      'title': title.trim(),
      if (description is String && description.trim().isNotEmpty)
        'description': description.trim(),
      'uses': uses.cast<String>().toSet().toList(growable: false),
      if (runtime != null && runtime != 'html') 'runtime': runtime,
      if (display != null && display != 'utility') 'display': display,
      if (orientation != null && orientation != 'auto')
        'orientation': orientation,
      if (normalizedFiles.isNotEmpty) 'files': normalizedFiles,
      'source': source,
    });
  }

  @override
  Future<ToolResult> execute(ToolExecutionContext context) async {
    // Permissions may have changed since the author read the SDK index.
    final available = await _availableModules();
    final uses = context.arguments['uses'] as List;
    if (available.isEmpty || !uses.every(available.contains)) {
      return ToolResult(
        toolName: definition.name,
        status: ToolExecutionStatus.failure,
        summary: '所需应用能力不可用',
        errorMessage: 'application_capability_unavailable',
        data: {
          'message': available.isEmpty
              ? 'Application creation is disabled.'
              : 'Read create_application__guideline again. Adapt the application to the available modules: ${available.join(', ')}.',
        },
      );
    }
    String? replacesInstanceId;
    final replaces = context.arguments['replaces_source_path'] as String?;
    if (replaces != null) {
      final lifecycle = await _publisher.artifactRepository
          .applicationLifecycle(context.groupId);
      final prior = lifecycle.currentAtPath(replaces);
      if (prior == null) {
        return ToolResult(
          toolName: definition.name,
          status: ToolExecutionStatus.failure,
          summary: '无法替代此应用',
          errorMessage: 'invalid_application_replacement',
          data: {
            'message':
                'Provide the exact sourcePath of a current application in this conversation, or omit replaces_source_path.'
          },
        );
      }
      replacesInstanceId = prior.instanceId;
    }
    // The caller cannot choose or resume a data namespace by reusing an ID.
    final random = Random.secure();
    final instanceId = List.generate(
      16,
      (_) => random.nextInt(256).toRadixString(16).padLeft(2, '0'),
    ).join();
    final files = (context.arguments['files'] as Map?)
            ?.cast<String, String>() ??
        const <String, String>{};
    return _publisher.publish(
      context,
      type: ArtifactType.html,
      source: context.arguments['source'] as String,
      replacesInstanceId: replacesInstanceId,
      application: (
        instanceId: instanceId,
        description: context.arguments['description'] as String? ?? '',
        uses: uses.cast<String>(),
        runtime: switch (context.arguments['runtime']) {
          'react' => ApplicationRuntime.react18,
          'three' => ApplicationRuntime.three180,
          'react-three' => ApplicationRuntime.reactThree180,
          _ => ApplicationRuntime.html,
        },
        displayMode:
            ApplicationDisplayMode.fromSaved(context.arguments['display']),
        orientation:
            ApplicationOrientation.fromSaved(context.arguments['orientation']),
        files: files,
      ),
    );
  }
}

const _runtimes = ['html', 'react', 'three', 'react-three'];
const _displays = ['utility', 'immersive'];
const _orientations = ['auto', 'portrait', 'landscape'];

const _runtimeDescription =
    'Optional authoring runtime. Defaults to html. Use react for JSX UI or 2D games, three for standalone HTML Three.js scenes, or react-three for 3D games and apps combining Three.js with React HUD/menus.';

const _displayDescription =
    'Optional presentation mode. Defaults to utility (native title bar and outer padding). Use immersive for games, 3D scenes, canvas simulations, and full-bleed interactive apps.';

const _orientationDescription =
    'Optional preferred screen orientation while open. Defaults to auto. Choose portrait or landscape when gameplay or layout needs it.';

const _filesDescription =
    'Optional companion module map for react or react-three runtimes only. Keys are relative paths (e.g. engine.js, components/Hud.jsx, style.css, levels.json) and values are source strings; max 16 files and 384 KiB total.';

const _source =
    'Inner HTML of #artifact-root for html or three, or entry JSX for react or react-three (which may import relative modules from files). Use the guide’s theme and controls.';

const _english = '''
Create a standalone application the user opens full screen and returns to repeatedly (such as persistent trackers, multi-view workbenches, games, or full-bleed tools), even when it needs no device access. Keep explanations, interactive illustrations, and lightweight in-chat calculators, converters, checklists, quizzes, or quick-reference cards in the reply (native `ui` fences or `create_visualization`) instead of creating a standalone app.

<authoring_protocol>
- Read create_application__guideline before the first version. Apply its mobile design, runtime, and SDK contract to the initial screen and subsequent states. Declare only needed modules.
- Choose the fitting runtime: html is the default for lightweight tools; react fits stateful interactive apps and 2D games (with offline lucide-react icons); three fits standalone HTML 3D scenes; react-three fits 3D games and apps combining Three.js (mountLoop/OrbitControls) with React HUD and menus.
- Choose display: "immersive" (plus orientation when appropriate) for games, 3D scenes, canvas simulations, and full-bleed stages. Respect --app-safe-* insets and keep the top-right floating capsule zone clear. Use default display: "utility" for forms, trackers, and structured tools.
- For complex react or react-three apps/games, split logic, levels, and HUD cleanly into companion files (e.g. engine.js, levels.json, components/Hud.jsx) so each file stays focused and easy to Read and Edit incrementally.
- When the user wants to bring results back to this conversation, offer an explicit action to place text in the chat draft. The user decides whether to send it.
</authoring_protocol>

<preflight_checklist>
- Imagine opening this on a phone with real content. Can the user see what matters and act immediately? Spend visual detail on that focal point. Let ordinary controls recede.
- Walk through the requested starting state, an interaction and reopening. Keep the working area clear of repeated chrome and management controls. Preserve input when interrupted.
</preflight_checklist>

For changes to an existing app, Read and Edit its sourcePath (or companion module paths under .app.modules/) to retain its data. Use replaces_source_path only when the user explicitly wants a new independent instance to replace an existing one. The old data remains separate. Creation saves an entry. It runs only when opened. Each creation starts with independent data, even with the same id. Edit the existing sourcePath to keep data.
''';

const _chinese = '''
创建需要全屏打开、反复使用或跨次留存状态的独立应用（如持续记录器、多视图工作台、游戏或全屏工具），即使不需要设备能力也适用。讲解、交互图示，以及在对话内就能直接完成的轻量试算、换算、清单、测验和速查卡应留在回复中（优先用原生 `ui` 围栏，或用 `create_visualization`），不要为此创建独立应用。

<authoring_protocol>
- 首次创建前先读取 create_application__guideline。首屏和后续状态都遵循其中的手机设计规范、运行时能力与 SDK 约定。仅声明所需模块。
- 按形态选择运行时：轻量工具默认使用 html；复杂交互应用与 2D 游戏适合用 react（支持离线 lucide-react 图标）；纯 HTML 3D 场景用 three；需要 Three.js（mountLoop/OrbitControls）搭配 React HUD 与菜单的 3D 游戏或应用请用 react-three。
- 游戏、3D 场景、画布模拟和全屏交互舞台请使用 display: "immersive"（按需配合 orientation），遵循 --app-safe-* 安全区变量并避开右上角悬浮胶囊区域；表单、记录器等常规工具使用默认 display: "utility"。
- 复杂的 react 或 react-three 应用/游戏可通过 files 拆分为清晰的伴随模块（如 engine.js、levels.json、components/Hud.jsx），便于后续增量 Read 与 Edit。
- 用户希望把结果带回本对话时，提供明确操作将文字放入对话草稿，由用户决定是否发送。
</authoring_protocol>

<preflight_checklist>
- 想象在手机上打开已有真实内容的应用。用户能否一眼看出重点并直接操作？把视觉细节用在这个重点上，弱化常规控件。
- 核对用户要求的初始内容、一次操作及重新打开后的状态。避免重复的外框和管理操作挤占工作区。操作中断时保留输入。
</preflight_checklist>

修改已有应用时先 Read 再 Edit 原 sourcePath（或 .app.modules/ 下的伴随模块路径）以保留数据。用户明确要求用独立新实例替代旧应用时才填写 replaces_source_path，旧数据仍独立保留。创建只保存入口，用户打开才运行。同一 id 再次创建也会拥有独立数据。保留原数据时请编辑已有 sourcePath。
''';
