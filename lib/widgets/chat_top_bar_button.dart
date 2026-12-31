import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../theme/app_control_style.dart';
import '../theme/app_theme_context.dart';
import 'chat_top_chrome_motion.dart';
import 'shared/app_chat_icons.dart';
import 'shared/app_icon.dart';
import 'shared/app_press_feedback.dart';
import 'shared/app_toolbar_button.dart';

/// One capability check for all floating navigation in this app instance.
/// Standalone Flutter hosts and older systems use the same Flutter fallback.
final chatNavigationGlassProvider = FutureProvider<bool>((ref) async {
  if (kIsWeb || defaultTargetPlatform != TargetPlatform.iOS) return false;
  try {
    const channel = MethodChannel('ai_chat/navigation');
    return await channel.invokeMethod<bool>('supportsGlass') == true;
  } on MissingPluginException {
    return false;
  } on PlatformException {
    return false;
  }
});

/// Chat navigation control with a fixed hit target and scroll-linked elevation.
class ChatTopBarButton extends StatelessWidget {
  const ChatTopBarButton({
    super.key,
    this.shellKey,
    this.buttonKey,
    required this.tooltip,
    required this.onPressed,
    this.onLongPress,
    this.icon,
    this.label,
    this.width,
    this.secondary = false,
    this.motion,
    this.nativeGlass = false,
    this.action,
  }) : assert(icon != null || label != null || action != null);

  final Key? shellKey;
  final Key? buttonKey;
  final String tooltip;
  final VoidCallback? onPressed;
  final VoidCallback? onLongPress;
  final IconData? icon;
  final String? label;
  final double? width;
  final bool secondary;
  final ChatTopChromeMotion? motion;

  /// Enabled only after iOS confirms registration of the UIKit view factory.
  final bool nativeGlass;

  /// Shared production glyph. Lab and debug controls may pass a plain [icon].
  final AppChatIcon? action;

  static const double extent = 44;

  @override
  Widget build(BuildContext context) {
    if (secondary) {
      return AppToolbarButton(
        key: shellKey,
        buttonKey: buttonKey,
        tooltip: tooltip,
        icon: icon,
        secondary: true,
        onPressed: onPressed,
        onLongPress: onLongPress,
      );
    }
    final colors = context.appThemeSpec;
    final gap = colors.core.spacing;
    final reduced = MediaQuery.disableAnimationsOf(context);
    final focus = reduced ? 0.0 : motion?.shadowTightenProgress ?? 0.0;
    final style = context.uiType(12, weight: FontWeight.w500);
    final title = label;
    final showChevron = title != null && onPressed != null;
    final radius = BorderRadius.circular(colors.core.radius.pill);
    return ConstrainedBox(
      key: shellKey,
      constraints: BoxConstraints(
        minHeight: extent,
        maxHeight: extent,
        minWidth: extent,
        maxWidth: title == null ? extent : width ?? double.infinity,
      ),
      child: nativeGlass
          ? _NativeButton(
              key: buttonKey,
              style: style,
              properties: {
                'title': title,
                'tooltip': tooltip,
                'symbol': action?.sfSymbol,
                'symbolSize': action?.sfSize,
                'enabled': onPressed != null,
                'longPress': onLongPress != null,
                'dark': colors.brightness == Brightness.dark,
                'fontSize':
                    MediaQuery.textScalerOf(context).scale(style.fontSize!),
                'color': colors.primaryText.toARGB32(),
              },
              onPressed: onPressed,
              onLongPress: onLongPress,
            )
          : Tooltip(
              message: tooltip,
              triggerMode:
                  onLongPress == null ? null : TooltipTriggerMode.manual,
              child: AppPressFeedback(
                enabled: onPressed != null || onLongPress != null,
                pressedScale: .955,
                shape: RoundedRectangleBorder(borderRadius: radius),
                child: DecoratedBox(
                  decoration: BoxDecoration(
                    borderRadius: radius,
                    boxShadow: [
                      BoxShadow(
                        color: colors.core.elevation.shadowColor
                            .withValues(alpha: .085),
                        offset: Offset(0, 3 - focus),
                        blurRadius: 14 - 5 * focus,
                      )
                    ],
                  ),
                  child: Material(
                    color: colors.paper.withValues(alpha: .97),
                    shape: RoundedRectangleBorder(
                      borderRadius: radius,
                      side: BorderSide(
                          color: colors.divider.withValues(alpha: .72),
                          width: .7),
                    ),
                    child: InkWell(
                      key: buttonKey,
                      borderRadius: radius,
                      highlightColor: Colors.transparent,
                      onTap: onPressed,
                      onLongPress: onLongPress,
                      child: title == null
                          ? AppIcon(action?.icon ?? icon!,
                              size: action?.size ?? AppIconSize.md,
                              optical: action?.optical,
                              color: colors.primaryText)
                          : Padding(
                              padding: EdgeInsets.symmetric(horizontal: gap.md),
                              child: Row(
                                  mainAxisSize: MainAxisSize.min,
                                  children: [
                                    Flexible(
                                        child: Text(title,
                                            overflow: TextOverflow.ellipsis,
                                            maxLines: 1,
                                            style: style)),
                                    if (showChevron) ...[
                                      SizedBox(width: gap.xs),
                                      AppIcon(AppChatIcon.model.icon,
                                          size: AppChatIcon.model.size,
                                          optical: AppChatIcon.model.optical,
                                          color: colors.secondaryText),
                                    ],
                                  ]),
                            ),
                    ),
                  ),
                ),
              ),
            ),
    );
  }
}

