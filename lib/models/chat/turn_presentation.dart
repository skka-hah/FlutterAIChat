import 'assistant_turn_block.dart';

/// Global reading preference. Does not change the conversation or its context.
enum TurnPresentationMode { smart, detailed }

/// The absence of a manual choice follows the current mode and execution phase.
enum ProcessDisclosure { automatic, expanded, collapsed }

/// Effective visibility of a consecutive run of process blocks.
enum ProcessView { preview, expanded, collapsed }

/// A process section references existing projections in their original order.
class TurnProcess {
  const TurnProcess({required this.blocks, required this.previewing});

  final List<AssistantTurnBlock> blocks;

  /// True while the latest turn has no confirmed answer yet.
  final bool previewing;

  ProcessView view(TurnPresentationMode mode, ProcessDisclosure choice) {
    if (choice == ProcessDisclosure.collapsed) return ProcessView.collapsed;
    if (choice == ProcessDisclosure.expanded ||
        mode == TurnPresentationMode.detailed) {
      return ProcessView.expanded;
    }
    return previewing ? ProcessView.preview : ProcessView.collapsed;
  }

  /// Count calls, not workflow cards (one card can contain several steps).
  int get toolCalls => blocks.fold(
      0,
      (total, block) =>
          total +
          (block.workflowSteps?.length ?? (block.toolResult == null ? 0 : 1)));
}
