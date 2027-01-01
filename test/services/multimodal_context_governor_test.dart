import 'package:ai_chat/database/database_helper.dart';
import 'package:ai_chat/models/chat/chat_attachment.dart';
import 'package:ai_chat/models/chat_event.dart';
import 'package:ai_chat/models/chat_group.dart';
import 'package:ai_chat/models/chat_message.dart';
import 'package:ai_chat/models/chat_turn.dart';
import 'package:ai_chat/models/context/planner_context_carrier.dart';
import 'package:ai_chat/repositories/chat_event_repository.dart';
import 'package:ai_chat/repositories/chat_turn_repository.dart';
import 'package:ai_chat/repositories/session_context_snapshot_repository.dart';
import 'package:ai_chat/services/chat_service.dart';
import 'package:ai_chat/services/multimodal_context_governor.dart';
import 'package:ai_chat/services/session_context_projector.dart';
import 'package:ai_chat/services/session_context_service.dart';
import 'package:ai_chat/services/session_summary_service.dart';
import 'package:flutter_test/flutter_test.dart';

import 'session_context/session_context_test_support.dart';

ChatAttachment _imageAttachment({
  required String id,
  String fileName = 'chart.png',
  int? width,
  int? height,
  String? localPath,
  String? agentPath,
}) {
  return ChatAttachment.image(
    localId: id,
    fileName: fileName,
    mimeType: 'image/png',
    status: ChatAttachmentStatus.ready,
    localPath: localPath,
    providerFileRefJson: <String, dynamic>{
      'data_url': 'data:image/png;base64,iVBORw0KGgo=',
      if (width != null) 'width': width,
      if (height != null) 'height': height,
      if (agentPath != null) 'agent_path': agentPath,
    },
  );
}

SessionContextTurnSegment _visualSegment({
  required int turnId,
  required List<PlannerContextCarrier> carriers,
}) {
  final tokens = carriers.fold<int>(0, (sum, c) => sum + c.estimatedTokens);
  return SessionContextTurnSegment(
    turnId: turnId,
    messages: const <ChatMessage>[],
    carriers: carriers,
    estimatedTokens: tokens,
  );
}

