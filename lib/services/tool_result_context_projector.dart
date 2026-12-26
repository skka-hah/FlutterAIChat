import '../models/tool/tool_result.dart';
import '../models/skill/invoked_skill_context.dart';
import 'skills/invoked_skill_reminder_builder.dart';
import 'web_search_images.dart';

/// Projects structured tool results into planner-visible context text.
/// The transcript payload remains the semantic source; summary text is UI-only.
class ToolResultContextProjector {
  const ToolResultContextProjector({
    InvokedSkillReminderBuilder invokedSkillReminderBuilder =
        const InvokedSkillReminderBuilder(),
  }) : _invokedSkillReminderBuilder = invokedSkillReminderBuilder;

  final InvokedSkillReminderBuilder _invokedSkillReminderBuilder;

  String? projectToContextText(ToolResult result) {
    // Partial result data must never turn a failed call into evidence of success.
    if (result.status == ToolExecutionStatus.failure) {
      return _projectFailure(result);
    }
    final action = result.externalActionOutcome;
    if (action != null) return _projectActionResult(result, action);
    final projected = switch (result.toolName.trim()) {
      'web_search' || 'image_search' => _projectWebSearch(result),
      'generate_image' => _projectGenerateImage(result),
      'create_artifact__guideline' => _projectArtifactGuideline(result),
      'search_chat_history' => _projectSearchChatHistory(result),
      'fetch_webpage' => _projectFetchWebpage(result),
      'LS' || 'Glob' || 'Grep' => _projectDiscoveryResult(result),
      'Read' ||
      'Write' ||
      'Edit' ||
      'Delete' ||
      'create_artifact' =>
        _projectFileResult(result),
      'skill' => _projectSkillResult(result),
      _ => null,
    };
    if (projected != null && projected.trim().isNotEmpty) {
      return projected.trim();
    }
    return _projectFallback(result);
  }

  // The planner receives only the projected string, never the raw tool data.
  // Preserve the contract as readable text without replaying UI or trace fields.
  String? _projectArtifactGuideline(ToolResult result) {
    final lines = <String>[];
    for (final key in const [
      'usage',
      'layout_constraints',
      'rendering_rules',
      'host_markup_contract',
    ]) {
      final value = result.data[key];
      if (value is String && value.trim().isNotEmpty) {
        lines.add(value.trim());
      } else if (value is List) {
        lines.addAll(value.whereType<String>().map((rule) => '- $rule'));
      }
    }
    return lines.isEmpty ? null : lines.join('\n');
  }

  String? _projectGenerateImage(ToolResult result) {
    final prompt = result.data['prompt']?.toString().trim();
    final model = result.data['model']?.toString().trim();
    final rawImages = result.data['generatedImages'];
    if (rawImages is! List || rawImages.isEmpty) {
      return null;
    }

    final imageCount = rawImages.length;
    final ready = rawImages.whereType<Map>().where((image) {
      final ref = image['providerFileRefJson'];
      final source =
          image['localPath'] ?? (ref is Map ? ref['data_url'] : null);
      final id = image['localId'];
      return image['kind'] == 'image' &&
          image['status'] == 'ready' &&
          id is String &&
          id.trim().isNotEmpty &&
          source is String &&
          source.isNotEmpty;
    }).length;
    final noun = imageCount == 1 ? 'image' : 'images';
    final lines = <String>[
      'generate_image generated $imageCount $noun',
      if (ready > 0)
        'Ready for inline display in chat: $ready. Rendering is unverified.',
    ];
    if (model != null && model.isNotEmpty) {
      lines.add('model: $model');
    }
    if (prompt != null && prompt.isNotEmpty) {
      lines.add('prompt: $prompt');
    }
    return lines.join('\n');
  }

  String? _projectWebSearch(ToolResult result) {
    final query = result.data['query']?.toString().trim();
    final rawResults = result.data['results'];
    final results = rawResults is List ? rawResults : const [];
    final images = normalizeWebSearchImages(result.data['images']);
    if (result.toolName == 'image_search') {
      final lines = ['image_search query: $query'];
      if (images.isEmpty) {
        lines.add(
            'No usable photos. Continue without a photo for this subject.');
      }
      _appendPhotos(lines, images);
      return lines.join('\n');
    }
    if (query == null || query.isEmpty) {
      return null;
    }
    final lines = <String>['web_search query: $query'];
    if (rawResults is List && results.isEmpty && images.isEmpty) {
      return '${lines.first}\nresults: empty';
    }
    // Bound combined excerpts as a search can return up to ten long pages.
    // Keep each result's title and URL available for targeted reading.
    final excerptLimit =
        results.isEmpty ? 0 : (1200 ~/ results.length).clamp(1, 480);
    for (var i = 0; i < results.length; i++) {
      final item = results[i];
      if (item is! Map) {
        continue;
      }
      final map = Map<String, dynamic>.from(item);
      final title = map['title']?.toString().trim();
      final url = map['url']?.toString().trim();
      final snippet = map['snippet']?.toString().trim();
      final parts = <String>[];
      if (title != null && title.isNotEmpty) {
        parts.add(title);
      }
      if (url != null && url.isNotEmpty) {
        parts.add(url);
      }
      if (parts.isEmpty) {
        continue;
      }
      lines.add('${i + 1}. ${parts.join(' - ')}');
      if (snippet != null && snippet.isNotEmpty) {
        // Limit planner context only. The original ToolResult retains evidence.
        final excerpt = String.fromCharCodes(snippet.runes.take(excerptLimit));
        lines.add(excerpt.length == snippet.length
            ? 'snippet: $snippet'
            : 'snippet: $excerpt… [truncated, use fetch_webpage for details]');
      }
    }
    _appendPhotos(lines, images);
    return lines.length > 1 ? lines.join('\n') : null;
  }

