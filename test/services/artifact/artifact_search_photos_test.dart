import 'package:ai_chat/models/chat_event.dart';
import 'package:ai_chat/services/artifact/artifact_search_photos.dart';
import 'package:ai_chat/services/web_search_images.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:html/parser.dart' as html;

void main() {
  const url = 'https://cdn.example.com/photo.jpg?a=1&b=2';
  final id = webSearchPhotoId(url);
  ChatEvent search({String status = 'success', String tool = 'web_search'}) =>
      ChatEvent(
        groupId: 1,
        turnId: 1,
        sequence: 2,
        eventType: ChatEventType.toolResult,
        payloadJson: {
          'status': status,
          'toolName': tool,
          'data': {
            'images': [
              {'url': url, 'description': 'A detail of a wooden joint'}
            ]
          }
        },
      );

  test('matches a photo only to a successful search in the current turn', () {
    final source = '<article><img data-photo-id="$id" alt="joinery" '
        'srcset="other.jpg 1x"><svg viewBox="0 0 80 40"><path d="M0 0"/></svg>'
        '<script>const test = a < b;</script></article>';
    final doc = html.parseFragment(resolveSearchPhotos(source, [search()]));
    final image = doc.querySelector('img')!;
    expect(image.attributes['src'], url);
    expect(image.attributes['alt'], 'joinery');
    expect(image.attributes['referrerpolicy'], 'no-referrer');
    expect(image.attributes.containsKey('srcset'), isFalse);
    expect(doc.querySelector('svg')!.attributes['viewBox'], '0 0 80 40');
    expect(doc.querySelector('script')!.text, 'const test = a < b;');
    for (final events in [
      <ChatEvent>[],
      [search(status: 'failure')],
      [search(tool: 'other')],
    ]) {
      final result = html.parseFragment(resolveSearchPhotos(source, events));
      expect(result.querySelector('img'), isNull);
      expect(result.querySelector('svg'), isNotNull);
    }
  });

  test('only edits matching tags, preserving all other source exactly', () {
    const before = " \r\n🛶<p title='a > b'>&#x41;</p>\r\n"
        "<svg viewBox='0 0 10 10'><circle r='2'/></svg>\r\n";
    const between = '\r\n<!-- <img data-photo-id=unknown> -->\r\n';
    const after = '''
<script>const template = '<img data-photo-id="unresolved">';</script>
<textarea><img data-photo-id=unknown></textarea>
''';
    final img = '<IMG DATA-PHOTO-ID="$id" ALT="A &amp; B" SRCSET="/other 2x">';
    const unknown = '<IMG DATA-PHOTO-ID=unknown alt="unknown">';
    final result =
        resolveSearchPhotos('$before$img$between$unknown$after', [search()]);
    expect(result, startsWith(before));
    expect(result, endsWith('$between$after'));
    final photo = html.parseFragment(result).querySelector('img')!;
    expect(photo.attributes['src'], url);
    expect(photo.attributes['srcset'], isNull);
    expect(photo.attributes['alt'], 'A & B');
  });

  test('handles uppercase-only references and multiple images', () {
    final photo = '<IMG DATA-PHOTO-ID="$id">';
    final result = resolveSearchPhotos(
      '<IMG DATA-PHOTO-ID=missing>$photo<br/>$photo',
      [search()],
    );
    final images = html.parseFragment(result).querySelectorAll('img');
    expect(images.map((e) => e.attributes['src']), [url, url]);
    expect(result, contains('<br/>'));
  });

  test('uses the same authorized image for searches and fetched pages', () {
    final source = '<picture><source srcset="https://cdn.example.com/b.jpg">'
        '<img data-photo-id="$id" src="override.jpg" srcset="other.jpg">'
        '</picture>';
    for (final tool in ['web_search', 'fetch_webpage', 'image_search']) {
      final event = search(tool: tool);
      final urls = artifactPhotoUrls([event.payloadJson]);
      final document = html.parseFragment(resolveSearchPhotos(source, [event]));
      expect(urls, {id: url});
      expect(document.querySelector('img')!.attributes['src'], urls[id]);
      expect(document.querySelector('source,[srcset]'), isNull);
    }
    expect(resolveSearchPhotos(source, []), '<picture></picture>');
  });

  test('ignores malformed tools and unrelated events', () {
    final payload = search().payloadJson!;
    expect(
        artifactPhotoUrls([
          null,
          {...payload, 'toolName': 23},
          {...payload, 'status': null},
          {...payload, 'data': 8},
        ]),
        isEmpty);
    final invocation = ChatEvent(
      groupId: 1,
      turnId: 1,
      sequence: 3,
      eventType: ChatEventType.assistantToolCall,
      payloadJson: payload,
    );
    expect(resolveSearchPhotos('<img data-photo-id="$id">', [invocation]), '');
  });

  test('leaves a visual without photo references byte-for-byte intact', () {
    const original = '<svg viewBox="0 0 100 100"><circle r="8"/></svg>';
    expect(resolveSearchPhotos(original, [search()]), original);
  });
}