void main() {
  setUpAll(initSessionContextTestDatabase);

  group('MultimodalContextGovernor.applyHistoryVisualDecay', () {
    const governor = MultimodalContextGovernor();

    test(
        'keeps newest keepRecentVisualTurns visual turns and decays older user '
        'and toolResult images into deterministic stubs', () {
      final oldUserImg = _imageAttachment(
        id: 'old-user',
        fileName: 'wireframe.png',
        width: 1200,
        height: 800,
        localPath: '/workspaces/.default/wireframe.png',
      );
      final oldToolImg = _imageAttachment(
        id: 'old-tool',
        fileName: 'diagram.png',
        width: 640,
        height: 480,
        agentPath: '/workspaces/.default/assets/diagram.png',
      );
      final recentImg1 = _imageAttachment(
        id: 'recent-1',
        fileName: 'screen1.png',
        width: 512,
        height: 512,
        localPath: '/workspaces/.default/screen1.png',
      );
      final recentImg2 = _imageAttachment(
        id: 'recent-2',
        fileName: 'screen2.png',
        width: 512,
        height: 512,
        localPath: '/workspaces/.default/screen2.png',
      );

      final segments = <SessionContextTurnSegment>[
        _visualSegment(
          turnId: 1,
          carriers: [
            SyntheticCarrier.user('Check old design', attachments: [oldUserImg]),
            const RawAssistantCarrier(
              apiStyle: ChatTurnProviderStyle.anthropicMessages,
              rawJson: {
                'role': 'assistant',
                'content': [
                  {'type': 'text', 'text': 'Inspecting diagram'},
                ],
              },
            ),
            SyntheticCarrier.toolResult(
              toolCallId: 'call_1',
              content: 'Read file completed',
              attachments: [oldToolImg],
            ),
          ],
        ),
        _visualSegment(
          turnId: 2,
          carriers: const [SyntheticCarrier.user('Plain text turn')],
        ),
        _visualSegment(
          turnId: 3,
          carriers: [
            SyntheticCarrier.user('Check screen 1', attachments: [recentImg1]),
          ],
        ),
        _visualSegment(
          turnId: 4,
          carriers: [
            SyntheticCarrier.user('Check screen 2', attachments: [recentImg2]),
          ],
        ),
      ];

      final governed = governor.applyHistoryVisualDecay(
        segments,
        keepRecentVisualTurns: 2,
        maxHistoryVisualTokens: 6000,
      );

      expect(governed, hasLength(4));

      // Turn 1 (oldest visual turn) is decayed.
      final decayedUser = governed[0].carriers[0] as SyntheticCarrier;
      expect(decayedUser.attachments, isEmpty);
      expect(
        decayedUser.content,
        contains(
          '[Earlier image attachment omitted to save context: wireframe.png '
          '(1200x800), path: /workspaces/.default/wireframe.png. '
          'Use Read if you need to re-inspect it visually.]',
        ),
      );
      expect(decayedUser.content, isNot(contains('iVBORw0KGgo')));

      // RawAssistantCarrier is untouched.
      expect(governed[0].carriers[1], isA<RawAssistantCarrier>());

      // Tool result image in turn 1 is also decayed.
      final decayedTool = governed[0].carriers[2] as SyntheticCarrier;
      expect(decayedTool.role, SyntheticRole.toolResult);
      expect(decayedTool.toolCallId, 'call_1');
      expect(decayedTool.attachments, isEmpty);
      expect(
        decayedTool.content,
        contains(
          '[Earlier image attachment omitted to save context: diagram.png '
          '(640x480), path: /workspaces/.default/assets/diagram.png. '
          'Use Read if you need to re-inspect it visually.]',
        ),
      );
      expect(governed[0].estimatedTokens, lessThan(segments[0].estimatedTokens));

      // Plain text turn is untouched.
      expect(
        (governed[1].carriers.single as SyntheticCarrier).content,
        'Plain text turn',
      );

      // Turns 3 and 4 (newest 2 visual turns) retain full inline images.
      final keptRecent1 = governed[2].carriers.single as SyntheticCarrier;
      final keptRecent2 = governed[3].carriers.single as SyntheticCarrier;
      expect(keptRecent1.attachments.single.localId, 'recent-1');
      expect(keptRecent2.attachments.single.localId, 'recent-2');
    });

    test('decays turns when maxHistoryVisualTokens budget is exceeded', () {
      // Each 1024x1024 image estimates 85 + 170 * 4 = 765 tokens.
      final img1 = _imageAttachment(
        id: 'img-1',
        fileName: 'first.png',
        width: 1024,
        height: 1024,
        localPath: '/workspaces/.default/first.png',
      );
      final img2 = _imageAttachment(
        id: 'img-2',
        fileName: 'second.png',
        width: 1024,
        height: 1024,
        localPath: '/workspaces/.default/second.png',
      );

      final segments = <SessionContextTurnSegment>[
        _visualSegment(
          turnId: 1,
          carriers: [SyntheticCarrier.user('One', attachments: [img1])],
        ),
        _visualSegment(
          turnId: 2,
          carriers: [SyntheticCarrier.user('Two', attachments: [img2])],
        ),
      ];

      final governed = governor.applyHistoryVisualDecay(
        segments,
        keepRecentVisualTurns: 4,
        maxHistoryVisualTokens: 900,
      );

      final older = governed[0].carriers.single as SyntheticCarrier;
      final newer = governed[1].carriers.single as SyntheticCarrier;
      expect(newer.attachments.single.localId, 'img-2');
      expect(older.attachments, isEmpty);
      expect(older.content, contains('first.png (1024x1024)'));
    });

    test('never leaks host filesystem paths or base64 in decayed stubs', () {
      final hostImg = _imageAttachment(
        id: 'host-img',
        fileName: 'photo.jpg',
        localPath: '/var/mobile/Containers/Data/photo.jpg',
      );
      final segments = <SessionContextTurnSegment>[
        _visualSegment(
          turnId: 1,
          carriers: [SyntheticCarrier.user('', attachments: [hostImg])],
        ),
      ];

      final governed = governor.applyHistoryVisualDecay(
        segments,
        keepRecentVisualTurns: 0,
      );

      final decayed = governed.single.carriers.single as SyntheticCarrier;
      expect(decayed.attachments, isEmpty);
      expect(
        decayed.content,
        '[Earlier image attachment omitted to save context: photo.jpg.]',
      );
      expect(decayed.content, isNot(contains('/var/mobile')));
      expect(decayed.content, isNot(contains('base64')));
    });
  });

  group('MultimodalContextGovernor.formatMediaFactsForSummary', () {
    test('formats deterministic image and document facts without leaking secrets',
        () {
      final facts = MultimodalContextGovernor.formatMediaFactsForSummary([
        _imageAttachment(
          id: 'img-1',
          fileName: 'architecture.png',
          width: 1600,
          height: 900,
          localPath: '/workspaces/.default/architecture.png',
        ),
        ChatAttachment(
          localId: 'doc-1',
          kind: ChatAttachmentKind.document,
          source: ChatAttachmentSource.localFile,
          fileName: 'spec.pdf',
          mimeType: 'application/pdf',
          status: ChatAttachmentStatus.ready,
          localPath: '/tmp/private/spec.pdf',
          providerFileRefJson: const {'text': 'Spec body'},
        ),
      ]);

      expect(
        facts,
        '[Media asset: image, file: architecture.png, dimensions: 1600x900, '
        'path: /workspaces/.default/architecture.png]\n'
        '[Media asset: document, file: spec.pdf]',
      );
      expect(facts, isNot(contains('/tmp/private')));
      expect(facts, isNot(contains('iVBORw0KGgo')));
    });

    test('returns empty string for empty attachments', () {
      expect(
        MultimodalContextGovernor.formatMediaFactsForSummary(const []),
        isEmpty,
      );
    });
  });

  group('SessionContextService multimodal governance integration', () {
    test(
        'buildPlannerCarriers decays older visual history turns while keeping '
        'recent visual turns intact', () async {
      final storage = DatabaseHelper(
        databaseName: 'multimodal_governor_decay_integration_test.db',
      );
      final groupId = await storage.insertGroup(
        ChatGroup(title: 'Multimodal History Decay'),
      );
      final turnRepository = ChatTurnRepository(storage);
      final eventRepository = ChatEventRepository(storage);
      final snapshotRepository = SessionContextSnapshotRepository(storage);

      for (var i = 1; i <= 3; i += 1) {
        final turnId = await turnRepository.createTurn(
          ChatTurn(
            groupId: groupId,
            status: ChatTurnStatus.completed,
            userInput: 'inspect image $i',
          ),
        );
        await eventRepository.appendUserMessage(
          turnId: turnId,
          groupId: groupId,
          content: 'inspect image $i',
          attachments: [
            _imageAttachment(
              id: 'img-$i',
              fileName: 'shot_$i.png',
              width: 800,
              height: 600,
              localPath: '/workspaces/.default/shot_$i.png',
            ),
          ],
        );
      }

      final currentTurnId = await turnRepository.createTurn(
        ChatTurn(
          groupId: groupId,
          status: ChatTurnStatus.running,
          userInput: 'compare all three',
        ),
      );

      final service = SessionContextService(
        chatTurnRepository: turnRepository,
        chatEventRepository: eventRepository,
        snapshotRepository: snapshotRepository,
        chatStorage: storage,
        contextProjector: SessionContextProjector(),
        tokenBudgetService: createTestTokenBudgetService(
          maxContextTokens: 20000,
          reservedOutputTokens: 1000,
          safetyMarginTokens: 500,
        ),
        summaryService: SessionSummaryService(
          summaryGenerator: (_) async => throw UnimplementedError(),
        ),
        chatService: ChatService(llm: FakeBaseLLM()),
      );

      final carriers = await service.buildPlannerCarriers(
        groupId: groupId,
        currentTurnId: currentTurnId,
        currentTurnTranscript: [
          ChatEvent(
            turnId: currentTurnId,
            groupId: groupId,
            sequence: 1,
            eventType: ChatEventType.userMessage,
            role: MessageRole.user,
            content: 'compare all three',
          ),
        ],
        config: ChatConfig(systemPrompt: ''),
      );

      final userCarriers = carriers
          .whereType<SyntheticCarrier>()
          .where((c) => c.role == SyntheticRole.user)
          .toList(growable: false);

      final turn1 = userCarriers.firstWhere(
        (c) => c.content.contains('inspect image 1'),
      );
      final turn2 = userCarriers.firstWhere(
        (c) => c.content.contains('inspect image 2'),
      );
      final turn3 = userCarriers.firstWhere(
        (c) => c.content.contains('inspect image 3'),
      );

      expect(turn1.attachments, isEmpty);
      expect(
        turn1.content,
        contains(
          '[Earlier image attachment omitted to save context: shot_1.png '
          '(800x600), path: /workspaces/.default/shot_1.png. '
          'Use Read if you need to re-inspect it visually.]',
        ),
      );
      expect(turn2.attachments.single.localId, 'img-2');
      expect(turn3.attachments.single.localId, 'img-3');

      await storage.deleteGroup(groupId);
    });

    test(
        'history compaction includes deterministic visual media facts in '
        'messages passed to SessionSummaryService', () async {
      final storage = DatabaseHelper(
        databaseName: 'multimodal_governor_summary_facts_test.db',
      );
      final groupId = await storage.insertGroup(
        ChatGroup(title: 'Multimodal Summary Facts'),
      );
      final turnRepository = ChatTurnRepository(storage);
      final eventRepository = ChatEventRepository(storage);
      final snapshotRepository = SessionContextSnapshotRepository(storage);

      final turn1 = await turnRepository.createTurn(
        ChatTurn(
          groupId: groupId,
          status: ChatTurnStatus.completed,
          userInput: '',
        ),
      );
      await eventRepository.appendUserMessage(
        turnId: turn1,
        groupId: groupId,
        content: '',
        attachments: [
          _imageAttachment(
            id: 'compact-img-1',
            fileName: 'receipt.png',
            width: 1000,
            height: 1400,
            localPath: '/workspaces/.default/receipt.png',
          ),
        ],
      );

      final turn2 = await turnRepository.createTurn(
        ChatTurn(
          groupId: groupId,
          status: ChatTurnStatus.completed,
          userInput: 'follow up',
        ),
      );
      await eventRepository.appendUserMessage(
        turnId: turn2,
        groupId: groupId,
        content: 'follow up',
      );

      var capturedSummaryInput = '';
      final service = SessionContextService(
        chatTurnRepository: turnRepository,
        chatEventRepository: eventRepository,
        snapshotRepository: snapshotRepository,
        chatStorage: storage,
        contextProjector: SessionContextProjector(),
        tokenBudgetService: createTestTokenBudgetService(
          maxContextTokens: 10000,
          reservedOutputTokens: 1000,
          safetyMarginTokens: 500,
        ),
        summaryService: SessionSummaryService(
          summaryGenerator: (messages) async {
            capturedSummaryInput =
                messages.map((m) => m.text).join('\n---\n');
            return 'Summary preserved receipt.png';
          },
        ),
        chatService: ChatService(llm: FakeBaseLLM()),
      );

      final compacted = await service.compactCompletedHistoryForGroup(
        groupId: groupId,
        keepRecentCompletedTurns: 1,
      );

      expect(compacted.didCompactHistory, isTrue);
      expect(
        capturedSummaryInput,
        contains(
          '[Media asset: image, file: receipt.png, dimensions: 1000x1400, '
          'path: /workspaces/.default/receipt.png]',
        ),
      );
      expect(capturedSummaryInput, isNot(contains('iVBORw0KGgo')));

      await storage.deleteGroup(groupId);
    });
  });
}
