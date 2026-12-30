import 'dart:async';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/cupertino.dart' show CupertinoIcons;
import 'package:flutter/material.dart';

import '../theme/app_control_style.dart';
import '../theme/app_theme_context.dart';

/// The same personal assistant character appears in chat and its settings.
class AssistantAvatar extends StatelessWidget {
  const AssistantAvatar({super.key, required this.size});

  static const assetPath = 'assets/images/assistant/avatar.webp';

  /// Transparent animation converted from the generated greeting GIF.
  static const greetingAnimationAssetPath =
      'assets/images/assistant/greeting-animation.webp';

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

typedef _GreetingFrame = ({ui.Image image, int endMicros});

class _GreetingAnimation {
  const _GreetingAnimation(this.frames);

  final List<_GreetingFrame> frames;

  Duration get duration => Duration(microseconds: frames.last.endMicros);

  ui.Image frameAt(double progress) {
    final elapsed = frames.last.endMicros * progress;
    return frames
        .firstWhere((frame) => elapsed < frame.endMicros,
            orElse: () => frames.last)
        .image;
  }

  void dispose() {
    for (final frame in frames) {
      frame.image.dispose();
    }
  }

  static Future<_GreetingAnimation?> decode(
    AssetBundle bundle, {
    required int width,
    required bool Function() isCurrent,
  }) async {
    final frames = <_GreetingFrame>[];
    ui.Codec? codec;
    var retained = false;
    try {
      final data =
          await bundle.load(AssistantAvatar.greetingAnimationAssetPath);
      if (!isCurrent()) return null;
      codec = await ui.instantiateImageCodec(
        data.buffer.asUint8List(data.offsetInBytes, data.lengthInBytes),
        targetWidth: width,
        allowUpscaling: false,
      );
      if (codec.frameCount < 2) return null;
      var endMicros = 0;
      for (var index = 0; index < codec.frameCount; index++) {
        if (!isCurrent()) return null;
        final frame = await codec.getNextFrame();
        endMicros += frame.duration.inMicroseconds;
        frames.add((image: frame.image, endMicros: endMicros));
      }
      if (!isCurrent() || endMicros == 0) return null;
      retained = true;
      return _GreetingAnimation(frames);
    } catch (_) {
      return null;
    } finally {
      codec?.dispose();
      if (!retained) _GreetingAnimation(frames).dispose();
    }
  }
}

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
  late final _motion = AnimationController(vsync: this)
    ..addStatusListener((status) {
      if (status == AnimationStatus.completed) _releaseGreeting();
    });
  _AvatarReaction _current = _AvatarReaction.greeting;
  int _nextReaction = 0;
  int _decodeRevision = 0;
  bool _decoding = false;
  _GreetingAnimation? _greetingAnimation;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (MediaQuery.disableAnimationsOf(context)) {
      _decodeRevision++;
      _decoding = false;
      if (_motion.isAnimating) _motion.value = 1;
    }
  }

  void _releaseGreeting() {
    _greetingAnimation?.dispose();
    _greetingAnimation = null;
  }

  @override
  void dispose() {
    _motion.dispose();
    _releaseGreeting();
    super.dispose();
  }

  Future<void> _play() async {
    if (_decoding ||
        _motion.isAnimating ||
        MediaQuery.disableAnimationsOf(context)) {
      return;
    }
    _current = _AvatarReaction.values[_nextReaction];
    _nextReaction = (_nextReaction + 1) % _AvatarReaction.values.length;
    if (_current == _AvatarReaction.greeting) {
      _decoding = true;
      final revision = ++_decodeRevision;
      bool isCurrent() => mounted && revision == _decodeRevision;
      final width = math.max(
          1, (widget.size * MediaQuery.devicePixelRatioOf(context)).ceil());
      final animation = await _GreetingAnimation.decode(
        DefaultAssetBundle.of(context),
        width: width,
        isCurrent: isCurrent,
      );
      if (!mounted || !isCurrent()) {
        animation?.dispose();
        return;
      }
      _decoding = false;
      _greetingAnimation = animation;
    }
    final duration = switch (_current) {
      _AvatarReaction.greeting =>
        _greetingAnimation?.duration ?? const Duration(milliseconds: 720),
      _AvatarReaction.wiggle => const Duration(milliseconds: 570),
      _AvatarReaction.hop => const Duration(milliseconds: 680),
    };
    _motion.duration = context.motionDuration(duration);
    unawaited(_motion.forward(from: 0));
  }

  (double, double, double, double) _pose(double t) {
    final wave = math.sin(math.pi * t);
    return switch (_current) {
      _AvatarReaction.greeting => (-widget.size * .10 * wave, 0, 1, 1),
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
                      final greeting = _greetingAnimation;
                      if (greeting != null) {
                        return IgnorePointer(
                          child: RawImage(
                            key: const ValueKey('assistant-avatar-greeting'),
                            image: greeting.frameAt(progress),
                            width: widget.size,
                            height: widget.size,
                            fit: BoxFit.contain,
                          ),
                        );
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
