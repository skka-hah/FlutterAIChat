import 'dart:convert';
import 'dart:io';

/// Token and request accounting for a single evaluated scenario run.
class AgentEvalUsage {
  const AgentEvalUsage({
    required this.parentRequests,
    required this.childRequests,
    required this.totalToolCalls,
    required this.inputTokens,
    required this.outputTokens,
    this.cachedInputTokens = 0,
    this.usageSource = 'estimated',
  });

  final int parentRequests;
  final int childRequests;
  final int totalToolCalls;
  final int inputTokens;
  final int outputTokens;
  final int cachedInputTokens;

  /// `'provider'` when reported by the upstream provider, else `'estimated'`.
  final String usageSource;

  int get totalRequests => parentRequests + childRequests;

  int get totalTokens => inputTokens + outputTokens;

  Map<String, dynamic> toJson() => {
        'parentRequests': parentRequests,
        'childRequests': childRequests,
        'totalRequests': totalRequests,
        'totalToolCalls': totalToolCalls,
        'inputTokens': inputTokens,
        'outputTokens': outputTokens,
        'cachedInputTokens': cachedInputTokens,
        'totalTokens': totalTokens,
        'usageSource': usageSource,
      };
}

/// Deterministic quality checks recorded for one evaluated scenario run.
class AgentEvalChecks {
  const AgentEvalChecks({
    required this.answerCorrect,
    required this.sourceGroundingPassed,
    required this.misdelegated,
    required this.toolSelectionValid,
    this.ungroundedCitations = const <String>[],
    this.notes = const <String>[],
  });

  final bool answerCorrect;
  final bool sourceGroundingPassed;
  final bool misdelegated;
  final bool toolSelectionValid;
  final List<String> ungroundedCitations;
  final List<String> notes;

  bool get passed =>
      answerCorrect &&
      sourceGroundingPassed &&
      !misdelegated &&
      toolSelectionValid;

  Map<String, dynamic> toJson() => {
        'passed': passed,
        'answerCorrect': answerCorrect,
        'sourceGroundingPassed': sourceGroundingPassed,
        'misdelegated': misdelegated,
        'toolSelectionValid': toolSelectionValid,
        if (ungroundedCitations.isNotEmpty)
          'ungroundedCitations': ungroundedCitations,
        if (notes.isNotEmpty) 'notes': notes,
      };
}

/// Structured result of one scenario execution inside an evaluation report.
class AgentEvalCaseResult {
  const AgentEvalCaseResult({
    required this.caseId,
    required this.category,
    required this.route,
    required this.model,
    required this.elapsedMs,
    required this.usage,
    required this.checks,
    this.subagentCount = 0,
    this.subagentCompletedCount = 0,
    this.maxConcurrentSubagents = 0,
    this.usedSideModelForSubagents = false,
    this.parentContextChars = 0,
    this.retrievedSourceCount = 0,
  });

  final String caseId;
  final String category;
  final String route;
  final String model;
  final int elapsedMs;
  final AgentEvalUsage usage;
  final AgentEvalChecks checks;
  final int subagentCount;
  final int subagentCompletedCount;
  final int maxConcurrentSubagents;
  final bool usedSideModelForSubagents;
  final int parentContextChars;
  final int retrievedSourceCount;

  bool get passed => checks.passed;

  Map<String, dynamic> toJson() => {
        'caseId': caseId,
        'category': category,
        'route': route,
        'model': model,
        'passed': passed,
        'elapsedMs': elapsedMs,
        'subagentCount': subagentCount,
        'subagentCompletedCount': subagentCompletedCount,
        'maxConcurrentSubagents': maxConcurrentSubagents,
        'usedSideModelForSubagents': usedSideModelForSubagents,
        'parentContextChars': parentContextChars,
        'retrievedSourceCount': retrievedSourceCount,
        'usage': usage.toJson(),
        'checks': checks.toJson(),
      };
}

/// Versioned evaluation report consumed by `scripts/compare_agent_eval.py`.
class AgentEvalReport {
  static const schemaVersion = 1;

  const AgentEvalReport({
    required this.suiteName,
    required this.mode,
    required this.generatedAtUtc,
    required this.cases,
    this.metadata = const <String, dynamic>{},
  });

  final String suiteName;

  /// `'offline_replay'` or `'live_headless'`.
  final String mode;
  final String generatedAtUtc;
  final List<AgentEvalCaseResult> cases;
  final Map<String, dynamic> metadata;

  Map<String, dynamic> buildSummary() {
    final total = cases.length;
    if (total == 0) {
      return {
        'totalCases': 0,
        'passedCases': 0,
        'passRate': 0.0,
        'groundingRate': 0.0,
        'misdelegationRate': 0.0,
        'totalRequests': 0,
        'totalInputTokens': 0,
        'totalOutputTokens': 0,
        'totalElapsedMs': 0,
      };
    }
    final passed = cases.where((item) => item.passed).length;
    final grounded =
        cases.where((item) => item.checks.sourceGroundingPassed).length;
    final misdelegated =
        cases.where((item) => item.checks.misdelegated).length;
    final totalRequests =
        cases.fold<int>(0, (sum, item) => sum + item.usage.totalRequests);
    final totalInputTokens =
        cases.fold<int>(0, (sum, item) => sum + item.usage.inputTokens);
    final totalOutputTokens =
        cases.fold<int>(0, (sum, item) => sum + item.usage.outputTokens);
    final totalElapsedMs =
        cases.fold<int>(0, (sum, item) => sum + item.elapsedMs);
    return {
      'totalCases': total,
      'passedCases': passed,
      'passRate': passed / total,
      'groundingRate': grounded / total,
      'misdelegationRate': misdelegated / total,
      'totalRequests': totalRequests,
      'totalInputTokens': totalInputTokens,
      'totalOutputTokens': totalOutputTokens,
      'totalElapsedMs': totalElapsedMs,
    };
  }

  Map<String, dynamic> toJson() => {
        'schemaVersion': schemaVersion,
        'suiteName': suiteName,
        'mode': mode,
        'generatedAtUtc': generatedAtUtc,
        if (metadata.isNotEmpty) 'metadata': metadata,
        'summary': buildSummary(),
        'cases': [for (final item in cases) item.toJson()],
      };

  Future<void> writeToFile(String outputPath) async {
    final file = File(outputPath);
    await file.parent.create(recursive: true);
    const encoder = JsonEncoder.withIndent('  ');
    await file.writeAsString('${encoder.convert(toJson())}\n');
  }
}
