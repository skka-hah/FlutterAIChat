import 'package:ai_chat/models/chat/active_turn_status_presentation.dart';
import 'package:ai_chat/widgets/chat_blocks/unified_turn_status_bar.dart';
import 'package:flutter/material.dart';
import 'package:ai_chat/widgets/shared/app_press_feedback.dart';

class LatestMessageRunningStatusTail extends StatelessWidget {
  const LatestMessageRunningStatusTail({
    super.key,
    required this.statusText,
    this.onLongPress,
  });

  final String statusText;
  final VoidCallback? onLongPress;

  @override
  Widget build(BuildContext context) {
    return AppPressFeedback(
      enabled: onLongPress != null,
      pressedScale: 1,
      longPressOnly: true,
      child: GestureDetector(
        onLongPress: onLongPress,
        behavior: HitTestBehavior.opaque,
        child: UnifiedTurnStatusBar(
          status: ActiveTurnStatusPresentation(
            phase: ActiveTurnStatusPhase.planning,
            text: statusText,
            turnId: 'legacy-running-tail',
            sourceKind: ActiveTurnStatusSourceKind.sendPhaseFallback,
            allowFloating: true,
          ),
        ),
      ),
    );
  }
}
