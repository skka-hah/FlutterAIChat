import 'package:flutter/rendering.dart';

/// A retained row can still be attached after the sliver has moved it out
/// of layout. Flutter's getOffsetToReveal requires a measured scroll offset
/// from every sliver between the target and the viewport.
extension TimelineViewportGeometry on RenderAbstractViewport {
  /// Return null while a row is cached or awaiting layout after a page shift.
  double? measuredLeadingOffset(RenderBox box) {
    if (!box.attached || !box.hasSize) return null;
    RenderObject child = box;
    while (child != this) {
      final parent = child.parent;
      if (parent == null) return null;
      final data = child.parentData;
      if (data is SliverMultiBoxAdaptorParentData && data.keptAlive) return null;
      if (parent is RenderSliver && parent.childScrollOffset(child) == null) {
        return null;
      }
      child = parent;
    }
    final offset = getOffsetToReveal(box, 0).offset;
    return offset.isFinite ? offset : null;
  }
}
