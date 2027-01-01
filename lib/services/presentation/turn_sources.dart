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
    this.reusedAt,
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

  /// Original retrieval time for an excerpt reused from this conversation.
  final DateTime? reusedAt;

  /// Site identity always comes from the destination, never the model label.
  String get host => uri.host;
}

/// Source metadata for the collapsed menu. It never owns or rewrites the answer.
class AnswerReferences {
  const AnswerReferences({required this.sources});

  /// Cited pages in order, other pages read this turn, then saved excerpts.
  final List<AnswerSource> sources;
}

typedef _SavedExcerpt = ({Uri uri, DateTime time, String? title});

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
  final savedSources = <_SavedExcerpt>[];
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
    if (payload?['toolName'] == 'search_chat_history' &&
        data['range'] == 'sources') {
      final saved = data['sources'];
      if (saved is! List) continue;
      for (final source in saved.whereType<Map>().take(3)) {
        final url = _webUri(source['url']);
        final rawTime = source['retrievedAt'];
        final time = rawTime is String ? DateTime.tryParse(rawTime) : null;
        final sourceTurn = source['sourceTurnId'];
        if (url == null ||
            time == null ||
            sourceTurn is! int ||
            sourceTurn <= 0 ||
            (turnId != null && sourceTurn >= turnId) ||
            !_present(source['excerpt'])) {
          continue;
        }
        savedSources.add((
          uri: url,
          time: time,
          title: readableWebpageTitle(source['title']),
        ));
      }
      continue;
    }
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
    if (payload?['toolName'] == 'delegate_readonly') {
      final subagents = data['subagents'];
      if (subagents is! List) continue;
      for (final entry in subagents.whereType<Map>()) {
        final webSources = entry['webSources'];
        if (webSources is! List) continue;
        for (final rawPage in webSources.whereType<Map>()) {
          final requested = _webUri(rawPage['url']);
          final page = _present(rawPage['finalUrl'])
              ? _webUri(rawPage['finalUrl'])
              : requested;
          if (page == null) continue;
          final key = _key(page);
          if (requested != null) redirects[_key(requested)] = key;
          pages.putIfAbsent(key, () => page);
          final icon = sameOriginWebpageIcon(page, rawPage['iconUrl']);
          if (icon != null) {
            pageIcons[key] = icon;
            if (key.path == '/' && !key.hasQuery) {
              siteIcons[key.origin] = icon;
            } else {
              siteIcons.putIfAbsent(key.origin, () => icon);
            }
          }
          final title = readableWebpageTitle(rawPage['title']);
          if (title != null) titles[key] = title;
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

  final reuseByPage = <Uri, _SavedExcerpt>{};
  for (final saved in savedSources) {
    final requested = _key(saved.uri);
    final key = redirects[requested] ?? requested;
    final previous = reuseByPage[key];
    if (previous == null || saved.time.isAfter(previous.time)) {
      reuseByPage[key] = saved;
    }
  }
  final citations = <Uri, Uri>{};
  for (final (uri, label) in _linksForAnswer(answer, sourceMessage)) {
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
  for (final key in {...citations.keys, ...pages.keys, ...reuseByPage.keys}) {
    final retrieved = pages.containsKey(key);
    final reuse = retrieved ? null : reuseByPage[key];
    final uri = citations[key] ?? pages[key] ?? reuse!.uri;
    sources.add(AnswerSource(
      uri: uri,
      iconUri: pageIcons[key] ?? siteIcons[key.origin],
      title: titles[key] ?? reuse?.title ?? uri.host,
      cited: citations.containsKey(key),
      retrieved: retrieved,
      reusedAt: reuse?.time,
    ));
  }
  return AnswerReferences(sources: List.unmodifiable(sources));
}

// Cache only Markdown links on the owning message. Page reads and redirects
// can arrive later via pagination and are resolved from the current turn.
final _parsedAnswers = Expando<({String answer, List<(Uri, String)> links})>();

List<(Uri, String)> _linksForAnswer(String answer, ChatMessage? owner) {
  final cached = owner == null ? null : _parsedAnswers[owner];
  if (cached != null && cached.answer == answer) return cached.links;

  // GFM can form a web link from an explicit link, an angle autolink, a
  // bare URL or a www address. Explicit destinations may use HTML entities.
  if (!answer.contains('[') &&
      !answer.contains('<') &&
      !answer.contains('://') &&
      !answer.contains(RegExp(r'www\.', caseSensitive: false))) {
    if (owner != null) {
      _parsedAnswers[owner] = (answer: answer, links: const []);
    }
    return const [];
  }

  // Read anchor nodes only. Headings, list structure and adjacent prose have
  // no bearing on whether any part of the answer is displayed.
  final links = <(Uri, String)>[];
  bool containsImage(md.Node node) =>
      node is md.Element &&
      (node.tag == 'img' || node.children?.any(containsImage) == true);

  void visit(md.Node node) {
    if (node is! md.Element) return;
    switch (node.tag) {
      case 'code':
      case 'pre':
      case 'img':
        return;
      case 'a':
        final uri = _webUri(node.attributes['href']);
        if (uri != null && !containsImage(node)) {
          links.add((uri, node.textContent));
        }
        return;
      default:
        node.children?.forEach(visit);
    }
  }

  final document = md.Document(
    extensionSet: md.ExtensionSet.gitHubFlavored,
    encodeHtml: false,
  );
  document.parse(answer).forEach(visit);
  if (owner != null) _parsedAnswers[owner] = (answer: answer, links: links);
  return links;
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
