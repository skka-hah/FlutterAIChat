import 'dart:async';

import 'package:ai_chat/models/session/turn_model_binding.dart';
import 'package:ai_chat/theme/app_control_style.dart';
import 'package:ai_chat/theme/app_theme_context.dart';
import 'package:flutter/material.dart';

/// One in-flight decision. Its lifetime can span multiple question pages and
/// temporary dismissal of the panel, without locking unrelated requests.
class DecisionSubmission {
  DecisionSubmission(this._changed);

  final ValueChanged<DecisionSubmission> _changed;
  String? _action;
  String? _error;
  bool _modelUnavailable = false;

  /// A safe, local message until retry, without exposing backend details.
  String? get error => _error;

  /// Enables an explicit end action when the original model cannot resume.
  bool get modelUnavailable => _modelUnavailable;

  /// The explicit action waiting for a response, if any.
  String? get action => _action;

  /// Take the lock before dispatch, including for a second tap in this frame.
  Future<void> run(
    BuildContext context,
    String action,
    FutureOr<void> Function() submit, {
    required String failure,
  }) async {
    if (_action != null || !context.mounted) return;
    _error = null;
    if (action != 'cancel') _modelUnavailable = false;
    _action = action;
    _changed(this);
    try {
      await submit();
    } on PendingTurnModelUnavailable catch (error) {
      // The request can still be active after its card is collapsed or paged
      // away. Only the owner decides whether this result is still relevant.
      _error = error.message;
      _modelUnavailable = true;
    } catch (_) {
      _error = failure;
    } finally {
      _action = null;
      _changed(this);
    }
  }
}

/// Feedback stays inside the panel so it cannot cover the retry target.
class DecisionError extends StatelessWidget {
  const DecisionError(this.message, {super.key});

  final String message;

  @override
  Widget build(BuildContext context) {
    final spec = context.appThemeSpec;
    return Semantics(
      liveRegion: true,
      child: Padding(
        padding: EdgeInsets.only(bottom: spec.core.spacing.sm),
        child: Text(message,
            style: context.uiType(14, color: spec.semantic.state.error)),
      ),
    );
  }
}
