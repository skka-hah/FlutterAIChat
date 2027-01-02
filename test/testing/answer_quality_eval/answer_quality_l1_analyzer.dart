import 'dart:convert';

import 'package:ai_chat/models/chat/answer_ui_fence_syntax.dart';
import 'package:ai_chat/models/chat_event.dart';
import 'package:ai_chat/models/tool/tool_result.dart';
import 'package:ai_chat/services/artifact/artifact_control_script.dart';
import 'package:ai_chat/services/artifact/artifact_host_style_builder.dart';
import 'package:ai_chat/services/artifact/artifact_label_layout_script.dart';
import 'package:ai_chat/services/artifact/artifact_theme_token_mapper.dart';
import 'package:ai_chat/services/prompt/prompt_builder_service.dart';
import 'package:ai_chat/services/prompt/prompt_locale.dart';
import 'package:ai_chat/services/prompt/prompt_stage.dart';
import 'package:ai_chat/theme/app_theme_spec.dart';
import 'package:answer_ui/answer_ui.dart';
import 'package:markdown/markdown.dart' as md;

import '../agent_eval/agent_eval_grader.dart';

/// Deterministic L1 quality and structural diagnostics for one evaluated answer.
class AnswerQualityL1Report {
  const AnswerQualityL1Report({
    required this.passed,
    required this.failures,
    required this.warnings,
    required this.uiBlockCount,
    required this.uiChars,
    required this.usedComponents,
    required this.parseDiagnostics,
    required this.runtimeDiagnostics,
    required this.fallbackNodes,
    required this.validTrees,
    required this.hasState,
    required this.hasInteractiveControl,
    required this.stateMutatesOutput,
    required this.toolCalls,
    required this.toolErrors,
    required this.artifactCount,
    required this.artifactTypes,
    required this.applicationCount,
    required this.ungroundedCitations,
    required this.answerChars,
  });

  final bool passed;
  final List<String> failures;
  final List<String> warnings;
  final int uiBlockCount;
  final int uiChars;
  final List<String> usedComponents;
  final List<String> parseDiagnostics;
  final List<String> runtimeDiagnostics;
  final int fallbackNodes;
  final int validTrees;
  final bool hasState;
  final bool hasInteractiveControl;
  final bool stateMutatesOutput;
  final List<String> toolCalls;
  final List<Map<String, String>> toolErrors;
  final int artifactCount;
  final List<String> artifactTypes;
  final int applicationCount;
  final List<String> ungroundedCitations;
  final int answerChars;

  Map<String, dynamic> toJson() => {
        'passed': passed,
        'failures': failures,
        'warnings': warnings,
        'uiBlockCount': uiBlockCount,
        'uiChars': uiChars,
        'usedComponents': usedComponents,
        'parseDiagnostics': parseDiagnostics,
        'runtimeDiagnostics': runtimeDiagnostics,
        'fallbackNodes': fallbackNodes,
        'validTrees': validTrees,
        'hasState': hasState,
        'hasInteractiveControl': hasInteractiveControl,
        'stateMutatesOutput': stateMutatesOutput,
        'toolCalls': toolCalls,
        'toolErrors': toolErrors,
        'artifactCount': artifactCount,
        'artifactTypes': artifactTypes,
        'applicationCount': applicationCount,
        'ungroundedCitations': ungroundedCitations,
        'answerChars': answerChars,
      };
}

/// Pure-Dart L1 analyzer for Answer Richness & Quality Eval.
class AnswerQualityL1Analyzer {
  const AnswerQualityL1Analyzer();

  static const _controlComponents = <String>{
    'Slider',
    'Segmented',
    'Toggle',
    'NumberInput',
    'Select',
    'Checklist',
    'Quiz',
    'Flashcard',
    'Tabs',
    'Accordion',
    'ActionButton',
  };

  static const _reactiveControls = <String>{
    'Slider',
    'Segmented',
    'Toggle',
    'NumberInput',
    'Select',
  };

  /// Measures the default planner system prompt length for Prompt Budget checks.
  static int measureDefaultSystemPromptChars({
    PromptLocale locale = PromptLocale.chinese,
    AnswerUiDensity density = AnswerUiDensity.autoRich,
  }) {
    const builder = PromptBuilderService();
    return builder
        .buildSystemPrompt(
          stage: PromptStage.planner,
          locale: locale,
          answerUiDensity: density,
        )
        .length;
  }

