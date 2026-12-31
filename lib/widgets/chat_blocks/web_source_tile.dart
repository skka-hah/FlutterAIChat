import 'package:flutter/material.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import '../../theme/app_control_style.dart';
import '../../theme/app_theme_context.dart';
import '../shared/app_press_feedback.dart';
import '../shared/site_icon.dart';

/// Shared visual hierarchy for a cited page and a candidate in search results.
/// Only the answer supplies citation status. Search snippets remain secondary.
class WebSourceTile extends StatelessWidget {
  const WebSourceTile({
    super.key,
    required this.destination,
    required this.title,
    required this.onOpen,
    this.iconUri,
    this.tone,
    this.status,
    this.snippet,
  });

  /// Validated destination. A result without a web address stays readable.
  final Uri? destination;
  final String title;
  final ValueChanged<Uri> onOpen;
  final Uri? iconUri;
  final Color? tone;
  final Widget? status;
  final String? snippet;

  @override
  Widget build(BuildContext context) {
    final spec = context.appThemeSpec;
    final gap = spec.core.spacing;
    final radius = BorderRadius.circular(spec.core.radius.lg);
    final uri = destination;
    final host = uri?.host ?? '';
    final hasTitle = title.isNotEmpty && title != host;
    final heading = hasTitle
        ? title
        : uri == null
            ? '未知来源'
            : '${uri.authority}${uri.path}';
    return Semantics(
      link: uri != null,
      child: AppPressFeedback(
        enabled: uri != null,
        pressedScale: 1,
        shape: RoundedRectangleBorder(borderRadius: radius),
        child: Material(
          color: Color.lerp(spec.userBubbleSurface, spec.paper, .30)!,
          borderRadius: radius,
          child: InkWell(
            borderRadius: radius,
            highlightColor: Colors.transparent,
            onTap: uri == null ? null : () => onOpen(uri),
            child: Padding(
              padding: EdgeInsets.all(gap.md),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(children: [
                    DecoratedBox(
                      decoration: BoxDecoration(
                          color: spec.paper, shape: BoxShape.circle),
                      child: Padding(
                        padding: EdgeInsets.all(gap.xxs),
                        child: SiteIcon(
                            host: host, tone: tone, iconUri: iconUri, size: 24),
                      ),
                    ),
                    SizedBox(width: gap.sm),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(heading,
                              maxLines: 2,
                              overflow: TextOverflow.ellipsis,
                              style:
                                  context.uiType(15, weight: FontWeight.w600)),
                          if ((hasTitle && uri != null) || status != null) ...[
                            SizedBox(height: gap.xxs),
                            Wrap(
                                spacing: gap.xs,
                                runSpacing: gap.xxs,
                                children: [
                                  if (hasTitle && uri != null)
                                    Text(host,
                                        maxLines: 1,
                                        overflow: TextOverflow.ellipsis,
                                        style: context.captionStyle),
                                  if (status != null) status!,
                                ]),
                          ],
                        ],
                      ),
                    ),
                    if (uri != null) ...[
                      SizedBox(width: gap.xs),
                      Icon(LucideIcons.arrowUpRight,
                          size: 17, color: spec.secondaryText),
                    ],
                  ]),
                  if (snippet != null && snippet!.isNotEmpty) ...[
                    SizedBox(height: gap.xs),
                    Text(snippet!,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: context.uiType(14, color: spec.secondaryText)),
                  ],
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}
