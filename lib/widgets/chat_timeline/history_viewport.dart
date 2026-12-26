import 'package:flutter/rendering.dart';
import 'package:flutter/widgets.dart';

/// Measured scroll positions for the active children of a variable-height list.
typedef TimelineRowPosition = ({int index, double top, double bottom});

/// The loading indicator occupies sliver index zero. Navigation uses timeline
/// indices; no persistent key or render object is allocated per message.
class HistoryViewport {
  /// Identifies the single sliver that owns the timeline rows.
  final sliverKey = GlobalKey(debugLabel: 'history-sliver');

  /// Returns only laid-out rows, including the viewport cache.
  Iterable<TimelineRowPosition> get rows sync* {
    final list = sliverKey.currentContext?.findRenderObject();
    if (list is! RenderSliverList || !list.attached) return;
    final viewport = RenderAbstractViewport.of(list);
    var child = list.firstChild;
    while (child != null) {
      final index = list.indexOf(child) - 1;
      if (index >= 0 && child.hasSize) {
        final top = viewport.getOffsetToReveal(child, 0).offset;
        yield (index: index, top: top, bottom: top + child.size.height);
      }
      child = list.childAfter(child);
    }
  }

  /// Move towards an unbuilt row, then align its measured top below the header.
  /// A jump is only complete once the real child has been laid out.
  bool position(ScrollController controller, int index, double inset) {
    final visible = rows.toList();
    if (visible.isEmpty) return false;
    final position = controller.position;
    final target = visible.where((row) => row.index == index).firstOrNull;
    final double offset;
    if (target != null) {
      offset = target.top - inset;
    } else if (index < visible.first.index) {
      offset = visible.first.top - position.viewportDimension;
    } else {
      offset = visible.last.bottom;
    }
    final next =
        offset.clamp(position.minScrollExtent, position.maxScrollExtent);
    if ((position.pixels - next).abs() > .5) controller.jumpTo(next);
    return target != null;
  }
}
