import 'dart:async';

import 'package:ai_chat/services/agent_run_manager.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('detached attempts use unique owners on the shared quota', () async {
    final manager = AgentRunManager(maxConcurrentRuns: 1);
    final finishChat = Completer<AgentRunOutcome>();
    final chat = manager.start(groupId: 1, execute: (_) => finishChat.future)!;
    final first = manager.startDetached(execute: (run) async {
      run.bindTurn(1);
      return AgentRunOutcome.completed;
    });
    final second = manager.startDetached(execute: (run) async {
      run.bindTurn(1);
      return AgentRunOutcome.suspended;
    });
    final rejected = expectLater(second.done, throwsStateError);
    expect(first.groupId, lessThan(-1));
    expect(second.groupId, isNot(first.groupId));
    expect(first.phase, AgentRunPhase.queued);
    expect(second.phase, AgentRunPhase.queued);
    expect(manager.mainTurnForGroup(first.groupId), isNull);
    expect(manager.mainTurnForGroup(second.groupId), isNull);
    expect(manager.mainTurnForGroup(1), same(chat));

    finishChat.complete(AgentRunOutcome.completed);
    expect(await first.done, AgentRunOutcome.completed);
    await rejected;
    expect(manager.mainTurnForGroup(first.groupId), isNull);
    expect(manager.mainTurnForGroup(second.groupId), isNull);
  });

  test('a finished stream ignores late steering but still honors stop',
      () async {
    final manager = AgentRunManager();
    final started = Completer<PlannerRequest>();
    final run = manager.start(
      groupId: 1,
      execute: (run) async {
        final planner = run.beginPlannerRequest();
        planner.finishStream();
        started.complete(planner);
        await planner.cancellationRequested;
        run.endPlannerRequest();
        return AgentRunOutcome.completed;
      },
    )!;
    final request = await started.future;
    await expectLater(
      manager.runChildren(
          parent: run, maxConcurrentChildren: 1, children: [_unexpected]),
      throwsStateError,
    );
    expect(run.plannerRequest, same(request));
    request.interrupt();
    expect(request.isCancellationRequested, isFalse);
    expect(manager.cancel(run.runId), isTrue);
    expect(request.isCancellationRequested, isTrue);
    expect(await run.done, AgentRunOutcome.cancelled);
    expect(run.plannerRequest, isNull);
  });

  test('reserves synchronously and runs different groups in FIFO order',
      () async {
    final manager = AgentRunManager();
    final enteredFirst = Completer<void>();
    final enteredSecond = Completer<void>();
    final firstResult = Completer<AgentRunOutcome>();
    final secondResult = Completer<AgentRunOutcome>();
    final started = <int>[];

    final first = manager.start(
        groupId: 1,
        execute: (run) {
          run.bindTurn(10);
          started.add(run.groupId);
          enteredFirst.complete();
          return firstResult.future;
        })!;
    expect(manager.start(groupId: 1, execute: _unexpected), isNull);
    final second = manager.start(
        groupId: 2,
        execute: (run) {
          started.add(run.groupId);
          enteredSecond.complete();
          return secondResult.future;
        })!;
    final third = manager.start(
        groupId: 3,
        execute: (run) async {
          started.add(run.groupId);
          return AgentRunOutcome.completed;
        })!;
    final fourth = manager.start(
        groupId: 4,
        execute: (run) async {
          started.add(run.groupId);
          return AgentRunOutcome.completed;
        })!;
    final removed = manager.start(groupId: 5, execute: _unexpected)!;

    await Future.wait([enteredFirst.future, enteredSecond.future]);
    expect(started, [1, 2]);
    expect(first.phase, AgentRunPhase.running);
    expect(first.turnId, 10);
    expect(third.phase, AgentRunPhase.queued);
    expect(fourth.phase, AgentRunPhase.queued);
    expect(manager.cancel(removed.runId), isTrue);
    expect(await removed.done, AgentRunOutcome.cancelled);
    expect(manager.mainTurnForGroup(5), isNull);

    firstResult.complete(AgentRunOutcome.completed);
    expect(await first.done, AgentRunOutcome.completed);
    await Future.wait([third.done, fourth.done]);
    expect(started, [1, 2, 3, 4]);
    expect(second.phase, AgentRunPhase.running);
    secondResult.complete(AgentRunOutcome.completed);
    await second.done;
  });

  test('suspension releases capacity and resume gets a new run ID', () async {
    final manager = AgentRunManager(maxConcurrentRuns: 1);
    final first = manager.start(
        groupId: 1,
        execute: (run) async {
          run.bindTurn(10);
          return AgentRunOutcome.suspended;
        })!;
    final enteredSecond = Completer<void>();
    final secondResult = Completer<AgentRunOutcome>();
    final second = manager.start(
        groupId: 2,
        execute: (run) {
          enteredSecond.complete();
          return secondResult.future;
        })!;

    expect(await first.done, AgentRunOutcome.suspended);
    await enteredSecond.future;
    expect(manager.start(groupId: 1, execute: _unexpected), isNull);
    expect(
        manager.resume(groupId: 1, turnId: 11, execute: _unexpected), isNull);
    expect(manager.releaseSuspendedTurn(groupId: 1, turnId: 11), isFalse);

    final abandoned = manager.resume(
      groupId: 1,
      turnId: 10,
      execute: _unexpected,
    )!;
    expect(manager.cancel(abandoned.runId), isTrue);
    expect(await abandoned.done, AgentRunOutcome.cancelled);
    expect(manager.mainTurnForGroup(1), same(first));

    final resumed = manager.resume(
      groupId: 1,
      turnId: 10,
      execute: (run) async {
        expect(run.turnId, 10);
        expect(run.isCancellationRequested, isFalse);
        return AgentRunOutcome.completed;
      },
    )!;
    expect(resumed.runId, isNot(first.runId));
    expect(manager.cancel(first.runId), isFalse);
    expect(
        manager.resume(groupId: 1, turnId: 10, execute: _unexpected), isNull);
    expect(resumed.phase, AgentRunPhase.queued);
    secondResult.complete(AgentRunOutcome.completed);
    await second.done;
    expect(await resumed.done, AgentRunOutcome.completed);
    expect(manager.mainTurnForGroup(1), isNull);
  });

  test('cancellation waits for its own cleanup and leaves other runs active',
      () async {
    final manager = AgentRunManager();
    final firstStarted = Completer<void>();
    final firstSawCancellation = Completer<void>();
    final cleanup = Completer<void>();
    final secondResult = Completer<AgentRunOutcome>();
    final first = manager.start(
        groupId: 1,
        execute: (run) async {
          firstStarted.complete();
          await run.cancellationRequested;
          firstSawCancellation.complete();
          await cleanup.future;
          return AgentRunOutcome.completed;
        })!;
    final second = manager.start(
        groupId: 2,
        execute: (_) {
          return secondResult.future;
        })!;
    final queued = manager.start(
        groupId: 3,
        execute: (_) async {
          return AgentRunOutcome.completed;
        })!;

    await firstStarted.future;
    expect(manager.cancel(first.runId), isTrue);
    expect(manager.cancel(first.runId), isFalse);
    await firstSawCancellation.future;
    expect(first.phase, AgentRunPhase.cancelling);
    expect(queued.phase, AgentRunPhase.queued);
    expect(manager.mainTurnForGroup(1), same(first));
    expect(second.isCancellationRequested, isFalse);

    cleanup.complete();
    expect(await first.done, AgentRunOutcome.cancelled);
    expect(await queued.done, AgentRunOutcome.completed);
    expect(second.phase, AgentRunPhase.running);
    secondResult.complete(AgentRunOutcome.completed);
    await second.done;
  });

  test('an executor failure releases the reservation and scheduler capacity',
      () async {
    final manager = AgentRunManager(maxConcurrentRuns: 1);
    final failure = StateError('execution failed');
    final failed = manager.start(groupId: 1, execute: (_) => throw failure)!;
    final next = manager.start(
        groupId: 2,
        execute: (_) async {
          return AgentRunOutcome.completed;
        })!;

    await expectLater(failed.done, throwsA(same(failure)));
    expect(manager.mainTurnForGroup(1), isNull);
    expect(await next.done, AgentRunOutcome.completed);
  });

  test('children and parent reacquisition share FIFO with one execution slot',
      () async {
    final manager = AgentRunManager(maxConcurrentRuns: 1);
    final childStarted = [Completer<AgentRun>(), Completer<AgentRun>()];
    final finishChild = [Completer<void>(), Completer<void>()];
    final otherStarted = [Completer<void>(), Completer<void>()];
    final finishOther = [Completer<void>(), Completer<void>()];
    final parent = manager.start(
      groupId: 1,
      execute: (run) async {
        run.bindTurn(10);
        await manager.runChildren(
          parent: run,
          maxConcurrentChildren: 2,
          children: List.generate(
              childStarted.length,
              (index) => (child) async {
                    childStarted[index].complete(child);
                    await finishChild[index].future;
                    return AgentRunOutcome.completed;
                  }),
        );
        expect(run.phase, AgentRunPhase.running);
        expect(run.turnId, 10);
        run.beginPlannerRequest();
        run.endPlannerRequest();
        return AgentRunOutcome.completed;
      },
    )!;
    final first = await childStarted[0].future;
    expect(first.groupId, isNot(parent.groupId));
    expect(manager.mainTurnForGroup(first.groupId), isNull);
    expect(parent.phase, AgentRunPhase.waitingForChildren);
    expect(manager.mainTurnForGroup(1), same(parent));
    expect(manager.start(groupId: 1, execute: _unexpected), isNull);
    expect(
        manager.resume(groupId: 1, turnId: 10, execute: _unexpected), isNull);
    for (final invalidParent in [first, parent]) {
      await expectLater(
        manager.runChildren(
            parent: invalidParent,
            maxConcurrentChildren: 1,
            children: [_unexpected]),
        throwsStateError,
      );
    }

    for (var index = 0; index < otherStarted.length; index++) {
      final other = manager.start(
        groupId: index + 2,
        execute: (_) async {
          otherStarted[index].complete();
          await finishOther[index].future;
          return AgentRunOutcome.completed;
        },
      )!;
      finishChild[index].complete();
      await otherStarted[index].future;
      expect(parent.phase, AgentRunPhase.waitingForChildren);
      if (index == 0) expect(childStarted[1].isCompleted, isFalse);
      finishOther[index].complete();
      await other.done;
      if (index == 0) await childStarted[1].future;
    }

    expect(await parent.done, AgentRunOutcome.completed);
    expect(manager.mainTurnForGroup(1), isNull);
  });

  test('two parents make progress within their own child concurrency limits',
      () async {
    final manager = AgentRunManager(maxConcurrentRuns: 2);
    final childStarted =
        List.generate(2, (_) => [Completer<void>(), Completer<void>()]);
    final finishChild =
        List.generate(2, (_) => [Completer<void>(), Completer<void>()]);
    final parents = List.generate(
        2,
        (index) => manager.start(
              groupId: index + 1,
              execute: (run) async {
                await manager.runChildren(
                  parent: run,
                  maxConcurrentChildren: 1,
                  children: List.generate(
                      2,
                      (child) => (_) async {
                            childStarted[index][child].complete();
                            await finishChild[index][child].future;
                            return AgentRunOutcome.completed;
                          }),
                );
                expect(run.phase, AgentRunPhase.running);
                return AgentRunOutcome.completed;
              },
            )!);

    await Future.wait(childStarted.map((children) => children[0].future));
    for (var index = 0; index < parents.length; index++) {
      expect(manager.mainTurnForGroup(index + 1), same(parents[index]));
      expect(parents[index].phase, AgentRunPhase.waitingForChildren);
      expect(childStarted[index][1].isCompleted, isFalse);
    }
    final otherStarted = Completer<void>();
    final finishOther = Completer<void>();
    final other = manager.start(
        groupId: 3,
        execute: (_) async {
          otherStarted.complete();
          await finishOther.future;
          return AgentRunOutcome.completed;
        })!;
    finishChild[0][0].complete();
    await otherStarted.future;
    expect(childStarted[0][1].isCompleted, isFalse);
    finishChild[1][0].complete();
    await childStarted[0][1].future;
    expect(childStarted[1][1].isCompleted, isFalse);
    finishOther.complete();
    await childStarted[1][1].future;
    for (final children in finishChild) {
      children[1].complete();
    }
    expect(await Future.wait(parents.map((parent) => parent.done)),
        everyElement(AgentRunOutcome.completed));
    expect(await other.done, AgentRunOutcome.completed);
  });

  test(
      'stopping a parent cancels its running and queued children before cleanup',
      () async {
    final manager = AgentRunManager(maxConcurrentRuns: 2);
    final started = Completer<AgentRun>();
    final cancelled = Completer<void>();
    final cleanup = Completer<void>();
    var lateStarts = 0;
    Future<AgentRunOutcome> unstarted(AgentRun _) async {
      lateStarts++;
      return AgentRunOutcome.completed;
    }

    final parent = manager.start(
        groupId: 1,
        execute: (run) async {
          await manager.runChildren(
            parent: run,
            maxConcurrentChildren: 2,
            children: [
              (child) async {
                started.complete(child);
                await child.cancellationRequested;
                cancelled.complete();
                await cleanup.future;
                return AgentRunOutcome.completed;
              },
              unstarted,
              unstarted,
            ],
          );
          expect(run.phase, AgentRunPhase.cancelling);
          expect(cleanup.isCompleted, isTrue);
          return AgentRunOutcome.completed;
        })!;
    final finishOther = Completer<AgentRunOutcome>();
    final other =
        manager.start(groupId: 2, execute: (_) => finishOther.future)!;
    final child = await started.future;

    expect(manager.cancel(parent.runId), isTrue);
    await cancelled.future;
    expect(child.phase, AgentRunPhase.cancelling);
    expect(manager.mainTurnForGroup(1), same(parent));
    expect(other.isCancellationRequested, isFalse);
    cleanup.complete();

    expect(await parent.done, AgentRunOutcome.cancelled);
    expect(lateStarts, 0);
    expect(manager.mainTurnForGroup(1), isNull);
    final next = manager.start(
        groupId: 1, execute: (_) async => AgentRunOutcome.completed)!;
    expect(await next.done, AgentRunOutcome.completed);
    finishOther.complete(AgentRunOutcome.completed);
    expect(await other.done, AgentRunOutcome.completed);
  });

  test('stopping a parent queued to reacquire lets it settle without a slot',
      () async {
    final manager = AgentRunManager(maxConcurrentRuns: 1);
    final childStarted = Completer<void>();
    final finishChild = Completer<void>();
    final parent = manager.start(
        groupId: 1,
        execute: (run) async {
          await manager
              .runChildren(parent: run, maxConcurrentChildren: 1, children: [
            (_) async {
              childStarted.complete();
              await finishChild.future;
              return AgentRunOutcome.completed;
            },
          ]);
          expect(run.phase, AgentRunPhase.cancelling);
          return AgentRunOutcome.completed;
        })!;
    await childStarted.future;
    final finishOther = Completer<AgentRunOutcome>();
    final other =
        manager.start(groupId: 2, execute: (_) => finishOther.future)!;
    finishChild.complete();
    await Future<void>.delayed(Duration.zero);
    expect(parent.phase, AgentRunPhase.waitingForChildren);
    expect(other.phase, AgentRunPhase.running);

    expect(manager.cancel(parent.runId), isTrue);
    expect(await parent.done, AgentRunOutcome.cancelled);
    expect(other.phase, AgentRunPhase.running);
    finishOther.complete(AgentRunOutcome.completed);
    expect(await other.done, AgentRunOutcome.completed);
  });

  testWidgets('child deadline also expires work queued behind another group',
      (tester) async {
    final manager = AgentRunManager(maxConcurrentRuns: 1);
    var childStarted = false;
    AgentRunPhase? resumedPhase;
    final parent = manager.start(
        groupId: 1,
        execute: (run) async {
          await manager.runChildren(
            parent: run,
            maxConcurrentChildren: 1,
            timeLimit: const Duration(seconds: 1),
            children: [
              (_) async {
                childStarted = true;
                return AgentRunOutcome.completed;
              }
            ],
          );
          resumedPhase = run.phase;
          return AgentRunOutcome.completed;
        })!;
    final finishOther = Completer<AgentRunOutcome>();
    final other =
        manager.start(groupId: 2, execute: (_) => finishOther.future)!;
    await tester.pump();
    await tester.pump(const Duration(seconds: 1));
    expect(parent.phase, AgentRunPhase.waitingForChildren);
    expect(parent.isCancellationRequested, isFalse);
    expect(other.phase, AgentRunPhase.running);
    finishOther.complete(AgentRunOutcome.completed);
    await tester.pump();

    expect(childStarted, isFalse);
    expect(await parent.done, AgentRunOutcome.completed);
    expect(resumedPhase, AgentRunPhase.running);
  });

  testWidgets(
      'child deadline waits for running cleanup and leaves the parent active',
      (tester) async {
    final manager = AgentRunManager(maxConcurrentRuns: 1);
    final cleanup = Completer<void>();
    var childCancelled = false;
    var secondStarted = false;
    AgentRunPhase? resumedPhase;
    final parent = manager.start(
        groupId: 1,
        execute: (run) async {
          await manager.runChildren(
            parent: run,
            maxConcurrentChildren: 1,
            timeLimit: const Duration(seconds: 1),
            children: [
              (child) async {
                await child.cancellationRequested;
                childCancelled = true;
                await cleanup.future;
                return AgentRunOutcome.completed;
              },
              (_) async {
                secondStarted = true;
                return AgentRunOutcome.completed;
              },
            ],
          );
          resumedPhase = run.phase;
          return AgentRunOutcome.completed;
        })!;
    await tester.pump();
    await tester.pump(const Duration(seconds: 1));
    expect(childCancelled, isTrue);
    expect(parent.phase, AgentRunPhase.waitingForChildren);
    expect(parent.isCancellationRequested, isFalse);
    cleanup.complete();
    await tester.pump();

    expect(secondStarted, isFalse);
    expect(await parent.done, AgentRunOutcome.completed);
    expect(resumedPhase, AgentRunPhase.running);
  });

  test(
      'child failure surfaces after all children settle and the parent resumes',
      () async {
    final manager = AgentRunManager(maxConcurrentRuns: 1);
    final failure = StateError('child failed');
    final otherStarted = Completer<void>();
    final finishOther = Completer<void>();
    final parent = manager.start(
        groupId: 1,
        execute: (run) async {
          await expectLater(
              manager.runChildren(
                parent: run,
                maxConcurrentChildren: 1,
                children: [
                  (_) async => throw failure,
                  (_) async {
                    otherStarted.complete();
                    await finishOther.future;
                    return AgentRunOutcome.completed;
                  },
                ],
              ),
              throwsA(same(failure)));
          expect(finishOther.isCompleted, isTrue);
          expect(run.phase, AgentRunPhase.running);
          return AgentRunOutcome.completed;
        })!;
    await otherStarted.future;
    expect(parent.phase, AgentRunPhase.waitingForChildren);
    finishOther.complete();
    expect(await parent.done, AgentRunOutcome.completed);
  });

  test('releases a suspended turn only when group and turn both match',
      () async {
    final manager = AgentRunManager();
    final run = manager.start(
        groupId: 1,
        execute: (run) async {
          run.bindTurn(10);
          return AgentRunOutcome.suspended;
        })!;

    await run.done;
    expect(manager.releaseSuspendedTurn(groupId: 2, turnId: 10), isFalse);
    expect(manager.releaseSuspendedTurn(groupId: 1, turnId: 10), isTrue);
    expect(manager.releaseSuspendedTurn(groupId: 1, turnId: 10), isFalse);
    final next = manager.start(
        groupId: 1,
        execute: (_) async {
          return AgentRunOutcome.completed;
        })!;
    expect(manager.cancel(run.runId), isFalse);
    expect(await next.done, AgentRunOutcome.completed);
  });
}

Future<AgentRunOutcome> _unexpected(AgentRun run) async {
  fail('Run ${run.runId} should not execute');
}
