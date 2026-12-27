import 'dart:io';

import 'package:ai_chat/models/chat_message.dart';
import 'package:ai_chat/models/response/message_content_type.dart';
import 'package:ai_chat/services/artifact/artifact_file_storage_service.dart';
import 'package:ai_chat/services/artifact/artifact_turn_resolver.dart';
import 'package:ai_chat/services/chat_timeline_projection_service.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';

class _CountingStorage extends ArtifactFileStorageService {
  _CountingStorage(Directory root) : super(rootDirectory: root);

  final reads = <String, int>{};
  final statTime = Stopwatch();
  int versions = 0;

  @override
  ArtifactSourceVersion? sourceVersionSync(String relativePath) {
    versions++;
    statTime.start();
    try {
      return super.sourceVersionSync(relativePath);
    } finally {
      statTime.stop();
    }
  }

  @override
  String readArtifactSourceSync(String relativePath) {
    reads.update(relativePath, (n) => n + 1, ifAbsent: () => 1);
    return super.readArtifactSourceSync(relativePath);
  }
}

List<ChatMessage> _turn(int n) => [
      ChatMessage(
        id: 2 * n,
        role: MessageRole.user,
        timestamp: DateTime.utc(2026, 1, 1, 0, n),
        text: 'Question $n',
      ),
      ChatMessage(
        id: 2 * n + 1,
        role: MessageRole.assistant,
        timestamp: DateTime.utc(2026, 1, 1, 0, n, 1),
        text: 'Created',
        contentType: MessageContentType.toolResult,
        payloadJson: {
          'toolName': 'create_visualization',
          'status': 'success',
          'providerCallId': 'call-$n',
          'data': {
            'artifactId': 'reused-id',
            'type': 'html',
            'title': 'Plan $n',
            'sourcePath': '/plan-$n.html',
          },
        },
      ),
    ];

void main() {
  late _CountingStorage storage;
  late ArtifactTurnResolver resolver;
  File plan(int n) => File('${storage.rootDirectory.path}/plan-$n.html');

  setUp(() async {
    final root = await Directory.systemTemp.createTemp('timeline-reads-');
    addTearDown(() => root.delete(recursive: true));
    storage = _CountingStorage(root);
    resolver = ArtifactTurnResolver(fileStorageService: storage);
  });

  test('paging and updates read unchanged source bodies once per conversation',
      () async {
    final timeline = ChatTimelineProjectionService(
      artifactTurnResolver: resolver,
    );
    final history = [for (var i = 0; i < 80; i++) ..._turn(i)];
    final body = '<div>chart</div>' * 1024;
    for (var i = 0; i < 80; i++) {
      plan(i).writeAsStringSync('$i$body');
    }
    final elapsed = Stopwatch()..start();
    var visible = 0;
    for (var step = 0; step < 20; ++step) {
      final snapshot = timeline.build(groupId: 1, messages: [
        ...history.skip(step < 4 ? 120 - 40 * step : 0),
        ChatMessage(
          id: 500,
          role: MessageRole.user,
          text: 'Follow-up $step',
          timestamp: DateTime.utc(2026, 2),
        ),
      ]);
      for (final block in snapshot.assistantBlocks) {
        final artifact = block.artifactProjection;
        if (artifact == null) continue;
        visible++;
        expect(artifact.source, '${artifact.title.substring(5)}$body');
      }
    }
    elapsed.stop();
    final reads = storage.reads.values.fold(0, (sum, count) => sum + count);
    debugPrint('20 history snapshots: $visible cards, $reads source reads, '
        '${elapsed.elapsedMicroseconds} us '
        '(${storage.versions} metadata checks in ${storage.statTime.elapsedMicroseconds} us)');
    expect(visible, 1480);
    expect(reads, 80);
    timeline.build(groupId: 2, messages: _turn(0));
    timeline.build(groupId: 1, messages: _turn(0));
    expect(storage.reads['/plan-0.html'], 3);
  });

  test('loads same-length edits, replacements, deletions and recreated paths',
      () async {
    final target = plan(1);
    final unchanged = plan(2);
    final history = [..._turn(1), ..._turn(2)];
    target.writeAsStringSync('before');
    unchanged.writeAsStringSync('keep');
    final modified = target.lastModifiedSync();
    // Let the initial versions become eligible for retention.
    await Future<void>.delayed(const Duration(milliseconds: 5));
    List<String?> render() => resolver
        .resolve(messages: history, groupId: 7)
        .map((a) => a.source)
        .toList();
    expect(render(), ['before', 'keep']);
    expect(render(), ['before', 'keep']);
    expect(storage.reads['/plan-1.html'], 1);
    target.writeAsStringSync('edited');
    target.setLastModifiedSync(modified);
    expect(render(), ['edited', 'keep']);
    await Future<void>.delayed(const Duration(milliseconds: 5));
    expect(render(), ['edited', 'keep']);
    final replacement = plan(3)..writeAsStringSync('change');
    replacement.setLastModifiedSync(modified);
    replacement.renameSync(target.path);
    expect(render(), ['change', 'keep']);
    target.deleteSync();
    expect(render(), [null, 'keep']);
    target.writeAsStringSync('reborn');
    expect(render(), ['reborn', 'keep']);
    expect(storage.reads['/plan-2.html'], 1);
  });

  for (final (count, length) in [(129, 10), (24, 192 * 1024)]) {
    test('bounded reuse keeps recent cards when $count files exceed a limit',
        () async {
      final history = [for (var i = 0; i < count; i++) ..._turn(i)];
      for (var i = 0; i < count; i++) {
        plan(i).writeAsStringSync('x' * length);
      }
      await Future<void>.delayed(const Duration(milliseconds: 5));
      for (var i = 0; i < 2; i++) {
        final cards = resolver.resolve(messages: history, groupId: 1);
        expect(cards, hasLength(count));
        expect(cards.map((a) => a.source?.length), everyElement(length));
      }
      expect(storage.reads['/plan-0.html'], 2);
      expect(storage.reads['/plan-${count - 1}.html'], 1);
    });
  }
}
