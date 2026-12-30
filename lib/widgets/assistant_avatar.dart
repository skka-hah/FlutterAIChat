import 'dart:math' as math;

import 'package:flutter/cupertino.dart' show CupertinoIcons;
import 'package:flutter/material.dart';

import '../theme/app_control_style.dart';
import '../theme/app_theme_context.dart';

/// The same personal assistant character appears in chat and its settings.
class AssistantAvatar extends StatelessWidget {
  const AssistantAvatar({super.key, required this.size});

  static const assetPath = 'assets/images/assistant/avatar.webp';
  static const greetingAssetPath = 'assets/images/assistant/greeting.webp';

  /// Width and height of the avatar's layout box.
  final double size;

  @override
  Widget build(BuildContext context) => SizedBox.square(
        dimension: size,
        child: Image.asset(
          assetPath,
          fit: BoxFit.contain,
          excludeFromSemantics: true,
          errorBuilder: (_, __, ___) => Icon(CupertinoIcons.person_crop_circle,
              size: size * .58, color: context.appThemeSpec.secondaryText),
        ),
      );
}

enum _AvatarReaction { greeting, wiggle, hop }

/// Gives the assistant a short reaction to a direct tap.
class AssistantAvatarButton extends StatefulWidget {
  const AssistantAvatarButton({super.key, required this.size});

  /// Width and height of the image. The button always has a 44-point target.
  final double size;

  @override
  State<AssistantAvatarButton> createState() => _AssistantAvatarButtonState();
}

class _AssistantAvatarButtonState extends State<AssistantAvatarButton>
    with SingleTickerProviderStateMixin {
  late final _motion = AnimationController(vsync: this);
  _AvatarReaction _current = _AvatarReaction.greeting;
  int _nextReaction = 0;
  bool _preparedGreeting = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (MediaQuery.disableAnimationsOf(context)) {
      if (_motion.isAnimating) _motion.value = 1;
    } else if (!_preparedGreeting) {
      _preparedGreeting = true;
      precacheImage(
          const AssetImage(AssistantAvatar.greetingAssetPath), context,
          onError: (_, __) {});
    }
  }

  @override
  void dispose() {
    _motion.dispose();
    super.dispose();
  }

  void _play() {
    if (_motion.isAnimating || MediaQuery.disableAnimationsOf(context)) return;
    _current = _AvatarReaction.values[_nextReaction];
    _nextReaction = (_nextReaction + 1) % _AvatarReaction.values.length;
    final duration = switch (_current) {
      _AvatarReaction.greeting => const Duration(milliseconds: 720),
      _AvatarReaction.wiggle => const Duration(milliseconds: 570),
      _AvatarReaction.hop => const Duration(milliseconds: 680),
    };
    _motion.duration = context.motionDuration(duration);
    _motion.forward(from: 0);
  }

  (double, double, double, double) _pose(double t) {
    final wave = math.sin(math.pi * t);
    return switch (_current) {
      _AvatarReaction.greeting => (0, 0, 1, 1),
      _AvatarReaction.wiggle => (
          0,
          .21 * math.sin(4 * math.pi * t) * wave,
          1,
          1
        ),
      _AvatarReaction.hop => _hopPose(t),
    };
  }

  (double, double, double, double) _hopPose(double t) {
    double pulse(double start, double end) =>
        math.sin(math.pi * ((t - start) / (end - start)).clamp(0.0, 1.0));
    final lift = pulse(.16, .76);
    final squash = pulse(0, .20) * .09 + pulse(.72, 1) * .13;
    return (-widget.size * .18 * lift, 0, 1 + squash, 1 - squash);
  }

  Widget _greeting(Widget head, double progress) {
    final motion = context.appThemeSpec.core.motion;
    final phase =
        math.min(progress / .27, (1 - progress) / .28).clamp(0.0, 1.0);
    final reveal = motion.easeOut.transform(phase);
    final tilt = .055 * math.sin(4 * math.pi * progress) * reveal;
    final size = widget.size;
    return Stack(
      alignment: Alignment.center,
      clipBehavior: Clip.none,
      children: [
        Opacity(opacity: 1 - reveal, child: head),
        Positioned.fill(
          child: IgnorePointer(
            child: OverflowBox(
              maxWidth: size * 1.24,
              maxHeight: size * 1.24,
              child: Transform.translate(
                offset:
                    Offset(size * .07 * reveal, size * (.28 - .34 * reveal)),
                child: Transform.rotate(
                  angle: tilt,
                  alignment: Alignment.bottomCenter,
                  child: Opacity(
                    key: const ValueKey('assistant-avatar-greeting'),
                    opacity: reveal,
                    child: Image.asset(
                      AssistantAvatar.greetingAssetPath,
                      width: size * 1.24,
                      height: size * 1.24,
                      fit: BoxFit.contain,
                      excludeFromSemantics: true,
                      errorBuilder: (_, __, ___) => AssistantAvatar(size: size),
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) => TextFieldTapRegion(
        child: Semantics(
          button: true,
          label: '和个人助手打招呼',
          child: Material(
            type: MaterialType.transparency,
            child: InkWell(
              customBorder: const CircleBorder(),
              onTap: _play,
              child: SizedBox.square(
                dimension: math.max(44.0, widget.size),
                child: Center(
                  child: AnimatedBuilder(
                    animation: _motion,
                    child: AssistantAvatar(size: widget.size),
                    builder: (_, avatar) {
                      final progress = _motion.value;
                      if (_current == _AvatarReaction.greeting &&
                          progress > 0 &&
                          progress < 1) {
                        return _greeting(avatar!, progress);
                      }
                      final (y, angle, scaleX, scaleY) = _pose(progress);
                      return Transform.translate(
                        key: const ValueKey('assistant-avatar-translation'),
                        offset: Offset(0, y),
                        child: Transform.rotate(
                          key: const ValueKey('assistant-avatar-rotation'),
                          angle: angle,
                          child: Transform.scale(
                            key: const ValueKey('assistant-avatar-scale'),
                            alignment: Alignment.bottomCenter,
                            scaleX: scaleX,
                            scaleY: scaleY,
                            child: avatar,
                          ),
                        ),
                      );
                    },
                  ),
                ),
              ),
            ),
          ),
        ),
      );
}
