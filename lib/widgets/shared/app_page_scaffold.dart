import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import '../../theme/app_control_style.dart';
import '../../theme/app_layout.dart';
import '../../theme/app_theme_context.dart';
import 'app_native_glass.dart';
import 'app_toolbar_button.dart';

/// Top spacing presets for secondary and detail pages.
enum AppPageHeaderStyle { root, nested, editor }

/// Unified page shell with a floating translucent veil header, consistent
/// Lucide back navigation, and responsive content column constraints.
class AppPageScaffold extends StatelessWidget {
  const AppPageScaffold({
    super.key,
    required this.title,
    required this.body,
    this.headerStatus,
    this.headerStyle = AppPageHeaderStyle.root,
    this.leading,
    this.trailing,
    this.bodyPadding,
    this.maxContentWidth = AppLayout.pageMaxWidth,
    this.scrollController,
    this.centerTitle = true,
  });

  final String title;
  final Widget body;

  /// Temporary status in the title slot, visible while the body scrolls.
  final Widget? headerStatus;

  final AppPageHeaderStyle headerStyle;
  final Widget? leading;
  final Widget? trailing;
  final EdgeInsetsGeometry? bodyPadding;
  final double maxContentWidth;
  final ScrollController? scrollController;
  final bool centerTitle;

  static const double headerHeight = AppLayout.headerHeight;
  static const double _headerRegionHeight = 88;

  static double contentStartPadding(
    BuildContext context, {
    required AppPageHeaderStyle headerStyle,
  }) {
    final spacing = context.appThemeSpec.core.spacing;
    final topInset = MediaQuery.paddingOf(context).top +
        headerHeight +
        _topGapForStyle(headerStyle);
    switch (headerStyle) {
      case AppPageHeaderStyle.root:
        return topInset + spacing.lg;
      case AppPageHeaderStyle.nested:
      case AppPageHeaderStyle.editor:
        return topInset + spacing.md;
    }
  }

  @override
  Widget build(BuildContext context) {
    final colors = context.appThemeSpec;
    final isDarkTheme = colors.brightness == Brightness.dark;

    return AnnotatedRegion<SystemUiOverlayStyle>(
      value: SystemUiOverlayStyle(
        statusBarColor: Colors.transparent,
        statusBarIconBrightness:
            isDarkTheme ? Brightness.light : Brightness.dark,
        statusBarBrightness: isDarkTheme ? Brightness.dark : Brightness.light,
      ),
      child: Scaffold(
        backgroundColor: colors.chatBackground,
        body: SizedBox.expand(
          child: Stack(
            children: [
              Positioned.fill(
                child: Align(
                  alignment: Alignment.topCenter,
                  child: ConstrainedBox(
                    constraints: BoxConstraints(maxWidth: maxContentWidth),
                    child: Padding(
                      padding: _resolveBodyPadding(context),
                      child: bodyPadding == null
                          ? MediaQuery.removePadding(
                              context: context,
                              removeTop: true,
                              child: body,
                            )
                          : body,
                    ),
                  ),
                ),
              ),
              const _PageTopOverlayVeil(),
              _PageFloatingHeader(
                title: title,
                headerStatus: headerStatus,
                leading: leading,
                trailing: trailing,
                centerTitle: centerTitle,
              ),
            ],
          ),
        ),
      ),
    );
  }

  static double _topGapForStyle(AppPageHeaderStyle headerStyle) {
    switch (headerStyle) {
      case AppPageHeaderStyle.root:
        return 10;
      case AppPageHeaderStyle.nested:
      case AppPageHeaderStyle.editor:
        return 8;
    }
  }

  EdgeInsetsGeometry _resolveBodyPadding(BuildContext context) {
    if (bodyPadding != null) {
      return bodyPadding!;
    }
    final spacing = context.appThemeSpec.core.spacing;
    final topInset = MediaQuery.paddingOf(context).top +
        headerHeight +
        _topGapForStyle(headerStyle);
    return EdgeInsets.fromLTRB(
      spacing.lg,
      topInset,
      spacing.lg,
      spacing.xl,
    );
  }
}

