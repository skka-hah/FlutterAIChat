import 'package:flutter/material.dart';

import 'app_control_style.dart';
import 'app_layout.dart';
import 'app_theme_spec.dart';
import 'app_typography.dart';

/// Material defaults for every route, including menus hosted in overlays.
class AppComponentTheme {
  static ThemeData apply(ThemeData base, AppThemeSpec spec) {
    final c = spec.semantic;
    final r = spec.core.radius;
    final gap = spec.core.spacing;
    final ink = spec.actionInk;
    final accent = c.interaction.focus;
    final disabled = spec.primaryText.withValues(alpha: .38);
    final quiet = spec.structuredSurface;
    final scrim = base.colorScheme.scrim.withValues(alpha: .21);
    final outline = BorderSide(color: c.interaction.border);
    final control =
        RoundedRectangleBorder(borderRadius: BorderRadius.circular(r.md));
    final panel =
        RoundedRectangleBorder(borderRadius: BorderRadius.circular(r.lg));
    final floating =
        panel.copyWith(side: BorderSide(color: spec.divider, width: 0));
    TextStyle roleText(AppTextRole role,
            {Color? color, FontWeight? weight}) =>
        AppTypography.uiStyle(
          color: color ?? spec.primaryText,
          fontSize: role.fontSize,
          fontWeight: weight ?? role.defaultWeight,
          height: role.height,
        );
    final type = base.textTheme.copyWith(
      titleLarge: roleText(AppTextRole.pageTitle),
      titleMedium: roleText(AppTextRole.sectionTitle),
      titleSmall: roleText(AppTextRole.body, weight: FontWeight.w600),
      bodyLarge: roleText(AppTextRole.rowTitle, weight: FontWeight.w400),
      bodyMedium: roleText(AppTextRole.body),
      bodySmall: roleText(AppTextRole.caption, color: c.text.tertiary),
      labelLarge: roleText(AppTextRole.body, weight: FontWeight.w500),
      labelMedium: roleText(AppTextRole.micro),
    );
    WidgetStateProperty<Color> whenEnabled(Color normal, Color inactive) =>
        WidgetStateProperty.resolveWith((states) =>
            states.contains(WidgetState.disabled) ? inactive : normal);
    ButtonStyle button({bool primary = false, bool bordered = false}) {
      final foreground = primary ? c.text.inverse : ink;
      return ButtonStyle(
        // Material swaps a solid fill immediately but tweens its label. Keep
        // them on the same frame. Ink overlays still handle press feedback.
        animationDuration: primary ? Duration.zero : spec.core.motion.quick,
        minimumSize: const WidgetStatePropertyAll(Size(44, 44)),
        padding: WidgetStatePropertyAll(EdgeInsets.symmetric(
            horizontal: primary || bordered ? gap.lg : gap.sm,
            vertical: gap.xs)),
        textStyle: WidgetStatePropertyAll(type.labelLarge),
        shape: WidgetStatePropertyAll(control),
        elevation: const WidgetStatePropertyAll(0),
        foregroundColor: whenEnabled(foreground, disabled),
        backgroundColor: primary ? whenEnabled(ink, quiet) : null,
        side: WidgetStateProperty.resolveWith((states) {
          if (states.contains(WidgetState.focused)) {
            return BorderSide(color: accent, width: spec.core.stroke.strong);
          }
          if (!bordered) return BorderSide.none;
          return states.contains(WidgetState.disabled)
              ? BorderSide(color: spec.divider)
              : outline;
        }),
        overlayColor: WidgetStateProperty.resolveWith((states) {
          if (states.contains(WidgetState.pressed)) {
            return foreground.withValues(alpha: .12);
          }
          if (states.contains(WidgetState.hovered) ||
              states.contains(WidgetState.focused)) {
            return foreground.withValues(alpha: .065);
          }
          return null;
        }),
      );
    }

    OutlineInputBorder field(Color color, {bool focus = false}) =>
        OutlineInputBorder(
            borderRadius: BorderRadius.circular(r.md),
            borderSide: BorderSide(
                color: color,
                width:
                    focus ? spec.core.stroke.strong : spec.core.stroke.thin));
    final sliderColor = c.chart.series1;
    final selected = WidgetStateProperty.resolveWith<Color?>((states) {
      if (states.contains(WidgetState.disabled)) return null;
      return states.contains(WidgetState.selected) ? ink : null;
    });
    return base.copyWith(
      textTheme: type,
      pageTransitionsTheme: const PageTransitionsTheme(builders: {
        TargetPlatform.android: _PaperTransition(),
        TargetPlatform.iOS: CupertinoPageTransitionsBuilder(),
        TargetPlatform.macOS: CupertinoPageTransitionsBuilder(),
        TargetPlatform.windows: _PaperTransition(),
        TargetPlatform.linux: _PaperTransition(),
      }),
      disabledColor: disabled,
      filledButtonTheme: FilledButtonThemeData(style: button(primary: true)),
      elevatedButtonTheme:
          ElevatedButtonThemeData(style: button(primary: true)),
      outlinedButtonTheme:
          OutlinedButtonThemeData(style: button(bordered: true)),
      textButtonTheme: TextButtonThemeData(style: button()),
      inputDecorationTheme: InputDecorationThemeData(
          filled: true,
          fillColor: spec.paper,
          contentPadding:
              EdgeInsets.symmetric(horizontal: gap.md, vertical: gap.md),
          hintStyle: roleText(AppTextRole.body, color: c.text.tertiary),
          labelStyle: roleText(AppTextRole.body, color: c.text.secondary),
          floatingLabelStyle: roleText(AppTextRole.body, color: accent),
          errorStyle: roleText(AppTextRole.micro,
              color: c.state.error, weight: FontWeight.w400),
          border: field(c.interaction.border),
          enabledBorder: field(c.interaction.border),
          disabledBorder: field(spec.divider),
          focusedBorder: field(accent, focus: true),
          errorBorder: field(c.state.error),
          focusedErrorBorder: field(c.state.error, focus: true)),
      cardTheme: CardThemeData(
          color: spec.paper,
          elevation: 0,
          margin: EdgeInsets.zero,
          shape: panel),
      listTileTheme: ListTileThemeData(
          shape: control,
          iconColor: spec.secondaryText,
          selectedColor: ink,
          selectedTileColor: quiet,
          titleTextStyle: type.bodyLarge,
          subtitleTextStyle: type.bodySmall,
          contentPadding: EdgeInsets.symmetric(horizontal: gap.lg),
          horizontalTitleGap: gap.md,
          minLeadingWidth: gap.xl),
      dialogTheme: DialogThemeData(
          backgroundColor: spec.paper,
          barrierColor: scrim,
          constraints: const BoxConstraints(
              minWidth: 280, maxWidth: AppLayout.dialogMaxWidth),
          insetPadding: EdgeInsets.all(gap.xl),
          shape: panel,
          elevation: 0,
          titleTextStyle: roleText(AppTextRole.sheetTitle),
          contentTextStyle:
              roleText(AppTextRole.body, color: spec.secondaryText)),
      popupMenuTheme: PopupMenuThemeData(
          color: spec.paper,
          surfaceTintColor: Colors.transparent,
          position: PopupMenuPosition.under,
          shape: floating,
          elevation: 3,
          shadowColor: spec.core.elevation.shadowColor,
          textStyle: type.bodyMedium),
      menuTheme: MenuThemeData(
          style: MenuStyle(
              elevation: const WidgetStatePropertyAll(3),
              shadowColor:
                  WidgetStatePropertyAll(spec.core.elevation.shadowColor),
              backgroundColor: WidgetStatePropertyAll(spec.paper),
              shape: WidgetStatePropertyAll(floating))),
      bottomSheetTheme: BottomSheetThemeData(
          backgroundColor: spec.paper,
          modalBarrierColor: scrim,
          modalElevation: 0,
          clipBehavior: Clip.antiAlias,
          shape: RoundedRectangleBorder(
              borderRadius:
                  BorderRadius.vertical(top: Radius.circular(r.lg + gap.xxs)))),
      snackBarTheme: SnackBarThemeData(
          backgroundColor: spec.primaryText,
          contentTextStyle: roleText(AppTextRole.body, color: c.text.inverse),
          actionTextColor: c.text.inverse,
          closeIconColor: c.text.inverse,
          insetPadding: EdgeInsets.fromLTRB(gap.lg, gap.xxs, gap.lg, gap.lg),
          shape: control,
          behavior: SnackBarBehavior.floating,
          elevation: 0),
      tooltipTheme: TooltipThemeData(
          decoration: BoxDecoration(
              color: spec.primaryText,
              borderRadius: BorderRadius.circular(r.sm)),
          constraints: const BoxConstraints(maxWidth: 320),
          padding: EdgeInsets.symmetric(horizontal: gap.md, vertical: gap.xs),
          textStyle: roleText(AppTextRole.caption, color: c.text.inverse),
          waitDuration: spec.core.motion.emphasized,
          preferBelow: false),
      switchTheme: SwitchThemeData(
          trackColor: selected,
          thumbColor: whenEnabled(spec.paper, quiet),
          trackOutlineColor: WidgetStateProperty.resolveWith((states) =>
              states.contains(WidgetState.selected)
                  ? null
                  : c.interaction.border)),
      checkboxTheme: CheckboxThemeData(
          fillColor: selected,
          shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(gap.xxs))),
      radioTheme: RadioThemeData(fillColor: selected),
      progressIndicatorTheme: ProgressIndicatorThemeData(
          color: sliderColor,
          linearTrackColor: quiet,
          borderRadius: BorderRadius.circular(r.pill)),
      sliderTheme: SliderThemeData(
          trackHeight: gap.xxs,
          activeTrackColor: sliderColor,
          inactiveTrackColor: sliderColor.withValues(alpha: .15),
          thumbColor: sliderColor,
          activeTickMarkColor: spec.paper,
          inactiveTickMarkColor: sliderColor.withValues(alpha: .4),
          overlayColor: sliderColor.withValues(alpha: .08),
          thumbShape: _Thumb(spec.paper, gap.xs)),
    );
  }
}

