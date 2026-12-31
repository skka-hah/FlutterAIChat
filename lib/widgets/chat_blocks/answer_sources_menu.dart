import 'package:flutter/material.dart';

import '../../services/presentation/turn_sources.dart';
import '../../theme/app_control_style.dart';
import '../../theme/app_theme_context.dart';
import '../markdown/reader_link.dart';
import '../shared/app_bottom_sheet.dart';
import '../shared/app_press_feedback.dart';
import '../shared/site_icon.dart';
import 'web_source_tile.dart';

typedef _Site = ({Color tone, Uri? iconUri});

/// Opens a sheet for the links cited and pages read for a finished answer.
class AnswerSourcesMenu extends StatefulWidget {
  const AnswerSourcesMenu({super.key, required this.sources});

  /// Distinct pages in presentation order. Multiple pages may share a site.
  final List<AnswerSource> sources;

  @override
  State<AnswerSourcesMenu> createState() => _AnswerSourcesMenuState();
}

class _AnswerSourcesMenuState extends State<AnswerSourcesMenu> {
  final _trigger = FocusNode();

  @override
  void dispose() {
    _trigger.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final sources = widget.sources;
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
      shape: const StadiumBorder(),
      child: IconButton(
        focusNode: _trigger,
        tooltip: '查看来源（${sources.length} 个）',
        onPressed: () => _showSources(context, sources, sites),
        style: IconButton.styleFrom(
          minimumSize: const Size.square(44),
          tapTargetSize: MaterialTapTargetSize.shrinkWrap,
          shape: const StadiumBorder(),
        ).copyWith(
            overlayColor: AppPressFeedback.inklessOverlay(spec.primaryText)),
        icon: Row(mainAxisSize: MainAxisSize.min, children: [
          SizedBox(
            width: 22 + (hosts.length - 1) * 17,
            height: 22,
            child: Stack(children: [
              for (var i = 0; i < hosts.length; i++)
                PositionedDirectional(
                  start: i * 17,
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
                          size: 20),
                    ),
                  ),
                ),
            ]),
          ),
          SizedBox(width: spec.core.spacing.xxs),
          ExcludeSemantics(
            child: Text('${sources.length}', style: context.captionStyle),
          ),
        ]),
      ),
    );
  }

  Future<void> _showSources(BuildContext context, List<AnswerSource> sources,
      Map<String, _Site> sites) async {
    final gap = context.appThemeSpec.core.spacing;
    final title = '来源（${sources.length}）';
    final wide = MediaQuery.sizeOf(context).width >= 1040;
    final restoreFocus = wide || _trigger.hasFocus;
    final list = ListView.separated(
      shrinkWrap: true,
      padding: EdgeInsets.fromLTRB(gap.lg, gap.xxs, gap.lg, gap.lg),
      itemCount: sources.length,
      separatorBuilder: (_, __) => SizedBox(height: gap.xs),
      itemBuilder: (context, index) {
        final source = sources[index];
        return _SourceRow(source, sites[source.host]!);
      },
    );
    final uri = await (wide
        ? _showSidePanel(context, title: title, list: list)
        : showAppBottomSheet<Uri>(
            context: context,
            mode: AppBottomSheetMode.adaptive,
            title: title,
            body: list,
          ));
    if (!context.mounted) return;
    if (restoreFocus) _trigger.requestFocus();
    if (uri != null) await openReaderLink(context, uri);
  }
}

// Overlay the trailing edge without changing line breaks or scroll offsets.
Future<Uri?> _showSidePanel(
  BuildContext context, {
  required String title,
  required Widget list,
}) {
  final spec = context.appThemeSpec;
  final gap = spec.core.spacing;
  final motion = spec.core.motion;
  return showGeneralDialog<Uri>(
    context: context,
    useRootNavigator: false,
    barrierDismissible: true,
    barrierLabel: MaterialLocalizations.of(context).modalBarrierDismissLabel,
    barrierColor: Theme.of(context).colorScheme.scrim.withValues(alpha: .10),
    transitionDuration: context.motionDuration(motion.standard),
    transitionBuilder: (_, animation, __, child) {
      final progress = animation.drive(CurveTween(curve: motion.easeOut));
      return FadeTransition(
        opacity: progress,
        child: SlideTransition(
          position: Tween(begin: const Offset(.06, 0), end: Offset.zero)
              .animate(progress),
          child: child,
        ),
      );
    },
    pageBuilder: (context, _, __) => SafeArea(
      minimum: EdgeInsets.all(gap.lg),
      child: Align(
        alignment: Alignment.centerRight,
        child: SizedBox(
          width: 376,
          height: double.infinity,
          child: Material(
            key: const ValueKey('answer-sources-side-panel'),
            elevation: 6,
            shadowColor: spec.core.elevation.shadowColor,
            color: spec.paper,
            borderRadius: BorderRadius.circular(spec.core.radius.lg),
            clipBehavior: Clip.antiAlias,
            child: Column(children: [
              Padding(
                padding: EdgeInsets.fromLTRB(gap.xl, gap.md, gap.md, gap.xs),
                child: Row(children: [
                  Expanded(
                      child: Semantics(
                          header: true,
                          child: Text(title, style: context.sectionTitle))),
                  const AppSheetCloseButton(),
                ]),
              ),
              Expanded(child: list),
            ]),
          ),
        ),
      ),
    ),
  );
}

class _SourceRow extends StatelessWidget {
  const _SourceRow(this.source, this.site);
  final AnswerSource source;
  final _Site site;

  @override
  Widget build(BuildContext context) {
    final spec = context.appThemeSpec;
    final reuse = source.reusedAt?.toLocal();
    final status = source.retrieved
        ? (source.cited ? '已读并引用' : '已读取')
        : reuse == null
            ? '仅引用'
            : '${source.cited ? '复用' : '历史摘录'} · '
                '${reuse.year}年${reuse.month}月${reuse.day}日读取';
    return WebSourceTile(
      destination: source.uri,
      title: source.title,
      tone: site.tone,
      iconUri: source.iconUri ?? site.iconUri,
      status: Text(status,
          style: context.uiType(12,
              color: source.cited && (source.retrieved || reuse != null)
                  ? spec.workflowSuccess
                  : spec.secondaryText)),
      onOpen: (uri) => Navigator.of(context).pop(uri),
    );
  }
}