class _PageTopOverlayVeil extends StatelessWidget {
  const _PageTopOverlayVeil();

  @override
  Widget build(BuildContext context) {
    final colors = context.appThemeSpec;
    final topPadding = MediaQuery.paddingOf(context).top;
    final totalHeight = topPadding + AppPageScaffold._headerRegionHeight;
    final headerBottomFraction =
        ((topPadding + AppPageScaffold.headerHeight) / totalHeight)
            .clamp(0.0, 1.0);

    return IgnorePointer(
      child: SizedBox(
        key: const ValueKey('settings-top-overlay-veil'),
        width: double.infinity,
        height: totalHeight,
        child: DecoratedBox(
          decoration: BoxDecoration(
            gradient: LinearGradient(
              begin: Alignment.topCenter,
              end: Alignment.bottomCenter,
              colors: [
                colors.chatBackground.withValues(alpha: 0.96),
                colors.chatBackground.withValues(alpha: 0.99),
                colors.chatBackground.withValues(alpha: 0.96),
                colors.chatBackground.withValues(alpha: 0),
              ],
              stops: [
                0,
                headerBottomFraction * 0.55,
                (topPadding + AppPageScaffold.headerHeight + 6) / totalHeight,
                1,
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _PageFloatingHeader extends StatelessWidget {
  const _PageFloatingHeader({
    required this.title,
    required this.headerStatus,
    required this.leading,
    required this.trailing,
    required this.centerTitle,
  });

  final String title;
  final Widget? headerStatus;
  final Widget? leading;
  final Widget? trailing;
  final bool centerTitle;

  @override
  Widget build(BuildContext context) {
    final spec = context.appThemeSpec;
    final spacing = spec.core.spacing;
    final resolvedLeading = leading ??
        AppToolbarButton(
          tooltip: '返回',
          onPressed: () => Navigator.maybePop(context),
          icon: LucideIcons.arrowLeft,
        );
    final heading = headerStatus ??
        Text(
          title,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: context.uiText(AppTextRole.sectionTitle),
        );

    AppNativeGlass.checkSupport();
    return ValueListenableBuilder<bool>(
      valueListenable: AppNativeGlass.supported,
      builder: (context, nativeGlass, _) => AppFloatingGlassScope(
        enabled: nativeGlass,
        child: SafeArea(
          bottom: false,
          child: Padding(
            padding: EdgeInsets.fromLTRB(
              spacing.lg,
              spacing.xs,
              spacing.lg,
              spacing.xs,
            ),
            child: SizedBox(
              key: const ValueKey('settings-floating-header'),
              height: AppPageScaffold.headerHeight,
              child: Stack(
                clipBehavior: Clip.none,
                alignment: Alignment.center,
                children: [
                  if (centerTitle)
                    Padding(
                      padding: EdgeInsets.symmetric(horizontal: spacing.xl + 28),
                      child: heading,
                    ),
                  Row(
                    children: [
                      _HeaderSlot(
                          alignment: Alignment.centerLeft,
                          child: resolvedLeading),
                      Expanded(
                        child: centerTitle ? const SizedBox.shrink() : heading,
                      ),
                      _HeaderSlot(
                          alignment: Alignment.centerRight, child: trailing),
                    ],
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _HeaderSlot extends StatelessWidget {
  const _HeaderSlot({required this.alignment, this.child});

  final Alignment alignment;
  final Widget? child;

  @override
  Widget build(BuildContext context) {
    return ConstrainedBox(
      constraints: const BoxConstraints(minWidth: 56),
      child: Align(
        alignment: alignment,
        child: child ?? const SizedBox.shrink(),
      ),
    );
  }
}
