@Tags(['live-headless-agent'])
library;

import 'dart:convert';
import 'dart:io';

import 'package:ai_chat/models/chat_event.dart';
import 'package:ai_chat/models/chat_turn.dart';
import 'package:ai_chat/models/tool/tool_result.dart';
import 'package:ai_chat/repositories/chat_event_repository.dart';
import 'package:ai_chat/theme/app_theme_spec.dart';
import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

import '../../test_utils/local_test_provider_selector.dart';
import '../../testing/answer_quality_eval/answer_quality_l1_analyzer.dart';
import 'chat_send_live_test_harness.dart';

const _androidPhonePlatformContext = <String>[
  'Current runtime platform: Android app.',
  'Current device form factor: phone.',
  'Prefer compact, touch-friendly layouts that fit narrow mobile screens without horizontal scrolling.',
];

ChatTurnProviderStyle _resolveStyle(Map<String, String> env) {
  if (isHeadlessLiveEnabled(ChatTurnProviderStyle.openaiResponses,
      environment: env)) {
    return ChatTurnProviderStyle.openaiResponses;
  }
  if (isHeadlessLiveEnabled(ChatTurnProviderStyle.anthropicMessages,
      environment: env)) {
    return ChatTurnProviderStyle.anthropicMessages;
  }
  return ChatTurnProviderStyle.openaiChatCompletions;
}

String _sha256File(String filePath) {
  final bytes = File(filePath).readAsBytesSync();
  return sha256.convert(bytes).toString().substring(0, 16);
}

String _gitHeadSha() {
  try {
    final result = Process.runSync('git', const ['rev-parse', '--short', 'HEAD']);
    if (result.exitCode == 0) {
      return result.stdout.toString().trim();
    }
  } catch (_) {}
  return 'unknown';
}

