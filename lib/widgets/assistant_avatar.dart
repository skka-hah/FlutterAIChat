import 'dart:async';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/cupertino.dart' show CupertinoIcons;
import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart' show SchedulerBinding, timeDilation;

import '../models/assistant_display_name.dart' show defaultAssistantDisplayName;
import '../theme/app_theme_context.dart';
import 'shared/app_press_feedback.dart';

/// The same personal assistant character appears in chat and its settings.
class AssistantAvatar extends StatelessWidget {
  const AssistantAvatar({super.key, required this.size});

  static const assetPath = 'assets/images/assistant/avatar.webp';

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

/// The currently visible assistant's work status.
enum AssistantAvatarActivity { idle, working, needsInput, completed }

enum _AvatarReaction {
  greeting,
  curious,
  celebration,
  puzzled,
  working;

  static const tapSequence = [greeting, curious, celebration];
  static const compactPixels = 144;

  String assetPath(int pixelWidth) {
    // Flutter's animated WebP decoder may keep the asset's intrinsic size.
    final suffix = pixelWidth <= compactPixels ? '-compact' : '';
    return 'assets/images/assistant/$name-animation$suffix.webp';
  }
}

/// Streams an animation with one decoded frame ready ahead of presentation.
class _AvatarFrames {
  _AvatarFrames(this.bundle, this.path, this.pixelWidth, this.onReady);

  final AssetBundle bundle;
  final String path;
  final int pixelWidth;
  final VoidCallback onReady;

  ui.Codec? _codec;
  ui.FrameInfo? _nextFrame;
  int? _remaining;
  bool _reading = false;
  bool _disposed = false;

  bool get hasFrame => _nextFrame != null;
  bool get exhausted => _remaining == 0 && !hasFrame;

  Future<void> decodeNext() async {
    if (_disposed || _reading || hasFrame || exhausted) return;
    _reading = true;
    try {
      if (_remaining == null) {
        final buffer = await bundle.loadBuffer(path);
        if (_disposed) {
          buffer.dispose();
          return;
        }
        final codec =
            await PaintingBinding.instance.instantiateImageCodecWithSize(
          buffer,
          getTargetSize: (width, _) =>
              ui.TargetImageSize(width: math.min(width, pixelWidth)),
        );
        _codec = codec;
        _remaining = codec.frameCount - 1;
        if (_disposed || _remaining == 0) return;
        // Every clip opens on the idle pose already visible in the slot.
        (await codec.getNextFrame()).image.dispose();
        if (_disposed) return;
      }
      final frame = await _codec!.getNextFrame();
      if (_disposed) {
        frame.image.dispose();
      } else {
        _nextFrame = frame;
        _remaining = _remaining! - 1;
      }
    } catch (_) {
      _remaining = 0;
    } finally {
      _reading = false;
      if (_disposed || _remaining == 0) _closeCodec();
      if (!_disposed) onReady();
    }
  }

  ui.FrameInfo? takeFrame() {
    final frame = _nextFrame;
    _nextFrame = null;
    return frame;
  }

  void _closeCodec() {
    _codec?.dispose();
    _codec = null;
  }

  void dispose() {
    _disposed = true;
    _nextFrame?.image.dispose();
    _nextFrame = null;
    // An in-flight decode releases the returned frame and codec on completion.
    if (!_reading) _closeCodec();
  }
}

/// Plays a short reaction to a tap or a change in assistant activity.
class AssistantAvatarButton extends StatefulWidget {
  const AssistantAvatarButton({
    super.key,
    required this.size,
    this.activity = AssistantAvatarActivity.idle,
    this.reactToActivity = true,
    this.assistantName = defaultAssistantDisplayName,
  });

  /// Width and height of the image. The button always has a 44-point target.
  final double size;

  /// Changes animate once while this button is visible and motion is enabled.
  final AssistantAvatarActivity activity;

  /// Whether to play activity reactions. Re-enabling uses the current status
  /// as the baseline for future reactions.
  final bool reactToActivity;

  /// Current nickname used to identify the button to assistive technology.
  final String assistantName;

  @override
  State<AssistantAvatarButton> createState() => _AssistantAvatarButtonState();
}

class _AssistantAvatarButtonState extends State<AssistantAvatarButton> {
  final _image = ValueNotifier<ui.Image?>(null);

  AssetBundle? _bundle;
  int _pixelWidth = 0;
  bool _canAnimate = false;

  int _nextTap = 0;
  _AvatarReaction? _preparedReaction;
  _AvatarFrames? _frames;
  _AvatarReaction? _activeReaction;
  bool _automatic = false;
  int? _scheduledFrame;
  Timer? _frameTimer;
  Duration? _frameEnd;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _updatePlaybackConfiguration();
  }

  @override
  void didUpdateWidget(covariant AssistantAvatarButton oldWidget) {
    super.didUpdateWidget(oldWidget);
    _updatePlaybackConfiguration();
    if (!widget.reactToActivity) {
      if (_automatic) _finish();
      return;
    }
    if (!oldWidget.reactToActivity ||
        widget.activity == oldWidget.activity ||
        !_canAnimate) {
      return;
    }

    final reaction = switch (widget.activity) {
      AssistantAvatarActivity.idle => null,
      AssistantAvatarActivity.working => _AvatarReaction.working,
      AssistantAvatarActivity.needsInput => _AvatarReaction.puzzled,
      AssistantAvatarActivity.completed => _AvatarReaction.celebration,
    };
    if (reaction == null) {
      if (_automatic) _finish();
    } else if (reaction != _activeReaction) {
      if (_activeReaction != null) _stop();
      _play(reaction, automatic: true);
    }
  }