/// Keep navigation directional without zooming the reading surface.
class _PaperTransition extends PageTransitionsBuilder {
  const _PaperTransition();
  @override
  Widget buildTransitions<T>(
      PageRoute<T> route,
      BuildContext context,
      Animation<double> animation,
      Animation<double> secondaryAnimation,
      Widget child) {
    if (MediaQuery.disableAnimationsOf(context) || route.isFirst) return child;
    final spec = Theme.of(context).extension<AppThemeSpec>()!;
    final motion = spec.core.motion;
    // Cover the previous text before revealing the next page. The same
    // intervals run backwards on pop, including interrupted transitions.
    const handoff = .32;
    final progress = animation.drive(CurveTween(
      curve: Interval(route.opaque ? handoff : 0, 1, curve: motion.easeOut),
    ));
    final content = FadeTransition(
      opacity: progress,
      child: SlideTransition(
        textDirection: Directionality.of(context),
        position: Tween(begin: const Offset(.035, 0), end: Offset.zero)
            .animate(progress),
        child: child,
      ),
    );
    if (!route.opaque) return content;
    return FadeTransition(
      opacity: animation.drive(CurveTween(
        curve: Interval(0, handoff, curve: motion.easeIn),
      )),
      child: ColoredBox(color: spec.chatBackground, child: content),
    );
  }
}

/// Two flat concentric discs keep the focus visible on either track color.
class _Thumb extends RoundSliderThumbShape {
  const _Thumb(this.paper, double radius)
      : super(enabledThumbRadius: radius, elevation: 0, pressedElevation: 0);
  final Color paper;
  @override
  void paint(
    PaintingContext context,
    Offset center, {
    required Animation<double> activationAnimation,
    required Animation<double> enableAnimation,
    required bool isDiscrete,
    required TextPainter labelPainter,
    required RenderBox parentBox,
    required SliderThemeData sliderTheme,
    required TextDirection textDirection,
    required double value,
    required double textScaleFactor,
    required Size sizeWithOverflow,
  }) {
    final r = enabledThumbRadius * (1 + activationAnimation.value * .14);
    final brush = Paint()
      ..color = Color.lerp(
          sliderTheme.disabledThumbColor ?? sliderTheme.inactiveTrackColor,
          sliderTheme.thumbColor,
          enableAnimation.value)!;
    context.canvas.drawCircle(center, r, brush);
    context.canvas.drawCircle(center, r * .82, brush..color = paper);
  }
}
