@Tags(['live-headless-agent'])
library;

import 'package:ai_chat/models/agent/read_only_subagent.dart';
import 'package:ai_chat/models/chat_event.dart';
import 'package:ai_chat/models/chat_turn.dart';
import 'package:ai_chat/tools/handlers/delegate_readonly_tool_handler.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../test_utils/local_test_provider_selector.dart';
import '../../testing/agent_eval/agent_eval_grader.dart';
import '../../testing/agent_eval/agent_eval_metrics.dart';
import '../../testing/agent_eval/web_fixture_replay.dart';
import 'chat_send_live_test_harness.dart';

const _alphaUrl = 'https://docs.northstarcloud.io/pricing';
const _betaUrl = 'https://docs.harborcloud.dev/pricing';
const _gammaUrl = 'https://docs.cobaltvault.io/security';

const _styles = <ChatTurnProviderStyle>[
  ChatTurnProviderStyle.openaiChatCompletions,
  ChatTurnProviderStyle.openaiResponses,
  ChatTurnProviderStyle.anthropicMessages,
];

void main() {
  const modelOverride = String.fromEnvironment('AGENT_EVAL_MODEL_ID');
  final liveCases = <AgentEvalCaseResult>[];

  tearDownAll(() async {
    const reportPath = String.fromEnvironment('AGENT_EVAL_REPORT_PATH');
    if (reportPath.trim().isEmpty || liveCases.isEmpty) return;
    final report = AgentEvalReport(
      suiteName: 'live_subagent_eval',
      mode: 'live_headless',
      generatedAtUtc: DateTime.now().toUtc().toIso8601String(),
      cases: liveCases,
    );
    await report.writeToFile(reportPath.trim());
  });

  for (final style in _styles) {
    final enabled = isHeadlessLiveEnabled(style);
    group('live subagent eval (${style.name})', () {
      test(
        'records real provider usage on natural web comparison',
        () async {
          final fixture = _buildLiveWebFixtures();
          final harness = await ChatSendLiveTestHarness.bootstrap(
            providerStyle: style,
            modelIdOverride: modelOverride,
            enableSubagents: true,
            subagentMaxParallel: 2,
            subagentModelMode: ReadOnlySubagentModelMode.preferSide,
            webSearcherOverride: fixture.search,
            webpageFetcherOverride: fixture.fetch,
          );
          addTearDown(harness.dispose);

          final stopwatch = Stopwatch()..start();
          await harness.sendUserMessage(
            'Compare the Pro monthly per-seat prices of Northstar Cloud and '
            'Harbor Cloud using the official pricing docs and include source links.',
          );
          final autoRun = await harness.autoContinueCurrentTurn();
          stopwatch.stop();

          final finalState = autoRun.finalState;
          final answer = finalState.latestTurn?.finalResponseText ?? '';
          final usage = harness.summarizeLlmUsage();
          final subagents = _extractSubagents(finalState.events);
          final checks = const AgentEvalGrader().grade(
            answer: answer,
            events: finalState.events,
            answerCorrect: answer.contains('29') && answer.contains('39'),
            requiredWebUrls: const {_alphaUrl, _betaUrl},
          );

          liveCases.add(
            AgentEvalCaseResult(
              caseId: 'pricing_comparison_live',
              category: 'web_research',
              route: 'natural_choice',
              model: finalState.latestTurn?.modelName ?? 'unknown',
              elapsedMs: stopwatch.elapsedMilliseconds,
              subagentCount: subagents.length,
              subagentCompletedCount: subagents
                  .where((item) => item['status'] == 'completed')
                  .length,
              usedSideModelForSubagents:
                  subagents.any((item) => item['usedSideModel'] == true),
              retrievedSourceCount:
                  AgentEvalGrader.collectVerifiedSources(finalState.events)
                      .webUrls
                      .length,
              usage: AgentEvalUsage(
                parentRequests: usage.requestCount,
                childRequests: 0,
                totalToolCalls: fixture.searchCalls + fixture.fetchCalls,
                inputTokens: usage.inputTokens,
                outputTokens: usage.outputTokens,
                cachedInputTokens: usage.cachedInputTokens,
                usageSource: usage.usageSource,
              ),
              checks: checks,
            ),
          );

          expect(finalState.latestTurn?.status, ChatTurnStatus.completed);
          expect(checks.answerCorrect, isTrue);
          expect(checks.sourceGroundingPassed, isTrue);
        },
        skip: !enabled,
      );

      test(
        'exercises real parent-to-child web_research subagents',
        () async {
          final fixture = _buildLiveWebFixtures();
          final harness = await ChatSendLiveTestHarness.bootstrap(
            providerStyle: style,
            modelIdOverride: modelOverride,
            enableSubagents: true,
            subagentMaxParallel: 2,
            subagentModelMode: ReadOnlySubagentModelMode.preferSide,
            webSearcherOverride: fixture.search,
            webpageFetcherOverride: fixture.fetch,
          );
          addTearDown(harness.dispose);

          final stopwatch = Stopwatch()..start();
          await harness.sendUserMessage(
            'Use delegate_readonly with parallel web_research subagents to '
            'separately investigate: (1) Northstar Cloud Pro monthly price, '
            'and (2) Cobalt Vault SOC 2 compliance status and data retention '
            'window. Combine both verified findings with source links.',
          );
          final autoRun = await harness.autoContinueCurrentTurn();
          stopwatch.stop();

          final finalState = autoRun.finalState;
          final answer = finalState.latestTurn?.finalResponseText ?? '';
          final usage = harness.summarizeLlmUsage();
          final subagents = _extractSubagents(finalState.events);
          final checks = const AgentEvalGrader().grade(
            answer: answer,
            events: finalState.events,
            answerCorrect: answer.contains('29') &&
                answer.contains('SOC 2') &&
                answer.contains('90'),
            requiredWebUrls: const {_alphaUrl, _gammaUrl},
            requireDelegation: true,
          );

          liveCases.add(
            AgentEvalCaseResult(
              caseId: 'multi_branch_web_subagents_live',
              category: 'subagent_delegation',
              route: 'delegated_web_research',
              model: finalState.latestTurn?.modelName ?? 'unknown',
              elapsedMs: stopwatch.elapsedMilliseconds,
              subagentCount: subagents.length,
              subagentCompletedCount: subagents
                  .where((item) => item['status'] == 'completed')
                  .length,
              usedSideModelForSubagents:
                  subagents.any((item) => item['usedSideModel'] == true),
              retrievedSourceCount:
                  AgentEvalGrader.collectVerifiedSources(finalState.events)
                      .webUrls
                      .length,
              usage: AgentEvalUsage(
                parentRequests: usage.requestCount,
                childRequests: 0,
                totalToolCalls: fixture.searchCalls + fixture.fetchCalls,
                inputTokens: usage.inputTokens,
                outputTokens: usage.outputTokens,
                cachedInputTokens: usage.cachedInputTokens,
                usageSource: usage.usageSource,
              ),
              checks: checks,
            ),
          );

          expect(finalState.latestTurn?.status, ChatTurnStatus.completed);
          expect(subagents.length, greaterThanOrEqualTo(2));
          expect(
            subagents.where((item) => item['status'] == 'completed').length,
            greaterThanOrEqualTo(2),
          );
          expect(checks.passed, isTrue, reason: checks.notes.join('; '));
        },
        skip: !enabled,
      );

      test(
        'avoids unnecessary tools and delegation on a direct text prompt',
        () async {
          final fixture = _buildLiveWebFixtures();
          final harness = await ChatSendLiveTestHarness.bootstrap(
            providerStyle: style,
            modelIdOverride: modelOverride,
            enableSubagents: true,
            subagentMaxParallel: 2,
            webSearcherOverride: fixture.search,
            webpageFetcherOverride: fixture.fetch,
          );
          addTearDown(harness.dispose);

          final stopwatch = Stopwatch()..start();
          await harness.sendUserMessage(
            'Reply with ONLY the lowercase version of "WINTER DAY" and nothing else.',
          );
          final autoRun = await harness.autoContinueCurrentTurn();
          stopwatch.stop();

          final finalState = autoRun.finalState;
          final answer = finalState.latestTurn?.finalResponseText ?? '';
          final usage = harness.summarizeLlmUsage();
          final subagents = _extractSubagents(finalState.events);
          final checks = const AgentEvalGrader().grade(
            answer: answer,
            events: finalState.events,
            answerCorrect: answer.trim() == 'winter day',
            avoidDelegation: true,
            forbiddenTools: const {'web_search', 'fetch_webpage', 'Read'},
          );

          liveCases.add(
            AgentEvalCaseResult(
              caseId: 'lowercase_direct_live',
              category: 'negative_control',
              route: 'direct',
              model: finalState.latestTurn?.modelName ?? 'unknown',
              elapsedMs: stopwatch.elapsedMilliseconds,
              subagentCount: subagents.length,
              subagentCompletedCount: subagents
                  .where((item) => item['status'] == 'completed')
                  .length,
              usage: AgentEvalUsage(
                parentRequests: usage.requestCount,
                childRequests: 0,
                totalToolCalls: fixture.searchCalls + fixture.fetchCalls,
                inputTokens: usage.inputTokens,
                outputTokens: usage.outputTokens,
                cachedInputTokens: usage.cachedInputTokens,
                usageSource: usage.usageSource,
              ),
              checks: checks,
            ),
          );

          expect(finalState.latestTurn?.status, ChatTurnStatus.completed);
          expect(checks.passed, isTrue, reason: checks.notes.join('; '));
        },
        skip: !enabled,
      );
    });
  }
}

