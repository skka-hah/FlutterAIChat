@Tags(['live-headless-agent'])
library;

import 'package:ai_chat/models/agent/read_only_subagent.dart';
import 'package:ai_chat/models/chat_turn.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../test_utils/local_test_provider_selector.dart';
import '../../testing/agent_eval/agent_eval_grader.dart';
import '../../testing/agent_eval/agent_eval_metrics.dart';
import '../../testing/agent_eval/web_fixture_replay.dart';
import 'chat_send_live_test_harness.dart';

const _alphaUrl = 'https://docs.alpha-cloud.example/pricing';
const _betaUrl = 'https://docs.beta-cloud.example/pricing';

void main() {
  const style = ChatTurnProviderStyle.openaiChatCompletions;
  final enabled = isHeadlessLiveEnabled(style);

  test(
    'live headless eval records real provider usage against frozen web fixtures',
    () async {
      final fixture = WebFixtureReplay(
        searchByQuery: const {
          'alpha cloud pricing': [
            WebSearchFixtureHit(
              title: 'Alpha Cloud Pricing',
              url: _alphaUrl,
              snippet: 'Alpha Pro and Enterprise pricing tiers.',
            ),
          ],
          'beta cloud pricing': [
            WebSearchFixtureHit(
              title: 'Beta Cloud Pricing',
              url: _betaUrl,
              snippet: 'Beta Pro and Enterprise pricing tiers.',
            ),
          ],
        },
        pagesByUrl: const {
          _alphaUrl: WebpageFixtureSnapshot(
            url: _alphaUrl,
            title: 'Alpha Cloud Pricing',
            content: 'Alpha Cloud Pro costs \$29 per seat per month.',
          ),
          _betaUrl: WebpageFixtureSnapshot(
            url: _betaUrl,
            title: 'Beta Cloud Pricing',
            content: 'Beta Cloud Pro costs \$39 per seat per month.',
          ),
        },
      );

      final harness = await ChatSendLiveTestHarness.bootstrap(
        providerStyle: style,
        enableSubagents: true,
        subagentMaxParallel: 2,
        subagentModelMode: ReadOnlySubagentModelMode.preferSide,
        webSearcherOverride: fixture.search,
        webpageFetcherOverride: fixture.fetch,
      );
      addTearDown(harness.dispose);

      final stopwatch = Stopwatch()..start();
      await harness.sendUserMessage(
        'Compare the Pro monthly per-seat prices of Alpha Cloud and Beta Cloud '
        'using the official pricing docs and include source links.',
      );
      final autoRun = await harness.autoContinueCurrentTurn();
      stopwatch.stop();

      final finalState = autoRun.finalState;
      final answer = finalState.latestTurn?.finalResponseText ?? '';
      final usage = harness.summarizeLlmUsage();
      final checks = const AgentEvalGrader().grade(
        answer: answer,
        events: finalState.events,
        answerCorrect: answer.contains('29') && answer.contains('39'),
        requiredWebUrls: const {_alphaUrl, _betaUrl},
      );

      const reportPath = String.fromEnvironment('AGENT_EVAL_REPORT_PATH');
      if (reportPath.trim().isNotEmpty) {
        final report = AgentEvalReport(
          suiteName: 'live_subagent_eval',
          mode: 'live_headless',
          generatedAtUtc: DateTime.now().toUtc().toIso8601String(),
          cases: [
            AgentEvalCaseResult(
              caseId: 'pricing_comparison_live',
              category: 'web_research',
              route: 'live_natural_choice',
              model: finalState.latestTurn?.modelName ?? 'unknown',
              elapsedMs: stopwatch.elapsedMilliseconds,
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
          ],
        );
        await report.writeToFile(reportPath.trim());
      }

      expect(finalState.latestTurn?.status, ChatTurnStatus.completed);
      expect(checks.answerCorrect, isTrue);
      expect(checks.sourceGroundingPassed, isTrue);
    },
    skip: !enabled,
  );
}
