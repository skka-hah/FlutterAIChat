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
      'Read the mobile design guide, display modes (utility/immersive), HTML, React, Three.js, and React-Three multi-file authoring requirements, offline utilities, and available SDK methods. You can batch this call with independent source lookups. Wait for the guide before the first create_application call. Reuse the guide for edits while current.';
  static const _chinese =
      '读取手机应用设计指南、展示形态（utility/immersive）、HTML、React、Three.js 与 React-Three 多文件创作要求、离线样式与可用接口。可与独立的资料查证同批调用。首次调用 create_application 前须等待读取结果。修改时可复用仍然有效的指南。';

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
            'For HTML, write the inner HTML of #artifact-root with inline CSS and plain JavaScript last. Three.js uses the same HTML source shape; react and react-three use JSX (with optional modular companion files). Choose display: "immersive" (plus orientation: "portrait"|"landscape"|"auto") for games, 3D scenes, canvas simulations, and full-bleed interactive apps; keep default display: "utility" for forms, trackers, and structured tools. Applications work offline without external requests, nested frames or browser storage (offline Blob Web Workers and Web Audio API are supported). ${ApplicationUiGuide.review} ${ArtifactGuidelineContractBuilder.authoringNote}',
        'react': {
          'runtime': 'react',
          'authoring':
              'Entry JSX up to 128 KiB (output up to 400 KiB). Import React/hooks from "react", {createRoot} from "react-dom/client", and icons from "lucide-react" (e.g. import { Play, RotateCcw } from "lucide-react"). Split complex apps/games into companion files via files (max 16 files, 384 KiB, e.g. engine.js, levels.json, components/Hud.jsx) and import via "./...". For 3D apps/games with React HUD, use runtime "react-three" and import * as THREE from "three" and { mount, mountLoop, OrbitControls } from "artifact/3d". Render into #artifact-root.',
          'revision':
              'Read and Edit the entry .jsx sourcePath or any companion path under .app.modules/ to retain saved app data. Changes recompile the full module bundle before saving.',
        },
        'three': {
          'runtime': 'three',
          'authoring':
              'Use mount({canvas, scene, camera, resetButton, fallback, target}) for static on-demand 3D views, or mountLoop({canvas, scene, camera, onFrame, orbit, shadows, toneMapping, maxPixelRatio, fallback}) for host-managed continuous loops with clamped dt, background pause, and GPU disposal. THREE includes BufferGeometry, InstancedMesh, ShaderMaterial, CanvasTexture, Raycaster, Clock, Fog, lights, shadows, particles, and curves. Access {THREE, OrbitControls, mount, mountLoop} on window.artifact3d in HTML three, or import OrbitControls/mountLoop from "artifact/3d" in "react-three".',
          'revision':
              'Provide a readable fallback before the first frame or when WebGL is unavailable. Read and Edit saved source or companion modules to retain app data. Keep geometry local with no external URLs.',
        },
        'host_markup_contract': ApplicationUiGuide.markup,
        'layout_constraints': ApplicationUiGuide.layout,
        'rendering_rules': [
          ...ApplicationUiGuide.rendering,
          'The sandbox blocks native form submission. Use buttons with type="button" and handle activation locally. For keyboard submission, handle Enter on the relevant input.',
          ArtifactIcons.guide,
          'In react and react-three apps, prefer importing icons directly from "lucide-react" (e.g. import { Play, Pause, RotateCcw } from "lucide-react") which maps to the offline Lucide catalog with zero extra payload.',
          'Honor supplied content and requested starting values on first open. Never invent personal records. For persistence, await storage.get (up to 4 MiB total). Use initial state only for a missing key (null). Keep deliberately emptied data empty. On failure preserve work and offer retry. Await writes before showing success.',
          'Use device actions only on explicit taps. Handle cancellation and rejected Promises, including optional feedback. Put user and device text into the DOM via textContent. An ImageRef cannot be used as an image URL.',
          'To retain data, Read then Edit the existing sourcePath (or companion .app.modules/ paths). Editing cannot add permissions. If new modules are necessary, explain that a new creation has separate data.',
        ],
        'sdk': ApplicationCapabilities.guide(modules),
      }),
    );
  }
}
