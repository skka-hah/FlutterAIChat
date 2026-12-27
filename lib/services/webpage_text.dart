import 'dart:convert';
import 'dart:typed_data';

import 'package:chinese_codec/chinese_codec.dart' as chinese;
import 'package:html/dom.dart';
import 'package:html/parser.dart' as html;
import 'package:http/http.dart' as http;
import 'package:http_parser/http_parser.dart';

// Windows-1252 remaps Latin-1's C1 block. Keep the undefined positions so a
// single byte has the same index in both directions.
const _windowsC1 = '€\u0081‚ƒ„…†‡ˆ‰Š‹Œ\u008dŽ\u008f\u0090‘’“”•–—˜™š›œ\u009džŸ';

/// Decodes the response once for page text, title and image descriptions.
/// Response.body defaults to Latin-1 on unlabelled HTML, including UTF-8 pages.
String decodeWebpageBody(http.Response response) {
  final bytes = response.bodyBytes;
  if (bytes.length >= 3 &&
      bytes[0] == 0xef &&
      bytes[1] == 0xbb &&
      bytes[2] == 0xbf) {
    return utf8.decode(bytes, allowMalformed: true);
  }
  if (bytes.length >= 2) {
    if (bytes[0] == 0xff && bytes[1] == 0xfe) {
      return _utf16(bytes, Endian.little);
    }
    if (bytes[0] == 0xfe && bytes[1] == 0xff) return _utf16(bytes, Endian.big);
  }

  final type = CaseInsensitiveMap.from(response.headers)['content-type'];
  final encoding = _encoding(_charset(type)) ?? _htmlEncoding(bytes);
  if (encoding == utf8) return utf8.decode(bytes, allowMalformed: true);
  // A bad byte in the body should not turn a valid Chinese title into
  // Latin-1. GB2312 pages on the web commonly use GBK extensions.
  final codec = switch (encoding) {
    chinese.big5 => const chinese.Big5Codec(allowInvalid: true),
    chinese.big5hkscs => const chinese.Big5HkscsCodec(allowInvalid: true),
    chinese.gb18030 => const chinese.Gb18030Codec(allowInvalid: true),
    chinese.gbk || chinese.gb2312 => const chinese.GbkCodec(allowInvalid: true),
    _ => null,
  };
  if (codec != null) {
    final decoded = codec.decode(bytes);
    if (!decoded.contains('\ufffd')) return decoded;
    return chinese.tryDecode(bytes, utf8) ?? decoded;
  }
  // A conflicting default Latin-1 header is common on UTF-8 pages. A strict
  // decode preserves those pages without replacing genuine Western text.
  return chinese.tryDecode(bytes, utf8) ??
      latin1.decode(bytes).replaceAllMapped(RegExp(r'[\x80-\x9f]'),
          (match) => _windowsC1[match[0]!.codeUnitAt(0) - 0x80]);
}

String _utf16(Uint8List bytes, Endian order) {
  final data = ByteData.sublistView(bytes);
  return String.fromCharCodes([
    for (var i = 2; i + 1 < bytes.length; i += 2) data.getUint16(i, order),
  ]);
}

String? _charset(String? type) {
  if (type == null) return null;
  try {
    return MediaType.parse(type).parameters['charset'];
  } on FormatException {
    return null;
  }
}

Encoding? _encoding(String? label) {
  if (label == null) return null;
  final name = label.trim().toLowerCase();
  return switch (name) {
    'windows-1252' || 'cp1252' => latin1,
    _ => chinese.chineseEncodingByName(name) ?? Encoding.getByName(name),
  };
}

Encoding? _htmlEncoding(Uint8List bytes) {
  // Charset declarations are ASCII-compatible. Inspect only the document
  // prefix and ignore lookalikes inside scripts and comments.
  final prefix = latin1.decode(bytes.take(4096).toList());
  for (final meta in html.parse(prefix).querySelectorAll('head meta')) {
    final attrs = meta.attributes;
    final direct = _encoding(attrs['charset']);
    if (direct != null) return direct;
    if (attrs['http-equiv']?.trim().toLowerCase() == 'content-type') {
      final encoding = _encoding(_charset(attrs['content']));
      if (encoding != null) return encoding;
    }
  }
  return null;
}

/// Uses HTML text nodes so numeric and named character references are
/// interpreted once and markup inside script strings cannot supply a title.
({String? title, String content}) extractWebpageText(String source) {
  final document = html.parse(source);
  final title =
      readableWebpageTitle(document.querySelector('head title')?.text);
  for (final element in document.querySelectorAll('script, style, template')) {
    element.remove();
  }
  for (final block in document.querySelectorAll(
      'title, p, div, section, article, h1, h2, h3, h4, h5, h6, li, br, tr, td, th')) {
    block.append(Text('\n'));
  }
  final content = (document.documentElement?.text ?? '')
      .replaceAll(RegExp(r'[ \t\u00a0]+'), ' ')
      .replaceAll(RegExp(r'\n\s+'), '\n')
      .trim();
  return (title: title, content: content);
}

/// A display title for a retrieved page. An unreadable title falls back to
/// the site's address in the caller, without rewriting the stored tool result.
String? readableWebpageTitle(Object? value) {
  if (value is! String || value.isEmpty) return null;
  final text = _recoverUtf8(value).replaceAll(RegExp(r'\s+'), ' ').trim();
  if (text.isEmpty || RegExp(r'[\x00-\x1f\x7f-\x9f\ufffd]').hasMatch(text)) {
    return null;
  }
  return text;
}

/// Repairs short saved previews without normalizing whitespace or scanning
/// entire articles passed as a fallback when a preview is missing.
String readableWebpagePreview(String text) =>
    text.length > 512 ? text : _recoverUtf8(text);

// Old pages could have been decoded as Latin-1 by the HTTP client. Reverse
// that operation only when the entire string can be decoded as strict UTF-8.
String _recoverUtf8(String text) {
  if (!text.contains(RegExp(r'[\xc2-\xf4]'))) return text;
  final bytes = <int>[];
  for (final unit in text.codeUnits) {
    if (unit <= 0xff) {
      bytes.add(unit);
    } else {
      final index = _windowsC1.indexOf(String.fromCharCode(unit));
      if (index < 0) return text;
      bytes.add(0x80 + index);
    }
  }
  return chinese.tryDecode(bytes, utf8) ?? text;
}
