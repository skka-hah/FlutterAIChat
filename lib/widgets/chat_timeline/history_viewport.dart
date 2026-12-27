import 'dart:math' as math;

import 'package:flutter/rendering.dart';
import 'package:flutter/widgets.dart';

/// Measured scroll positions for the active children of a variable-height list.
typedef TimelineRowPosition = ({int index, double top, double bottom});

/// The loading indicator occupies slot zero. The other slots are timeline
/// indices plus one. A null target slot requests the bottom of the last row.
typedef HistoryDestination = ({Object request, int? slot});

/// Keep the timeline's normal, forward scroll axis. Resolve navigation and
/// changes above the reader during sliver layout, before a frame can be painted.
class HistoryViewport extends SingleChildRenderObjectWidget {
  const HistoryViewport({
    super.key,
    required this.groupId,
    required this.rowKeys,
    required this.destination,
    required this.followResizes,
    required SliverPadding sliver,
  }) : super(child: sliver);

  /// Only rows in the same conversation can share an anchor.
  final int? groupId;

  /// Unique timeline identities in display order, excluding the loading slot.
  final List<String> rowKeys;

  /// A new request supersedes automatic reading-position maintenance.
  final HistoryDestination? destination;

  /// A live reply has a separate policy for the space below the latest user.
  final bool followResizes;

  @override
  RenderObject createRenderObject(BuildContext context) => _HistoryLayout(this);

  @override
  void updateRenderObject(
      BuildContext context, covariant RenderObject renderObject) {
    (renderObject as _HistoryLayout).update(this);
  }

  /// Only laid-out rows, including the viewport cache.
  static Iterable<TimelineRowPosition> rows(
      RenderSliverList list, double inset) sync* {
    var child = list.firstChild;
    while (child != null) {
      final index = list.indexOf(child) - 1;
      final offset = list.childScrollOffset(child);
      final next = list.childAfter(child);
      if (index >= 0 && offset != null) {
        final top = inset + offset;
        final end = next == null ? null : list.childScrollOffset(next);
        yield (
          index: index,
          top: top,
          bottom: end == null ? double.infinity : inset + end
        );
      }
      child = next;
    }
  }
}

class _HistoryLayout extends RenderProxySliver {
  _HistoryLayout(this._view);

  HistoryViewport _view;
  Object? _handled;
  ({String key, int slot, double top})? _anchor;
  String? _dockedTail;
  double? _lastPixels;

  // Preserve the screen position across layout retries. A sliver may first
  // need to rewind to find a row that shifted towards the beginning.
  double? _anchorScreenY;

  void update(HistoryViewport next) {
    if (next.groupId != _view.groupId) {
      _anchor = null;
      _anchorScreenY = null;
      _dockedTail = null;
    }
    _view = next;
    markNeedsLayout();
  }

  RenderSliverList get _list =>
      (child! as RenderSliverPadding).child! as RenderSliverList;

  @override
  void performLayout() {
    final pixels = constraints.scrollOffset;
    final viewport = constraints.viewportMainAxisExtent;
    final keys = _view.rowKeys;
    final request = _view.destination;
    final navigate = request != null && !identical(request.request, _handled);
    final anchor = _anchor;
    final stationary = _lastPixels == pixels;
    final dock = navigate
        ? request.slot == null
        : stationary &&
            _view.followResizes &&
            _dockedTail != null &&
            _dockedTail == keys.lastOrNull;
    int? slot;
    if (navigate) {
      slot = request.slot;
    } else if (!dock && anchor != null) {
      final index = anchor.slot - 1;
      if (index < keys.length && keys[index] == anchor.key) {
        slot = anchor.slot;
      } else {
        final newIndex = keys.indexOf(anchor.key);
        if (newIndex >= 0 && newIndex == keys.lastIndexOf(anchor.key)) {
          slot = newIndex + 1;
        }
      }
    }

    if (navigate || dock || slot == null) {
      _anchorScreenY = null;
    } else {
      _anchorScreenY ??= anchor!.top - pixels;
    }
    super.performLayout();
    if (geometry!.scrollOffsetCorrection != null) return;
    final list = _list;
    // Ordinary scrolling uses Flutter's normal cache. When a page was prepended
    // or a specific row was requested, measure only until we reach that row.
    final target = dock ? keys.length : slot;
    final locate = navigate ||
        dock ||
        (slot != null && (stationary || slot != anchor?.slot));
    if (locate && target != null) {
      final first = list.firstChild;
      if (first != null && list.indexOf(first) > target && pixels > 0) {
        geometry = SliverGeometry(scrollOffsetCorrection: -pixels);
        return;
      }
      var extent = constraints.remainingCacheExtent;
      while (list.lastChild != null && list.indexOf(list.lastChild!) < target) {
        // A single long answer can consume several viewports. Grow the
        // cache until layout reaches the target, even if it is still
        // measuring the same row after the first expansion.
        final expanded = math.max(extent * 2, extent + viewport);
        if (expanded <= extent || !expanded.isFinite) break;
        extent = expanded;
        child!.layout(constraints.copyWith(remainingCacheExtent: extent),
            parentUsesSize: true);
        geometry = child!.geometry;
        if (geometry!.scrollOffsetCorrection != null) return;
        if (geometry!.cacheExtent < extent - .5) break;
      }
    }
    final header = (child! as RenderSliverPadding).resolvedPadding!.top;
    final rows = HistoryViewport.rows(list, header);
    final max = math.max(0.0, geometry!.scrollExtent - viewport);
    final row = slot == null
        ? null
        : rows.where((r) => r.index + 1 == slot).firstOrNull;
    final desired = dock
        ? max
        : row == null
            ? pixels
            : navigate
                ? row.top - header
                : row.top - _anchorScreenY!;
    if (navigate) _handled = request.request;

    // ScrollOffsetCorrection keeps any drag or ballistic activity intact.
    // Never reapply the same height change on the corrected layout pass.
    final measuredEnd =
        list.lastChild != null && list.indexOf(list.lastChild!) == keys.length;
    final next = desired.clamp(0.0, measuredEnd ? max : double.infinity);
    _anchor = null;
    _anchorScreenY = null;
    _dockedTail = null;
    if ((next - pixels).abs() > .5 && (dock || row != null)) {
      geometry = SliverGeometry(scrollOffsetCorrection: next - pixels);
      return;
    }
    _lastPixels = pixels;
    if (_view.followResizes && (max - pixels).abs() <= .5 && measuredEnd) {
      _dockedTail = keys.lastOrNull;
    }
    for (final row in rows) {
      if (row.bottom <= pixels + header || row.index >= keys.length) continue;
      _anchor = (key: keys[row.index], slot: row.index + 1, top: row.top);
      break;
    }
  }
}
