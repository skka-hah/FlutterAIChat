import 'package:ai_chat/models/chat/answer_media.dart';
import 'package:flutter_test/flutter_test.dart';

const _photo = '{"type":"photo","id":"abc123def456","caption":"实物局部"}';
const _visual = '{"type":"visualization","id":"force-path","caption":"受力方向"}';

String _fence(String body) => '```answer-media\n$body\n```';

void main() {
  test('closed answer references retain their order and line positions', () {
    final photo = _fence(_photo);
    final source = '概述\n\n$photo\n\n讲到受力方向。\n\n${_fence(_visual)}';
    final references = parseAnswerMediaReferences(source);

    expect(references.map((e) => e.line), [2, 8]);
    expect(
        references.map((e) => e.reference.id), ['abc123def456', 'force-path']);
    expect(references.map((e) => e.reference.kind),
        [AnswerMediaKind.photo, AnswerMediaKind.visualization]);
    expect(references.map((e) => e.reference.caption), ['实物局部', '受力方向']);
  });

  test('examples, quotes, math and unfinished fences cannot claim results', () {
    final example = _fence(_photo);
    final quoted = example.split('\n').map((line) => '> $line').join('\n');
    const math = r'$$';
    final source = [
      '````markdown\n$example\n````',
      quoted,
      '$math\n$example\n$math',
      '```component\n{}\n$example',
      '```answer-media\n$_photo',
    ].join('\n\n');
    expect(parseAnswerMediaReferences(source), isEmpty);
  });

  test('accepts only typed IDs and bounded captions in parsed references', () {
    for (final bad in [
      _photo.replaceFirst('abc123def456', 'https://example.com/photo.jpg'),
      _visual.replaceFirst('force-path', '../force-path'),
      _photo.replaceFirst('实物局部', ''),
      _photo.replaceFirst('实物局部', '字' * 241),
      _visual.replaceFirst('visualization', 'application'),
      _photo.replaceFirst('}', ',"src":"https://example.com/photo.jpg"}'),
    ]) {
      expect(AnswerMediaReference.parse(bad), isNull);
    }
  });
}
