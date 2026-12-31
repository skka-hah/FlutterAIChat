import 'package:ai_chat/theme/app_theme.dart';
import 'package:ai_chat/theme/app_theme_spec.dart';
import 'package:ai_chat/widgets/shared/app_chat_icons.dart';
import 'package:ai_chat/widgets/task_notification_center.dart';
import 'package:flutter/cupertino.dart' show CupertinoIcons;
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

void main() {
  const first = TaskNotificationItem(
    id: 'turn/89',
    conversationTitle: '发布复核',
    status: TaskNotificationStatus.completed,
    unread: true,
    preview: '已经检查了变更范围。',
  );
  const second = TaskNotificationItem(
    id: 'turn/53',
    conversationTitle: '客户会议',
    status: TaskNotificationStatus.confirmation,
    unread: true,
  );
  const third = TaskNotificationItem(
    id: 'turn/42',
    conversationTitle: '周末安排',
    status: TaskNotificationStatus.question,
    unread: false,
  );

  testWidgets('unread bell opens on tap and shows only unread ordered entries',
      (tester) async {
    final selections = <TaskNotificationItem?>[];
    await _pump(tester, [first, second, third], selections);

    final button = find.byType(TaskNotificationButton);
    expect(tester.getSize(button).shortestSide, greaterThanOrEqualTo(44));
    expect(find.byIcon(LucideIcons.bell), findsOneWidget);
    expect(find.text('全部通知'), findsNothing);
    expect(find.byTooltip('未读通知，2 条'), findsOneWidget);
    expect(find.text('2'), findsOneWidget);
    expect(find.text('发布复核'), findsNothing);

    await tester.tap(button);
    await tester.pumpAndSettle();
    expect(find.text('未读通知'), findsOneWidget);
    _expectNoticeTypography(tester, '发布复核', '已完成 · 已经检查了变更范围。');
    expect(find.byIcon(CupertinoIcons.checkmark_circle), findsNothing);
    expect(find.byIcon(CupertinoIcons.exclamationmark_circle), findsNothing);
    expect(find.byIcon(AppChatIcon.pending.icon), findsNothing);
    expect(find.text('待确认'), findsOneWidget);
    // Read items are excluded from the unread notification sheet.
    expect(find.text('周末安排'), findsNothing);
    expect(find.text('待回复'), findsNothing);
    expect(tester.getTopLeft(find.text('发布复核')).dy,
        lessThan(tester.getTopLeft(find.text('客户会议')).dy));
    expect(selections, isEmpty);

    await tester.tap(find.text('客户会议'));
    await tester.pumpAndSettle();
    expect(selections, [same(second)]);
    expect(find.text('待确认'), findsNothing);
  });

  testWidgets('closing the notifications leaves the unread count to the caller',
      (tester) async {
    final selections = <TaskNotificationItem?>[];
    await _pump(tester, [first], selections);

    final button = find.byTooltip('未读通知，1 条');
    await tester.tap(button);
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('关闭'));
    await tester.pumpAndSettle();

    expect(selections, [null]);
    expect(button, findsOneWidget);
    expect(find.text('发布复核'), findsNothing);
  });

  testWidgets('notification sheet shows empty state when no unread items remain',
      (tester) async {
    final selections = <TaskNotificationItem?>[];
    await _pump(tester, [third], selections);

    await tester.tap(find.byTooltip('未读通知'));
    await tester.pumpAndSettle();
    expect(find.text('暂无未读通知'), findsOneWidget);
    expect(selections, isEmpty);
  });

  testWidgets('large type on a narrow screen keeps distant updates reachable',
      (tester) async {
    final selections = <TaskNotificationItem?>[];
    final items = [
      for (var i = 0; i < 17; i++)
        TaskNotificationItem(
          id: 'turn/$i',
          conversationTitle: '需要续接的较长工作会话名称 $i',
          status: TaskNotificationStatus.completed,
          unread: true,
          preview: '夜间汇总的结果已经保存到对应会话，可以打开会话查看。',
        ),
    ];
    await _pump(
      tester,
      items,
      selections,
      size: const Size(320, 640),
      scale: 2,
      theme: AppThemeSpec.builtInThemes().last,
    );
    await tester.tap(find.byTooltip('未读通知，17 条'));
    await tester.pumpAndSettle();
    _expectNoticeTypography(
      tester,
      items.first.conversationTitle,
      '已完成 · ${items.first.preview}',
    );

    final last = find.byKey(ValueKey(items.last.id));
    await tester.scrollUntilVisible(last, 300, maxScrolls: 20);
    await tester.tap(last);
    await tester.pumpAndSettle();
    expect(selections, [same(items.last)]);
    expect(tester.takeException(), isNull);
  });
}

void _expectNoticeTypography(
  WidgetTester tester,
  String title,
  String details,
) {
  final titleText = find.text(title);
  final detailsText = find.descendant(
    of: find.ancestor(
      of: titleText,
      matching: find.byType(TaskNotificationContent),
    ),
    matching: find.text(details),
  );
  expect(titleText, findsOneWidget);
  expect(detailsText, findsOneWidget);

  final titleWidget = tester.widget<Text>(titleText);
  final detailsWidget = tester.widget<Text>(detailsText);
  expect(titleWidget.maxLines, 1);
  expect(detailsWidget.maxLines, 2);
  expect(titleWidget.overflow, TextOverflow.ellipsis);
  expect(detailsWidget.overflow, TextOverflow.ellipsis);
  final sheetTheme = Theme.of(tester.element(detailsText)).bottomSheetTheme;
  final background =
      sheetTheme.modalBackgroundColor ?? sheetTheme.backgroundColor!;
  for (final widget in [titleWidget, detailsWidget]) {
    final ink = widget.style!.color!.computeLuminance();
    final paper = background.computeLuminance();
    final contrast =
        ink > paper ? (ink + .05) / (paper + .05) : (paper + .05) / (ink + .05);
    expect(contrast, greaterThanOrEqualTo(4.5));
  }
}

Future<void> _pump(
  WidgetTester tester,
  List<TaskNotificationItem> items,
  List<TaskNotificationItem?> selections, {
  Size size = const Size(390, 844),
  double scale = 1,
  AppThemeSpec? theme,
}) async {
  tester.view.devicePixelRatio = 1;
  tester.view.physicalSize = size;
  addTearDown(() {
    tester.view.resetPhysicalSize();
    tester.view.resetDevicePixelRatio();
  });
  await tester.pumpWidget(
    MaterialApp(
      theme: AppTheme.fromSpec(theme ?? AppThemeSpec.light()),
      builder: (context, child) => MediaQuery(
        data: MediaQuery.of(context)
            .copyWith(textScaler: TextScaler.linear(scale)),
        child: child!,
      ),
      home: Scaffold(
        body: Builder(
          builder: (context) => TaskNotificationButton(
            unreadCount: items.where((item) => item.unread).length,
            onPressed: () async {
              selections
                  .add(await showTaskNotificationCenter(context, items: items));
            },
          ),
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();
}