  void _updatePlaybackConfiguration() {
    final bundle = DefaultAssetBundle.of(context);
    final pixelWidth = math.max(
        1, (widget.size * MediaQuery.devicePixelRatioOf(context)).ceil());
    final subtreeEnabled = TickerMode.of(context);
    final canAnimate =
        subtreeEnabled && !MediaQuery.disableAnimationsOf(context);
    if (_bundle == bundle &&
        _pixelWidth == pixelWidth &&
        _canAnimate == canAnimate) {
      return;
    }
    _stop();
    _bundle = bundle;
    _pixelWidth = pixelWidth;
    _canAnimate = canAnimate;
    if (_canAnimate) _warmNextTap();
  }

  void _warmNextTap() {
    // Let the current screen paint before opening an animation asset.
    SchedulerBinding.instance.addPostFrameCallback((_) {
      if (mounted && _canAnimate && _activeReaction == null) {
        _prepare(_AvatarReaction.tapSequence[_nextTap]);
      }
    });
  }

  _AvatarFrames _prepare(_AvatarReaction reaction) {
    if (_preparedReaction == reaction) return _frames!;
    _frames?.dispose();
    _preparedReaction = reaction;
    final frames = _AvatarFrames(
      _bundle!,
      reaction.assetPath(_pixelWidth),
      _pixelWidth,
      _onFrameReady,
    );
    _frames = frames;
    unawaited(frames.decodeNext());
    return frames;
  }

  void _tap() {
    if (!_canAnimate || _activeReaction != null) return;
    const sequence = _AvatarReaction.tapSequence;
    final reaction = sequence[_nextTap];
    _nextTap = (_nextTap + 1) % sequence.length;
    _play(reaction, automatic: false);
  }

  void _play(_AvatarReaction reaction, {required bool automatic}) {
    _activeReaction = reaction;
    _automatic = automatic;
    final frames = _prepare(reaction);
    if (frames.hasFrame || frames.exhausted) _onFrameReady();
  }

  void _onFrameReady() {
    if (_activeReaction == null || _frameTimer != null) return;
    _scheduledFrame ??=
        SchedulerBinding.instance.scheduleFrameCallback(_presentFrame);
  }

  void _presentFrame(Duration timestamp) {
    _scheduledFrame = null;
    final previousEnd = _frameEnd;
    if (previousEnd != null && timestamp < previousEnd) {
      _scheduleNext(previousEnd - timestamp);
      return;
    }

    final frames = _frames!;
    final frame = frames.takeFrame();
    if (frame == null) {
      if (frames.exhausted) _finish();
      return;
    }

    // Anchor each frame to the source timeline so a late decode doesn't shift
    // every following frame.
    final end = (previousEnd ?? timestamp) + frame.duration;
    _frameEnd = end;
    unawaited(frames.decodeNext());
    if (timestamp < end) {
      _show(frame.image);
      _scheduleNext(end - timestamp);
    } else {
      frame.image.dispose();
      if (frames.exhausted) _finish();
    }
  }

  void _scheduleNext(Duration delay) {
    _frameTimer = Timer(delay * timeDilation, () {
      _frameTimer = null;
      _onFrameReady();
    });
  }

  void _show(ui.Image? image) {
    final oldImage = _image.value;
    _image.value = image;
    oldImage?.dispose();
  }

  void _finish() {
    _stop();
    _warmNextTap();
  }

  void _stop() {
    _releasePlayback();
    _show(null);
  }

  void _releasePlayback() {
    final scheduledFrame = _scheduledFrame;
    if (scheduledFrame != null) {
      SchedulerBinding.instance.cancelFrameCallbackWithId(scheduledFrame);
      _scheduledFrame = null;
    }
    _frameTimer?.cancel();
    _frameTimer = null;
    _frames?.dispose();
    _frames = null;
    _preparedReaction = null;
    _frameEnd = null;
    _activeReaction = null;
    _automatic = false;
  }

  @override
  void dispose() {
    _releasePlayback();
    _image.value?.dispose();
    _image.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => TextFieldTapRegion(
        child: Semantics(
          button: true,
          label: '和${widget.assistantName}打招呼',
          child: AppPressFeedback(
            shape: const CircleBorder(),
            tintSize: Size.square(widget.size),
            child: Material(
              type: MaterialType.transparency,
              child: InkWell(
                customBorder: const CircleBorder(),
                highlightColor: Colors.transparent,
                onTap: _tap,
                child: SizedBox.square(
                  dimension: math.max(44.0, widget.size),
                  child: Center(
                    child: RepaintBoundary(
                      child: ValueListenableBuilder<ui.Image?>(
                        valueListenable: _image,
                        child: AssistantAvatar(size: widget.size),
                        builder: (_, image, avatar) => image == null
                            ? avatar!
                            : IgnorePointer(
                                child: RawImage(
                                  key: const ValueKey('assistant-avatar-frame'),
                                  image: image,
                                  width: widget.size,
                                  height: widget.size,
                                  fit: BoxFit.contain,
                                ),
                              ),
                            ),
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      );
}
