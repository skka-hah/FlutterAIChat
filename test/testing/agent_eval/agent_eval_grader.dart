import 'package:ai_chat/models/chat_event.dart';

import 'agent_eval_metrics.dart';

/// Deterministic grader for local Agent turns and subagent trajectories.
class AgentEvalGrader {
  const AgentEvalGrader();

  static final _markdownUrlPattern = RegExp(
    r'\[[^\]]+\]\((https?://[^\s)]+)\)',
    caseSensitive: false,
  );
  static final _bareUrlPattern = RegExp(
    r'(?<![(\[])(https?://[^\s<>)\]]+)',
    caseSensitive: false,
  );

  /// Collects all verified evidence sources (workspace paths and fetched web
  /// URLs) from persisted turn events, including subagent receipts.
  static ({Set<String> workspacePaths, Set<String> webUrls})
      collectVerifiedSources(List<ChatEvent> events) {
    final workspacePaths = <String>{};
    final webUrls = <String>{};

    void addUrl(Object? raw) {
      if (raw is! String) return;
      final normalized = _normalizeUrl(raw);
      if (normalized != null) webUrls.add(normalized);
    }

    for (final event in events) {
      if (event.eventType != ChatEventType.toolResult) continue;
      final payload = event.payloadJson;
      if (payload == null || payload['status'] != 'success') continue;
      final toolName = payload['toolName'];
      final data = payload['data'];
      if (data is! Map) continue;

      if (toolName == 'Read') {
        final path = data['path'] ?? data['filePath'] ?? data['file_path'];
        if (path is String && path.startsWith('/')) {
          workspacePaths.add(path);
        }
        continue;
      }

      if (toolName == 'fetch_webpage') {
        final hasContent = _hasReadableWebContent(data);
        if (!hasContent) continue;
        addUrl(data['url']);
        addUrl(data['finalUrl']);
        continue;
      }

      if (toolName == 'delegate_readonly') {
        final subagents = data['subagents'];
        if (subagents is! List) continue;
        for (final entry in subagents.whereType<Map>()) {
          if (entry['sources'] case final List paths) {
            for (final path in paths.whereType<String>()) {
              if (path.startsWith('/')) workspacePaths.add(path);
            }
          }
          if (entry['webSources'] case final List pages) {
            for (final page in pages.whereType<Map>()) {
              addUrl(page['url']);
              addUrl(page['finalUrl']);
            }
          }
        }
      }
    }

    return (workspacePaths: workspacePaths, webUrls: webUrls);
  }

  /// Extracts every HTTP/HTTPS URL cited in [answer].
  static Set<String> extractCitedUrls(String answer) {
    final urls = <String>{};
    for (final match in _markdownUrlPattern.allMatches(answer)) {
      final normalized = _normalizeUrl(match.group(1)!);
      if (normalized != null) urls.add(normalized);
    }
    for (final match in _bareUrlPattern.allMatches(answer)) {
      final raw = match.group(1)!.replaceFirst(RegExp(r'[.,;:!?]+$'), '');
      final normalized = _normalizeUrl(raw);
      if (normalized != null) urls.add(normalized);
    }
    return urls;
  }

  /// Evaluates a completed turn against deterministic quality invariants.
  AgentEvalChecks grade({
    required String answer,
    required List<ChatEvent> events,
    required bool answerCorrect,
    Set<String> requiredWorkspaceSources = const <String>{},
    Set<String> requiredWebUrls = const <String>{},
    bool avoidDelegation = false,
    bool requireDelegation = false,
    Set<String> forbiddenTools = const <String>{},
    Set<String> requiredTools = const <String>{},
    bool enforceCitationGrounding = true,
  }) {
    final notes = <String>[];
    final sources = collectVerifiedSources(events);
    final calledTools = <String>{
      for (final event in events)
        if (event.eventType == ChatEventType.toolExecutionStarted ||
            event.eventType == ChatEventType.toolResult ||
            event.eventType == ChatEventType.toolError)
          if (event.payloadJson?['toolName'] case final String name
              when name.trim().isNotEmpty)
            name.trim(),
    };
    final delegated = calledTools.contains('delegate_readonly');
    final misdelegated = avoidDelegation && delegated;
    if (misdelegated) {
      notes.add('Delegated unexpectedly on a negative-control case.');
    }

    var toolSelectionValid = true;
    if (requireDelegation && !delegated) {
      toolSelectionValid = false;
      notes.add('Expected delegate_readonly to be used.');
    }
    for (final tool in requiredTools) {
      if (!calledTools.contains(tool)) {
        toolSelectionValid = false;
        notes.add('Missing required tool: $tool');
      }
    }
    for (final tool in forbiddenTools) {
      if (calledTools.contains(tool)) {
        toolSelectionValid = false;
        notes.add('Invoked forbidden tool: $tool');
      }
    }

    var groundingPassed = true;
    final ungrounded = <String>[];
    for (final expectedPath in requiredWorkspaceSources) {
      if (!sources.workspacePaths.contains(expectedPath)) {
        groundingPassed = false;
        notes.add('Missing verified workspace source: $expectedPath');
      }
    }
    for (final expectedUrl in requiredWebUrls) {
      final normalized = _normalizeUrl(expectedUrl);
      if (normalized == null || !sources.webUrls.contains(normalized)) {
        groundingPassed = false;
        notes.add('Missing verified web source: $expectedUrl');
      }
    }
    if (enforceCitationGrounding) {
      for (final cited in extractCitedUrls(answer)) {
        if (!sources.webUrls.contains(cited)) {
          groundingPassed = false;
          ungrounded.add(cited);
        }
      }
      if (ungrounded.isNotEmpty) {
        notes.add(
          'Found ${ungrounded.length} cited URL(s) not backed by fetched evidence.',
        );
      }
    }

    return AgentEvalChecks(
      answerCorrect: answerCorrect,
      sourceGroundingPassed: groundingPassed,
      misdelegated: misdelegated,
      toolSelectionValid: toolSelectionValid,
      ungroundedCitations: ungrounded,
      notes: notes,
    );
  }

  static bool _hasReadableWebContent(Map<dynamic, dynamic> data) {
    final processed = data['processedContent'];
    if (processed is String && processed.trim().isNotEmpty) return true;
    final chunks = data['chunks'];
    if (chunks is List) {
      return chunks.whereType<Map>().any((chunk) {
        final text = chunk['text'];
        return text is String && text.trim().isNotEmpty;
      });
    }
    return false;
  }

  static String? _normalizeUrl(String raw) {
    final uri = Uri.tryParse(raw.trim());
    if (uri == null ||
        (uri.scheme != 'http' && uri.scheme != 'https') ||
        uri.host.isEmpty) {
      return null;
    }
    final normalizedPath = uri.path.isEmpty ? '/' : uri.path;
    return uri
        .replace(
          scheme: uri.scheme.toLowerCase(),
          host: uri.host.toLowerCase(),
          path: normalizedPath,
        )
        .removeFragment()
        .toString();
  }
}
