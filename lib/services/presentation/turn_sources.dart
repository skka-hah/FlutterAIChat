import '../../models/chat_message.dart';
import '../../models/response/message_content_type.dart';

/// Pages with actual retrieved content in this answer's turn. Search candidates
/// are not treated as citations and stay in their original search card.
List<Map<String, dynamic>> readPagesForTurn(Iterable<ChatMessage> messages) {
  final pages = <String, Map<String, dynamic>>{};
  for (final message in messages) {
    final payload = message.payloadJson;
    if (message.contentType != MessageContentType.toolResult ||
        payload?['toolName'] != 'fetch_webpage' ||
        payload?['status'] != 'success') {
      continue;
    }
    final data = payload?['data'];
    if (data is! Map) continue;
    final chunks = data['chunks'];
    if (!_present(data['processedContent']) &&
        !(chunks is List &&
            chunks.whereType<Map>().any((chunk) => _present(chunk['text'])))) {
      continue;
    }
    final url = _present(data['finalUrl']) ? data['finalUrl'] : data['url'];
    final uri = url is String ? Uri.tryParse(url.trim()) : null;
    if (uri == null ||
        !{'http', 'https'}.contains(uri.scheme) ||
        uri.host.isEmpty ||
        uri.userInfo.isNotEmpty) {
      continue;
    }
    final key = uri.removeFragment().toString();
    pages.putIfAbsent(
        key,
        () => {
              'url': uri.toString(),
              'title': _present(data['title']) ? data['title'] : uri.host,
            });
  }
  return pages.values.toList(growable: false);
}

bool _present(Object? value) => value is String && value.trim().isNotEmpty;