void main() {
  final env = Platform.environment;
  final style = _resolveStyle(env);
  final enabled = isHeadlessLiveEnabled(style, environment: env);

  final splitFilter =
      (env['ANSWER_QUALITY_EVAL_SPLIT'] ?? 'dev').trim().toLowerCase();
  final singleCaseId = (env['ANSWER_QUALITY_EVAL_CASE'] ?? '').trim();
  final outDirPath = (env['ANSWER_QUALITY_EVAL_OUT'] ??
          'build/answer_quality_eval/latest')
      .trim();

  const datasetPath = 'test/testing/answer_quality_eval/cases.json';
  const rubricPath = 'test/testing/answer_quality_eval/rubric.json';
  final rawDataset =
      jsonDecode(File(datasetPath).readAsStringSync()) as Map<String, dynamic>;
  final allCases = ((rawDataset['cases'] as List?) ?? const [])
      .whereType<Map>()
      .map((e) => e.cast<String, dynamic>())
      .where((c) {
        if (singleCaseId.isNotEmpty) return c['id'] == singleCaseId;
        if (splitFilter == 'all') return true;
        return (c['split'] ?? '').toString().toLowerCase() == splitFilter;
      })
      .toList(growable: false);

  final collectedSummaries = <Map<String, dynamic>>[];
  String resolvedProviderId = '';
  String resolvedModelId = '';

  tearDownAll(() async {
    if (!enabled || collectedSummaries.isEmpty) return;
    final outDir = Directory(outDirPath);
    await outDir.create(recursive: true);
    final manifest = <String, dynamic>{
      'schemaVersion': 1,
      'generatedAtUtc': DateTime.now().toUtc().toIso8601String(),
      'gitSha': _gitHeadSha(),
      'split': singleCaseId.isNotEmpty ? 'single:$singleCaseId' : splitFilter,
      'providerStyle': style.name,
      'providerId': resolvedProviderId,
      'modelId': resolvedModelId,
      'datasetPath': datasetPath,
      'datasetHash': _sha256File(datasetPath),
      'rubricPath': rubricPath,
      'rubricHash': _sha256File(rubricPath),
      'systemPromptChars':
          AnswerQualityL1Analyzer.measureDefaultSystemPromptChars(),
      'caseCount': collectedSummaries.length,
      'cases': collectedSummaries,
    };
    await File(p.join(outDir.path, 'manifest.json')).writeAsString(
      const JsonEncoder.withIndent('  ').convert(manifest),
    );
  });

  for (final item in allCases) {
    final caseId = item['id'] as String;
    test(
      'answer quality eval collector: $caseId',
      () async {
        final outDir = Directory(outDirPath);
        final casesDir = Directory(p.join(outDir.path, 'cases'));
        final assetsDir = Directory(p.join(outDir.path, 'assets'));
        await casesDir.create(recursive: true);
        await assetsDir.create(recursive: true);

        final stopwatch = Stopwatch()..start();
        var answer = '';
        var events = const <ChatEvent>[];
        var turnStatus = 'unknown';
        final artifacts = <Map<String, dynamic>>[];
        final usage = <String, int>{
          'requests': 0,
          'inputTokens': 0,
          'outputTokens': 0,
          'cachedInputTokens': 0,
        };
        String? runtimeError;

        final harness = await ChatSendLiveTestHarness.bootstrap(
          providerStyle: style,
          enableArtifacts: true,
          platformContextProvider: () => _androidPhonePlatformContext,
        );
        try {
          final selected = await harness.settingsRepository.getSelectionState();
          resolvedProviderId = selected.selectedProviderId ?? style.name;
          resolvedModelId = selected.selectedModelId ?? '';

          final priorTurns =
              (await harness.listTurns()).map((t) => t.id).toSet();
          await harness.sendUserMessage(item['prompt'] as String);
          final state = (await harness.autoContinueCurrentTurn()).finalState;
          stopwatch.stop();

          turnStatus = state.turns.isEmpty
              ? 'unknown'
              : state.turns.last.status.name;
          final ledger = ChatEventRepository(harness.databaseHelper);
          final turnEvents = <ChatEvent>[];
          for (final turn
              in state.turns.where((t) => !priorTurns.contains(t.id))) {
            turnEvents.addAll(await ledger.listEventsByTurn(turn.id!));
          }
          events = turnEvents;
          final finalEvents = events
              .where((e) => e.eventType == ChatEventType.finalAnswer)
              .toList();
          answer = finalEvents.isEmpty ? '' : (finalEvents.last.content ?? '');

          for (final entry in harness.llmRequestDoneEvents()) {
            final data = entry['data'] is Map
                ? (entry['data'] as Map).cast<String, dynamic>()
                : entry;
            usage['requests'] = (usage['requests'] ?? 0) + 1;
            usage['inputTokens'] = (usage['inputTokens'] ?? 0) +
                ((data['inputTokens'] as num?)?.toInt() ?? 0);
            usage['outputTokens'] = (usage['outputTokens'] ?? 0) +
                ((data['outputTokens'] as num?)?.toInt() ?? 0);
            usage['cachedInputTokens'] = (usage['cachedInputTokens'] ?? 0) +
                ((data['cachedInputTokens'] as num?)?.toInt() ?? 0);
          }

          var artifactIdx = 0;
          final seenPaths = <String>{};
          for (final event in events) {
            if (event.eventType != ChatEventType.toolResult) continue;
            final payload = event.payloadJson;
            if (payload == null ||
                payload['toolName'] != 'create_visualization') {
              continue;
            }
            final result = ToolResult.fromJson(payload);
            if (result.status != ToolExecutionStatus.success) continue;
            final sourcePath = (result.data['sourcePath'] ?? '').toString();
            if (sourcePath.isEmpty || !seenPaths.add(sourcePath)) continue;
            final type = (result.data['type'] ?? 'html').toString();
            final title = (result.data['title'] ?? '').toString();
            final rawSource = await harness.readWorkspaceFile(
              sourcePath.startsWith('/')
                  ? sourcePath.substring(1)
                  : sourcePath,
            );
            artifactIdx++;
            final rawName = '${caseId}_artifact_$artifactIdx.$type';
            final hostName = '${caseId}_artifact_${artifactIdx}_host.html';
            await File(p.join(assetsDir.path, rawName))
                .writeAsString(rawSource);
            final hostHtml =
                AnswerQualityL1Analyzer.buildHostVisualizationDocument(
              source: rawSource,
              type: type,
              themeSpec: AppThemeSpec.claude(),
            );
            await File(p.join(assetsDir.path, hostName))
                .writeAsString(hostHtml);
            artifacts.add({
              'index': artifactIdx,
              'id': (result.data['id'] ?? '').toString(),
              'title': title,
              'type': type,
              'sourceChars': rawSource.length,
              'rawFile': p.join('assets', rawName),
              'hostHtmlFile': p.join('assets', hostName),
            });
          }
        } catch (e) {
          stopwatch.stop();
          runtimeError = e.toString();
          turnStatus = 'error';
        } finally {
          await harness.dispose();
        }

        final l1 = const AnswerQualityL1Analyzer().analyze(
          answer: answer,
          events: events,
          expectRichUi: item['expectRichUi'] == true,
          expectInteractive: item['expectInteractive'] == true,
          expectVisualization: item['expectVisualization'] == true,
          isRestraintControl: item['isRestraintControl'] == true,
          allowTools: item['allowTools'] == true,
        );

        final record = <String, dynamic>{
          'case': item,
          'turnStatus': turnStatus,
          'runtimeError': runtimeError,
          'renderException': null,
          'elapsedMs': stopwatch.elapsedMilliseconds,
          'usage': usage,
          'answer': answer,
          'l1': l1.toJson(),
          'artifacts': artifacts,
          'screenshots': {
            'flutterInitial': null,
            'flutterAfter': null,
            'flutterInteracted': false,
          },
        };
        await File(p.join(casesDir.path, '$caseId.json')).writeAsString(
          const JsonEncoder.withIndent('  ').convert(record),
        );
        collectedSummaries.add({
          'id': caseId,
          'split': item['split'],
          'archetype': item['archetype'],
          'turnStatus': turnStatus,
          'elapsedMs': stopwatch.elapsedMilliseconds,
          'l1Passed': l1.passed && runtimeError == null,
          'caseFile': p.join('cases', '$caseId.json'),
        });

        stdout.writeln(
          '[EVAL-COLLECT] $caseId status=$turnStatus ms=${stopwatch.elapsedMilliseconds} '
          'uiBlocks=${l1.uiBlockCount} artifacts=${artifacts.length} l1Pass=${l1.passed}',
        );
      },
      skip: !enabled,
      timeout: const Timeout(Duration(minutes: 3)),
    );
  }
}
