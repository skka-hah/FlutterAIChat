import 'dart:io';

import 'package:ai_chat/models/artifact/application_display.dart';
import 'package:ai_chat/models/artifact/application_runtime.dart';
import 'package:ai_chat/models/tool/tool_result.dart';
import 'package:ai_chat/services/application/application_document.dart';
import 'package:ai_chat/services/application/capabilities.dart';
import 'package:ai_chat/services/debug_test_case_loader.dart';
import 'package:ai_chat/services/tool_result_context_projector.dart';
import 'package:ai_chat/tools/core/tool_execution_context.dart';
import 'package:ai_chat/tools/handlers/create_application_guideline_tool_handler.dart';
import 'package:ai_chat/tools/handlers/create_application_tool_handler.dart';
import 'package:ai_chat/tools/handlers/artifact_source_publisher.dart';
import 'package:flutter_test/flutter_test.dart';

/// Guards cross-layer drift between the standalone application runtimes,
/// compiler, sandbox document, host SDK, tool schemas, and the guideline
/// actually projected into the planner's context.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('projected guideline matches runtime, compiler, document, and SDK',
      () async {
    final handler = CreateApplicationGuidelineToolHandler(
      availableModules: () async => ApplicationCapabilities.modules,
    );
    final result = await handler.execute(ToolExecutionContext(
      groupId: 1,
      toolName: handler.definition.name,
      arguments: const {},
      history: const [],
      now: DateTime(2026),
    ));
    expect(result.status, ToolExecutionStatus.success);

    final projected =
        const ToolResultContextProjector().projectToContextText(result)!;
    expect(projected, isNotEmpty);
    expect(
      projected,
      isNot(contains('[truncated]')),
      reason: 'Guideline projection must never clip runtime authoring rules.',
    );

    // 1. Three.js runtime contract matches tool/application_three/runtime.mjs.
    final runtimeMjs =
        File('tool/application_three/runtime.mjs').readAsStringSync();
    expect(runtimeMjs, contains('function mount('));
    expect(runtimeMjs, contains('function mountLoop('));
    for (final symbol in const [
      'mount(',
      'mountLoop(',
      'onFrame(dt, elapsed)',
      'onResize(',
      'OrbitControls',
      'window.artifact3d',
      '"artifact/3d"',
      '"react-three"',
    ]) {
      expect(projected, contains(symbol), reason: 'Missing Three.js contract: $symbol');
    }
    for (final handleMethod in const [
      'dispose',
      'pause',
      'resume',
      'setPaused',
      'isPaused',
      'invalidate',
      'controls',
      'renderer',
    ]) {
      expect(runtimeMjs, contains(handleMethod));
      expect(projected, contains(handleMethod),
          reason: 'mountLoop return handle missing from guideline: $handleMethod');
    }

    // 2. React multi-file compiler contract matches assets/application/react/compiler.js.
    final compilerJs =
        File('assets/application/react/compiler.js').readAsStringSync();
    for (final moduleName in const [
      'react',
      'react-dom/client',
      'lucide-react',
      'three',
      'artifact/3d',
    ]) {
      expect(compilerJs, contains("'$moduleName'"));
      expect(projected, contains('"$moduleName"'),
          reason: 'Compiler module missing from guideline: $moduleName');
    }
    for (final budget in const ['128 KiB', '400 KiB', '16', '384 KiB']) {
      expect(projected, contains(budget),
          reason: 'Compiler budget missing from guideline: $budget');
    }

    // 3. Sandbox document CSS safe-area & immersive capsule variables stay synced.
    final immersiveHtml = buildApplicationDocument(
      source: '<div id="x"></div>',
      session: '0123456789abcdef0123456789abcdef',
      modules: const {'storage'},
      theme: const {},
      reducedMotion: false,
      displayMode: ApplicationDisplayMode.immersive,
      safeArea: (top: 47, right: 0, bottom: 34, left: 0),
    );
    for (final cssVar in const [
      '--app-safe-top',
      '--app-safe-right',
      '--app-safe-bottom',
      '--app-safe-left',
      '--app-capsule-width',
      '--app-capsule-height',
    ]) {
      expect(immersiveHtml, contains(cssVar));
    }
    expect(projected, contains('--app-safe-top/right/bottom/left'));
    expect(projected, contains('--app-capsule-width'));
    expect(projected, contains('--app-capsule-height'));

    // 4. Every host SDK method declared in ApplicationCapabilities is documented.
    for (final method
        in ApplicationCapabilities.methods(ApplicationCapabilities.modules)) {
      expect(projected, contains('artifact.$method'),
          reason: 'SDK method missing from guideline: artifact.$method');
    }
  });

  test('create_application schema enums match runtime and display models', () {
    final handler = CreateApplicationToolHandler(
      publisher: throwOnUsePublisher(),
      availableModules: () async => ApplicationCapabilities.modules,
    );
    final props = handler.definition.argumentSchema!.properties;

    expect(
      props['runtime']!.enumValues,
      const ['html', 'react', 'three', 'react-three'],
    );
    expect(
      props['runtime']!.enumValues!.length,
      ApplicationRuntime.values.length,
    );
    expect(
      props['display']!.enumValues,
      ApplicationDisplayMode.values.map((d) => d.wireValue).toList(),
    );
    expect(
      props['orientation']!.enumValues,
      ApplicationOrientation.values.map((o) => o.wireValue).toList(),
    );
    expect(
      props['uses']!.items!.enumValues,
      ApplicationCapabilities.moduleNames,
    );
  });

  test('complex application and negative control live cases remain registered',
      () async {
    final library = await AssetDebugTestCaseLoader().load();
    final ids = library.allCases.map((c) => c.id).toSet();
    for (final requiredId in const [
      'app-complex-3d-neon-orbit',
      'app-complex-2d-othello-worker',
      'app-complex-utility-expense-workbench',
    ]) {
      expect(ids, contains(requiredId));
    }
    final controls = library.allCases
        .where((c) => c.tags.contains('application-control'))
        .toList();
    expect(controls, isNotEmpty);
  });
}

ArtifactSourcePublisher throwOnUsePublisher() => _UnusedPublisher();

class _UnusedPublisher implements ArtifactSourcePublisher {
  @override
  dynamic noSuchMethod(Invocation invocation) =>
      throw UnimplementedError('Schema-only test should not publish.');
}
