import 'dart:convert';

import 'package:ai_chat/services/artifact/artifact_source_sanitizer.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('ArtifactSourceSanitizer', () {
    const sanitizer = ArtifactSourceSanitizer();

    test('removes only external dependencies in a full document', () {
      const script = '<script src="https://cdn.example.com/app.js"></script>';
      const style =
          '<link rel="stylesheet" href="https://cdn.example.com/app.css">';
      const before = '<html>\n<head><style>body { color: red; }</style>\n';
      const after = '\n</head>\n<body>Hello</body></html>\n';
      final result = sanitizer.sanitize('$before$script$style$after');

      expect(result.isValid, isTrue);
      expect(result.sanitizedSource, '$before$after');
      expect(result.warnings, [
        'removed_external_script',
        'removed_external_stylesheet',
      ]);
    });

    test('edits actual nodes regardless of quoting, attribute order and case',
        () {
      const before = " \r\n🍎中文 <p title='a > b'>&#x41;</p>\r\n";
      const script = '<ScRiPt defer\r\n SRC=/js/app.js data-info=">">\r\n'
          'if (x < y) fallback();\r\n</ScRiPt \r\n>';
      const style = '<LINK HREF=//cdn.example.com/app.css '
          'rel="alternate&#32;StyleSheet">';
      const keep = '<link rel="icon" href="icon.png">\r\n'
          '<script data-src="hint">run();</script>';
      const after = "<svg viewBox='0 0 20 40'><path d='M 1 2'/></svg>\n";
      final result = sanitizer.sanitize('$before$script$keep$style$after');
      expect(result.sanitizedSource, '$before$keep$after');
      expect(result.bytes, utf8.encode('$before$keep$after').length);
    });

    test('keeps adjacent inline scripts and siblings after multiple removals',
        () {
      const first = '<script src="one.js"></script>';
      const second = '<script src="two.js"> \n</script>';
      const inline = '<script>const example = "&lt;script&gt;";</script>';
      const after = '<section>Still here</section>';
      final result = sanitizer.sanitize('$first$inline$second$after');
      expect(result.sanitizedSource, '$inline$after');
      expect(result.warnings, ['removed_external_script']);
    });

    test('handles both SVG script references without consuming the next shape',
        () {
      const before = '<svg viewBox="0 0 1 1">';
      const first = '<script xlink:href="a.js"/>';
      const second = '<script href="b.js"><![CDATA[if (a < b) f();]]></script>';
      const after = '<circle r="1"/><script>run()</script></svg>';
      final result = sanitizer.sanitize('$before$first$second$after');
      expect(result.sanitizedSource, '$before$after');
      expect(result.warnings, ['removed_external_script']);
    });

    test(
        'distinguishes an unquoted URL ending in slash from a closed SVG script',
        () {
      const source = '<svg><script href=dir/></script><text>OK</text></svg>';
      expect(sanitizer.sanitize(source).sanitizedSource,
          '<svg><text>OK</text></svg>');
    });

    test('does not remove a nested dependency twice', () {
      const source = '<svg><script href="a">'
          '<link rel="stylesheet" href="b"/></script><text>OK</text></svg>';
      expect(sanitizer.sanitize(source).sanitizedSource,
          '<svg><text>OK</text></svg>');
    });

    test('rejects ambiguous HTML script boundaries without deleting siblings',
        () {
      for (final source in [
        '<p>Before</p><script src="app.js"><section>After</section>',
        '<script src="app.js"/><p>Keep</p><script>run()</script>',
      ]) {
        final result = sanitizer.sanitize(source);
        expect(result.errorCode, 'unclosed_external_script');
        expect(result.correction, contains('script'));
      }
    });

    test('does not edit escaped HTML, comments, raw text or script literals',
        () {
      const source = r'''
<!-- <script src="docs.js"></script><link rel=stylesheet href="docs.css"> -->
<pre>&lt;script src="docs.js"&gt;&lt;/script&gt;</pre>
<textarea><script src="docs.js"></script></textarea>
<script>
const template = '<link rel="stylesheet" href="https://cdn.example.com/a.css">';
const tags = '<script src="docs.js"><\/script>';
const icon = '<img data-photo-id="other">';
</script>
''';
      final result = sanitizer.sanitize(source);
      expect(result.sanitizedSource, source);
      expect(result.warnings, isEmpty);
    });

    test('checks uniqueness across HTML and SVG even without scripts', () {
      for (final source in [
        '<svg><line id="radius"/></svg><input id=radius>',
        '<input id="radius"><DIV ID="rad&#105;us"></DIV><script>draw()</script>',
        '<svg><defs><path id="radius"/></defs><circle id="radius"/></svg>',
      ]) {
        final result = sanitizer.sanitize(source);
        expect(result.errorCode, 'duplicate_element_id', reason: source);
        expect(result.correction, contains('"radius"'));
        expect(result.correction, contains('retry create_visualization'));
      }
    });

    test('protects the existing host root id', () {
      final result = sanitizer.sanitize('<section id=artifact-root></section>');
      expect(result.errorCode, 'duplicate_element_id');
      expect(result.correction, contains('#artifact-root'));
    });

    test('does not confuse templates or removed tags with live elements', () {
      const source = '''
<input id="slider"><!-- <span id="slider"></span> -->
<template><input id="slider"></template>
<script>const template = '<input id="slider">';</script>
''';
      const removed = '<script id="slider" src="a.js"></script>';
      final result = sanitizer.sanitize('$removed$source');
      expect(result.sanitizedSource, source);
    });

    test('leaves JavaScript control flow and dynamic lookups to its engine',
        () {
      const source = r'''
<script>
if (document.querySelector('#optional')) {
  document.getElementById('optional').textContent = 'optional';
}
const byId = key => document.getElementById(key);
function update() {
  byId('later').setAttribute('data-info', 'ready');
}
const pattern = /[)]/;
const example = `draw(x, ...)`;
const text = `value ${12 / 2}`;
const input = document.createElement('input');
input.id = 'later';
document.body.append(input);
update();
</script>
''';
      expect(sanitizer.sanitize(source).sanitizedSource, source);
    });

    test('measures UTF-8 bytes including whitespace after stripping assets',
        () {
      const limited = ArtifactSourceSanitizer(maxBytes: 8);
      const text = '你🌲 ';
      const script = '<script src="x.js"></script>';
      final result = limited.sanitize('$script$text');
      expect(result.sanitizedSource, text);
      expect(result.bytes, 8);
      expect(limited.sanitize('${text}a').errorCode, 'source_too_large');
      expect(limited.sanitize(' \r\n').errorCode, 'empty_source');
      expect(limited.sanitize(script).errorCode, 'empty_source');
    });
  });
}
