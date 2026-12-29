import 'package:html/parser.dart' as html;

import '../../models/chat_event.dart';
import '../web_search_images.dart';
import 'artifact_source_edits.dart';

/// Maps photo IDs to approved URLs from one turn's tool results. Both the
/// streaming host and the persisted document use this same selection.
Map<String, String> artifactPhotoUrls(Iterable<Map<String, dynamic>?> results) {
  final urls = <String, String>{};
  for (final result in results) {
    final toolName = result?['toolName'];
    if (result == null ||
        result['status'] != 'success' ||
        toolName is! String ||
        !providesWebPhotos(toolName)) {
      continue;
    }
    final data = result['data'];
    if (data is! Map) continue;
    for (final image in normalizeWebSearchImages(data['images'])) {
      final url = image['url']!;
      urls[webSearchPhotoId(url)] = url;
    }
  }
  return Map.unmodifiable(urls);
}

/// Resolves photo references against successful tool results in this turn.
/// Missing IDs leave no broken image or placeholder in the saved artifact.
String resolveSearchPhotos(String source, List<ChatEvent> events) {
  if (!source.toLowerCase().contains('data-photo-id')) return source;
  final fragment = html.parseFragment(source, generateSpans: true);
  final photos = fragment.querySelectorAll('img[data-photo-id]');
  if (photos.isEmpty) return source;
  final urls = artifactPhotoUrls(events
      .where((event) => event.eventType == ChatEventType.toolResult)
      .map((event) => event.payloadJson));
  final edits = ArtifactSourceEdits(source);
  // A <picture> source would otherwise override the authorized img URL.
  for (final parent in photos.map((photo) => photo.parent).toSet()) {
    if (parent == null || parent.localName != 'picture') continue;
    for (final child in parent.children) {
      if (child.localName == 'source') edits.replace(child, '');
    }
  }
  for (final photo in photos) {
    final url = urls[photo.attributes['data-photo-id']];
    if (url == null) {
      edits.replace(photo, '');
      continue;
    }
    photo.attributes
      ..remove('srcset')
      ..['src'] = url
      ..['referrerpolicy'] = 'no-referrer'
      ..['decoding'] = 'async';
    edits.replace(photo, photo.outerHtml);
  }
  return edits.apply();
}
