import 'package:ai_chat/theme/app_theme.dart';
import 'package:ai_chat/theme/app_motion.dart';
import 'package:ai_chat/widgets/shared/app_bottom_sheet.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('AppBottomSheet', () {
    testWidgets('sheet extends through the bottom safe area', (tester) async {
      const simulatedBottomInset = 34.0;
      tester.view.devicePixelRatio = 1;
      tester.view.viewPadding =
          const FakeViewPadding(bottom: simulatedBottomInset);
      tester.view.padding = const FakeViewPadding(bottom: simulatedBottomInset);
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(tester.view.resetViewPadding);
      addTearDown(tester.view.resetPadding);

      await tester.pumpWidget(
        const _Harness(
          mode: AppBottomSheetMode.fixed80,
          body: SizedBox.expand(
            key: ValueKey('safe-content'),
            child: Text('long content'),
          ),
        ),
      );

      await tester.tap(find.text('open'));
      await tester.pumpAndSettle();

      final windowHeight =
          tester.view.physicalSize.height / tester.view.devicePixelRatio;
      final sheetBottom = tester
          .getBottomRight(find.byKey(const ValueKey('app-bottom-sheet')))
          .dy;
      expect(sheetBottom, closeTo(windowHeight, 1));
      final body = find.byKey(const ValueKey('safe-content'));
      expect(tester.getBottomRight(body).dy,
          closeTo(windowHeight - simulatedBottomInset, 1));
    });

    testWidgets('adaptive sheet keeps short content below the 80 percent cap', (
      tester,
    ) async {
      await tester.pumpWidget(
        const _Harness(
          mode: AppBottomSheetMode.adaptive,
          body: SizedBox(
            height: 120,
            child: Text('short content'),
          ),
        ),
      );

      await tester.tap(find.text('open'));
      await tester.pumpAndSettle();

      final windowHeight =
          tester.view.physicalSize.height / tester.view.devicePixelRatio;
      final sheetHeight =
          tester.getSize(find.byKey(const ValueKey('app-bottom-sheet'))).height;

      expect(sheetHeight, lessThan(windowHeight * 0.8));
    });

    testWidgets('fixed80 sheet takes 80 percent of the viewport height', (
      tester,
    ) async {
      await tester.pumpWidget(
        const _Harness(
          mode: AppBottomSheetMode.fixed80,
          body: SizedBox.expand(
            child: Text('long content'),
          ),
        ),
      );

      await tester.tap(find.text('open'));
      await tester.pumpAndSettle();

      final windowHeight =
          tester.view.physicalSize.height / tester.view.devicePixelRatio;
      final sheetHeight =
          tester.getSize(find.byKey(const ValueKey('app-bottom-sheet'))).height;

      expect(sheetHeight, closeTo(windowHeight * 0.8, 2));
    });

    testWidgets('drag handle stays visible after scrolling long body', (
      tester,
    ) async {
      await tester.pumpWidget(
        _Harness(
          mode: AppBottomSheetMode.fixed80,
          body: ListView.builder(
            itemCount: 40,
            itemBuilder: (_, index) => SizedBox(
              height: 56,
              child: Text('item $index'),
            ),
          ),
        ),
      );

      await tester.tap(find.text('open'));
      await tester.pumpAndSettle();

      final handleFinder = find.byKey(
        const ValueKey('app-bottom-sheet-drag-handle'),
      );
      final before = tester.getTopLeft(handleFinder);

      await tester.drag(find.byType(ListView), const Offset(0, -300));
      await tester.pumpAndSettle();

      final after = tester.getTopLeft(handleFinder);
      expect(after.dy, closeTo(before.dy, 1));
      expect(find.text('item 0').hitTestable(), findsNothing);
    });

    testWidgets(
      'scrollable body keeps spacing below drag handle without title',
      (tester) async {
        await tester.pumpWidget(
          _Harness(
            mode: AppBottomSheetMode.fixed80,
            title: null,
            subtitle: null,
            body: ListView.builder(
              itemCount: 20,
              itemBuilder: (_, index) => SizedBox(
                height: 56,
                child: Text('item $index'),
              ),
            ),
          ),
        );

        await tester.tap(find.text('open'));
        await tester.pumpAndSettle();

        final handleBottom = tester
            .getBottomLeft(
              find.byKey(const ValueKey('app-bottom-sheet-drag-handle')),
            )
            .dy;
        final firstItemTop = tester.getTopLeft(find.text('item 0')).dy;

        expect(firstItemTop - handleBottom, greaterThan(0));
      },
    );

    testWidgets('a titled sheet exposes one accessible close action',
        (tester) async {
      await tester.pumpWidget(
        const _Harness(
          mode: AppBottomSheetMode.adaptive,
          body: SizedBox(height: 110),
        ),
      );
      await tester.tap(find.text('open'));
      await tester.pumpAndSettle();
      final close = find.byTooltip('关闭');
      expect(close, findsOneWidget);
      expect(tester.getSize(close).shortestSide, greaterThanOrEqualTo(44));
      final route = ModalRoute.of(tester.element(close))!;
      expect(route.barrierColor!.a, closeTo(.21, .01));
      await tester.tap(close);
      await tester.pumpAndSettle();
      expect(find.byType(AppBottomSheetScaffold), findsNothing);
    });

    testWidgets('a custom header owns its close action', (tester) async {
      await tester.pumpWidget(
        const _Harness(
          mode: AppBottomSheetMode.adaptive,
          title: null,
          subtitle: null,
          body: Row(children: [Text('附件'), AppSheetCloseButton()]),
        ),
      );
      await tester.tap(find.text('open'));
      await tester.pumpAndSettle();
      expect(find.byTooltip('关闭'), findsOneWidget);
    });

    testWidgets('a covered sheet cannot dismiss the dialog above it',
        (tester) async {
      await tester.pumpWidget(_Harness(
        mode: AppBottomSheetMode.adaptive,
        body: Builder(
          builder: (context) => TextButton(
            onPressed: () => showDialog<void>(
              context: context,
              builder: (_) => const AlertDialog(title: Text('确认操作')),
            ),
            child: const Text('继续'),
          ),
        ),
      ));
      await tester.tap(find.text('open'));
      await tester.pumpAndSettle();
      final close = tester.widget<IconButton>(find.byType(IconButton));
      await tester.tap(find.text('继续'));
      await tester.pumpAndSettle();
      close.onPressed!();
      await tester.pumpAndSettle();
      expect(find.text('确认操作'), findsOneWidget);
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(find.byTooltip('关闭').hitTestable(), findsOneWidget);
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(find.byType(AppBottomSheetScaffold), findsNothing);
    });

    testWidgets('keyboard and large text preserve both header and content',
        (tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(320, 620);
      tester.platformDispatcher.textScaleFactorTestValue = 2;
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetViewInsets);
      addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
      await tester.pumpWidget(
        const _Harness(
          mode: AppBottomSheetMode.adaptive,
          title: '这个对话有比较长的标题',
          subtitle: '对话中的文字很长时，仍然可以查看提示和操作内容。',
          body: SingleChildScrollView(child: Text('继续编辑')),
        ),
      );
      await tester.tap(find.text('open'));
      await tester.pumpAndSettle();
      tester.view.viewInsets = const FakeViewPadding(bottom: 300);
      await tester.pumpAndSettle();
      expect(find.byTooltip('关闭').hitTestable(), findsOneWidget);
      expect(find.text('继续编辑').hitTestable(), findsOneWidget);
      expect(
          tester.getBottomLeft(find.text('继续编辑')).dy, lessThanOrEqualTo(320));
      expect(tester.takeException(), isNull);
    });

    testWidgets('tapping barrier dismisses sheet', (tester) async {
      await tester.pumpWidget(
        const _Harness(
          mode: AppBottomSheetMode.adaptive,
          body: SizedBox(height: 120, child: Text('short content')),
        ),
      );

      await tester.tap(find.text('open'));
      await tester.pumpAndSettle();

      expect(find.byKey(const ValueKey('app-bottom-sheet')), findsOneWidget);

      await tester.tapAt(const Offset(20, 20));
      await tester.pumpAndSettle();

      expect(find.byKey(const ValueKey('app-bottom-sheet')), findsNothing);
    });

    testWidgets(
        'a long explanation scrolls without displacing the close action or body',
        (tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(390, 844);
      addTearDown(tester.view.reset);
      await tester.pumpWidget(_Harness(
        mode: AppBottomSheetMode.adaptive,
        title: '查看附件',
        subtitle: '文档内容较长，只展示实际发送给模型的部分。' * 40,
        body: const SizedBox(height: 140, child: Text('附件正文')),
      ));
      await tester.tap(find.text('open'));
      await tester.pumpAndSettle();
      final close = find.byTooltip('关闭');
      final body = find.text('附件正文');
      final closeBefore = tester.getRect(close);
      final bodyBefore = tester.getRect(body);
      expect(body.hitTestable(), findsOneWidget);
      await tester.drag(
          find.byType(SingleChildScrollView), const Offset(0, -240));
      await tester.pumpAndSettle();
      expect(find.text('查看附件').hitTestable(), findsNothing);
      expect(tester.getRect(body), bodyBefore);
      expect(tester.getRect(close), closeBefore);
      await tester.tap(close);
      await tester.pumpAndSettle();
      expect(find.byType(AppBottomSheetScaffold), findsNothing);
    });

    testWidgets(
        'a short sheet uses its actual height for dragging and avoids side insets',
        (tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(620, 390);
      tester.view.viewPadding = const FakeViewPadding(left: 42, right: 24);
      tester.view.padding = const FakeViewPadding(left: 42, right: 24);
      addTearDown(tester.view.reset);
      await tester.pumpWidget(const _Harness(
        mode: AppBottomSheetMode.adaptive,
        body: SizedBox(height: 92),
      ));
      await tester.tap(find.text('open'));
      await tester.pumpAndSettle();

      final sheet =
          tester.getRect(find.byKey(const ValueKey('app-bottom-sheet')));
      expect(sheet.left, greaterThanOrEqualTo(42));
      expect(sheet.right, lessThanOrEqualTo(620 - 24));
      expect(tester.getSize(find.byType(BottomSheet)).height, sheet.height);
      await tester.timedDrag(
        find.byKey(const ValueKey('app-bottom-sheet-drag-handle')),
        Offset(0, sheet.height * .8),
        const Duration(milliseconds: 600),
      );
      await tester.pumpAndSettle();
      expect(find.byType(AppBottomSheetScaffold), findsNothing);
    });

    for (final mode in AppBottomSheetMode.values) {
      testWidgets('tap above the sheet dismisses it on a phone (${mode.name})',
          (tester) async {
        tester.view.devicePixelRatio = 1;
        tester.view.physicalSize = const Size(390, 844);
        addTearDown(tester.view.resetDevicePixelRatio);
        addTearDown(tester.view.resetPhysicalSize);
        await tester.pumpWidget(_Harness(
          mode: mode,
          body: const SizedBox(height: 120, child: Text('content')),
        ));
        await tester.tap(find.text('open'));
        await tester.pumpAndSettle();

        // A corner tap on a wide screen can miss the entire modal route.
        // Exercise the transparent region within the sheet's horizontal bounds.
        final sheet = find.byKey(const ValueKey('app-bottom-sheet'));
        final top = tester.getRect(sheet).topCenter;
        expect(top.dy, greaterThan(0));
        await tester.tapAt(Offset(top.dx, top.dy / 2));
        await tester.pumpAndSettle();
        expect(sheet, findsNothing);
      });
    }

    testWidgets('dragging down dismisses sheet', (tester) async {
      await tester.pumpWidget(
        _Harness(
          mode: AppBottomSheetMode.fixed80,
          body: ListView.builder(
            itemCount: 20,
            itemBuilder: (_, index) => SizedBox(
              height: 56,
              child: Text('item $index'),
            ),
          ),
        ),
      );

      await tester.tap(find.text('open'));
      await tester.pumpAndSettle();

      expect(find.byKey(const ValueKey('app-bottom-sheet')), findsOneWidget);

      await tester.drag(
        find.byKey(const ValueKey('app-bottom-sheet-drag-handle')),
        const Offset(0, 400),
      );
      await tester.pumpAndSettle();

      expect(find.byKey(const ValueKey('app-bottom-sheet')), findsNothing);
    });

    testWidgets('disabling drag keeps the header spacing and close action',
        (tester) async {
      const body = SizedBox(height: 120, child: Text('editor'));
      await tester.pumpWidget(const _Harness(
        mode: AppBottomSheetMode.adaptive,
        subtitle: null,
        body: body,
      ));
      final open = find.text('open');
      final handle = find.byKey(const ValueKey('app-bottom-sheet-drag-handle'));
      final sheet = find.byKey(const ValueKey('app-bottom-sheet'));
      final close = find.byTooltip('关闭');
      await tester.tap(open);
      await tester.pumpAndSettle();
      final sheetRect = tester.getRect(sheet);
      final closeRect = tester.getRect(close);
      final dragStart = tester.getCenter(handle);
      final offset = Offset(0, sheetRect.height * .8);
      await tester.dragFrom(dragStart, offset);
      await tester.pumpAndSettle();
      expect(sheet, findsNothing);

      final dismissed = showAppBottomSheet<void>(
        context: tester.element(open),
        mode: AppBottomSheetMode.adaptive,
        title: 'Title',
        enableDrag: false,
        body: body,
      );
      await tester.pumpAndSettle();
      expect(handle, findsNothing);
      expect(tester.getRect(sheet), sheetRect);
      expect(tester.getRect(close), closeRect);
      await tester.dragFrom(dragStart, offset);
      await tester.pumpAndSettle();
      expect(tester.getRect(sheet), sheetRect);
      await tester.tap(close);
      await tester.pumpAndSettle();
      expect(sheet, findsNothing);
      await dismissed;
    });

    testWidgets('a non-draggable editor can guard all remaining dismissals',
        (tester) async {
      await tester.pumpWidget(const _Harness(
        mode: AppBottomSheetMode.adaptive,
        body: SizedBox.shrink(),
      ));
      final attempts = <bool>[];
      final dismissed = showAppBottomSheet<void>(
        context: tester.element(find.text('open')),
        mode: AppBottomSheetMode.fixed80,
        title: '编辑',
        enableDrag: false,
        body: PopScope<void>(
          canPop: false,
          onPopInvokedWithResult: (didPop, _) => attempts.add(didPop),
          child: const Text('草稿'),
        ),
      );
      await tester.pumpAndSettle();
      await tester.drag(find.text('编辑'), const Offset(0, 400));
      await tester.pumpAndSettle();
      expect(attempts, isEmpty);
      await tester.tap(find.byTooltip('关闭'));
      await tester.pumpAndSettle();
      await tester.tapAt(const Offset(400, 20));
      await tester.pumpAndSettle();
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(attempts, [false, false, false]);
      expect(find.text('草稿'), findsOneWidget);

      Navigator.pop(tester.element(find.text('草稿')));
      await tester.pumpAndSettle();
      await dismissed;
      expect(attempts.last, isTrue);
      expect(find.byType(AppBottomSheetScaffold), findsNothing);
    });

    testWidgets('sheet animation style follows app motion tokens',
        (tester) async {
      await tester.pumpWidget(
        const _Harness(
          mode: AppBottomSheetMode.adaptive,
          body: SizedBox(height: 120, child: Text('short content')),
        ),
      );

      await tester.tap(find.text('open'));
      await tester.pump();

      final route = ModalRoute.of(
        tester.element(find.byKey(const ValueKey('app-bottom-sheet'))),
      );

      expect(route, isA<PopupRoute<void>>());
      final popupRoute = route! as PopupRoute<void>;
      expect(
        popupRoute.transitionDuration,
        AppTheme.light().extension<AppMotion>()!.standard,
      );
      expect(
        popupRoute.reverseTransitionDuration,
        AppTheme.light().extension<AppMotion>()!.quick,
      );
    });
  });
}

class _Harness extends StatelessWidget {
  const _Harness({
    required this.mode,
    required this.body,
    this.title = 'Title',
    this.subtitle = 'Subtitle',
  });

  final AppBottomSheetMode mode;
  final Widget body;
  final String? title;
  final String? subtitle;

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      theme: AppTheme.light(),
      home: Scaffold(
        body: Builder(
          builder: (context) => Center(
            child: TextButton(
              onPressed: () {
                showAppBottomSheet<void>(
                  context: context,
                  mode: mode,
                  title: title,
                  subtitle: subtitle,
                  body: body,
                );
              },
              child: const Text('open'),
            ),
          ),
        ),
      ),
    );
  }
}
