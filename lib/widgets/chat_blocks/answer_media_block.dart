import 'package:ai_chat/models/chat/answer_geo.dart';
import 'package:ai_chat/models/chat/answer_media.dart';
import 'package:ai_chat/theme/app_control_style.dart';
import 'package:ai_chat/theme/app_motion.dart';
import 'package:ai_chat/theme/app_theme_context.dart';
import 'package:flutter/foundation.dart' show mapEquals;
import 'package:flutter/material.dart';
import 'package:flutter_markdown_plus/flutter_markdown_plus.dart';
import 'package:markdown/markdown.dart' as md;

import '../animations/action_mark.dart';
import '../answer_ui/answer_ui_markdown_bridge.dart';
import '../markdown/reader_link.dart';
import 'artifact_block.dart';

/// Resolved placements for the current answer, indexed by Markdown line and ID.
class AnswerMediaScope extends InheritedWidget {
  const AnswerMediaScope({
    super.key,
    required this.byLine,
    this.byId = const {},
    required super.child,
  });

  /// Resolved tool assets, with any repeated placement left unbound.
  final Map<int, ResolvedAnswerMedia> byLine;

  /// Turn-verified photos and visualizations indexed by exact photoId / artifactId
  /// for use inside native Answer UI blocks (`MediaCard`, `Photo`, `PhotoGallery`, `EmbedVisualization`).
  final Map<String, ResolvedAnswerMedia> byId;

  @override
  bool updateShouldNotify(AnswerMediaScope oldWidget) =>
      !mapEquals(byLine, oldWidget.byLine) || !mapEquals(byId, oldWidget.byId);
}

/// Turn-verified geographic places and routes resolved for the current answer.
class AnswerGeoScope extends InheritedWidget {
  const AnswerGeoScope({
    super.key,
    required this.geo,
    required super.child,
  });

  final ResolvedAnswerGeo geo;

  static ResolvedAnswerGeo? maybeOf(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<AnswerGeoScope>()?.geo;

  @override
  bool updateShouldNotify(AnswerGeoScope oldWidget) =>
      !mapEquals(geo.placesById, oldWidget.geo.placesById) ||
      !mapEquals(geo.routesById, oldWidget.geo.routesById);
}

/// Makes a parsed media fence a reading block in the Markdown body.
class AnswerMediaBuilder extends MarkdownElementBuilder {
  @override
  bool isBlockElement() => true;

  @override
  Widget visitElementAfter(md.Element element, TextStyle? preferredStyle) {
    if (element.attributes['closed'] != 'true') {
      return const PendingAnswerBlock();
    }
    final line = int.parse(element.attributes['line']!);
    final reference = AnswerMediaReference.parse(element.attributes['source']!);
    return _AnswerMediaSlot(
      key: ValueKey((line, reference?.id)),
      line: line,
      reference: reference,
    );
  }
}

class _AnswerMediaSlot extends StatelessWidget {
  const _AnswerMediaSlot(
      {super.key, required this.line, required this.reference});

  final int line;
  final AnswerMediaReference? reference;

  @override
  Widget build(BuildContext context) {
    final scope =
        context.dependOnInheritedWidgetOfExactType<AnswerMediaScope>();
    final caption = reference?.caption ?? '媒体内容不可用';
    final media = reference == null ? null : scope?.byLine[line];
    return switch (media) {
      ResolvedAnswerPhoto(:final url, :final description) =>
        _AnswerPhoto(url: url, description: description, caption: caption),
      ResolvedAnswerVisualization(:final projection, :final logicalId) =>
        Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            ArtifactBlock(projection: projection, logicalId: logicalId),
            _Caption(caption),
          ],
        ),
      null => _Caption(caption),
    };
  }
}

class _AnswerPhoto extends StatefulWidget {
  const _AnswerPhoto({
    required this.url,
    required this.description,
    required this.caption,
  });

  final String url;
  final String description;
  final String caption;

  @override
  State<_AnswerPhoto> createState() => _AnswerPhotoState();
}

class _AnswerPhotoState extends State<_AnswerPhoto> {
  bool? _enteredDuringStream;

