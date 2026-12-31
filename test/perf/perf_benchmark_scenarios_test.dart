import 'dart:async';

import 'package:ai_chat/bootstrap/app_bootstrap_scope.dart';
import 'package:ai_chat/bootstrap/bootstrap_startup_probe.dart';
import 'package:ai_chat/models/chat/assistant_turn_block.dart';
import 'package:ai_chat/models/chat_group.dart';
import 'package:ai_chat/models/chat_message.dart';
import 'package:ai_chat/providers/chat_providers.dart';
import 'package:ai_chat/services/agent_run_manager.dart';
import 'package:ai_chat/services/artifact/artifact_turn_resolver.dart';
import 'package:ai_chat/services/artifact/artifact_webview_lease_coordinator.dart';
import 'package:ai_chat/services/chat_block_builder.dart';
import 'package:ai_chat/services/chat_timeline_order_anchor_store.dart';
import 'package:ai_chat/services/chat_timeline_projection_service.dart';
import 'package:ai_chat/theme/app_theme.dart';
import 'package:ai_chat/widgets/chat_blocks/artifact_preview_surface.dart';
import 'package:ai_chat/widgets/chat_blocks/final_response_block.dart';
import 'package:ai_chat/widgets/chat_message_list.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:webview_flutter_platform_interface/webview_flutter_platform_interface.dart';

import '../helpers/fake_webview_platform.dart';
import '../support/perf_benchmark_fixture.dart';
import '../support/streaming_timeline_fixture.dart';

class _CountingChatBlockBuilder extends ChatBlockBuilder {
  int builds = 0;

  @override
  List<AssistantTurnBlock> buildAssistantBlocks({
    required List<ChatMessage> messages,
    int? groupId,
  }) {
    builds += 1;
    return super.buildAssistantBlocks(messages: messages, groupId: groupId);
  }
}

