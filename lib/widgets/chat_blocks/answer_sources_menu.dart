import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../services/presentation/turn_sources.dart';
import '../../theme/app_control_style.dart';
import '../../theme/app_theme_context.dart';
import '../shared/app_bottom_sheet.dart';
import '../shared/app_press_feedback.dart';

/// Opens a sheet for the links cited and pages read for a finished answer.
class AnswerSourcesMenu extends StatelessWidget {
  const AnswerSourcesMenu({super.key, required this.sources});

  /// Distinct pages in presentation order. Multiple pages may share a site.
  final List<AnswerSource> sources;

  @override
  Widget build(BuildContext context) {
    if (sources.isEmpty) return const SizedBox.shrink();
    final spec = context.appThemeSpec;
    final screen = MediaQuery.sizeOf(context);
    final chart = spec.semantic.chart;
    final palette = [
      chart.series1,
      chart.series2,
      chart.series3,
      chart.series4,
      chart.series5,
    ];
    final colors = <String, Color>{};
    for (final source in sources) {
      colors.putIfAbsent(
          source.host, () => palette[colors.length % palette.length]);
    }
    // Leave room for copy, read aloud and quote on compact phones.
    final hosts = colors.keys.take(screen.width < 360 ? 2 : 3).toList();
    return AppPressFeedback(
      child: IconButton(
        tooltip: '查看来源（${sources.length} 个）',
        onPressed: () => _showSources(context, colors),
        style: IconButton.styleFrom(
          minimumSize: const Size.square(44),
          tapTargetSize: MaterialTapTargetSize.shrinkWrap,
          shape: const StadiumBorder(),
        ),
        icon: SizedBox(
          width: 24 + (hosts.length - 1) * 16,
          height: 24,
          child: Stack(children: [
            for (var i = 0; i < hosts.length; i++)
              PositionedDirectional(
                start: i * 16,
                child: DecoratedBox(
                  decoration: BoxDecoration(
                    shape: BoxShape.circle,
                    color: spec.chatBackground,
                  ),
                  child: Padding(
                    padding: const EdgeInsets.all(1),
                    child: _SiteIcon(hosts[i], colors[hosts[i]]!, size: 22),
                  ),
                ),
              ),
          ]),
        ),
      ),
    );
  }

  Future<void> _showSources(
      BuildContext context, Map<String, Color> colors) async {
    final gap = context.appThemeSpec.core.spacing;
    final uri = await showAppBottomSheet<Uri>(
      context: context,
      mode: AppBottomSheetMode.adaptive,
      title: '来源（${sources.length}）',
      body: ListView.builder(
        shrinkWrap: true,
        padding: EdgeInsets.only(bottom: gap.lg),
        itemCount: sources.length,
        itemBuilder: (context, index) {
          final source = sources[index];
          return InkWell(
            onTap: () => Navigator.of(context).pop(source.uri),
            child: Padding(
              padding:
                  EdgeInsets.symmetric(horizontal: gap.lg, vertical: gap.md),
              child: _SourceRow(source, colors[source.host]!),
            ),
          );
        },
      ),
    );
    if (uri == null || !context.mounted) return;
    try {
      if (await launchUrl(uri, mode: LaunchMode.platformDefault)) return;
    } on Exception {
      // Both a missing handler and an unavailable launcher need the same feedback.
    }
    if (context.mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('无法打开此来源，请检查浏览器设置。')),
      );
    }
  }
}

class _SourceRow extends StatelessWidget {
  const _SourceRow(this.source, this.tone);
  final AnswerSource source;
  final Color tone;

  @override
  Widget build(BuildContext context) {
    final spec = context.appThemeSpec;
    final gap = spec.core.spacing;
    final hasTitle = source.title != source.host;
    final status = source.retrieved ? (source.cited ? '已读并引用' : '已读取') : '仅引用';
    return Row(children: [
      _SiteIcon(source.host, tone, size: 28),
      SizedBox(width: gap.sm),
      Expanded(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(
                hasTitle
                    ? source.title
                    : '${source.uri.authority}${source.uri.path}',
                softWrap: true,
                style: context.uiType(15, weight: FontWeight.w500)),
            SizedBox(height: gap.xxs),
            Wrap(spacing: gap.sm, children: [
              if (hasTitle) Text(source.host, style: context.captionStyle),
              Text(status, softWrap: true, style: context.captionStyle),
            ]),
          ],
        ),
      ),
      SizedBox(width: gap.xs),
      Icon(Icons.open_in_new_rounded, size: 15, color: spec.secondaryText),
    ]);
  }
}

class _SiteIcon extends StatelessWidget {
  const _SiteIcon(this.host, this.tone, {required this.size});
  final String host;
  final Color tone;
  final double size;

  @override
  Widget build(BuildContext context) {
    final spec = context.appThemeSpec;
    final name = host.replaceFirst(RegExp(r'^www\.'), '');
    final monogram = ColoredBox(
      color: Color.lerp(tone, spec.primaryText, .25)!,
      child: Center(
        child: Text(name.isEmpty ? '?' : name.characters.first.toUpperCase(),
            textScaler: TextScaler.noScaling,
            style: context.uiType(size * .52,
                weight: FontWeight.w700, color: spec.semantic.text.inverse)),
      ),
    );
    final key = NetworkImage('https://$host/favicon.ico');
    return ExcludeSemantics(
      child: ClipOval(
        child: SizedBox.square(
          dimension: size,
          child: !imageCache.containsKey(key)
              ? monogram
              : Image(
                  image: _CachedFavicon(key),
                  fit: BoxFit.contain,
                  errorBuilder: (_, __, ___) => monogram,
                ),
        ),
      ),
    );
  }
}

/// Reuse favicons already loaded by search. Even if the cache is evicted
/// between build and resolution, a generated link must not trigger a request.
class _CachedFavicon extends ImageProvider<NetworkImage> {
  const _CachedFavicon(this.key);
  final NetworkImage key;

  @override
  Future<NetworkImage> obtainKey(ImageConfiguration configuration) =>
      SynchronousFuture(key);

  @override
  ImageStreamCompleter loadImage(
          NetworkImage key, ImageDecoderCallback decode) =>
      throw StateError('Favicon was evicted');
}
