import 'package:flutter/material.dart';

import '../contract/answer_ui_ports.dart';
import '../registry/component_spec.dart';
import '../registry/text_projector.dart';
import '../runtime/session.dart';
import '../theme/answer_ui_theme.dart';
import 'renderer_context.dart';
import 'shared_ui_primitives.dart';

/// Stateful host widget for a single fenced Answer UI block.
///
/// Keyed by a stable block identity (`blockKey`) rather than the raw source
/// string, so [AnswerUiSession] survives streaming token appends and final
/// answer takeover without losing user interactions.
class AnswerUiBlockView extends StatefulWidget {
  const AnswerUiBlockView({
    super.key,
    required this.blockKey,
    required this.source,
    required this.streaming,
    required this.catalog,
    required this.registry,
    required this.host,
  });

  final String blockKey;
  final String source;
  final bool streaming;
  final UiComponentCatalog catalog;
  final AnswerUiRendererRegistry registry;
  final AnswerUiHostServices host;

  @override
  State<AnswerUiBlockView> createState() => _AnswerUiBlockViewState();
}

class _AnswerUiBlockViewState extends State<AnswerUiBlockView> {
  late AnswerUiSession _session;
  bool _ownsSession = false;

  void _attachSession() {
    final store = widget.host.sessionStore;
    if (store != null) {
      _session = store.obtain(widget.blockKey, catalog: widget.catalog);
      _ownsSession = false;
    } else {
      _session = AnswerUiSession(catalog: widget.catalog);
      _ownsSession = true;
    }
    _session.update(widget.source, streaming: widget.streaming, notify: false);
  }

  @override
  void initState() {
    super.initState();
    _attachSession();
  }

  @override
  void didUpdateWidget(AnswerUiBlockView oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.blockKey != widget.blockKey ||
        oldWidget.host.sessionStore != widget.host.sessionStore) {
      if (_ownsSession) _session.dispose();
      _attachSession();
      return;
    }
    if (oldWidget.source != widget.source ||
        oldWidget.streaming != widget.streaming) {
      _session.update(widget.source, streaming: widget.streaming, notify: false);
    }
  }

  @override
  void dispose() {
    if (_ownsSession) _session.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final theme = AnswerUiTheme.of(context);
    return ListenableBuilder(
      listenable: _session,
      builder: (context, _) {
        final tree = _session.tree;
        final root = tree?.root;
        if (root == null) {
          if (widget.streaming) {
            return Padding(
              padding: EdgeInsets.symmetric(vertical: theme.spacingXs),
              child: UiSurfaceBox(
                surface: 'subtle',
                padding: EdgeInsets.symmetric(
                  horizontal: theme.spacingMd,
                  vertical: theme.spacingSm,
                ),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    SizedBox(
                      width: 14,
                      height: 14,
                      child: CircularProgressIndicator(
                        strokeWidth: 1.8,
                        color: theme.accent,
                      ),
                    ),
                    SizedBox(width: theme.spacingSm),
                    Text(
                      theme.strings.buildingBlock,
                      style: theme.uiStyle(13, color: theme.textSecondary),
                    ),
                  ],
                ),
              ),
            );
          }
          // Completed block that failed to produce any valid root node.
          final fallback = UiTextProjector(
            catalog: widget.catalog,
            strings: theme.strings,
          ).projectSource(
            widget.source,
            media: widget.host.media,
            geo: widget.host.geoResolver,
          );
          return Padding(
            padding: EdgeInsets.symmetric(vertical: theme.spacingXs),
            child: Text(
              fallback,
              style: theme.uiStyle(14, color: theme.textSecondary),
            ),
          );
        }

        late final AnswerUiRenderContext renderCtx;
        renderCtx = AnswerUiRenderContext(
          session: _session,
          host: widget.host,
          theme: theme,
          streaming: widget.streaming,
          blockKey: widget.blockKey,
          renderNode: (node) => widget.registry.render(context, node, renderCtx),
        );

        return Padding(
          padding: EdgeInsets.symmetric(vertical: theme.spacingXs),
          child: DefaultTextStyle(
            style: theme.uiStyle(15),
            child: widget.registry.render(context, root, renderCtx),
          ),
        );
      },
    );
  }
}
