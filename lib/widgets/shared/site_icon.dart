import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';

import '../../services/site_icon_loader.dart';
import '../../theme/app_control_style.dart';
import '../../theme/app_theme_context.dart';

/// A cached, first-party website icon with an immediate local alternative.
class SiteIcon extends StatelessWidget {
  const SiteIcon({
    super.key,
    required this.host,
    required this.size,
    this.tone,
    this.iconUri,
  });

  /// Destination host, never a search result's free-form display label.
  final String host;

  /// Diameter in logical pixels.
  final double size;

  /// Background of the local monogram.
  final Color? tone;

  /// Optional icon declared by a page on this host.
  final Uri? iconUri;

  @override
  Widget build(BuildContext context) {
    final spec = context.appThemeSpec;
    final name = host.replaceFirst(RegExp(r'^www\.'), '');
    final monogram = ColoredBox(
      color: Color.lerp(
          tone ?? spec.semantic.chart.series1, spec.primaryText, .25)!,
      child: Center(
        child: Text(name.isEmpty ? '?' : name.characters.first.toUpperCase(),
            textScaler: TextScaler.noScaling,
            style: context.uiType(size * .52,
                weight: FontWeight.w700, color: spec.semantic.text.inverse)),
      ),
    );
    final provider = _SiteImage.forHost(host, iconUri);
    return ExcludeSemantics(
      child: ClipOval(
        child: SizedBox.square(
          dimension: size,
          child: provider == null
              ? monogram
              : Image(
                  image: provider,
                  fit: BoxFit.contain,
                  frameBuilder: (_, child, frame, __) =>
                      frame == null ? monogram : child,
                  errorBuilder: (_, __, ___) => monogram,
                ),
        ),
      ),
    );
  }
}

/// Use Flutter's image cache for both decoded images and in-flight requests.
/// Never ask NetworkImage itself to fetch an unvalidated destination.
class _SiteImage extends ImageProvider<NetworkImage> {
  const _SiteImage(this.key);

  final NetworkImage key;
  static final _retryAfter = <NetworkImage, DateTime>{};

  static _SiteImage? forHost(String host, Uri? preferred) {
    final uri = siteIconUri(host, preferred: preferred);
    if (uri == null) return null;
    final key = NetworkImage(uri.toString());
    if (imageCache.containsKey(key)) return _SiteImage(key);
    if (preferred != null) {
      final root = NetworkImage('https://$host/favicon.ico');
      if (imageCache.containsKey(root)) return _SiteImage(root);
    }
    if (kIsWeb || (_retryAfter[key]?.isAfter(DateTime.now()) ?? false)) {
      return null;
    }
    return _SiteImage(key);
  }

  @override
  Future<NetworkImage> obtainKey(ImageConfiguration configuration) =>
      SynchronousFuture(key);

  @override
  ImageStreamCompleter loadImage(
          NetworkImage key, ImageDecoderCallback decode) =>
      OneFrameImageStreamCompleter(_firstFrame(decode));

  Future<ImageInfo> _firstFrame(ImageDecoderCallback decode) async {
    try {
      final bytes = await loadSiteIcon(Uri.parse(key.url));
      if (bytes == null) throw const FormatException('No site icon');
      final buffer = await ui.ImmutableBuffer.fromUint8List(bytes);
      final codec = await decode(buffer, getTargetSize: (width, height) {
        if (width > 1024 || height > 1024) {
          throw const FormatException('Oversized site icon');
        }
        return ui.TargetImageSize(width: width > 84 ? 84 : width);
      });
      try {
        return ImageInfo(image: (await codec.getNextFrame()).image);
      } finally {
        codec.dispose();
      }
    } catch (_) {
      // A failed icon must not start another request on every timeline rebuild.
      imageCache.evict(key);
      _retryAfter.remove(key);
      if (_retryAfter.length >= 256) _retryAfter.remove(_retryAfter.keys.first);
      _retryAfter[key] = DateTime.now().add(const Duration(minutes: 10));
      rethrow;
    }
  }
}
