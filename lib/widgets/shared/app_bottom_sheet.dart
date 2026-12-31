import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import '../../theme/app_control_style.dart';
import '../../theme/app_theme_context.dart';
import 'app_icon.dart';
import 'app_native_glass.dart';
import 'app_press_feedback.dart';

/// Shared height presets for modal bottom sheets in the app.
enum AppBottomSheetMode {
  adaptive,
  fixed80,
}

/// Opens a modal bottom sheet with the app's shared shell and interactions.
///
/// Set [enableDrag] to false when a [PopScope] must guard unsaved edits.
/// Drag dismissal pops the route directly, bypassing that guard.
Future<T?> showAppBottomSheet<T>({
  required BuildContext context,
  required AppBottomSheetMode mode,
  required Widget body,
  String? title,
  String? subtitle,
  EdgeInsetsGeometry? bodyPadding,
  bool enableDrag = true,
  bool useSafeArea = true,
  bool useRootNavigator = false,
}) {
  final motion = context.appThemeSpec.core.motion;
  return showModalBottomSheet<T>(
    context: context,
    isScrollControlled: true,
    useRootNavigator: useRootNavigator,
    isDismissible: true,
    enableDrag: enableDrag,
    useSafeArea: useSafeArea,
    sheetAnimationStyle: AnimationStyle(
      duration: context.motionDuration(motion.standard),
      reverseDuration: context.motionDuration(motion.quick),
    ),
    builder: (_) => AppBottomSheetScaffold(
      mode: mode,
      title: title,
      subtitle: subtitle,
      bodyPadding: bodyPadding,
      enableDrag: enableDrag,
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
    final spec = context.appThemeSpec;
    void close() {
      if (!context.mounted || ModalRoute.isCurrentOf(context) != true) {
        return;
      }
      Navigator.of(context).maybePop();
    }

    AppNativeGlass.checkSupport();
    return ValueListenableBuilder<bool>(
      valueListenable: AppNativeGlass.supported,
      builder: (context, nativeGlass, _) {
        if (nativeGlass) {
          return AppNativeGlassButton(
            tooltip: '关闭',
            symbol: 'xmark',
            symbolSize: 15,
            color: spec.primaryText,
            extent: 44,
            onPressed: close,
          );
        }
        return AppPressFeedback(
          shape: const CircleBorder(),
          tintSize: const Size.square(30),
          child: IconButton(
            tooltip: '关闭',
            onPressed: close,
            style: IconButton.styleFrom(
              fixedSize: const Size.square(44),
              padding: EdgeInsets.zero,
              tapTargetSize: MaterialTapTargetSize.shrinkWrap,
            ).copyWith(
                overlayColor: AppPressFeedback.inklessOverlay(spec.primaryText)),
            icon: Container(
              width: 30,
              height: 30,
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                color: spec.userBubbleSurface,
              ),
              child: AppIcon(LucideIcons.x,
                  size: AppIconSize.sm, color: spec.primaryText),
            ),
          ),
        );
      },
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
    this.enableDrag = true,
    this.useSafeArea = true,
  });

  final AppBottomSheetMode mode;
  final Widget body;
  final String? title;
  final String? subtitle;
  final EdgeInsetsGeometry? bodyPadding;

  /// Show the handle only when the enclosing route supports dragging.
  final bool enableDrag;
  final bool useSafeArea;

  @override
  Widget build(BuildContext context) {
    final colors = context.appThemeSpec;
    final spacing = colors.core.spacing;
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
    // Size the modal route to its visible surface. The native barrier handles
    // outside taps, and a drag is measured against the actual sheet height.
    return ConstrainedBox(
      key: const ValueKey('app-bottom-sheet'),
      constraints: BoxConstraints(
        minHeight: mode == AppBottomSheetMode.fixed80 ? sheetHeight : 0,
        maxHeight: sheetHeight,
      ),
      child: Padding(
        padding: EdgeInsets.only(bottom: bottomInset),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            SizedBox(height: spacing.sm),
            if (enableDrag)
              Center(
                child: Container(
                  key: const ValueKey('app-bottom-sheet-drag-handle'),
                  width: spacing.xl + spacing.lg,
                  height: spacing.xxs,
                  decoration: BoxDecoration(
                    color: colors.semantic.interaction.border,
                    borderRadius:
                        BorderRadius.circular(colors.core.radius.pill),
                  ),
                ),
              )
            else
              SizedBox(width: double.infinity, height: spacing.xxs),
            if (hasHeader)
              Padding(
                padding: EdgeInsetsDirectional.fromSTEB(
                    spacing.xl, spacing.xxs, spacing.md, spacing.xs),
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Expanded(
                      child: Container(
                        constraints: const BoxConstraints(minHeight: 44),
                        alignment: AlignmentDirectional.centerStart,
                        child: _SheetHeading(
                            heading: heading,
                            detail: detail,
                            available: available),
                      ),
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
    final spec = context.appThemeSpec;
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
          Text(detail, style: context.uiType(14, color: spec.secondaryText)),
        ],
      ],
    );
    // Keep guidance accessible when the keyboard or large text leaves little
    // room. The common title-only header shares no scroll gestures with the list.
    final scaler = MediaQuery.textScalerOf(context);
    final maxHeight = available * .40;
    if (detail.isEmpty && scaler.scale(17) * 1.4 * 2 <= maxHeight) return text;
    return ConstrainedBox(
      constraints: BoxConstraints(maxHeight: maxHeight),
      child: SingleChildScrollView(primary: false, child: text),
    );
  }
}