  void _appendPhotos(List<String> lines, List<Map<String, String>> images) {
    if (images.isNotEmpty) {
      lines.add(
        'Candidate images only. Relevance and usage rights are unverified. '
        'For an HTML artifact in this turn only, use '
        '<img data-photo-id="PHOTO_ID" alt="..."> with a photoId below.',
      );
      for (final image in images) {
        final url = image['url']!;
        lines.add(
            'photoId=${webSearchPhotoId(url)} ${Uri.parse(url).host} - ${image['description']}');
      }
    }
  }

  String? _projectFetchWebpage(ToolResult result) {
    final url = result.data['url']?.toString().trim();
    final title = result.data['title']?.toString().trim();
    final processed = result.data['processedContent']?.toString().trim();
    final chunks = result.data['chunks'];
    final lines = <String>[];
    if (url != null && url.isNotEmpty) {
      lines.add('fetch_webpage url: $url');
    }
    if (title != null && title.isNotEmpty) {
      lines.add('title: $title');
    }
    if (processed != null && processed.isNotEmpty) {
      lines.add(processed);
    } else if (chunks is List && chunks.isNotEmpty) {
      final chunk = chunks.first;
      if (chunk is Map) {
        final text = chunk['text']?.toString().trim();
        if (text != null && text.isNotEmpty) {
          lines.add(text);
        }
      }
    }
    _appendPhotos(lines, normalizeWebSearchImages(result.data['images']));
    return lines.isEmpty ? null : lines.join('\n');
  }

  String? _projectSearchChatHistory(ToolResult result) {
    final query = result.data['query']?.toString().trim();
    final rawMatches = result.data['matches'];
    final matches = rawMatches is List ? rawMatches : const [];
    final lines = <String>[];
    if (query != null && query.isNotEmpty) {
      lines.add('search_chat_history query: $query');
    }
    if (rawMatches is List && matches.isEmpty) {
      lines.add('matches: empty');
    }
    // The search service already limits the number and length of excerpts.
    for (var i = 0; i < matches.length; i++) {
      final item = matches[i];
      if (item is! Map) {
        continue;
      }
      final map = Map<String, dynamic>.from(item);
      final text = map['text']?.toString().trim();
      if (text != null && text.isNotEmpty) {
        lines.add('${i + 1}. $text');
        final source = [
          for (final key in const ['id', 'role', 'timestamp'])
            if (map[key] != null) '$key: ${map[key]}',
        ];
        if (source.isNotEmpty) lines.add(source.join(', '));
      }
    }
    return lines.isEmpty ? null : lines.join('\n');
  }

  String? _projectFileResult(ToolResult result) {
    final path = result.data['filePath']?.toString().trim() ??
        result.data['path']?.toString().trim() ??
        result.data['sourcePath']?.toString().trim();
    final message = result.data['message']?.toString().trim();
    final lines = <String>[];
    if (path != null && path.isNotEmpty) {
      lines.add('${result.toolName} path: $path');
    }
    final content = result.data['content'];
    if (result.toolName == 'Read' && content is String) {
      // Read already applies the shared file budget before numbering lines.
      // Keeping the footer after the content preserves trailing whitespace
      // through the context carrier's trim().
      final start = result.data['startLine'];
      final count = result.data['linesReturned'];
      final total = result.data['totalLines'];
      lines.add('content:\n$content');
      if (start is int && count is int && total is int) {
        lines.add(
            'startLine: $start, linesReturned: $count, totalLines: $total');
        if (total == 0) {
          lines.add('empty file');
        } else if (count > 0 && start - 1 + count < total) {
          // The Read argument is zero-based. A clipped final line alone
          // doesn't imply another page.
          lines.add('next Read offset: ${start - 1 + count}');
        }
      }
      if (result.data['truncated'] is bool) {
        lines.add('truncated: ${result.data['truncated']}');
      }
      return lines.join('\n');
    }
    final artifactId = result.data['artifactId'];
    final source = result.data['sourcePath'];
    if (result.toolName == 'create_artifact' &&
        artifactId is String &&
        artifactId.trim().isNotEmpty &&
        source is String &&
        source.trim().isNotEmpty) {
      lines.add('Artifact $artifactId created for inline display in chat. '
          'Rendering is unverified.');
    } else if (message != null && message.isNotEmpty) {
      lines.add(message);
    }
    return lines.isEmpty ? null : lines.join('\n');
  }

