import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import '../../theme/app_control_style.dart';
import '../../theme/app_layout.dart';
import '../../theme/app_theme_context.dart';

/// Shared capability probe and SF Symbol mapping for iOS 26+ native Liquid Glass
/// floating navigation and sheet chrome controls.
class AppNativeGlass {
  const AppNativeGlass._();

  static const _channel = MethodChannel('ai_chat/navigation');
  static const _viewType = 'ai_chat/navigation/button';

  /// Live capability state updated once per app process on iOS 26+.
  static final ValueNotifier<bool> supported = ValueNotifier<bool>(false);
  static Future<bool>? _probe;
  static bool? _debugOverride;

  /// Probes UIKit availability once and caches the result.
  static Future<bool> checkSupport() {
    if (_debugOverride != null) {
      return SynchronousFuture<bool>(_debugOverride!);
    }
    if (kIsWeb || defaultTargetPlatform != TargetPlatform.iOS) {
      return SynchronousFuture<bool>(false);
    }
    return _probe ??= _invokeSupportCheck();
  }

  static Future<bool> _invokeSupportCheck() async {
    try {
      final result = await _channel.invokeMethod<bool>('supportsGlass') == true;
      supported.value = result;
      return result;
    } on MissingPluginException {
      return false;
    } on PlatformException {
      return false;
    }
  }

  @visibleForTesting
  static void debugSetSupportedForTest(bool? value) {
    _debugOverride = value;
    _probe = null;
    supported.value = value ?? false;
  }

  /// Semantic SF Symbol name matching a Lucide glyph on iOS 26+ floating chrome.
  static String? sfSymbolFor(IconData? icon) {
    if (icon == null) return null;
    return _sfSymbols[icon];
  }

  static final Map<IconData, String> _sfSymbols = <IconData, String>{
    LucideIcons.arrowLeft: 'chevron.backward',
    LucideIcons.chevronLeft: 'chevron.backward',
    LucideIcons.x: 'xmark',
    LucideIcons.plus: 'plus',
    LucideIcons.refreshCw: 'arrow.clockwise',
    LucideIcons.copy: 'doc.on.doc',
    LucideIcons.code: 'chevron.left.forwardslash.chevron.right',
    LucideIcons.eye: 'eye',
    LucideIcons.eyeOff: 'eye.slash',
    LucideIcons.ellipsis: 'ellipsis',
    LucideIcons.search: 'magnifyingglass',
    LucideIcons.share2: 'square.and.arrow.up',
    LucideIcons.download: 'arrow.down.to.line',
    LucideIcons.trash2: 'trash',
    LucideIcons.settings: 'gearshape',
    LucideIcons.slidersHorizontal: 'slider.horizontal.3',
    LucideIcons.listTodo: 'checklist',
    LucideIcons.folder: 'folder',
    LucideIcons.arrowDown: 'arrow.down',
    LucideIcons.chevronDown: 'chevron.down',
    LucideIcons.menu: 'line.3.horizontal',
    LucideIcons.squarePen: 'square.and.pencil',
  };
}

/// Marks a floating header region where child [AppToolbarButton]s may upgrade
/// to native iOS 26+ Liquid Glass controls when supported.
class AppFloatingGlassScope extends InheritedWidget {
  const AppFloatingGlassScope({
    super.key,
    required this.enabled,
    required super.child,
  });

  final bool enabled;

  static bool isEnabled(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<AppFloatingGlassScope>()?.enabled ==
      true;

  @override
  bool updateShouldNotify(AppFloatingGlassScope oldWidget) =>
      enabled != oldWidget.enabled;
}

/// Native iOS 26+ Liquid Glass capsule button backed by UIKit's
/// `UIButton.Configuration.glass()`. UIKit owns highlighting, press morphing,
/// accessibility, and Reduce Transparency / Increase Contrast adaptation.
class AppNativeGlassButton extends StatefulWidget {
  const AppNativeGlassButton({
    super.key,
    required this.tooltip,
    this.title,
    this.symbol,
    this.symbolSize = 16,
    this.style,
    this.color,
    this.extent = AppLayout.minTouchTarget,
    this.onPressed,
    this.onLongPress,
  });

