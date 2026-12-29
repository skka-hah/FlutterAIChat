import '../session/model_budget_profile.dart';
import '../session/context_compaction_config.dart';
import 'resolved_model_capability.dart';

/// Runtime budget derived from resolved capability facts and app policy.
class ResolvedModelBudget {
  final ResolvedModelCapability capability;
  final ModelBudgetProfile policy;

  const ResolvedModelBudget({
    required this.capability,
    required this.policy,
  });

  int get maxContextTokens =>
      capability.contextWindowTotal ??
      capability.maxInputTokens ??
      policy.maxContextTokens;

  int get reservedOutputTokens => policy.reservedOutputTokens;

  int get reasoningReserveTokens => policy.reasoningReserveTokens;

  int get safetyMarginTokens => policy.safetyMarginTokens;

  ContextCompactionConfig get compactionConfig => policy.compactionConfig;

  int get effectiveInputBudget {
    final contextWindow = maxContextTokens;
    final remaining = contextWindow -
        policy.reservedOutputTokens -
        policy.reasoningReserveTokens -
        policy.safetyMarginTokens;
    final usable = remaining < 0 ? 0 : remaining;
    final providerCap = capability.maxInputTokens ?? policy.providerInputCap;
    if (providerCap == null || providerCap < 0) {
      return usable;
    }
    return providerCap < usable ? providerCap : usable;
  }

  int get plannerMaxOutputTokens => _clampOutput(policy.reservedOutputTokens);

  int get summaryMaxOutputTokens => _clampOutput(
        policy.reservedOutputTokens + policy.reasoningReserveTokens,
      );

  int get sideTaskMaxOutputTokens => summaryMaxOutputTokens;

  int _clampOutput(int requested) {
    final upperLimit = capability.maxOutputTokens;
    if (upperLimit == null) {
      return requested;
    }
    return requested > upperLimit ? upperLimit : requested;
  }
}