  String? _projectDiscoveryResult(ToolResult result) {
    final lines = <String>[];
    final path = result.data['path']?.toString().trim();
    final pattern = result.data['pattern']?.toString().trim();
    if (path != null && path.isNotEmpty) {
      lines.add('${result.toolName} path: $path');
    }
    if (pattern != null && pattern.isNotEmpty) {
      lines.add('pattern: $pattern');
    }

    // Grep supplies all three collections. Only the requested mode carries
    // evidence, so the other empty collections do not mean "no matches".
    final mode = result.data['mode'];
    final key = switch (result.toolName) {
      'LS' => 'entries',
      'Grep' when mode == 'count' => 'counts',
      'Grep' when mode == 'files_with_matches' => 'files',
      _ => 'matches',
    };
    final values = result.data[key];
    final items = switch (values) {
      List list => list,
      Map counts => counts.entries.map((e) => '${e.key}: ${e.value}').toList(),
      _ => null,
    };
    if (items != null) {
      // Keep unbounded directory listings and path sets out of the transcript.
      // Content matches already carry a file-tool character and line budget.
      final limit = mode == 'content' ? items.length : 50;
      if (items.isEmpty) lines.add('$key: empty');
      for (final item in items.take(limit)) {
        if (item is String) {
          lines.add(item);
        } else if (item is Map && item['relativePath'] is String) {
          final type = item['isDirectory'] == true ? 'directory' : 'file';
          lines.add('$type: ${item['relativePath']}');
        } else if (item is Map && item['filePath'] is String) {
          final number = item['lineNumber'];
          final location = number == null ? '' : ':$number';
          lines.add('${item['filePath']}$location: ${item['lineText']}');
        }
      }
      if (items.length > limit) {
        lines.add('$key truncated: $limit of ${items.length}');
      }
    }
    return lines.isEmpty ? null : lines.join('\n');
  }

  String _projectActionResult(ToolResult result, ExternalActionOutcome action) {
    final evidence = switch (action) {
      ExternalActionOutcome.opened => 'host app opened, saving is unconfirmed',
      ExternalActionOutcome.calendarOpened =>
        'calendar opened instead, no reminder created, saving is unconfirmed',
      ExternalActionOutcome.copied =>
        'details copied to clipboard only, nothing was created',
      ExternalActionOutcome.shareInitiated =>
        'sharing initiated, delivery is unconfirmed',
      ExternalActionOutcome.cancelled => 'sharing cancelled',
      ExternalActionOutcome.created => 'creation confirmed',
      ExternalActionOutcome.unconfirmed => 'completion unconfirmed',
      ExternalActionOutcome.failed => 'failed',
    };
    final requestedTime = result.data['scheduledAt'] ??
        result.data['dueAt'] ??
        result.data['startAt'];
    return [
      '${result.toolName} outcome: $evidence',
      for (final key in const [
        'title',
        'launchStatus',
        'launchMode',
        'fallbackAction',
        'shareStatus'
      ])
        if (result.data[key] != null) '$key: ${result.data[key]}',
      if (requestedTime != null) 'requested time: $requestedTime',
      if (action == ExternalActionOutcome.created)
        'id: ${result.createdItemId}',
    ].join('\n');
  }

  String? _projectSkillResult(ToolResult result) {
    final name = result.data['name']?.toString().trim();
    final qualifiedPath = result.data['qualifiedPath']?.toString().trim();
    final baseDirectory = result.data['baseDirectory']?.toString().trim();
    final instructionBody = result.data['instructionBody']?.toString().trim();

    if (name == null ||
        name.isEmpty ||
        qualifiedPath == null ||
        qualifiedPath.isEmpty ||
        baseDirectory == null ||
        baseDirectory.isEmpty ||
        instructionBody == null ||
        instructionBody.isEmpty) {
      return null;
    }

    return _invokedSkillReminderBuilder.build(
      InvokedSkillContext(
        skillId: result.data['skillId']?.toString().trim() ?? '',
        name: name,
        qualifiedPath: qualifiedPath,
        baseDirectory: baseDirectory,
        instructionBody: instructionBody,
        instructionBodyTruncated:
            result.data['instructionBodyTruncated'] == true,
        originalInstructionLength:
            result.data['originalInstructionLength'] is int
                ? result.data['originalInstructionLength'] as int
                : int.tryParse(
                    result.data['originalInstructionLength']?.toString() ?? '',
                  ),
      ),
    );
  }

  String _projectFailure(ToolResult result) {
    final error = result.errorMessage?.trim();
    // File tools report the resolved agent path, and the artifact validator
    // can return a correction the planner needs for a retry.
    final path = result.data['filePath'];
    final correction = result.data['message'];
    return [
      '${result.toolName} failed${error == null || error.isEmpty ? '' : ': $error'}',
      if (path is String && path.isNotEmpty) 'path: $path',
      if (result.toolName == 'create_artifact' && correction is String)
        correction,
    ].join('\n');
  }

  String? _projectFallback(ToolResult result) {
    if (result.data.isNotEmpty) {
      return '${result.toolName} returned structured result';
    }
    return null;
  }
}
