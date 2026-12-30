import 'dart:async';

import 'package:ai_chat/models/chat_group.dart';
import 'package:ai_chat/models/chat_message.dart';
import 'package:ai_chat/models/chat_turn.dart';
import 'package:ai_chat/pages/chat_page.dart';
import 'package:ai_chat/providers/chat_providers.dart';
import 'package:ai_chat/providers/task_notification_navigation_provider.dart';
import 'package:ai_chat/providers/task_notifications.dart';
import 'package:ai_chat/storage/web_chat_storage.dart';
import 'package:ai_chat/theme/app_theme.dart';
import 'package:ai_chat/theme/app_theme_spec.dart';
import 'package:ai_chat/widgets/task_notification_banner.dart';
import 'package:flutter/material.dart';
import 'package:flutter/semantics.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  testWidgets('a live notice appears below the safe inset without moving focus',
      (tester) async {
    final fixture = await _BannerFixture.create(tester);
    final saved = await fixture.createResult('项目回顾', '此前收到的结果');
    fixture.deliver(saved);
    await fixture.mount(realChatPage: true);

    final field = find.byKey(const ValueKey('chat-input-field'));
    await tester.enterText(field, '正在输入的草稿');
    tester.view.viewInsets = const FakeViewPadding(bottom: 280);
    await tester.pumpAndSettle();
    final composerRect = tester.getRect(field);
    final composer = tester.widget<TextField>(field);
    expect(composer.focusNode?.hasFocus, isTrue);
    expect(find.byKey(_bannerKey), findsNothing);

    final recovered = await fixture.createResult('昨日排期', '恢复的个人任务结果');
    fixture.deliver(recovered, announce: false);
    await tester.pumpAndSettle();
    expect(find.byKey(_bannerKey), findsNothing);

    final live = await fixture.createResult('接口联调', '核对接口清单');
    fixture.deliver(live);
    await tester.pumpAndSettle();

    final title = find.text('接口联调');
    expect(title, findsOneWidget);
    final banner = find.byKey(_bannerKey);
    expect(tester.getTopLeft(banner).dy,
        inInclusiveRange(_safeTop, _safeTop + 24));
    expect(find.textContaining('已完成'), findsOneWidget);
    expect(find.textContaining('核对接口清单'), findsOneWidget);
    expect(composer.focusNode?.hasFocus, isTrue);
    expect(find.text('正在输入的草稿'), findsOneWidget);
    expect(tester.getRect(field), composerRect);
    expect(fixture.notices.map((entry) => entry.key),
        [live.key, recovered.key, saved.key]);
    expect(fixture.notices.every((entry) => !entry.isRead), isTrue);
    expect(
      find.descendant(of: banner, matching: find.byType(IconButton)),
      findsNothing,
    );
    await tester.drag(banner, const Offset(-240, 0));
    await tester.pumpAndSettle();
    expect(banner, findsNothing);
    expect(composer.focusNode?.hasFocus, isTrue);
  });

  testWidgets(
      'simultaneous notices advance at four seconds with accessible navigation',
      (tester) async {
    final fixture = await _BannerFixture.create(tester);
    final first = await fixture.createResult('采购进度', '核对采购清单');
    final second = await fixture.createResult('会议安排', '整理会议纪要');
    await fixture.mount(accessibleNavigation: true);

    fixture.deliver(first);
    fixture.deliver(second);
    await tester.pumpAndSettle();
    expect(find.text('采购进度'), findsOneWidget);
    expect(find.text('会议安排'), findsNothing);

    await tester.pump(const Duration(milliseconds: 3400));
    expect(find.text('采购进度'), findsOneWidget);
    await tester.pump(const Duration(milliseconds: 600));
    await tester.pumpAndSettle();
    expect(find.text('采购进度'), findsNothing);
    expect(find.text('会议安排'), findsOneWidget);

    await tester.drag(find.byKey(_bannerKey), const Offset(0, -100));
    await tester.pumpAndSettle();
    expect(find.text('会议安排'), findsNothing);
    final overview = await fixture.scope
        .read(taskNotificationNavigationProvider)
        .loadOverview();
    expect(overview.map((row) => row.notice.key), [second.key, first.key]);
    expect(overview.every((row) => !row.notice.isRead), isTrue);
  });

  for (final (direction, offset) in const [
    ('up', Offset(0, -100)),
    ('left', Offset(-240, 0)),
    ('right', Offset(240, 0)),
  ]) {
    testWidgets('swiping $direction ignores the banner and keeps it unread',
        (tester) async {
      final fixture = await _BannerFixture.create(tester);
      final notice = await fixture.createResult('待核对进度', '核对接口清单');
      await fixture.mount();
      final startingGroup = fixture.scope.read(currentGroupProvider)?.id;
      fixture.deliver(notice);
      await tester.pumpAndSettle();

      final banner = find.byKey(_bannerKey);
      await tester.drag(banner, offset);
      await tester.pumpAndSettle();

      expect(banner, findsNothing);
      expect(fixture.scope.read(currentGroupProvider)?.id, startingGroup);
      expect(fixture.scope.read(chatHistoryTargetProvider), isNull);
      expect(fixture.notices.single.key, notice.key);
      expect(fixture.notices.single.isRead, isFalse);
    });
  }

  testWidgets('downward and short drags return the banner to its position',
      (tester) async {
    final fixture = await _BannerFixture.create(tester);
    final notice = await fixture.createResult('待核对进度', '核对接口清单');
    await fixture.mount();
    fixture.deliver(notice);
    await tester.pumpAndSettle();

    final banner = find.byKey(_bannerKey);
    final restingPosition = tester.getTopLeft(banner);
    for (final drag in [const Offset(0, 100), const Offset(26, 0)]) {
      await tester.drag(banner, drag);
      await tester.pumpAndSettle();
      expect(banner, findsOneWidget);
      expect(tester.getTopLeft(banner), restingPosition);
      expect(fixture.scope.read(chatHistoryTargetProvider), isNull);
      expect(fixture.notices.single.isRead, isFalse);
    }
  });

  testWidgets('cancelling a drag past the threshold restores the same banner',
      (tester) async {
    final fixture = await _BannerFixture.create(tester);
    final notice = await fixture.createResult('待核对进度', '核对接口清单');
    await fixture.mount();
    fixture.deliver(notice);
    await tester.pumpAndSettle();

    final banner = find.byKey(_bannerKey);
    final restingPosition = tester.getTopLeft(banner);
    final gesture = await tester.startGesture(tester.getCenter(banner));
    await gesture.moveBy(const Offset(240, 0));
    await tester.pump();
    expect(tester.getTopLeft(banner).dx, greaterThan(restingPosition.dx + 180));

    await tester.pump(const Duration(seconds: 4));
    expect(banner, findsOneWidget);
    await gesture.cancel();
    await tester.pumpAndSettle();

    expect(tester.getTopLeft(banner), restingPosition);
    expect(fixture.scope.read(chatHistoryTargetProvider), isNull);
    expect(fixture.notices.single.isRead, isFalse);
  });

  testWidgets('screen readers can dismiss a banner and leave it unread',
      (tester) async {
    final fixture = await _BannerFixture.create(tester);
    final notice = await fixture.createResult('待核对进度', '核对接口清单');
    await fixture.mount(accessibleNavigation: true);
    fixture.deliver(notice);
    final semantics = tester.ensureSemantics();
    try {
      await tester.pumpAndSettle();
      final dismissal = find.semantics.byAction(SemanticsAction.dismiss);
      expect(dismissal.evaluate(), hasLength(1));
      tester.semantics.performAction(dismissal, SemanticsAction.dismiss);
      await tester.pumpAndSettle();
    } finally {
      semantics.dispose();
    }

    expect(find.byKey(_bannerKey), findsNothing);
    expect(fixture.scope.read(chatHistoryTargetProvider), isNull);
    expect(fixture.notices.single.isRead, isFalse);
  });

  for (final spec in AppThemeSpec.builtInThemes()) {
    testWidgets('frosted banner stays readable in ${spec.displayName}',
        (tester) async {
      final fixture = await _BannerFixture.create(tester);
      final notice = await fixture.createResult('待核对进度', '核对接口清单');
      await fixture.mount(theme: AppTheme.fromSpec(spec));
      fixture.deliver(notice);
      await tester.pumpAndSettle();

      final banner = find.byKey(_bannerKey);
      final filter = find.ancestor(
        of: banner,
        matching: find.byType(BackdropFilter),
      );
      expect(tester.widget<BackdropFilter>(filter).enabled, isTrue);
      final tint = tester.widget<Material>(banner).color!;
      expect(tint.a, inExclusiveRange(0, 1));
      expect(tint.computeLuminance(), greaterThan(.5));

      final onChat = Color.alphaBlend(tint, spec.chatBackground);
      expect(_contrastRatio(onChat, spec.chatBackground),
          inInclusiveRange(1.15, 1.5));
      for (final ink in [find.text('待核对进度'), find.textContaining('核对接口清单')]) {
        final textWidget = tester.widget<Text>(ink);
        final color = textWidget.style?.color ??
            DefaultTextStyle.of(tester.element(ink)).style.color!;
        // A black patch behind the glass is the lowest possible light surface.
        for (final background in [spec.chatBackground, Colors.black]) {
          final surface = Color.alphaBlend(tint, background);
          expect(_contrastRatio(Color.alphaBlend(color, surface), surface),
              greaterThanOrEqualTo(4.5));
        }
      }
    });
  }

  testWidgets('a drawer and another route keep notifications in the inbox',
      (tester) async {
    final fixture = await _BannerFixture.create(tester);
    final visible = await fixture.createResult('回归结果', '核对回归清单');
    final inDrawer = await fixture.createResult('抽屉期间', '整理抽屉期间的结果');
    final inSettings = await fixture.createResult('设置期间', '整理设置期间的结果');
    await fixture.mount();

    fixture.deliver(visible);
    await tester.pumpAndSettle();
    expect(find.text('回归结果'), findsOneWidget);

    fixture.controlsOpacity.value = 0;
    fixture.deliver(inDrawer);
    await tester.pumpAndSettle();
    expect(find.text('回归结果'), findsNothing);
    expect(find.text('抽屉期间'), findsNothing);
    fixture.controlsOpacity.value = 1;
    await tester.pumpAndSettle();
    expect(find.text('抽屉期间'), findsNothing);

    unawaited(fixture.navigator.currentState!.push<void>(MaterialPageRoute(
      builder: (_) => const Scaffold(body: Text('设置页')),
    )));
    await tester.pumpAndSettle();
    fixture.deliver(inSettings);
    await tester.pumpAndSettle();
    expect(find.text('设置页'), findsOneWidget);
    expect(find.text('设置期间'), findsNothing);
    fixture.navigator.currentState!.pop();
    await tester.pumpAndSettle();
    expect(find.text('设置期间'), findsNothing);
    expect(fixture.notices.map((entry) => entry.key),
        [inSettings.key, inDrawer.key, visible.key]);
    expect(fixture.notices.every((entry) => !entry.isRead), isTrue);
  });

  testWidgets('tapping the banner opens its original result', (tester) async {
    final fixture = await _BannerFixture.create(tester);
    final result = await fixture.createResult('原始会话', '核对联调问题');
    final later = await fixture.createResult('原始会话', '核对上线问题');
    await fixture.mount();

    fixture.deliver(result);
    fixture.deliver(later);
    await tester.pumpAndSettle();
    final originalPreview = find.textContaining('核对联调问题');
    expect(originalPreview, findsOneWidget);
    await tester.tap(originalPreview);
    await tester.pumpAndSettle();

    expect(fixture.scope.read(currentGroupProvider)?.id, result.groupId);
    final target = fixture.scope.read(chatHistoryTargetProvider);
    expect(target?.ready, isTrue);
    expect(target?.messageId, result.messageId);
    expect({
      for (final entry in fixture.notices) entry.key: entry.isRead,
    }, {
      result.key: true,
      later.key: false
    });
    await tester.pumpWidget(const SizedBox.shrink());
  });
}

