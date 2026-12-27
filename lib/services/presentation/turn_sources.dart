import 'dart:convert';

import 'package:markdown/markdown.dart' as md;

import '../../models/chat_message.dart';
import '../../models/response/message_content_type.dart';
import '../webpage_text.dart';

/// A page can be linked in prose, read by a tool, or both.
class AnswerSource {
  const AnswerSource({
    required this.uri,
    required this.title,
    required this.cited,
    required this.retrieved,
    this.iconUri,
  });

  /// Linked page or known final origin, retaining the first cited fragment.
  final Uri uri;

  /// Explicit same-origin icon from a page read in this turn, if available.
  final Uri? iconUri;

  /// Readable page title, link label or host, in that order.
  final String title;

  /// The final answer includes a Markdown link to this page.
  final bool cited;

  /// This turn successfully retrieved page content.
  final bool retrieved;

  /// Site identity always comes from the destination, never the model label.
  String get host => uri.host;
}

/// Display projection only. The stored answer and its export stay intact.
class AnswerReferences {
  const AnswerReferences({required this.body, required this.sources});

  /// Markdown with any redundant, link-only bibliography folded into sources.
  final String body;

  /// Cited pages in reading order, followed by other pages read this turn.
  final List<AnswerSource> sources;
}

/// Continuous voice has the saved answer but no timeline row or tool results.
String answerBodyForSpeech(String answer) => _projectLinks(answer, []);

/// Collect usable evidence from the same turn as the completed answer.
/// Search results can supply a title but never create an entry on their own.
/// [sourceMessage] lets the timeline reuse unchanged Markdown on rebuilds.
AnswerReferences referencesForTurn({
  required String answer,
  required Iterable<ChatMessage> messages,
  int? turnId,
  ChatMessage? sourceMessage,
}) {
  final pages = <Uri, Uri>{};
  final titles = <Uri, String>{};
  final redirects = <Uri, Uri>{};
  final pageIcons = <Uri, Uri>{};
  final siteIcons = <String, Uri>{};
  for (final message in messages) {
    final payload = message.payloadJson;
    if (!message.isAssistant ||
        message.contentType != MessageContentType.toolResult ||
        payload?['status'] != 'success' ||
        (turnId != null && payload?['agentTurnId'] != turnId)) {
      continue;
    }
    final data = payload?['data'];
    if (data is! Map) continue;
    if (payload?['toolName'] == 'web_search') {
      final results = data['results'];
      if (results is! List) continue;
      for (final result in results.whereType<Map>()) {
        final url = _webUri(result['url']);
        final title = readableWebpageTitle(result['title']);
        if (url != null && title != null) {
          titles.putIfAbsent(_key(url), () => title);
        }
      }
      continue;
    }
    if (payload?['toolName'] != 'fetch_webpage') continue;
    final chunks = data['chunks'];
    if (!_present(data['processedContent']) &&
        !(chunks is List &&
            chunks.whereType<Map>().any((chunk) => _present(chunk['text'])))) {
      continue;
    }
    final requested = _webUri(data['url']);
    final page =
        _present(data['finalUrl']) ? _webUri(data['finalUrl']) : requested;
    if (page == null) continue;
    final key = _key(page);
    if (requested != null) redirects[_key(requested)] = key;
    pages.putIfAbsent(key, () => page);
    final icon = sameOriginWebpageIcon(page, data['iconUrl']);
    if (icon != null) {
      pageIcons[key] = icon;
      if (key.path == '/' && !key.hasQuery) {
        siteIcons[key.origin] = icon;
      } else {
        siteIcons.putIfAbsent(key.origin, () => icon);
      }
    }
    final title = readableWebpageTitle(data['title']);
    if (title != null) titles[key] = title;
  }

  final projection = _linksForAnswer(answer, sourceMessage);
  final citations = <Uri, Uri>{};
  for (final (uri, label) in projection.links) {
    final requested = _key(uri);
    final key = redirects[requested] ?? requested;
    citations.putIfAbsent(key, () {
      // A redirect to another origin should display the site we read,
      // without using its icon to represent the original redirector.
      if (requested.origin == key.origin) return uri;
      final target = pages[key]!;
      return uri.hasFragment && !target.hasFragment
          ? target.replace(fragment: uri.fragment)
          : target;
    });
    if (titles.containsKey(key)) continue;
    final title = titles[requested] ?? readableWebpageTitle(label);
    // A later bibliography can supply the full name behind an inline [1].
    if (title != null &&
        !RegExp(r'^\[?\d+\]?$').hasMatch(title) &&
        _webUri(title) == null) {
      titles[key] = title;
    }
  }
  final sources = <AnswerSource>[];
  for (final key in {...citations.keys, ...pages.keys}) {
    final uri = citations[key] ?? pages[key]!;
    sources.add(AnswerSource(
      uri: uri,
      iconUri: pageIcons[key] ?? siteIcons[key.origin],
      title: titles[key] ?? uri.host,
      cited: citations.containsKey(key),
      retrieved: pages.containsKey(key),
    ));
  }
  return AnswerReferences(
    body: projection.body,
    sources: List.unmodifiable(sources),
  );
}

