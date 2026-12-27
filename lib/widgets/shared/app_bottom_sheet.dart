import 'dart:math' as math;

import 'package:ai_chat/theme/app_control_style.dart';
import 'package:flutter/material.dart';

import '../../theme/app_radius.dart';
import '../../theme/app_spacing.dart';
import '../../theme/app_theme_spec.dart';
import 'app_press_feedback.dart';

/// Shared height presets for modal bottom sheets in the app.
enum AppBottomSheetMode {
  adaptive,
  fixed80,
}

/// Opens a modal bottom sheet with the app's shared shell and interactions.
Future<T?> showAppBottomSheet<T>({
  required BuildContext context,
  required AppBottomSheetMode mode,
  required Widget body,
  String? title,
  String? subtitle,
  EdgeInsetsGeometry? bodyPadding,
  bool useSafeArea = true,
  bool useRootNavigator = false,
}) {
  final motion = AppThemeSpec.of(context).core.motion;
  return showModalBottomSheet<T>(
    context: context,
    isScrollControlled: true,
    useRootNavigator: useRootNavigator,
    isDismissible: true,
    enableDrag: true,
    backgroundColor: Colors.transparent,
    barrierColor: Theme.of(context).colorScheme.scrim.withValues(alpha: .21),
    sheetAnimationStyle: AnimationStyle(
      duration: context.motionDuration(motion.standard),
      reverseDuration: context.motionDuration(motion.quick),
    ),
    builder: (_) => AppBottomSheetScaffold(
      mode: mode,
      title: title,
      subtitle: subtitle,
      bodyPadding: bodyPadding,
      useSafeArea: useSafeArea,
      body: body,
    ),
  );
}

/// Dismisses a sheet from its own header or the default shared header.
class AppSheetCloseButton extends StatelessWidget {
  const AppSheetCloseButton({super.key});

  @override
  Widget build(BuildContext context) {
    final spec = AppThemeSpec.of(context);
    return AppPressFeedback(
      child: IconButton(
        tooltip: '关闭',
        onPressed: () => Navigator.of(context).maybePop(),
        style: IconButton.styleFrom(
          fixedSize: const Size.square(44),
          padding: EdgeInsets.zero,
          tapTargetSize: MaterialTapTargetSize.shrinkWrap,
        ),
        icon: Container(
          width: 30,
          height: 30,
          decoration: BoxDecoration(
            shape: BoxShape.circle,
            color: spec.userBubbleSurface,
          ),
          child: Icon(Icons.close_rounded, size: 18, color: spec.primaryText),
        ),
      ),
    );
  }
}

/// Shared outer shell that keeps the drag handle fixed above the content area.
class AppBottomSheetScaffold extends StatelessWidget {
  const AppBottomSheetScaffold({
    super.key,
    required this.mode,
    required this.body,
    this.title,
    this.subtitle,
    this.bodyPadding,
    this.useSafeArea = true,
  });

  final AppBottomSheetMode mode;
  final Widget body;
  final String? title;
  final String? subtitle;
  final EdgeInsetsGeometry? bodyPadding;
  final bool useSafeArea;

  @override
  Widget build(BuildContext context) {
    final spacing = Theme.of(context).extension<AppSpacing>()!;
    final radius = Theme.of(context).extension<AppRadius>()!;
    final colors = Theme.of(context).extension<AppThemeSpec>()!;
    final screenHeight = MediaQuery.sizeOf(context).height;
    final viewInsets = MediaQuery.viewInsetsOf(context);
    final viewPadding = MediaQuery.viewPaddingOf(context);
    final bottomInset = useSafeArea
        ? math.max(viewInsets.bottom, viewPadding.bottom)
        : viewInsets.bottom;
    final heading = title?.trim() ?? '';
    final detail = subtitle?.trim() ?? '';
    final hasHeader = heading.isNotEmpty || detail.isNotEmpty;
    // Cap the usable part of the sheet, excluding the keyboard.
    final sheetHeight =
        (screenHeight - viewInsets.bottom) * .8 + viewInsets.bottom;
    final available = math.max(sheetHeight - bottomInset, 0.0);
    final content = bodyPadding == null
        ? body
        : Padding(
            padding: bodyPadding!,
            child: body,
          );
    final shell = Container(
      key: const ValueKey('app-bottom-sheet'),
      decoration: BoxDecoration(
        color: colors.paper,
        borderRadius: BorderRadius.vertical(
          top: Radius.circular(radius.lg + spacing.sm),
        ),
        boxShadow: [
          BoxShadow(
            color: colors.core.elevation.shadowColor,
            blurRadius: 24,
            offset: const Offset(0, -4),
          ),
        ],
      ),
      child: Padding(
        padding: EdgeInsets.only(bottom: bottomInset),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            SizedBox(height: spacing.sm),
            Center(
              child: Container(
                key: const ValueKey('app-bottom-sheet-drag-handle'),
                width: spacing.xl + spacing.lg,
                height: spacing.xxs,
                decoration: BoxDecoration(
                  color: colors.semantic.interaction.border,
                  borderRadius: BorderRadius.circular(radius.pill),
                ),
              ),
            ),
            if (hasHeader)
              Padding(
                padding: EdgeInsets.fromLTRB(
                    spacing.xl, spacing.xs, spacing.md, spacing.xs),
                child: Row(
                  children: [
                    Expanded(
                      child: _SheetHeading(
                          heading: heading,
                          detail: detail,
                          available: available),
                    ),
                    SizedBox(width: spacing.sm),
                    const AppSheetCloseButton(),
                  ],
                ),
              )
            else
              SizedBox(height: spacing.md),
            Flexible(
              fit: mode == AppBottomSheetMode.fixed80
                  ? FlexFit.tight
                  : FlexFit.loose,
              child: content,
            ),
          ],
        ),
      ),
    );

    final constrainedShell = ConstrainedBox(
      constraints: BoxConstraints(
        minHeight: mode == AppBottomSheetMode.fixed80 ? sheetHeight : 0,
        maxHeight: sheetHeight,
      ),
      child: shell,
    );

    return Stack(
      children: [
        Positioned.fill(
          child: GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTap: () => Navigator.of(context).maybePop(),
            child: const SizedBox.expand(),
          ),
        ),
        Align(
          alignment: Alignment.bottomCenter,
          child: constrainedShell,
        ),
      ],
    );
  }
}

class _SheetHeading extends StatelessWidget {
  const _SheetHeading({
    required this.heading,
    required this.detail,
    required this.available,
  });

  final String heading;
  final String detail;
  final double available;

  @override
  Widget build(BuildContext context) {
    final spec = AppThemeSpec.of(context);
    final text = Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (heading.isNotEmpty)
          Semantics(
            header: true,
            child: Text(
              heading,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: context.uiType(17, weight: FontWeight.w600),
            ),
          ),
        if (detail.isNotEmpty) ...[
          if (heading.isNotEmpty) SizedBox(height: spec.core.spacing.xxs),
          Text(detail, style: context.uiType(13, color: spec.secondaryText)),
        ],
      ],
    );
    // Keep guidance accessible when the keyboard or large text leaves little
    // room. The common title-only header shares no scroll gestures with the list.
    final scaler = MediaQuery.textScalerOf(context);
    final maxHeight = available * .40;
    if (detail.isEmpty && scaler.scale(17) * 1.4 * 2 <= maxHeight) return text;
    if (available >= 320 && scaler.scale(17) <= 24) return text;
    return ConstrainedBox(
      constraints: BoxConstraints(maxHeight: maxHeight),
      child: SingleChildScrollView(primary: false, child: text),
    );
  }
}