const _safeTop = 44.0;
const _bannerKey = ValueKey('task-notification-banner');

double _contrastRatio(Color first, Color second) {
  final a = first.computeLuminance() + .05;
  final b = second.computeLuminance() + .05;
  return a >= b ? a / b : b / a;
}

class _BannerFixture {
  _BannerFixture(this.tester, this.scope, this.storage);

  final WidgetTester tester;
  final ProviderContainer scope;
  final WebChatStorage storage;
  final navigator = GlobalKey<NavigatorState>();
  final controlsOpacity = ValueNotifier<double>(1);
  final composerFocus = FocusNode();

  static Future<_BannerFixture> create(WidgetTester tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(390, 844);
    tester.view.viewPadding = const FakeViewPadding(top: _safeTop);
    tester.view.padding = const FakeViewPadding(top: _safeTop);
    SharedPreferences.setMockInitialValues({});
    final preferences = await SharedPreferences.getInstance();
    final storage = WebChatStorage(preferences);
    final scope = ProviderContainer(overrides: [
      databaseProvider.overrideWithValue(storage),
      sharedPreferencesProvider.overrideWithValue(preferences),
    ]);
    final fixture = _BannerFixture(tester, scope, storage);
    addTearDown(() async {
      await tester.pumpWidget(const SizedBox.shrink());
      fixture.composerFocus.dispose();
      fixture.controlsOpacity.dispose();
      scope.dispose();
      tester.view.reset();
    });
    return fixture;
  }

