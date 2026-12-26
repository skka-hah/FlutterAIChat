import 'package:ai_chat/models/tool/tool_result.dart';
import 'package:ai_chat/services/file_tools/file_tool_models.dart';
import 'package:ai_chat/services/file_tools/file_tool_read_formatter.dart';
import 'package:ai_chat/services/tool_result_context_projector.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  String project(String tool, Map<String, dynamic> data) =>
      const ToolResultContextProjector().projectToContextText(ToolResult(
        toolName: tool,
        status: ToolExecutionStatus.success,
        data: data,
      ))!;

  test('Read distinguishes a page, a clipped final line and empty input', () {
    String page(List<String> lines, int start, int total) => project('Read', {
          'filePath': '/notes',
          ...const FileToolReadFormatter()
              .format(
                filePath: '/notes',
                lines: lines,
                startLine: start,
                totalLines: total,
                truncated: lines.isNotEmpty,
              )
              .toJson(),
        });
    final text = page(['地图', 'rain  '], 3, 8);
    expect(text, contains('     3\t地图\n     4\train  \n'));
    expect(text, contains('next Read offset: 4'));
    expect(text, contains('truncated: true'));
    expect(page(['long...'], 8, 8), isNot(contains('next Read offset')));
    expect(page([], 1, 0), contains('empty file'));
    expect(page([], 9, 8), isNot(contains('empty file')));
    expect(project('Write', {'filePath': '/notes', 'content': 'private'}),
        isNot(contains('private')));
  });

  test('uses actual directory, glob and grep output schemas', () {
    const path = '/memories/travel.md';
    const entry = FileToolDirectoryEntry(
        name: 'travel.md', relativePath: path, isDirectory: false);
    const match =
        FileToolGrepMatch(filePath: path, lineNumber: 7, lineText: 'lake');
    expect(
        project('LS', {
          'entries': [entry.toJson()]
        }),
        'file: $path');
    expect(
        project('Glob', {
          'matches': [path]
        }),
        path);
    expect(
        project('Grep', {
          'mode': 'content',
          'files': [],
          'counts': {},
          'matches': [match.toJson()],
        }),
        '$path:7: lake');
    expect(
        project('Grep', {
          'mode': 'files_with_matches',
          'files': [path],
          'counts': {},
          'matches': [],
        }),
        path);
    expect(
        project('Grep', {
          'mode': 'count',
          'files': [],
          'counts': {path: 3},
          'matches': [],
        }),
        '$path: 3');
    expect(project('Glob', {'matches': List.generate(51, (i) => '/$i')}),
        contains('truncated: 50 of 51'));
  });

  test('history preserves source attribution and distinguishes no results', () {
    final text = project('search_chat_history', {
      'query': 'road',
      'matches': [
        for (var i = 0; i < 6; i++)
          {
            'text': 'road $i',
            'role': 'user',
            'timestamp': '2026-01-02',
            'id': i
          },
      ],
    });
    expect(text, contains('6. road 5'));
    expect(text, contains('id: 5, role: user, timestamp: 2026-01-02'));
    expect(project('search_chat_history', {'query': 'road', 'matches': []}),
        contains('matches: empty'));
    expect(project('web_search', {'query': 'news', 'results': []}),
        contains('results: empty'));
  });

  test('partial payload never turns a failed call into a successful result',
      () {
    for (final tool in [
      'Read',
      'generate_image',
      'search_chat_history',
      'create_calendar_event',
      'share_result'
    ]) {
      final result = ToolResult(
        toolName: tool,
        status: ToolExecutionStatus.failure,
        summary: 'done',
        errorMessage: 'test_error',
        data: const {
          'content': 'partial',
          'generatedImages': [{}],
          'matches': [],
          'eventId': 42,
          'shareStatus': 'success',
        },
      );
      expect(const ToolResultContextProjector().projectToContextText(result),
          '$tool failed: test_error');
      expect(result.statusLabel, '失败');
    }
  });

  test('only a matching creation receipt verifies an external action', () {
    final data = {'eventId': 'confirmed-1'};
    expect(
        project('create_calendar_event', data), contains('creation confirmed'));
    expect(
        project('create_reminder', data), contains('completion unconfirmed'));
    expect(
        project('create_calendar_event', {
          ...data,
          'launchMode': 'clipboard_fallback',
        }),
        contains('nothing was created'));
  });

  test('inline artifact availability requires a saved source and identity', () {
    final data = {'artifactId': 'diagram', 'sourcePath': 'diagram.html'};
    expect(
        project('create_artifact', data), contains('inline display in chat'));
    expect(
        project('create_artifact', data), contains('Rendering is unverified'));
    expect(project('create_artifact', {'artifactId': 'diagram'}),
        isNot(contains('inline display')));
    expect(
        project('generate_image', {
          'generatedImages': [
            {'localId': 'a'}
          ]
        }),
        isNot(contains('inline display')));
  });

  test('failed guideline cannot leak partial instructions into the planner',
      () {
    const result = ToolResult(
      toolName: 'create_artifact__guideline',
      status: ToolExecutionStatus.failure,
      data: {'usage': 'partial contract'},
      errorMessage: 'read_failed',
    );

    expect(const ToolResultContextProjector().projectToContextText(result),
        'create_artifact__guideline failed: read_failed');
  });

  test('generate_image projection excludes inline base64 image data', () {
    const projector = ToolResultContextProjector();
    const result = ToolResult(
      toolName: 'generate_image',
      status: ToolExecutionStatus.success,
      summary: '已生成图片',
      data: {
        'prompt': 'A calendar cover',
        'model': 'gpt-image-2',
        'generatedImages': [
          {
            'localId': 'generated-1',
            'fileName': 'generated.png',
            'mimeType': 'image/png',
            'dataUrl': 'data:image/png;base64,AAAA',
          },
        ],
      },
    );

    final projected = projector.projectToContextText(result);

    expect(projected, contains('generate_image generated 1 image'));
    expect(projected, contains('model: gpt-image-2'));
    expect(projected, contains('prompt: A calendar cover'));
    expect(projected, isNot(contains('data:image')));
    expect(projected, isNot(contains('base64')));
    expect(projected, isNot(contains('AAAA')));
  });
}
