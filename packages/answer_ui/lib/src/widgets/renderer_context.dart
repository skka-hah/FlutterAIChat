import 'package:flutter/material.dart';

import '../contract/answer_ui_ports.dart';
import '../runtime/evaluator.dart';
import '../runtime/session.dart';
import '../theme/answer_ui_theme.dart';
import 'shared_ui_primitives.dart';

/// Shared rendering context supplied to every component renderer.
class AnswerUiRenderContext {
  const AnswerUiRenderContext({
    required this.session,
    required this.host,
    required this.theme,
    required this.streaming,
    required this.renderNode,
    this.blockKey = '',
  });

  final AnswerUiSession session;
  final AnswerUiHostServices host;
  final AnswerUiThemeData theme;
  final bool streaming;
  final Widget Function(UiResolvedNode node) renderNode;
  final String blockKey;

  /// Dispatches a DSL action locally (`@Set`/`@Toggle`) or forwards explicit
  /// host actions (`@Copy`/`@Draft`/`@Navigate`/`@OpenPlace`/external actions)
  /// to [AnswerUiActionPort].
  void dispatchAction(BuildContext context, UiResolvedAction action) {
    final hostAction = session.dispatchAction(
      action,
      geoResolver: host.geoResolver,
    );
    if (hostAction != null) {
      host.actions?.handleAction(context, hostAction);
    }
  }
}

/// Signature for a single component renderer inside `packages/answer_ui`.
typedef AnswerUiNodeRenderer = Widget Function(
  BuildContext context,
  UiResolvedElement element,
  AnswerUiRenderContext ctx,
);

/// Maps component wire names to native Flutter widget builders.
class AnswerUiRendererRegistry {
  AnswerUiRendererRegistry(Map<String, AnswerUiNodeRenderer> renderers)
      : _renderers = Map.unmodifiable(renderers);

  final Map<String, AnswerUiNodeRenderer> _renderers;

  bool hasRenderer(String name) => _renderers.containsKey(name);

  Widget render(
    BuildContext context,
    UiResolvedNode node,
    AnswerUiRenderContext ctx,
  ) {
    return switch (node) {
      UiResolvedPending() => _PendingSlot(key: ValueKey('p:${node.path}')),
      UiResolvedFallback(:final text) => Padding(
          key: ValueKey('fb:${node.path}'),
          padding: EdgeInsets.symmetric(vertical: ctx.theme.spacingXs),
          child: Text(
            text,
            style: ctx.theme.uiStyle(14, color: ctx.theme.textSecondary),
          ),
        ),
      UiResolvedElement() => () {
          final builder = _renderers[node.typeName];
          if (builder == null) {
            return const SizedBox.shrink();
          }
          return KeyedSubtree(
            key: ValueKey(node.path),
            child: UiNodeEntrance(
              animate: ctx.streaming,
              child: builder(context, node, ctx),
            ),
          );
        }(),
    };
  }
}

class _PendingSlot extends StatelessWidget {
  const _PendingSlot({super.key});

  @override
  Widget build(BuildContext context) {
    final theme = AnswerUiTheme.of(context);
    return UiSurfaceBox(
      surface: 'subtle',
      padding: EdgeInsets.all(theme.spacingMd),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          FractionallySizedBox(
            widthFactor: 0.45,
            child: Container(
              height: 12,
              decoration: BoxDecoration(
                color: theme.surfaceMuted,
                borderRadius: BorderRadius.circular(theme.radiusSm / 2),
              ),
            ),
          ),
          SizedBox(height: theme.spacingSm),
          FractionallySizedBox(
            widthFactor: 0.85,
            child: Container(
              height: 10,
              decoration: BoxDecoration(
                color: theme.surfaceMuted.withValues(alpha: 0.7),
                borderRadius: BorderRadius.circular(theme.radiusSm / 2),
              ),
            ),
          ),
        ],
      ),
    );
  }
}
