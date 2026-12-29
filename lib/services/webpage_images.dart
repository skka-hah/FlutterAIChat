import 'package:html/dom.dart';
import 'package:html/parser.dart' as html;

import 'web_search_images.dart';

/// Extracts up to three described images from already fetched HTML.
/// Relative URLs use the page address. No network requests are made here.
List<Map<String, String>> extractWebpageImages(String htmlSource, Uri pageUri) {
  // The page text remains useful even if a large or malformed page has no
  // usable images. Bound both the parser input and the candidate scans.
  const maxLength = 256 * 1024;
  final source = htmlSource.length > maxLength
      ? htmlSource.substring(0, maxLength)
      : htmlSource;
  if (!source.contains(RegExp(r'<(?:img|meta)\b', caseSensitive: false))) {
    return const [];
  }
  try {
    final document = html.parse(source);
    final href = document.querySelector('head base[href]')?.attributes['href'];
    final base = href == null ? null : Uri.tryParse(href);
    final address = base == null ? pageUri : pageUri.resolveUri(base);
    final candidates = <Map<String, String>>[];
    final otherImages = <Map<String, String>>[];

    void add(String? src, String? description, {bool primary = true}) {
      final path = src?.trim() ?? '';
      final text = description?.trim() ?? '';
      if (text.isEmpty ||
          path.isEmpty ||
          path.length > 512 ||
          _invalidPath.hasMatch(path)) {
        return;
      }
      final uri = Uri.tryParse(path);
      if (uri == null || uri.path.toLowerCase().endsWith('.ico')) return;
      (primary ? candidates : otherImages).add({
        'url': address.resolveUri(uri).toString(),
        'description': text,
      });
    }

    for (final image in _openGraphImages(document)) {
      if (_tooSmall(image['width']) || _tooSmall(image['height'])) continue;
      add(image['secure_url'] ?? image['url'], image['alt']);
    }

    for (final image in document.querySelectorAll('img[src]').take(80)) {
      final attrs = image.attributes;
      if (_tooSmall(attrs['width']) ||
          _tooSmall(attrs['height']) ||
          _styleSizes
              .allMatches(attrs['style'] ?? '')
              .any((m) => _tooSmall(m[1]))) {
        continue;
      }
      final section = _imageSection(image);
      if (section == null) continue;
      final alt = attrs['alt']?.trim() ?? '';
      add(attrs['src'], alt.isEmpty ? section.caption : alt,
          primary: section.primary);
    }
    return normalizeWebSearchImages([...candidates, ...otherImages]);
  } catch (_) {
    // Optional metadata must not interrupt the webpage's text result.
    return const [];
  }
}

// Open Graph structured fields belong to the preceding image, never the page
// title or a different image in the same document.
Iterable<Map<String, String>> _openGraphImages(Document document) sync* {
  var image = <String, String>{};
  for (final meta in document.querySelectorAll('head meta').take(128)) {
    final attrs = meta.attributes;
    final key = (attrs['property'] ?? attrs['name'] ?? '').trim().toLowerCase();
    final value = attrs['content']?.trim() ?? '';
    if (key == 'og:image' || key == 'og:image:url') {
      if (image.isNotEmpty) yield image;
      image = {'url': value};
    } else if (image.isNotEmpty &&
        key.startsWith('og:image:') &&
        value.isNotEmpty) {
      image.putIfAbsent(key.substring('og:image:'.length), () => value);
    }
  }
  if (image.isNotEmpty) yield image;
}

final _invalidPath = RegExp(r'[\x00-\x1f\x7f<>"\\]');
final _invisible = RegExp(
  r'(?:^|;)\s*(?:display\s*:\s*none|visibility\s*:\s*hidden)\b',
  caseSensitive: false,
);
final _styleSizes = RegExp(
  r'(?:^|;)\s*(?:width|height)\s*:\s*(\d+px|0)\s*(?=!important|;|$)',
  caseSensitive: false,
);

bool _tooSmall(String? raw) {
  if (raw == null) return false;
  final value = raw.trim().toLowerCase();
  final pixels = int.tryParse(
      value.endsWith('px') ? value.substring(0, value.length - 2) : value);
  return pixels != null && pixels < 100;
}

({String? caption, bool primary})? _imageSection(Element image) {
  const excludedTags = {
    'nav',
    'header',
    'footer',
    'aside',
    'template',
    'noscript'
  };
  const excludedRoles = {
    'navigation',
    'banner',
    'contentinfo',
    'complementary',
    'advertisement'
  };
  String? caption;
  var primary = false;
  for (Element? node = image; node != null; node = node.parent) {
    final attrs = node.attributes;
    final role = attrs['role']?.toLowerCase();
    if (excludedTags.contains(node.localName) ||
        excludedRoles.contains(role) ||
        (node == image && (role == 'presentation' || role == 'none')) ||
        attrs.containsKey('hidden') ||
        attrs['aria-hidden']?.toLowerCase() == 'true' ||
        _invisible.hasMatch(attrs['style'] ?? '')) {
      return null;
    }
    if (node.localName == 'figure') {
      for (final child in node.children) {
        if (child.localName == 'figcaption') {
          caption ??= child.text.trim();
          break;
        }
      }
    }
    if (node.localName == 'article' ||
        node.localName == 'main' ||
        role == 'main' ||
        caption != null) {
      primary = true;
    }
  }
  return (caption: caption, primary: primary);
}
