import 'package:ai_chat/services/webpage_images.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  final page = Uri.parse('https://news.example.org/section/story.html');
  List<Map<String, String>> extract(String html) =>
      extractWebpageImages(html, page);

  test('keeps Open Graph fields with their own image and prefers secure URLs',
      () {
    final photos = extract('''
      <title>Site name</title>
      <meta property="og:image" content="/undescribed.jpg">
      <meta property="og:image" content="http://cdn.example.org/one.jpg">
      <meta property="og:image:secure_url" content="https://cdn.example.org/one.jpg">
      <meta property="og:image:width" content="640">
      <meta property="og:image:height" content="480">
      <meta property="og:image:alt" content="First &amp;  foremost">
      <meta property="og:image" content="/tiny.jpg">
      <meta property="og:image:height" content="32">
      <meta property="og:image:alt" content="A small mark">
      <meta property="OG:IMAGE:URL" content="../second.jpg">
      <meta property="og:image:alt" content="第二张图">
    ''');
    expect(photos, [
      {
        'url': 'https://cdn.example.org/one.jpg',
        'description': 'First & foremost'
      },
      {'url': 'https://news.example.org/second.jpg', 'description': '第二张图'},
    ]);
  });

  test('resolves document base URLs and checks the resolved address', () {
    final photos = extract('''
      <base href="../assets/">
      <img src="one.jpg" alt="Photo">
    ''');
    expect(photos.single['url'], 'https://news.example.org/assets/one.jpg');
    expect(extract('''
      <base href="https://localhost/">
      <img src="local.jpg" alt="Private">
    '''), isEmpty);
  });

  test('selects editorial content before other described body images', () {
    final photos = extract('''
      <img src="/other.jpg" alt="Other">
      <article>
        <figure>
          <picture><img src="one.jpg"></picture>
          <figcaption>海边的 <strong>石碑</strong></figcaption>
        </figure>
        <figure>
          <img src="//cdn.example.org/view.jpg" alt="Sunset">
          <figcaption>Photographer credit</figcaption>
        </figure>
        <img src="./one.jpg" alt="Same URL">
      </article>
    ''');
    expect(photos, [
      {
        'url': 'https://news.example.org/section/one.jpg',
        'description': '海边的 石碑'
      },
      {'url': 'https://cdn.example.org/view.jpg', 'description': 'Sunset'},
      {'url': 'https://news.example.org/other.jpg', 'description': 'Other'},
    ]);
  });

  test('ignores page titles, hidden content, navigation and decorative images',
      () {
    expect(extract('''
      <title>The whole article</title>
      <meta property="og:image" content="no-alt.jpg">
      <nav><img src="n.jpg" alt="Home"></nav>
      <div role="banner"><img src="a.jpg" alt="Banner"></div>
      <aside><img src="s.jpg" alt="Promotion"></aside>
      <span aria-hidden="true"><img src="h.jpg" alt="Hidden"></span>
      <div style="color:red; display: none !important"><img src="d.jpg" alt="Hidden"></div>
      <img src="z.jpg" hidden alt="Hidden">
      <img src="tiny.jpg" height="20px" alt="Tiny">
      <img src="dot.jpg" style="width: 80%; height: 1px" alt="Tiny">
      <img src="tracking.jpg" width="1" alt="Pixel">
      <img src="site.ico" alt="Icon">
      <img src="mark.jpg" role="presentation" alt="Mark">
      <img src="silent.jpg" title="Site title" alt=" ">
      <script>const html = '<img src="script.jpg" alt="Unrelated">';</script>
    '''), isEmpty);
  });

  test('rejects unsafe, malformed or credentialed references independently',
      () {
    final photos = extract('''
      <img src="http://cdn.example.org/insecure.jpg" alt="Plain HTTP">
      <img src="https://user:pass@cdn.example.org/a.jpg" alt="Credentials">
      <img src="//localhost/avatar.jpg" alt="Local">
      <img src="//127.0.0.1/one.jpg" alt="IP">
      <img src="data:image/jpeg;base64,AAAA" alt="Data">
      <img src="https://[bad-url" alt="Malformed">
      <img src="signed.jpg?token=secret" alt="Signed">
      <img src="/good.jpg" alt="Kept">
    ''');
    expect(photos, [
      {'url': 'https://news.example.org/good.jpg', 'description': 'Kept'},
    ]);
  });

  test('normalizes and caps unique candidates across all markup sources', () {
    final photos = extract('''
      <meta property="og:image" content="/one.jpg">
      <meta property="og:image:alt" content="One">
      <main>
        <img src="/one.jpg" alt="Duplicate">
        <img src="/two.jpg" alt="${'🌳' * 105}">
        <img src="/three.jpg" alt="Three">
        <img src="/four.jpg" alt="Four">
      </main>
    ''');
    expect(
        photos.map((p) => p['description']), ['One', '${'🌳' * 96}…', 'Three']);
  });

  test('does not scan beyond the page budget or require valid markup', () {
    expect(extract('plain text'), isEmpty);
    expect(extract('<img src="unfinished'), isEmpty);
    final photos = extract('''
      <img src="/first.jpg" alt="First">
      ${'X' * (256 * 1024)}
      <img src="/late.jpg" alt="Later">
    ''');
    expect(photos.single['description'], 'First');
  });
}
