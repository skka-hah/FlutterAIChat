import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../tools/core/tool_handler.dart';

/// Optional settings supplied only by the selected entry point.
final productSettingsProvider = Provider<WidgetBuilder?>((ref) => null);

/// Factory supplying optional product-scoped tool handlers for a local turn.
typedef ProductToolHandlersFactory = List<ToolHandler> Function({
  required int groupId,
  required String sessionId,
  required String runId,
  required bool Function() ownerActive,
  required Future<void> ownerCancellation,
});

/// Optional product-specific tool handlers injected only by the selected entry point.
final productToolHandlersProvider =
    Provider<ProductToolHandlersFactory?>((ref) => null);

/// Cleanup callback invoked when a local turn finishes or is cancelled.
typedef ProductTurnCleanup = Future<void> Function({
  required String sessionId,
  required String runId,
  bool cancelled,
});

/// Optional product-specific turn cleanup injected only by the selected entry point.
final productTurnCleanupProvider =
    Provider<ProductTurnCleanup?>((ref) => null);

/// Optional product-specific runtime context sections appended to the planner's
/// runtime user context snapshot.
typedef ProductRuntimeContextProvider = Future<List<String>> Function(
  int? groupId,
);

/// Optional product-specific runtime context injected only by the selected entry point.
final productRuntimeContextProvider =
    Provider<ProductRuntimeContextProvider?>((ref) => null);
