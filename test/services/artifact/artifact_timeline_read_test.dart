import 'dart:io';

import 'package:ai_chat/models/chat_message.dart';
import 'package:ai_chat/models/response/message_content_type.dart';
import 'package:ai_chat/services/artifact/artifact_file_storage_service.dart';
import 'package:ai_chat/services/artifact/artifact_turn_resolver.dart';
import 'package:ai_chat/services/chat_timeline_projection_service.dart';
import 'package:ai_chat/services/tool_presentation_block_projector.dart';
import 'package:ai_chat/services/tool_ui_renderer_registry.dart';
import 'package:ai_chat/widgets/tool_renderers/create_artifact_tool_renderer.dart';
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

  test('application rows use host identities without reading any source', () {
    final timeline = ChatTimelineProjectionService(
      artifactTurnResolver: resolver,
      toolBlockProjector: const ToolPresentationBlockProjector(
        registry: ToolUiRendererRegistry(renderers: [
          CreateArtifactToolUiRenderer.application(),
        ]),
      ),
    );
    const first = '00000000000000000000000000000001';
    const second = '00000000000000000000000000000002';
    ChatMessage created(int id, String instanceId) => _turn(1).last.copyWith(
          id: id,
          payloadJson: {
            'toolName': 'create_application',
            'status': 'success',
            'providerCallId': 'same-call',
            'data': {
              'artifactId': 'notes',
              'title': '笔记',
              'description': '记录想法',
              'type': 'html',
              'instanceId': instanceId,
              'uses': ['chat'],
              'sourcePath': '/workspaces/shared/artifacts/notes-$id.html',
              'groupId': 99,
              'source': '<script>not in chat</script>',
            },
          },
        );
    final messages = [
      _turn(1).first,
      created(3, first),
      created(4, second),
    ];
    for (var pass = 0; pass < 2; pass++) {
      final blocks =
          timeline.build(groupId: 7, messages: messages).assistantBlocks;
      expect(blocks, hasLength(2));
      expect(blocks.map((b) => b.logicalId).toSet(), hasLength(2));
      expect(blocks.map((b) => b.id).toSet(), hasLength(2));
      expect(blocks.map((b) => b.artifactProjection!.instanceId),
          unorderedEquals([first, second]));
      for (final block in blocks) {
        final application = block.artifactProjection!;
        expect(application.groupId, 7);
        expect(application.turnId, '7_2');
        expect(application.description, '记录想法');
        expect(application.uses, ['chat']);
        expect(application.source, isNull);
        expect(block.text, isNull);
        expect(block.payload, isNot(contains('source')));
      }
      expect(storage.versions, 0);
      expect(storage.reads, isEmpty);
    }
    final seed = created(5, first);
    final payload = seed.payloadJson!;
    final data = payload['data'] as Map;
    final invalid = [
      seed.copyWith(contentType: MessageContentType.toolInvocation),
      seed.copyWith(role: MessageRole.system),
      seed.copyWith(payloadJson: {...payload, 'status': 'failure'}),
      seed.copyWith(payloadJson: {...payload, 'toolName': 'Write'}),
      created(6, ''),
      created(7, '../notes'),
      for (final field in [
        {'type': 'svg'},
        {'sourcePath': '/workspaces/../artifacts/notes.html'},
        {'sourcePath': '/memories/notes.html'},
      ])
        seed.copyWith(payloadJson: {
          ...payload,
          'data': {...data, ...field},
        }),
    ];
    expect(resolver.resolve(messages: invalid, groupId: 7), isEmpty);
    final visual = resolver.resolve(messages: [
      seed.copyWith(
          payloadJson: {...payload, 'toolName': 'create_visualization'}),
    ], groupId: 7).single;
    expect(visual.isApplication, isFalse);
    expect(visual.uses, isEmpty);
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