  List<InAppTaskNotice> get notices => scope.read(inAppTaskNoticesProvider);

  Future<void> mount({
    bool realChatPage = false,
    ThemeData? theme,
    bool accessibleNavigation = false,
  }) async {
    await tester.pumpWidget(UncontrolledProviderScope(
      container: scope,
      child: MaterialApp(
        navigatorKey: navigator,
        theme: theme ?? AppTheme.light(),
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(context)
              .copyWith(accessibleNavigation: accessibleNavigation),
          child: child!,
        ),
        home: realChatPage
            ? const ChatPage(title: '聊天')
            : Scaffold(
                body: Stack(
                  fit: StackFit.expand,
                  children: [
                    Align(
                      alignment: Alignment.bottomCenter,
                      child: TextField(focusNode: composerFocus),
                    ),
                    TaskNotificationBanner(controlsOpacity: controlsOpacity),
                  ],
                ),
              ),
      ),
    ));
    await tester.pumpAndSettle();
  }

  Future<InAppTaskNotice> createResult(String title, String subject) async {
    final groups = scope.read(groupsProvider);
    final existing = groups.where((group) => group.title == title).singleOrNull;
    final group = existing ?? ChatGroup(title: title);
    if (existing == null) {
      group.id = await storage.insertGroup(group);
      scope.read(groupsProvider.notifier).setGroups([...groups, group]);
    }
    final groupId = group.id!;
    final createdAt = DateTime(2026, 12, 30, 10);
    final turnId = await storage.insertTurn(ChatTurn(
      groupId: groupId,
      status: ChatTurnStatus.completed,
      userInput: subject,
      createdAt: createdAt,
      completedAt: createdAt,
    ));
    final messageId = await storage.insertMessage(
      ChatMessage(
        text: '结果：$subject',
        role: MessageRole.assistant,
        status: MessageStatus.completed,
        timestamp: createdAt,
        payloadJson: {'agentTurnId': turnId, 'isFinalAnswer': true},
      ),
      groupId,
    );
    return InAppTaskNotice(
      groupId: groupId,
      turnId: turnId,
      kind: InAppTaskNoticeKind.chatCompleted,
      createdAt: createdAt,
      messageId: messageId,
    );
  }

  void deliver(InAppTaskNotice notice, {bool announce = true}) {
    expect(
        scope.read(inAppTaskNoticesProvider.notifier).record(
              notice,
              allowVisibleSuppression: false,
              announce: announce,
            ),
        isTrue);
  }
}