/// Keep the same platform view alive while the title, palette or action changes.
class _NativeButton extends StatefulWidget {
  const _NativeButton({
    super.key,
    required this.style,
    required this.properties,
    required this.onPressed,
    required this.onLongPress,
  });

  final Map<String, Object?> properties;
  final TextStyle style;
  final VoidCallback? onPressed;
  final VoidCallback? onLongPress;

  @override
  State<_NativeButton> createState() => _NativeButtonState();
}

class _NativeButtonState extends State<_NativeButton> {
  static const _viewType = 'ai_chat/navigation/button';
  MethodChannel? _channel;

  void _attach(int id) {
    if (!mounted) return;
    _channel = MethodChannel('$_viewType/$id')
      ..setMethodCallHandler((call) async {
        if (!mounted) return;
        if (call.method == 'tap') widget.onPressed?.call();
        if (call.method == 'longPress') widget.onLongPress?.call();
      });
    // An asynchronous model load may have resolved during view creation.
    _channel!.invokeMethod<void>('update', widget.properties);
  }

  @override
  void didUpdateWidget(_NativeButton oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!mapEquals(oldWidget.properties, widget.properties)) {
      _channel?.invokeMethod<void>('update', widget.properties);
    }
  }

  @override
  void dispose() {
    _channel?.setMethodCallHandler(null);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final title = widget.properties['title'] as String?;
    final double width;
    if (title == null) {
      width = ChatTopBarButton.extent;
    } else {
      final text = TextPainter(
        text: TextSpan(text: title, style: widget.style),
        textDirection: Directionality.of(context),
        textScaler: MediaQuery.textScalerOf(context),
        maxLines: 1,
      )..layout();
      width = text.width.ceilToDouble() + (widget.onPressed == null ? 36 : 56);
      text.dispose();
    }
    return SizedBox(
      width: width,
      child: UiKitView(
        viewType: _viewType,
        creationParams: widget.properties,
        creationParamsCodec: const StandardMessageCodec(),
        onPlatformViewCreated: _attach,
        gestureRecognizers: const {
          Factory<EagerGestureRecognizer>(EagerGestureRecognizer.new)
        },
      ),
    );
  }
}