  /// Transparent bleed reserved around the native glass control on all four
  /// sides so iOS 26+ Liquid Glass shadows and press-expansion animations never
  /// clip against the rectangular `UiKitView` wrapper.
  static const double glassBleed = 18;

  final String tooltip;
  final String? title;
  final String? symbol;
  final double symbolSize;
  final TextStyle? style;
  final Color? color;
  final double extent;
  final VoidCallback? onPressed;
  final VoidCallback? onLongPress;

  @override
  State<AppNativeGlassButton> createState() => _AppNativeGlassButtonState();
}

class _AppNativeGlassButtonState extends State<AppNativeGlassButton> {
  MethodChannel? _channel;
  Map<String, Object?> _lastProps = const {};

  Map<String, Object?> _buildProps(BuildContext context, TextStyle style) {
    final spec = context.appThemeSpec;
    final foreground = widget.color ?? spec.primaryText;
    return <String, Object?>{
      'title': widget.title,
      'tooltip': widget.tooltip,
      'symbol': widget.symbol,
      'symbolSize': widget.symbol == null ? null : widget.symbolSize,
      'enabled': widget.onPressed != null,
      'longPress': widget.onLongPress != null,
      'dark': spec.brightness == Brightness.dark,
      'fontSize':
          MediaQuery.textScalerOf(context).scale(style.fontSize ?? 12),
      'color': foreground.toARGB32(),
      'bleed': AppNativeGlassButton.glassBleed,
    };
  }

  void _attach(int id) {
    if (!mounted) return;
    _channel = MethodChannel('${AppNativeGlass._viewType}/$id')
      ..setMethodCallHandler((call) async {
        if (!mounted) return;
        if (call.method == 'tap') widget.onPressed?.call();
        if (call.method == 'longPress') widget.onLongPress?.call();
      });
    _channel!.invokeMethod<void>('update', _lastProps);
  }

  @override
  void dispose() {
    _channel?.setMethodCallHandler(null);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final style = widget.style ??
        context.uiText(AppTextRole.micro, weight: FontWeight.w500);
    final props = _buildProps(context, style);
    if (_channel != null && !mapEquals(_lastProps, props)) {
      _channel!.invokeMethod<void>('update', props);
    }
    _lastProps = props;

    final title = widget.title;
    final double width;
    if (title == null) {
      width = widget.extent;
    } else {
      final painter = TextPainter(
        text: TextSpan(text: title, style: style),
        textDirection: Directionality.of(context),
        textScaler: MediaQuery.textScalerOf(context),
        maxLines: 1,
      )..layout();
      width = painter.width.ceilToDouble() + (widget.onPressed == null ? 36 : 56);
      painter.dispose();
    }

    return SizedBox(
      width: width,
      height: widget.extent,
      child: LayoutBuilder(
        builder: (context, constraints) {
          final resolvedWidth = constraints.maxWidth.isFinite
              ? constraints.maxWidth
              : width;
          final resolvedHeight = constraints.maxHeight.isFinite
              ? constraints.maxHeight
              : widget.extent;
          final viewWidth =
              resolvedWidth + AppNativeGlassButton.glassBleed * 2;
          final viewHeight =
              resolvedHeight + AppNativeGlassButton.glassBleed * 2;
          return OverflowBox(
            maxWidth: viewWidth,
            maxHeight: viewHeight,
            child: SizedBox(
              width: viewWidth,
              height: viewHeight,
              child: UiKitView(
                viewType: AppNativeGlass._viewType,
                creationParams: props,
                creationParamsCodec: const StandardMessageCodec(),
                onPlatformViewCreated: _attach,
                gestureRecognizers: const {
                  Factory<EagerGestureRecognizer>(EagerGestureRecognizer.new),
                },
              ),
            ),
          );
        },
      ),
    );
  }
}