typedef _ParsedAnswer = ({
  String answer,
  String body,
  List<(Uri, String)> links,
});

// Timeline rebuilds reuse completed messages. Keep only their Markdown
// projection, never a stale snapshot of the tool results loaded by pagination.
// Expando entries disappear when their owning message is released.
final _parsedAnswers = Expando<_ParsedAnswer>();

_ParsedAnswer _linksForAnswer(String answer, ChatMessage? owner) {
  final cached = owner == null ? null : _parsedAnswers[owner];
  if (cached != null && cached.answer == answer) return cached;
  final links = <(Uri, String)>[];
  final body = _projectLinks(answer, links);
  final projection = (answer: answer, body: body, links: links);
  if (owner != null) _parsedAnswers[owner] = projection;
  return projection;
}

bool _present(Object? value) => value is String && value.trim().isNotEmpty;

Uri? _webUri(Object? value) {
  if (value is! String) return null;
  final uri = Uri.tryParse(value.trim());
  if (uri == null ||
      !{'http', 'https'}.contains(uri.scheme) ||
      uri.host.isEmpty ||
      uri.userInfo.isNotEmpty) {
    return null;
  }
  return uri;
}

// Different fragments refer to the same page. Keep distinct query strings.
Uri _key(Uri uri) =>
    (uri.path.isEmpty ? uri.replace(path: '/') : uri).removeFragment();

/// Recognize only top-level bibliography markers. The Markdown
/// parser handles fenced code, nested lists and quoted examples first.
class _SourcesHeading extends md.BlockSyntax {
  const _SourcesHeading();

  static final _heading = RegExp(
    r'^ {0,3}(?:#{1,6}\s+)?(?:\*\*|__)?(?:sources?|references|参考资料|参考来源|参考文献|来源)'
    r'\s*[:：]?(?:\*\*|__)?[:：]?\s*(\[.*|<https?://.*)?$'
    r'|^ {0,3}>\s*\[!SOURCES\]\s*(?:sources|参考资料|来源)?[:：]?\s*$',
    caseSensitive: false,
  );

  @override
  RegExp get pattern => _heading;

  @override
  bool canParse(md.BlockParser parser) =>
      parser.parentSyntax == null && super.canParse(parser);

  @override
  md.Node parse(md.BlockParser parser) {
    final tail = pattern.firstMatch(parser.current.content)!.group(1);
    final marker = md.Element('p', [
      if (tail != null) md.UnparsedContent(tail),
    ]);
    marker.attributes['sourcesAt'] =
        parser.lines.indexOf(parser.current).toString();
    parser.advance();
    return marker;
  }
}

String _projectLinks(String answer, List<(Uri, String)> links) {
  if (!answer.contains('://') && !answer.contains('www.')) return answer;
  final lines = const LineSplitter().convert(answer);
  final document = md.Document(
    extensionSet: md.ExtensionSet.gitHubFlavored,
    blockSyntaxes: const [_SourcesHeading()],
    encodeHtml: false,
  );
  final nodes = document.parseLines(lines);
  final separators = RegExp(r'^[\s,，、;；]*$');
  bool containsImage(md.Node node) =>
      node is md.Element &&
      (node.tag == 'img' || node.children?.any(containsImage) == true);

  // Collect links even if prose, code or an unsafe URL prevents folding.
  bool linksOnly(md.Node node) {
    if (node is! md.Element) return separators.hasMatch(node.textContent);
    if (const {'code', 'pre', 'img'}.contains(node.tag)) return false;
    final children = node.children ?? const <md.Node>[];
    if (node.tag == 'a') {
      final uri = _webUri(node.attributes['href']);
      if (uri == null || containsImage(node)) return false;
      links.add((uri, node.textContent));
      return true;
    }
    var pure = const {'p', 'ul', 'ol', 'li', 'br', 'em', 'strong', 'blockquote'}
        .contains(node.tag);
    for (final child in children) {
      if (!linksOnly(child)) pure = false;
    }
    return pure;
  }

  int? start;
  var priorLinks = 0;
  for (final node in nodes) {
    final marker = node is md.Element ? node.attributes['sourcesAt'] : null;
    if (marker != null) {
      start = int.parse(marker);
      priorLinks = links.length;
    }
    if (!linksOnly(node)) start = null;
  }
  // Definitions at the end can also be used by preceding prose.
  if (start == null ||
      links.length == priorLinks ||
      document.linkReferences.isNotEmpty) {
    return answer;
  }
  final body = lines.take(start).join('\n').trimRight();
  return body.isEmpty ? answer : body;
}
