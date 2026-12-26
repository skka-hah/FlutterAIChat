import 'package:flutter/material.dart';

import 'shared/app_toolbar_button.dart';
import 'chat_top_chrome_motion.dart';

/// Chat toolbar action with scroll-linked icon emphasis.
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
  }) : assert(icon != null || label != null);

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

  @override
  Widget build(BuildContext context) {
    final focus = MediaQuery.disableAnimationsOf(context)
        ? 0.0
        : motion?.materialFocusProgress ?? 0.0;
    return ConstrainedBox(
      key: shellKey,
      constraints: BoxConstraints(maxWidth: width ?? double.infinity),
      child: Transform.scale(
        scale: 1 - .035 * focus,
        transformHitTests: false,
        child: AppToolbarButton(
          buttonKey: buttonKey,
          tooltip: tooltip,
          icon: icon,
          label: label,
          secondary: secondary,
          onPressed: onPressed,
          onLongPress: onLongPress,
        ),
      ),
    );
  }
}