void main() {
  group('P1 fixed benchmark scenarios (offline functional & work invariants)',
      () {
    testWidgets('scenario 1: cold_start records ordered monotonic milestones',
        (tester) async {
      final emitted = <Map<String, Object?>>[];
      var tick = 0;
      final probe = BootstrapStartupProbe(
        readElapsedMs: () => tick,
        emit: ({required name, required elapsedMsSinceStart, Object? error}) {
          emitted.add({
            'name': name,
            'elapsedMs': elapsedMsSinceStart,
            'error': error,
          });
        },
      )..mark('bootstrap.start');

      final runtimeCompleter = Completer<Object>();
      await tester.pumpWidget(
        AppBootstrapScope<Object>(
          initializeRuntime: (_) => runtimeCompleter.future,
          startupProbe: probe,
          child: const MaterialApp(
            home: Scaffold(body: Center(child: Text('boot-shell'))),
          ),
        ),
      );
      tick = 45;
      await tester.pump();
      tick = 110;
      probe.mark('bootstrap.composer_editable');
      tick = 160;
      runtimeCompleter.complete(const Object());
      await tester.pump();

      expect(
        emitted.map((e) => e['name']).toList(),
        [
          'bootstrap.start',
          'bootstrap.first_frame',
          'bootstrap.composer_editable',
          'bootstrap.ready',
        ],
      );
      final times = emitted.map((e) => e['elapsedMs']! as int).toList();
      expect(times.first, 0);
      for (var i = 1; i < times.length; i++) {
        expect(times[i], greaterThanOrEqualTo(times[i - 1]));
      }
    });

    testWidgets(
      'scenario 2: long_streaming keeps history builds constant across 120 updates',
      (tester) async {
        final storage = PerfOfflineArtifactStorage();
        final blocks = _CountingChatBlockBuilder();
        final anchors = ChatTimelineOrderAnchorStore();
        final container = ProviderContainer(
          overrides: [
            chatTimelineProjectionServiceProvider.overrideWithValue(
              ChatTimelineProjectionService(
                blockBuilder: blocks,
                orderAnchorStore: anchors,
                artifactTurnResolver:
                    ArtifactTurnResolver(fileStorageService: storage),
              ),
            ),
          ],
        );
        addTearDown(container.dispose);

        container.read(currentGroupProvider.notifier).state =
            ChatGroup(id: 101, title: 'Streaming Benchmark');
        container
            .read(selectedMessagesNotifierProvider)
            .setMessages(streamingTimelineHistory());

        final updates = perfLongStreamingUpdates();
        final expectedFinal = perfLongStreamingMarkdown();
        expect(updates, hasLength(120));
        expect(expectedFinal.length, greaterThan(5000));

        await tester.pumpWidget(
          UncontrolledProviderScope(
            container: container,
            child: MaterialApp(
              theme: AppTheme.light(),
              home: Scaffold(
                body: Consumer(
                  builder: (context, ref, _) {
                    final projection =
                        ref.watch(chatTimelineProjectionProvider);
                    final text = projection.assistantBlocks.isEmpty
                        ? ''
                        : (projection.assistantBlocks.last.text ?? '');
                    return SingleChildScrollView(
                      padding: const EdgeInsets.symmetric(horizontal: 14),
                      child: FinalResponseBlock(
                        title: 'Assistant',
                        text: text,
                        markdownCacheKey: 'perf-stream-1',
                        isStreaming: true,
                      ),
                    );
                  },
                ),
              ),
            ),
          ),
        );

        final stream =
            container.read(selectedRuntimeStreamingPreviewNotifierProvider);
        for (final snapshot in updates) {
          stream.replaceSnapshot(snapshot);
          final projection = container.read(chatTimelineProjectionProvider);
          expect(projection.assistantBlocks.last.text, isNotEmpty);
        }
        await tester.pump();

        final finalProjection = container.read(chatTimelineProjectionProvider);
        expect(finalProjection.assistantBlocks.last.text, expectedFinal);
        // Gate on work rather than wall-clock CPU time.
        expect(blocks.builds, 1);
        expect(storage.readCount, 10);
      },
    );

    testWidgets(
      'scenario 3: long_history_scroll mounts 120 turns / 30 HTML artifacts cleanly',
      (tester) async {
        WebViewPlatform.instance = FakeWebViewPlatform()
          ..javaScriptResultHandler = (js) =>
              js.contains('document.readyState') ? '"complete:true"' : '"ok"';
        final storage = PerfOfflineArtifactStorage();
        final history = perfLongHistoryMessages();
        expect(history, hasLength(270));

        final container = ProviderContainer(
          overrides: [
            artifactFileStorageServiceProvider.overrideWithValue(storage),
          ],
        );
        addTearDown(() async {
          await tester.pumpWidget(const SizedBox.shrink());
          container.dispose();
        });

        container.read(currentGroupProvider.notifier).state =
            ChatGroup(id: 102, title: 'History Benchmark');
        container.read(hasMoreMessagesProvider.notifier).state = false;
        container.read(chatBottomOverlayHeightProvider.notifier).state = 92;

        await tester.pumpWidget(
          UncontrolledProviderScope(
            container: container,
            child: MaterialApp(
              theme: AppTheme.light(),
              home: const Scaffold(body: ChatMessageList()),
            ),
          ),
        );
        container.read(selectedMessagesNotifierProvider).setMessages(history);
        container.read(isInitializingProvider.notifier).state = false;
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 50));

        final scrollController = container.read(scrollControllerProvider);
        expect(scrollController.hasClients, isTrue);

        // Scroll backward through history, then back to latest.
        for (var i = 0; i < 6; i++) {
          await tester.drag(find.byType(ChatMessageList), const Offset(0, 420));
          await tester.pump(const Duration(milliseconds: 50));
        }
        for (var i = 0; i < 6; i++) {
          await tester.drag(
            find.byType(ChatMessageList),
            const Offset(0, -420),
          );
          await tester.pump(const Duration(milliseconds: 50));
        }
        await tester.pumpAndSettle();

        expect(find.byType(ChatMessageList), findsOneWidget);
        expect(storage.readCount, greaterThan(0));
        expect(storage.readCount, lessThanOrEqualTo(30));
      },
      variant: TargetPlatformVariant.mobile(),
    );

    testWidgets(
      'scenario 4: webview_toggle releases all leases across repeated open/close and cancel',
      (tester) async {
        WebViewPlatform.instance = FakeWebViewPlatform()
          ..javaScriptResultHandler = (js) =>
              js.contains('document.readyState') ? '"complete:true"' : '"ok"';
        final leases = ArtifactWebViewLeaseCoordinator(maxMounted: 2);

        const cycles = 5;
        var cancelledCycles = 0;
        for (var i = 0; i < cycles; i++) {
          await tester.pumpWidget(
            MaterialApp(
              home: Scaffold(
                body: ArtifactPreviewSurface(
                  key: ValueKey('toggle-$i'),
                  artifactId: 'toggle-$i',
                  sourcePath: 'inline://toggle-$i',
                  source: perfSampleArtifactHtml('toggle-$i'),
                  leaseCoordinator: leases,
                ),
              ),
            ),
          );
          // Alternate settled cycles and early-cancelled unmount cycles.
          if (i.isOdd) {
            cancelledCycles += 1;
            await tester.pump(const Duration(milliseconds: 10));
          } else {
            await tester.pumpAndSettle();
          }

          await tester.pumpWidget(const MaterialApp(home: Scaffold()));
          await tester.pumpAndSettle();
          expect(
            leases.debugDescribeEntries(),
            isEmpty,
            reason: 'Lease entry leaked after closing cycle $i',
          );
        }

        expect(cancelledCycles, 2);
        expect(leases.debugDescribeEntries(), isEmpty);
      },
      variant: TargetPlatformVariant.mobile(),
    );

    test(
      'scenario 5: concurrent_switch isolates parallel runs and releases cancelled slots',
      () async {
        final manager = AgentRunManager(maxConcurrentRuns: 2);
        final container = ProviderContainer();
        addTearDown(container.dispose);

        final groupA = ChatGroup(id: 201, title: 'Chat A');
        final groupB = ChatGroup(id: 202, title: 'Chat B');
        final groupC = ChatGroup(id: 203, title: 'Chat C');

        final releaseA = Completer<AgentRunOutcome>();
        final startedC = Completer<void>();

        final runA = manager.start(
          groupId: groupA.id!,
          execute: (run) async {
            run.bindTurn(1);
            return releaseA.future;
          },
        )!;
        final runB = manager.start(
          groupId: groupB.id!,
          execute: (run) async {
            run.bindTurn(2);
            await run.cancellationRequested;
            return AgentRunOutcome.cancelled;
          },
        )!;
        final runC = manager.start(
          groupId: groupC.id!,
          execute: (run) async {
            run.bindTurn(3);
            startedC.complete();
            return AgentRunOutcome.completed;
          },
        )!;

        expect(runC.phase, AgentRunPhase.queued);

        // Switch across groups while runs are active and verify per-group preview isolation.
        container.read(currentGroupProvider.notifier).state = groupA;
        container
            .read(selectedRuntimeStreamingPreviewNotifierProvider)
            .replaceSnapshot(
                streamingTimelinePreview('Draft A', streamTurnId: '1'));

        container.read(currentGroupProvider.notifier).state = groupB;
        container
            .read(selectedRuntimeStreamingPreviewNotifierProvider)
            .replaceSnapshot(
                streamingTimelinePreview('Draft B', streamTurnId: '2'));

        container.read(currentGroupProvider.notifier).state = groupA;
        expect(
          container
              .read(selectedRuntimeStreamingPreviewNotifierProvider)
              .state
              .messages
              .single
              .blocks
              .single
              .text,
          'Draft A',
        );

        // Cancel run B; queued run C must immediately acquire the freed slot.
        expect(manager.cancel(runB.runId), isTrue);
        expect(await runB.done, AgentRunOutcome.cancelled);
        await startedC.future;
        expect(await runC.done, AgentRunOutcome.completed);

        releaseA.complete(AgentRunOutcome.completed);
        expect(await runA.done, AgentRunOutcome.completed);
        expect(manager.mainTurnForGroup(groupA.id!), isNull);
        expect(manager.mainTurnForGroup(groupB.id!), isNull);
        expect(manager.mainTurnForGroup(groupC.id!), isNull);
      },
    );
  });
}