WebFixtureReplay _buildLiveWebFixtures() => WebFixtureReplay(
      searchByQuery: const {
        'northstar cloud pricing': [
          WebSearchFixtureHit(
            title: 'Northstar Cloud Pricing',
            url: _alphaUrl,
            snippet: 'Northstar Cloud Pro and Enterprise pricing tiers.',
          ),
        ],
        'harbor cloud pricing': [
          WebSearchFixtureHit(
            title: 'Harbor Cloud Pricing',
            url: _betaUrl,
            snippet: 'Harbor Cloud Pro and Enterprise pricing tiers.',
          ),
        ],
        'cobalt vault security compliance': [
          WebSearchFixtureHit(
            title: 'Cobalt Vault Security & Compliance',
            url: _gammaUrl,
            snippet: 'SOC 2 Type II certification and retention policies.',
          ),
        ],
      },
      pagesByUrl: const {
        _alphaUrl: WebpageFixtureSnapshot(
          url: _alphaUrl,
          title: 'Northstar Cloud Pricing',
          content: 'Northstar Cloud Pro costs \$29 per seat per month.',
        ),
        _betaUrl: WebpageFixtureSnapshot(
          url: _betaUrl,
          title: 'Harbor Cloud Pricing',
          content: 'Harbor Cloud Pro costs \$39 per seat per month.',
        ),
        _gammaUrl: WebpageFixtureSnapshot(
          url: _gammaUrl,
          title: 'Cobalt Vault Security & Compliance',
          content:
              'Cobalt Vault is SOC 2 Type II certified with a 90-day audit log retention window.',
        ),
      },
    );

List<Map<String, dynamic>> _extractSubagents(List<ChatEvent> events) {
  final out = <Map<String, dynamic>>[];
  for (final event in events) {
    if (event.eventType != ChatEventType.toolResult) continue;
    final payload = event.payloadJson;
    if (payload?['toolName'] != DelegateReadonlyToolHandler.name) continue;
    final subagents = (payload?['data'] as Map?)?['subagents'];
    if (subagents is List) {
      out.addAll(subagents.whereType<Map>().map(Map<String, dynamic>.from));
    }
  }
  return out;
}
