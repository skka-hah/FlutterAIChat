import 'dart:async';

import 'package:ai_chat/labs/dsh/dsh_connection_providers.dart';
import 'package:ai_chat/labs/dsh/dsh_settings.dart';
import 'package:ai_chat/labs/dsh/dsh_settings_controller.dart';
import 'package:ai_chat/theme/app_theme.dart';
import 'package:ai_chat/widgets/animations/action_mark.dart';
import 'package:ai_chat/widgets/shared/app_compact_switch.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  const launch = 'https://studio.example.org/?token=sample-only';
  final toggle = find.byKey(const ValueKey('dsh-new-chat-switch'));
  final sheet = find.byKey(const ValueKey('app-bottom-sheet'));
  final disconnect = find.byKey(const ValueKey('dsh-disconnect'));

  Future<ProviderContainer> open(
    WidgetTester tester, {
    Future<void> Function()? verify,
    bool busy = false,
    bool embedded = false,
    double width = 390,
    double scale = 1,
  }) async {
    tester.view.physicalSize = Size(width, 780);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(ProviderScope(
      overrides: [
        dshAndroidHostStatusProvider.overrideWith((ref) async =>
            embedded ? DshHostStatus.ready : DshHostStatus.unsupported),
        dshApiKeyProvider.overrideWith((ref) async => ''),
        dshHostBusyProvider.overrideWithValue(busy),
        dshConnectionVerificationProvider
            .overrideWith((ref) async => verify?.call()),
      ],
      child: MaterialApp(
        theme: scale == 1 ? AppTheme.light() : AppTheme.dark(),
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(context).copyWith(
            textScaler: TextScaler.linear(scale),
            disableAnimations: scale > 1,
          ),
          child: child!,
        ),
        home: const Scaffold(body: Center(child: DshSettings())),
      ),
    ));
    await tester.pumpAndSettle();
    final scope =
        ProviderScope.containerOf(tester.element(find.byType(DshSettings)));
    await tester.tap(find.byKey(const ValueKey('agent-backend-settings')));
    await tester.pumpAndSettle();
    return scope;
  }

  Future<void> edit(WidgetTester tester, String value) async {
    await tester.tap(find.text('DSH 调试连接'));
    await tester.pumpAndSettle();
    expect(sheet, findsOneWidget);
    final field = find.byType(TextField);
    final input = tester.widget<TextField>(field);
    expect(input.obscureText, isTrue);
    expect(input.enableSuggestions, isFalse);
    await tester.enterText(field, value);
    await tester.pumpAndSettle();
  }

  testWidgets('remote address is masked and previewed locally until applied',
      (tester) async {
    final verification = Completer<void>();
    final scope = await open(tester, verify: () => verification.future);
    expect(find.descendant(of: sheet, matching: find.text('此设备不支持端内 DSH')),
        findsOneWidget);
    await edit(tester, 'https://studio.example.org');
    await tester.tap(find.text('应用'));
    await tester.pumpAndSettle();
    expect(find.text('请输入含启动令牌的 DSH 地址'), findsOneWidget);
    expect(scope.read(dshDebugConnectionProvider), isNull);
    await tester.enterText(find.byType(TextField), launch);
    await tester.pumpAndSettle();
    expect(find.text('https://studio.example.org'), findsOneWidget);
    expect(find.text('请输入含启动令牌的 DSH 地址'), findsNothing);
    expect(scope.read(dshDebugConnectionProvider), isNull);
    await tester.tap(find.text('应用'));
    await tester.pump();
    expect(sheet, findsOneWidget);
    expect(find.byType(TextField), findsNothing);
    expect(find.textContaining('sample-only'), findsNothing);
    expect(find.byType(ActionMark), findsOneWidget);
    expect(tester.widget<AppCompactSwitch>(toggle).onChanged, isNull);
    verification.complete();
    await tester.pumpAndSettle();
    expect(find.byType(ActionMark), findsNothing);
    expect(find.text('已验证'), findsOneWidget);
    expect(scope.read(dshDefaultForNewChatsProvider), isFalse);
    await tester.tap(toggle);
    await tester.pumpAndSettle();
    expect(scope.read(dshDefaultForNewChatsProvider), isTrue);
    await tester.tap(disconnect);
    await tester.pumpAndSettle();
    expect(scope.read(dshDebugConnectionProvider), isNull);
    expect(scope.read(dshDefaultForNewChatsProvider), isFalse);
  });

  testWidgets(
      'retry verifies the original host and busy tasks prevent disconnect',
      (tester) async {
    var attempts = 0;
    await open(tester, busy: true, verify: () async {
      if (++attempts == 1) throw Exception('private gateway details');
    });
    await edit(tester, launch);
    await tester.tap(find.text('应用'));
    await tester.pumpAndSettle();
    expect(find.textContaining('private gateway details'), findsNothing);
    expect(find.text('验证失败'), findsOneWidget);
    expect(tester.widget<AppCompactSwitch>(toggle).onChanged, isNull);
    await tester.tap(find.text('重试'));
    await tester.pumpAndSettle();
    expect(attempts, 2);
    expect(find.text('已验证'), findsOneWidget);
    expect(tester.widget<TextButton>(disconnect).onPressed, isNull);
  });

  testWidgets(
      'back abandons a remote draft without leaving the management sheet',
      (tester) async {
    final scope = await open(tester);
    await edit(tester, launch);
    expect(tester.getSize(find.byType(FilledButton)).shortestSide,
        greaterThanOrEqualTo(44));
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(sheet, findsOneWidget);
    expect(find.byType(TextField), findsNothing);
    expect(scope.read(dshDebugConnectionProvider), isNull);
    await tester.tap(find.text('DSH 调试连接'));
    await tester.pumpAndSettle();
    expect(tester.widget<TextField>(find.byType(TextField)).controller!.text,
        isEmpty);
    expect(find.text('https://studio.example.org'), findsNothing);
    await tester.tap(find.text('取消'));
    await tester.pumpAndSettle();
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(sheet, findsNothing);
  });

  testWidgets('both editors can be dismissed with large text and keyboard open',
      (tester) async {
    final scope = await open(tester, width: 320, scale: 2, embedded: true);
    await edit(tester, launch);
    tester.view.viewInsets = const FakeViewPadding(bottom: 300);
    await tester.pumpAndSettle();
    for (final label in ['DSH 启动地址', 'DeepSeek API Key']) {
      if (label == 'DeepSeek API Key') {
        await tester.ensureVisible(find.text(label));
        await tester.tap(find.text(label));
        await tester.pumpAndSettle();
        await tester.enterText(find.byType(TextField), 'cancelled-secret');
      }
      expect(sheet, findsOneWidget);
      expect(find.text(label), findsOneWidget);
      await tester.ensureVisible(find.text('取消'));
      await tester.tap(find.text('取消'));
      await tester.pumpAndSettle();
      expect(scope.read(dshDebugConnectionProvider), isNull);
      expect(find.byType(TextField), findsNothing);
      expect(tester.takeException(), isNull);
    }
  });
}
