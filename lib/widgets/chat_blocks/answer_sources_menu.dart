import 'package:flutter/material.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../services/presentation/turn_sources.dart';
import '../../theme/app_control_style.dart';
import '../../theme/app_theme_context.dart';
import '../shared/app_bottom_sheet.dart';
import '../shared/app_press_feedback.dart';
import '../shared/site_icon.dart';

typedef _Site = ({Color tone, Uri? iconUri});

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
    final sites = <String, _Site>{};
    for (final source in sources) {
      final site = sites[source.host];
      sites[source.host] = (
        tone: site?.tone ?? palette[sites.length % palette.length],
        iconUri: site?.iconUri ?? source.iconUri,
      );
    }
    // Leave room for copy, read aloud and quote on compact phones.
    final hosts = sites.keys.take(screen.width < 360 ? 2 : 3).toList();
    return AppPressFeedback(
      child: IconButton(
        tooltip: '查看来源（${sources.length} 个）',
        onPressed: () => _showSources(context, sites),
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
                    child: SiteIcon(
                        host: hosts[i],
                        tone: sites[hosts[i]]!.tone,
                        iconUri: sites[hosts[i]]!.iconUri,
                        size: 22),
                  ),
                ),
              ),
          ]),
        ),
      ),
    );
  }

  Future<void> _showSources(
      BuildContext context, Map<String, _Site> sites) async {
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
              child: _SourceRow(source, sites[source.host]!),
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
  const _SourceRow(this.source, this.site);
  final AnswerSource source;
  final _Site site;

  @override
  Widget build(BuildContext context) {
    final spec = context.appThemeSpec;
    final gap = spec.core.spacing;
    final hasTitle = source.title != source.host;
    final status = source.retrieved ? (source.cited ? '已读并引用' : '已读取') : '仅引用';
    return Row(children: [
      SiteIcon(
          host: source.host, tone: site.tone, iconUri: site.iconUri, size: 28),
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
