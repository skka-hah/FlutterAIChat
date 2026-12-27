import 'dart:convert';

import 'package:ai_chat/models/artifact/artifact_type.dart';
import 'package:ai_chat/models/chat/runtime_streaming_preview_state.dart';
import 'package:ai_chat/models/llm/streaming_message_event.dart';
import 'package:ai_chat/services/artifact/runtime_artifact_preview_parser.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('RuntimeArtifactPreviewParser', () {
    const parser = RuntimeArtifactPreviewParser();

    String arguments(String source) {
      final encoded = jsonEncode(source);
      return '{"source":${encoded.substring(0, encoded.length - 1)}';
    }

    void checkBoundary(String complete, String tail) {
      for (final escaped in [false, true]) {
        String raw(String html) =>
            escaped ? arguments(html).replaceAll('/', r'\/') : arguments(html);
        final boundary = RuntimeArtifactPreviewParser.htmlPreviewBoundary(
            raw('$complete$tail'));
        expect(boundary, complete.isEmpty ? -1 : raw(complete).length,
            reason: 'escaped slashes: $escaped');
      }
    }

    test('looks through comments but never publishes a partial attribute', () {
      const intro = '<p>Ready</p>';
      const comment = '<!-- <script>fake</script><p>not a milestone</p> -->';
      const image = '<img alt="x > y and <script>" src="data:,">';
      const input = "<input title='x > y' type='range'>";
      for (final tail in [
        '<!-- <script>fake</script><p>not a milestone</p>',
        '$comment<img alt="x > y and <script>"',
        "$comment<input title='x > y and </p>",
        '<style>.item::before { content: "</div>" }</style>',
        '<textarea>literal <img alt="x">',
      ]) {
        checkBoundary(intro, tail);
        expect(
            RuntimeArtifactPreviewParser.previewMarkup('$intro$tail'), intro);
      }
      const complete = '$intro$comment$image$input';
      checkBoundary(complete, '<p>');
      expect(RuntimeArtifactPreviewParser.previewMarkup(complete), complete);
    });

    test('resumes after data and executable scripts without forwarding either',
        () {
      const head = '<!doctype html><html><head>';
      const data =
          '<script type="application/json">{"html":"<p>data</p>"}</script>';
      const first = '</head><body><h1>Heading</h1>';
      const code =
          r'''<SCRIPT data-kind="a > b">const s = "<\/script><p>literal</p>";</SCRIPT>''';
      const body = '<p>Body</p>';
      const next = '$head$data$first$code$body';
      checkBoundary('', '$head$data</head><body>');
      checkBoundary('$head$data$first', code);
      checkBoundary(next, '<script>const other = "</p>";');
      expect(
          RuntimeArtifactPreviewParser.previewMarkup('$head$data$first$code'),
          '$head$first');
      expect(
          RuntimeArtifactPreviewParser.previewMarkup(next), '$head$first$body');
      expect(
          RuntimeArtifactPreviewParser.htmlPreviewBoundary(
              '${arguments(next)}","title":"</div>"}'),
          arguments(next).length);
    });

    test('does not advance the timeline on partial script tokens', () {
      const before = '<p>Ready</p>';
      const script = '<script>document.body.innerHTML = "<g></g>";</script>';
      for (var i = 0; i <= script.length; i++) {
        final chunk = script.substring(0, i);
        checkBoundary(before, chunk);
        expect(RuntimeArtifactPreviewParser.previewMarkup('$before$chunk'),
            before);
      }
      checkBoundary(before, '<script>${'x'.padRight(64000, 'a')}</div>');
      checkBoundary('$before$script<p>Next</p>', '<g>');
    });

    test('publishes a closed SVG shape before a group or outer closing tag',
        () {
      const start = '<svg viewBox="0 0 100 80">';
      const path = '$start<path d="M5 5 L70 72"/>';
      const raw =
          r'{"source":"<svg viewBox=\"0 0 100 80\"><path d=\"M5 5 L70 72\"\/>';
      expect(RuntimeArtifactPreviewParser.previewMarkup('$start<path d="M5'),
          isNull);
      expect(RuntimeArtifactPreviewParser.previewMarkup('$path<circle cx="5'),
          path);
      expect(RuntimeArtifactPreviewParser.htmlPreviewBoundary('$raw<circle'),
          raw.length);
      expect(
          RuntimeArtifactPreviewParser.previewMarkup(
              '$path<script>const shape="<circle r=20/>";'),
          path);
    });

    test('defers style-only HTML and retains the last layer during scripts',
        () {
      const preamble = '<style>.sky{color:blue}</style><canvas></canvas>';
      expect(RuntimeArtifactPreviewParser.previewMarkup(preamble), isNull);
      const layer = '$preamble<svg viewBox="0 0 8 8"><g><path d="M0 0"/></g>';
      expect(RuntimeArtifactPreviewParser.previewMarkup('$layer<g><pa'), layer);
      expect(
          RuntimeArtifactPreviewParser.previewMarkup(
              '$layer</svg><SCRIPT>if (1 > 0) render("</g>");'),
          '$layer</svg>');
      const raw = r'{"source":"<p>text<\/p>';
      expect(RuntimeArtifactPreviewParser.htmlPreviewBoundary(raw), raw.length);
    });

    test('parses partial create_visualization arguments into runtime preview', () {
      final preview = parser.parse(
        message: RuntimeStreamingPreviewMessage(
          messageId: 'message_1',
          createdAt: DateTime(2026, 5, 5, 10, 0, 0),
          updatedAt: DateTime(2026, 5, 5, 10, 0, 1),
          blocks: const [],
        ),
        block: RuntimeStreamingPreviewBlock(
          contentBlockId: 'message_1:tool:call_1',
          blockType: StreamingContentBlockType.toolUse,
          toolUseId: 'call_1',
          toolName: 'create_visualization',
          createdAt: DateTime(2026, 5, 5, 10, 0, 0),
          updatedAt: DateTime(2026, 5, 5, 10, 0, 1),
          text:
              '{"id":"sales-dashboard","type":"html","title":"Sales","source":"<style>body{margin:0}</style><div>Hello',
        ),
        turnId: '7_runtime',
      );

      expect(preview, isNotNull);
      expect(preview!.artifactId, 'sales-dashboard');
      expect(preview.title, 'Sales');
      expect(preview.type, ArtifactType.html);
      expect(preview.source, startsWith('<style>body{margin:0}</style>'));
    });

    test('ignores non artifact tool streams', () {
      final preview = parser.parse(
        message: RuntimeStreamingPreviewMessage(
          messageId: 'message_1',
          createdAt: DateTime(2026, 5, 5, 10, 0, 0),
          updatedAt: DateTime(2026, 5, 5, 10, 0, 1),
          blocks: const [],
        ),
        block: RuntimeStreamingPreviewBlock(
          contentBlockId: 'message_1:tool:call_1',
          blockType: StreamingContentBlockType.toolUse,
          toolUseId: 'call_1',
          toolName: 'Write',
          createdAt: DateTime(2026, 5, 5, 10, 0, 0),
          updatedAt: DateTime(2026, 5, 5, 10, 0, 1),
          text: '{"file_path":"a.txt"}',
        ),
        turnId: '7_runtime',
      );

      expect(preview, isNull);
    });
  });
}
