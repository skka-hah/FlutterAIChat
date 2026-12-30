import 'package:ai_chat/theme/app_control_style.dart';
import 'package:ai_chat/theme/app_theme_context.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

/// Lazy horizontal pages with one navigation policy for swipes and arrow keys.
/// The host owns page content, any zoom gestures and the actions in its frame.
class AppCarousel extends StatefulWidget {
  const AppCarousel({
    super.key,
    required this.itemCount,
    required this.itemBuilder,
    this.initialIndex = 0,
    this.enabled = true,
    this.autofocus = false,
    this.onPageChanged,
    this.frameBuilder,
  })  : assert(itemCount >= 0),
        assert(initialIndex >= 0 &&
            (initialIndex == 0 || initialIndex < itemCount));

  /// Number of pages in this collection.
  final int itemCount;

  /// Contents of a single page. The viewport must have finite dimensions.
  final IndexedWidgetBuilder itemBuilder;

  /// Starting position for this instance. Change the key for a new collection.
  final int initialIndex;

  /// Disable paging while content owns the gesture, such as a zoomed photo.
  final bool enabled;

  /// Request keyboard focus for a standalone viewer.
  final bool autofocus;

  /// Reports the page occupying the center of the viewport.
  final ValueChanged<int>? onPageChanged;

  /// Optional frame for a toolbar or counter sharing the same keyboard scope.
  final Widget Function(BuildContext context, Widget pages)? frameBuilder;

  @override
  State<AppCarousel> createState() => _AppCarouselState();
}

class _AppCarouselState extends State<AppCarousel> {
  late final _pages =
      PageController(initialPage: widget.initialIndex, keepPage: false);

  @override
  void dispose() {
    _pages.dispose();
    super.dispose();
  }

  void _move(int step) {
    if (!widget.enabled ||
        !_pages.hasClients ||
        ModalRoute.isCurrentOf(context) == false) {
      return;
    }
    final page = _pages.page;
    if (page == null) return;
    final delta =
        Directionality.of(context) == TextDirection.rtl ? -step : step;
    // During a transition, an opposite key should return to the page we just
    // left even if the new one has not crossed the viewport center yet.
    final next = delta > 0 ? page.floor() + 1 : page.ceil() - 1;
    if (next < 0 || next >= widget.itemCount) return;
    final motion = context.appThemeSpec.core.motion;
    final duration = context.motionDuration(motion.quick);
    if (duration == Duration.zero) {
      _pages.jumpToPage(next);
    } else {
      _pages.animateToPage(next, duration: duration, curve: motion.easeOut);
    }
  }

  @override
  Widget build(BuildContext context) {
    final pages = PageView.builder(
      controller: _pages,
      itemCount: widget.itemCount,
      itemBuilder: widget.itemBuilder,
      onPageChanged: widget.onPageChanged,
      physics: widget.enabled ? null : const NeverScrollableScrollPhysics(),
    );
    return CallbackShortcuts(
      bindings: {
        const SingleActivator(LogicalKeyboardKey.arrowLeft): () => _move(-1),
        const SingleActivator(LogicalKeyboardKey.arrowRight): () => _move(1),
      },
      child: Focus(
        autofocus: widget.autofocus,
        child: widget.frameBuilder?.call(context, pages) ?? pages,
      ),
    );
  }
}