  /// Wraps a `create_visualization` fragment in the exact host CSS/DOM shell
  /// so headless Playwright renders the same theme variables and controls.
  static String buildHostVisualizationDocument({
    required String source,
    required String type,
    AppThemeSpec? themeSpec,
  }) {
    final spec = themeSpec ?? AppThemeSpec.claude();
    final cssVars = ArtifactThemeTokenMapper.fromSpec(spec);
    final hostStyle = const ArtifactHostStyleBuilder().buildStyleBlock(cssVars);
    final bodyMarkup = type == 'svg' ? source : source;
    return '''
<!DOCTYPE html>
<html lang="zh-CN">
<head>
<meta charset="UTF-8">
<meta name="viewport" content="width=device-width, initial-scale=1.0">
$hostStyle
</head>
<body>
<div id="artifact-root">
$bodyMarkup
</div>
<script>
$artifactControlScript
</script>
<script>
$artifactLabelLayoutScript
</script>
</body>
</html>
''';
  }

  /// Runs deterministic L1 structural, reactivity, grounding, and restraint checks.
  AnswerQualityL1Report analyze({
    required String answer,
    required List<ChatEvent> events,
    required bool expectRichUi,
    required bool expectInteractive,
    required bool expectVisualization,
    required bool isRestraintControl,
    required bool allowTools,
  }) {
    final failures = <String>[];
    final warnings = <String>[];

    final nodes = md.Document(
      extensionSet: md.ExtensionSet.gitHubFlavored,
      blockSyntaxes: [AnswerUiFenceSyntax()],
    ).parse(answer);

    const parser = UiStreamingParser();
    final evaluator = UiEvaluator(catalog: standardAnswerUiCatalog);

    var uiBlockCount = 0;
    var uiChars = 0;
    var fallbackNodes = 0;
    var validTrees = 0;
    var hasState = false;
    var hasInteractiveControl = false;
    var hasReactiveControl = false;
    var stateMutatesOutput = false;
    final usedComponents = <String>{};
    final parseDiagnostics = <String>[];
    final runtimeDiagnostics = <String>[];

    for (final node in nodes.whereType<md.Element>()) {
      if (node.tag != 'answer-ui') continue;
      uiBlockCount++;
      final closed = node.attributes['closed'] == 'true';
      final source = node.attributes['source'] ?? '';
      uiChars += source.length;
      if (!closed) {
        failures.add('unclosed_ui_fence');
      }

      final program = parser.parse(source, streaming: false);
      parseDiagnostics.addAll(program.diagnostics.map((d) => d.toString()));
      if (program.stateDecls.isNotEmpty) {
        hasState = true;
      }

      final initialState = evaluator.evaluateInitialStates(program);
      final tree = evaluator.evaluate(
        program,
        state: initialState,
        streaming: false,
      );
      runtimeDiagnostics.addAll(tree.diagnostics.map((d) => d.toString()));

      if (tree.root != null) {
        validTrees++;
        final blockSignatureBefore = _serializeResolvedNode(tree.root!);
        void walk(UiResolvedNode current) {
          switch (current) {
            case UiResolvedPending():
              break;
            case UiResolvedFallback():
              fallbackNodes++;
            case UiResolvedElement(:final spec, :final children):
              usedComponents.add(spec.name);
              if (_controlComponents.contains(spec.name)) {
                hasInteractiveControl = true;
              }
              if (_reactiveControls.contains(spec.name)) {
                hasReactiveControl = true;
              }
              for (final child in children) {
                walk(child);
              }
          }
        }

        walk(tree.root!);

        // Deterministically probe whether mutating declared $state changes output.
        if (initialState.isNotEmpty) {
          for (final entry in initialState.entries) {
            final mutated = Map<String, Object?>.from(initialState);
            mutated[entry.key] = _mutateStateValue(entry.value);
            final nextTree = evaluator.evaluate(
              program,
              state: mutated,
              streaming: false,
            );
            if (nextTree.root != null &&
                _serializeResolvedNode(nextTree.root!) !=
                    blockSignatureBefore) {
              stateMutatesOutput = true;
              break;
            }
          }
        }
      } else {
        failures.add('ui_block_null_root');
      }
    }

    final toolCalls = <String>[];
    final toolErrors = <Map<String, String>>[];
    final artifactTypes = <String>[];
    var applicationCount = 0;

    for (final event in events) {
      final payload = event.payloadJson;
      if (event.eventType == ChatEventType.toolResult && payload != null) {
        final name = (payload['toolName'] ?? '').toString();
        if (name.isNotEmpty) toolCalls.add(name);
        if (name == 'create_visualization' &&
            payload['status'] == ToolExecutionStatus.success.name) {
          final data = payload['data'];
          if (data is Map && data['type'] is String) {
            artifactTypes.add(data['type'] as String);
          }
        } else if (name == 'create_application' &&
            payload['status'] == ToolExecutionStatus.success.name) {
          applicationCount++;
        }
      } else if (event.eventType == ChatEventType.toolError &&
          payload != null) {
        final name = (payload['toolName'] ?? '').toString();
        if (name.isNotEmpty) toolCalls.add(name);
        toolErrors.add({
          'toolName': name,
          'summary': (payload['summary'] ?? event.content ?? '').toString(),
        });
      }
    }

    // Citation grounding check via shared AgentEvalGrader.
    final grade = const AgentEvalGrader().grade(
      answer: answer,
      events: events,
      answerCorrect: answer.trim().isNotEmpty,
      enforceCitationGrounding: true,
    );

    if (answer.trim().isEmpty &&
        artifactTypes.isEmpty &&
        applicationCount == 0) {
      failures.add('empty_final_answer');
    }
    if (parseDiagnostics.isNotEmpty) {
      failures.add('ui_parse_diagnostics:${parseDiagnostics.length}');
    }
    if (runtimeDiagnostics.isNotEmpty) {
      failures.add('ui_runtime_diagnostics:${runtimeDiagnostics.length}');
    }
    if (fallbackNodes > 0) {
      failures.add('ui_fallback_nodes:$fallbackNodes');
    }
    if (grade.ungroundedCitations.isNotEmpty) {
      failures.add(
        'ungrounded_citations:${grade.ungroundedCitations.length}',
      );
    }
    if (toolErrors.isNotEmpty) {
      failures.add('tool_errors:${toolErrors.length}');
    }

    if (isRestraintControl) {
      if (uiBlockCount > 0) {
        failures.add('restraint_violated_ui_blocks:$uiBlockCount');
      }
      if (artifactTypes.isNotEmpty) {
        failures.add('restraint_violated_artifacts:${artifactTypes.length}');
      }
      if (!allowTools && toolCalls.isNotEmpty) {
        failures.add('restraint_violated_tools:${toolCalls.join(",")}');
      }
    } else {
      if (expectRichUi && uiBlockCount == 0 && artifactTypes.isEmpty) {
        warnings.add('expected_rich_ui_but_plain_markdown');
      }
      if (expectVisualization && artifactTypes.isEmpty) {
        failures.add('expected_visualization_artifact_missing');
      }
      if (expectRichUi &&
          !expectVisualization &&
          uiBlockCount == 0 &&
          applicationCount > 0) {
        failures.add('tier_mismatch_used_create_application_instead_of_native_ui');
      } else if (expectInteractive &&
          !expectVisualization &&
          !hasInteractiveControl) {
        failures.add('expected_interactive_ui_control_missing');
      }
      if (expectInteractive &&
          hasReactiveControl &&
          hasState &&
          !stateMutatesOutput) {
        failures.add('reactive_state_did_not_mutate_output');
      }
      if (!allowTools && toolCalls.isNotEmpty) {
        warnings.add('unexpected_tools_used:${toolCalls.join(",")}');
      }
    }

    return AnswerQualityL1Report(
      passed: failures.isEmpty,
      failures: failures,
      warnings: warnings,
      uiBlockCount: uiBlockCount,
      uiChars: uiChars,
      usedComponents: usedComponents.toList()..sort(),
      parseDiagnostics: parseDiagnostics,
      runtimeDiagnostics: runtimeDiagnostics,
      fallbackNodes: fallbackNodes,
      validTrees: validTrees,
      hasState: hasState,
      hasInteractiveControl: hasInteractiveControl,
      stateMutatesOutput: stateMutatesOutput,
      toolCalls: toolCalls,
      toolErrors: toolErrors,
      artifactCount: artifactTypes.length,
      artifactTypes: artifactTypes,
      applicationCount: applicationCount,
      ungroundedCitations: grade.ungroundedCitations,
      answerChars: answer.length,
    );
  }

  static Object? _mutateStateValue(Object? current) {
    if (current is bool) return !current;
    if (current is int) return current + 5;
    if (current is num) return current + 2.5;
    if (current is String) return '${current}_mutated';
    return 99;
  }

  static String _serializeResolvedNode(UiResolvedNode node) {
    return jsonEncode(_nodeToJson(node));
  }

  static Object? _nodeToJson(UiResolvedNode node) {
    return switch (node) {
      UiResolvedPending() => const {'kind': 'pending'},
      UiResolvedFallback(:final text) => {'kind': 'fallback', 'text': text},
      UiResolvedElement(:final typeName, :final props, :final children) => {
          'type': typeName,
          'props': _safeJsonValue(props),
          'children': [for (final c in children) _nodeToJson(c)],
        },
    };
  }

  static Object? _safeJsonValue(Object? value) {
    if (value == null || value is num || value is String || value is bool) {
      return value;
    }
    if (value is List) {
      return [for (final item in value) _safeJsonValue(item)];
    }
    if (value is Map) {
      return {
        for (final entry in value.entries)
          entry.key.toString(): _safeJsonValue(entry.value),
      };
    }
    return value.toString();
  }
}