  @override
  Widget build(BuildContext context) {
    final phase = context.dependOnInheritedWidgetOfExactType<AnswerUiPhase>();
    final animateArrival = _enteredDuringStream ??= phase?.streaming == true;
    final spec = context.appThemeSpec;
    final gap = spec.core.spacing;
    final uri = readerWebDestination(widget.url);
    if (uri == null) return _Caption(widget.caption);

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        LayoutBuilder(builder: (context, constraints) {
          final width = constraints.maxWidth;
          final placeholderHeight = (width * .6).clamp(80.0, 300.0).toDouble();
          final maximumHeight = (width * 1.25).clamp(120.0, 440.0).toDouble();
          Widget roundedFrame(Widget child, {bool placeholder = false}) =>
              ClipRRect(
                borderRadius: BorderRadius.circular(spec.core.radius.md),
                child: placeholder
                    ? ColoredBox(color: spec.structuredSurface, child: child)
                    : child,
              );
          final image = Image.network(
            widget.url,
            fit: BoxFit.contain,
            semanticLabel: widget.description,
            cacheWidth: (width * MediaQuery.devicePixelRatioOf(context))
                .ceil()
                .clamp(1, 1600),
            webHtmlElementStrategy: WebHtmlElementStrategy.fallback,
            frameBuilder: (_, child, frame, synchronous) => frame != null ||
                    synchronous
                // Let the decoded image choose its own aspect ratio.
                ? ConstrainedBox(
                    constraints: BoxConstraints(maxHeight: maximumHeight),
                    child: roundedFrame(
                      _LivePhotoEntrance(animate: animateArrival, child: child),
                    ),
                  )
                : roundedFrame(
                    SizedBox(
                      width: width,
                      height: placeholderHeight,
                      child: Center(
                        child: Semantics(
                          label: '正在加载图片',
                          child: const ActionMark(
                            glyph: ActionGlyph.imageSearch,
                            running: true,
                            size: 24,
                          ),
                        ),
                      ),
                    ),
                    placeholder: true,
                  ),
            // The failed image has no remaining footprint to reserve.
            errorBuilder: (_, __, ___) => roundedFrame(
              SizedBox(
                width: width,
                child: Padding(
                  padding: EdgeInsets.symmetric(
                      horizontal: gap.sm, vertical: gap.xs),
                  child: const _Caption('图片暂不可用'),
                ),
              ),
              placeholder: true,
            ),
          );
          return MediaQuery.disableAnimationsOf(context)
              ? image
              : AnimatedSize(
                  duration: spec.core.motion.standard,
                  curve: spec.core.motion.easeInOut,
                  alignment: AlignmentDirectional.topStart,
                  child: image,
                );
        }),
        SizedBox(height: gap.xs),
        _Caption(widget.caption),
        TextButton(
          onPressed: () => openReaderLink(context, uri),
          style: TextButton.styleFrom(
            minimumSize: const Size(44, 44),
            padding: EdgeInsets.zero,
            alignment: AlignmentDirectional.centerStart,
          ),
          child: Text('图片来源 · ${uri.host}',
              style: context.uiType(13, color: spec.secondaryText)),
        ),
      ],
    );
  }
}

class _LivePhotoEntrance extends StatefulWidget {
  const _LivePhotoEntrance({required this.animate, required this.child});

  final bool animate;
  final Widget child;

  @override
  State<_LivePhotoEntrance> createState() => _LivePhotoEntranceState();
}

class _LivePhotoEntranceState extends State<_LivePhotoEntrance>
    with SingleTickerProviderStateMixin {
  late final _opacity = AnimationController(vsync: this, value: 1);
  bool _entered = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final motion = Theme.of(context).extension<AppMotion>()!;
    final duration = context.motionDuration(motion.standard);
    if (!_entered && widget.animate && duration > Duration.zero) {
      _opacity.duration = duration;
      _opacity.forward(from: 0);
    } else if (duration == Duration.zero) {
      _opacity.value = 1;
    }
    _entered = true;
  }

  @override
  void dispose() {
    _opacity.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => FadeTransition(
        opacity: _opacity.drive(CurveTween(
          curve: Theme.of(context).extension<AppMotion>()!.easeInOut,
        )),
        child: widget.child,
      );
}

class _Caption extends StatelessWidget {
  const _Caption(this.text);

  final String text;

  @override
  Widget build(BuildContext context) => Text(text,
      style: context.uiType(13, color: context.appThemeSpec.secondaryText));
}
