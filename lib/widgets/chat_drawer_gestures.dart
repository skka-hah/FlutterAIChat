import 'dart:ui' show PointerDeviceKind;

import 'package:flutter/gestures.dart' show DragStartBehavior;
import 'package:flutter/material.dart';

/// A swipe on the conversation can reveal history from either hand. Flutter's
/// edge drag still tracks the finger. Nested horizontal scrollables, the
/// composer and decision controls retain their own gestures.
class ChatHistorySwipe extends StatefulWidget {
  const ChatHistorySwipe(
      {super.key, required this.onOpen, required this.child});

  final VoidCallback? onOpen;
  final Widget child;

  @override
  State<ChatHistorySwipe> createState() => _ChatHistorySwipeState();
}

class _ChatHistorySwipeState extends State<ChatHistorySwipe> {
  double _travel = 0;

  void _finish(DragEndDetails details) {
    final velocity = details.primaryVelocity ?? 0;
    final flick = velocity.abs() > 500 && velocity.sign == _travel.sign;
    if (_travel.abs() >= (flick ? 36 : 72)) widget.onOpen?.call();
  }

  @override
  Widget build(BuildContext context) {
    final enabled = widget.onOpen != null;
    return GestureDetector(
      supportedDevices: const {
        PointerDeviceKind.touch,
        PointerDeviceKind.stylus
      },
      dragStartBehavior: DragStartBehavior.down,
      behavior: HitTestBehavior.opaque,
      excludeFromSemantics: true,
      onHorizontalDragStart: enabled ? (_) => _travel = 0 : null,
      onHorizontalDragUpdate:
          enabled ? (details) => _travel += details.delta.dx : null,
      onHorizontalDragEnd: enabled ? _finish : null,
      child: widget.child,
    );
  }
}

/// Scaffold mounts the drawer on the first frame of a drag and removes it
/// after the last closing frame. Its open callback alone misses partial drags.
/// Keep Flutter and platform controls mounted but unpainted for that interval.
class ChatDrawerPresence extends StatefulWidget {
  const ChatDrawerPresence({
    super.key,
    required this.controlsOpacity,
    required this.child,
  });

  final ValueNotifier<double> controlsOpacity;
  final Widget child;

  @override
  State<ChatDrawerPresence> createState() => _ChatDrawerPresenceState();
}

class _ChatDrawerPresenceState extends State<ChatDrawerPresence> {
  @override
  void initState() {
    super.initState();
    widget.controlsOpacity.value = 0;
  }

  @override
  void dispose() {
    widget.controlsOpacity.value = 1;
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => widget.child;
}
