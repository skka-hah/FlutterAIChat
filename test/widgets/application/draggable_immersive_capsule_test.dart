import 'package:ai_chat/theme/app_spacing.dart';
import 'package:ai_chat/theme/app_theme.dart';
import 'package:ai_chat/widgets/application/draggable_immersive_capsule.dart';
import 'package:ai_chat/widgets/shared/app_menu.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

enum _TestAction { reload, viewSource }

void main() {
  final capsuleFinder = find.byKey(const Key('application-immersive-capsule'));
  final inset = AppSpacing.base().sm;

  Future<void> pumpCapsule(
    WidgetTester tester, {
    Size viewportSize = const Size(400, 800),
    EdgeInsets safePadding = const EdgeInsets.only(top: 44, bottom: 34),
    bool disableAnimations = false,
    bool enableIdleFade = true,
    Duration idleFadeDelay = DraggableImmersiveCapsule.defaultIdleFadeDelay,
    ValueChanged<_TestAction>? onMenuSelected,
    VoidCallback? onClose,
    CapsuleDockChangedCallback? onDockChanged,
    VoidCallback? onBackgroundTap,
    VoidCallback? onParentBuild,
    Key? capsuleWidgetKey,
  }) async {
    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.light(),
        home: MediaQuery(
          data: MediaQueryData(
            size: viewportSize,
            padding: safePadding,
            disableAnimations: disableAnimations,
          ),
          child: Align(
            alignment: Alignment.topLeft,
            child: SizedBox(
              width: viewportSize.width,
              height: viewportSize.height,
              child: Scaffold(
                body: Builder(
                  builder: (context) {
                    onParentBuild?.call();
                    return Stack(
                      fit: StackFit.expand,
                      children: [
                        Positioned.fill(
                          child: GestureDetector(
                            key: const Key('background-canvas'),
                            behavior: HitTestBehavior.opaque,
                            onTap: onBackgroundTap,
                            child: const SizedBox.expand(),
                          ),
                        ),
                        DraggableImmersiveCapsule<_TestAction>(
                          key: capsuleWidgetKey,
                          menuItems: const [
                            AppMenuItem(
                              value: _TestAction.reload,
                              label: '重新加载',
                              icon: LucideIcons.refreshCw,
                            ),
                            AppMenuItem(
                              value: _TestAction.viewSource,
                              label: '查看源码',
                              icon: LucideIcons.code,
                            ),
                          ],
                          onMenuSelected: onMenuSelected ?? (_) {},
                          onClose: onClose ?? () {},
                          enableIdleFade: enableIdleFade,
                          idleFadeDelay: idleFadeDelay,
                          onDockChanged: onDockChanged,
                        ),
                      ],
                    );
                  },
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  testWidgets(
      'docks to top-right inside safe area by default and notifies onDockChanged',
      (tester) async {
    const viewport = Size(400, 800);
    const safePadding = EdgeInsets.only(top: 44, right: 12, bottom: 34);
    final events = <({Rect rect, bool isTopRight})>[];

    await pumpCapsule(
      tester,
      viewportSize: viewport,
      safePadding: safePadding,
      onDockChanged: (rect, isTopRight) {
        events.add((rect: rect, isTopRight: isTopRight));
      },
    );
    await tester.pump();

    expect(capsuleFinder, findsOneWidget);
    final rect = tester.getRect(capsuleFinder);
    expect(rect.top, closeTo(safePadding.top + inset, 0.5));
    expect(
      rect.right,
      closeTo(viewport.width - safePadding.right - inset, 0.5),
    );

    expect(events, hasLength(1));
    expect(events.single.isTopRight, isTrue);
    expect(events.single.rect.left, closeTo(rect.left, 0.5));
    expect(events.single.rect.top, closeTo(rect.top, 0.5));
    expect(events.single.rect.width, closeTo(rect.width, 0.5));
    expect(events.single.rect.height, closeTo(rect.height, 0.5));

    // Rebuilding with identical geometry does not emit duplicate notifications.
    await pumpCapsule(
      tester,
      viewportSize: viewport,
      safePadding: safePadding,
      onDockChanged: (rect, isTopRight) {
        events.add((rect: rect, isTopRight: isTopRight));
      },
    );
    await tester.pump();
    expect(events, hasLength(1));
  });

  testWidgets(
      'menu and close buttons preserve >=44x44 targets, semantics, and pass through outside taps',
      (tester) async {
    final semantics = tester.ensureSemantics();
    try {
      final selected = <_TestAction>[];
      var closed = 0;
      var backgroundTaps = 0;

      await pumpCapsule(
        tester,
        onMenuSelected: selected.add,
        onClose: () => closed++,
        onBackgroundTap: () => backgroundTaps++,
      );
      await tester.pump();

      expect(
        tester.getSize(find.byTooltip('更多操作')).shortestSide,
        greaterThanOrEqualTo(44),
      );
      expect(
        tester.getSize(find.byTooltip('退出应用')).shortestSide,
        greaterThanOrEqualTo(44),
      );
      expect(find.bySemanticsLabel('更多操作'), findsOneWidget);
      expect(find.bySemanticsLabel('退出应用'), findsOneWidget);

      // Taps outside the capsule must reach the underlying canvas.
      await tester.tapAt(const Offset(50, 400));
      await tester.pump();
      expect(backgroundTaps, 1);

      // Tapping more opens menu and invokes onMenuSelected.
      await tester.tap(find.byTooltip('更多操作'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('查看源码'));
      await tester.pumpAndSettle();
      expect(selected, [_TestAction.viewSource]);

      // Tapping close invokes onClose.
      await tester.tap(find.byTooltip('退出应用'));
      await tester.pump();
      expect(closed, 1);
    } finally {
      semantics.dispose();
    }
  });

  testWidgets(
      'dragging toward left snaps to left edge, avoids per-frame parent rebuilds/callbacks, and dragging back to top-right restores isTopRight',
      (tester) async {
    const viewport = Size(400, 800);
    const safePadding = EdgeInsets.only(top: 44, left: 8, right: 8, bottom: 34);
    final events = <({Rect rect, bool isTopRight})>[];
    var parentBuilds = 0;
    var closeCount = 0;

    await pumpCapsule(
      tester,
      viewportSize: viewport,
      safePadding: safePadding,
      onClose: () => closeCount++,
      onDockChanged: (rect, isTopRight) {
        events.add((rect: rect, isTopRight: isTopRight));
      },
      onParentBuild: () => parentBuilds++,
    );
    await tester.pump();
    expect(events, hasLength(1));
    expect(events.last.isTopRight, isTrue);
    final buildsBeforeDrag = parentBuilds;

    // Drag across to the left side and downward via incremental pan frames.
    final startCenter = tester.getCenter(capsuleFinder);
    final gesture = await tester.startGesture(startCenter);
    await tester.pump();
    await gesture.moveBy(const Offset(-40, 20));
    await tester.pump();
    await gesture.moveBy(const Offset(-160, 80));
    await tester.pump();
    await gesture.moveBy(const Offset(-30, 40));
    await tester.pump();

    // Neither parent rebuilds nor dock-change callbacks fire during pan frames.
    expect(parentBuilds, buildsBeforeDrag);
    expect(events, hasLength(1));
    expect(closeCount, 0);

    // Release and let the horizontal edge snap settle.
    await gesture.up();
    await tester.pumpAndSettle();

    final leftRect = tester.getRect(capsuleFinder);
    expect(leftRect.left, closeTo(safePadding.left + inset, 0.5));
    expect(leftRect.top, closeTo(safePadding.top + inset + 140, 1.5));
    expect(events, hasLength(2));
    expect(events.last.isTopRight, isFalse);
    expect(events.last.rect.left, closeTo(safePadding.left + inset, 0.5));
    expect(parentBuilds, buildsBeforeDrag);

    // Drag back to top-right and verify it snaps right and restores isTopRight.
    final leftCenter = tester.getCenter(capsuleFinder);
    final returnGesture = await tester.startGesture(leftCenter);
    await tester.pump();
    await returnGesture.moveBy(const Offset(240, -140));
    await tester.pump();
    await returnGesture.up();
    await tester.pumpAndSettle();

    final topRightRect = tester.getRect(capsuleFinder);
    expect(
      topRightRect.right,
      closeTo(viewport.width - safePadding.right - inset, 0.5),
    );
    expect(topRightRect.top, closeTo(safePadding.top + inset, 1.5));
    expect(events, hasLength(3));
    expect(events.last.isTopRight, isTrue);
  });

  testWidgets('docking on right edge below 100px from safe-top sets isTopRight false',
      (tester) async {
    const safePadding = EdgeInsets.only(top: 40, bottom: 20);
    final events = <({Rect rect, bool isTopRight})>[];

    await pumpCapsule(
      tester,
      safePadding: safePadding,
      onDockChanged: (rect, isTopRight) {
        events.add((rect: rect, isTopRight: isTopRight));
      },
    );
    await tester.pump();
    expect(events.last.isTopRight, isTrue);

    await tester.drag(capsuleFinder, const Offset(0, 180));
    await tester.pumpAndSettle();

    final rect = tester.getRect(capsuleFinder);
    expect(rect.top, greaterThan(safePadding.top + 100));
    expect(events, hasLength(2));
    expect(events.last.isTopRight, isFalse);
  });

  testWidgets('idle fade dims opacity below 0.6 and pointer down restores 1.0',
      (tester) async {
    const delay = Duration(milliseconds: 1200);
    await pumpCapsule(
      tester,
      idleFadeDelay: delay,
    );
    await tester.pump();

    AnimatedOpacity readOpacity() =>
        tester.widget<AnimatedOpacity>(find.byType(AnimatedOpacity));

    expect(readOpacity().opacity, 1.0);

    // Before delay expires, opacity stays 1.0.
    await tester.pump(const Duration(milliseconds: 800));
    expect(readOpacity().opacity, 1.0);

    // Once delay elapses, opacity dims to < 0.6 (0.48).
    await tester.pump(const Duration(milliseconds: 500));
    await tester.pumpAndSettle();
    expect(readOpacity().opacity, lessThan(0.6));
    expect(readOpacity().opacity, closeTo(0.48, 0.01));

    // Pointer down on the drag grip immediately restores opacity to 1.0.
    final gripPoint = tester.getRect(capsuleFinder).centerLeft +
        const Offset(10, 0);
    final down = await tester.startGesture(gripPoint);
    await tester.pump();
    expect(readOpacity().opacity, 1.0);

    // Releasing restarts the idle timer.
    await down.up();
    await tester.pump(const Duration(milliseconds: 800));
    expect(readOpacity().opacity, 1.0);

    await tester.pump(const Duration(milliseconds: 500));
    await tester.pumpAndSettle();
    expect(readOpacity().opacity, lessThan(0.6));

    // Opening the menu restores 1.0 and pauses idle fade until dismissed.
    await tester.tap(find.byTooltip('更多操作'));
    await tester.pumpAndSettle();
    expect(readOpacity().opacity, 1.0);
    await tester.pump(const Duration(milliseconds: 2000));
    expect(readOpacity().opacity, 1.0);

    // Dismissing the menu restarts the idle timer.
    await tester.tapAt(const Offset(20, 400));
    await tester.pumpAndSettle();
    await tester.pump(const Duration(milliseconds: 1300));
    await tester.pumpAndSettle();
    expect(readOpacity().opacity, lessThan(0.6));
  });

  testWidgets('enableIdleFade false keeps capsule at full opacity',
      (tester) async {
    await pumpCapsule(
      tester,
      enableIdleFade: false,
      idleFadeDelay: const Duration(milliseconds: 500),
    );
    await tester.pump(const Duration(seconds: 5));
    await tester.pumpAndSettle();

    final opacity =
        tester.widget<AnimatedOpacity>(find.byType(AnimatedOpacity)).opacity;
    expect(opacity, 1.0);
  });

  testWidgets('viewport rotation preserves docked side and clamps to new safe bounds',
      (tester) async {
    const key = ValueKey('rotatable-capsule');
    final events = <({Rect rect, bool isTopRight})>[];

    // Portrait: dock to left edge near the bottom.
    await pumpCapsule(
      tester,
      capsuleWidgetKey: key,
      viewportSize: const Size(400, 800),
      safePadding: const EdgeInsets.only(top: 44, bottom: 34),
      onDockChanged: (rect, isTopRight) {
        events.add((rect: rect, isTopRight: isTopRight));
      },
    );
    await tester.pump();

    await tester.drag(capsuleFinder, const Offset(-320, 620));
    await tester.pumpAndSettle();
    expect(events.last.isTopRight, isFalse);

    // Rotate to landscape (shorter height, side safe-area insets).
    const landscapeSize = Size(800, 360);
    const landscapePadding = EdgeInsets.only(left: 44, right: 44, bottom: 20);
    await pumpCapsule(
      tester,
      capsuleWidgetKey: key,
      viewportSize: landscapeSize,
      safePadding: landscapePadding,
      onDockChanged: (rect, isTopRight) {
        events.add((rect: rect, isTopRight: isTopRight));
      },
    );
    await tester.pumpAndSettle();

    final rotatedRect = tester.getRect(capsuleFinder);
    expect(rotatedRect.left, closeTo(landscapePadding.left + inset, 0.5));
    expect(
      rotatedRect.bottom,
      lessThanOrEqualTo(landscapeSize.height - landscapePadding.bottom - inset + 0.5),
    );
    expect(events.last.isTopRight, isFalse);
  });

  testWidgets('reduced motion snaps immediately without waiting for spring ticks',
      (tester) async {
    const viewport = Size(400, 800);
    const safePadding = EdgeInsets.only(top: 44, left: 10, right: 10, bottom: 20);
    final events = <({Rect rect, bool isTopRight})>[];

    await pumpCapsule(
      tester,
      viewportSize: viewport,
      safePadding: safePadding,
      disableAnimations: true,
      onDockChanged: (rect, isTopRight) {
        events.add((rect: rect, isTopRight: isTopRight));
      },
    );
    await tester.pump();

    // Drag past midpoint toward left edge and release.
    final gesture = await tester.startGesture(tester.getCenter(capsuleFinder));
    await tester.pump();
    await gesture.moveBy(const Offset(-200, 0));
    await tester.pump();
    await gesture.up();
    await tester.pump();

    // Immediately docked on the left edge on the very next frame.
    final rect = tester.getRect(capsuleFinder);
    expect(rect.left, closeTo(safePadding.left + inset, 0.5));
    expect(events.last.isTopRight, isFalse);
  });
}
