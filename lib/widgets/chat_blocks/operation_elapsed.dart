import 'dart:async';

import 'package:flutter/material.dart';

import '../../theme/app_theme_spec.dart';
import '../../theme/app_control_style.dart';

/// Elapsed time for one live operation. Moving between the row and the
/// floating status uses the same start time without rebuilding the timeline.
class OperationElapsed extends StatefulWidget {
  const OperationElapsed({super.key, required this.startedAt});

  /// Timestamp of the actual operation, not the time the label mounted.
  final DateTime startedAt;

  @override
  State<OperationElapsed> createState() => _OperationElapsedState();
}

class _OperationElapsedState extends State<OperationElapsed> {
  Timer? _timer;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (TickerMode.of(context)) {
      _timer ??= Timer.periodic(const Duration(seconds: 1), (_) {
        setState(() {});
      });
    } else {
      _timer?.cancel();
      _timer = null;
    }
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final spec = theme.extension<AppThemeSpec>();
    final elapsed = DateTime.now().difference(widget.startedAt);
    final seconds = elapsed.isNegative ? 0 : elapsed.inSeconds;
    final minutes = (seconds ~/ 60).toString().padLeft(2, '0');
    final remainder = (seconds % 60).toString().padLeft(2, '0');
    // The surrounding status already announces the operation. Avoid
    // interrupting screen readers every second.
    return ExcludeSemantics(
      child: RepaintBoundary(
        child: Text(
          '$minutes:$remainder',
          maxLines: 1,
          style: context.uiType(12,
              color: spec?.secondaryText ?? theme.colorScheme.onSurfaceVariant),
        ),
      ),
    );
  }
}
