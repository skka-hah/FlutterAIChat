import 'dart:async';

import 'package:ai_chat/bootstrap/product_composition.dart';
import 'package:ai_chat/labs/dsh/dsh_connection_providers.dart';
import 'package:ai_chat/labs/dsh/dsh_settings_controller.dart';
import 'package:ai_chat/labs/labs_product.dart';
import 'package:ai_chat/models/chat_group.dart';
import 'package:ai_chat/providers/chat_providers.dart';
import 'package:ai_chat/theme/app_theme.dart';
import 'package:ai_chat/theme/app_theme_spec.dart';
import 'package:ai_chat/widgets/shared/app_bottom_sheet.dart';
import 'package:ai_chat/widgets/shared/app_compact_switch.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  final overview = find.byKey(const ValueKey('agent-backend-settings'));
  final toggle = find.byKey(const ValueKey('dsh-new-chat-switch'));
  final start = find.byKey(const ValueKey('dsh-embedded-start'));
  final disconnect = find.byKey(const ValueKey('dsh-disconnect'));
  final close = find.byType(AppSheetCloseButton).last;

  Future<ProviderContainer> pumpLabs(
    WidgetTester tester, {
    DshHostStatus host = DshHostStatus.missing,
    Future<void> Function()? verify,
    double width = 390,
    double scale = 1,
    AppThemeSpec? theme,
    bool reduced = false,
    bool useNativeCredentialStore = false,
  }) async {
    await tester.binding.setSurfaceSize(Size(width, 844));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    SharedPreferences.setMockInitialValues({});
    final scope = ProviderContainer(overrides: [
      ...labsOverrides(),
      if (!useNativeCredentialStore)
        dshSettingsRepositoryProvider
            .overrideWithValue(_MemoryDshSettingsRepository()),
      sharedPreferencesProvider
          .overrideWithValue(await SharedPreferences.getInstance()),
      dshAndroidHostStatusProvider.overrideWith((ref) async => host),
      dshConnectionVerificationProvider.overrideWith((ref) {
        ref.watch(dshDebugConnectionProvider);
        return verify?.call() ?? Future.value();
      }),
    ]);
    addTearDown(scope.dispose);
    await tester.pumpWidget(UncontrolledProviderScope(
      container: scope,
      child: MaterialApp(
        theme: AppTheme.fromSpec(theme ?? AppThemeSpec.light()),
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(context).copyWith(
            textScaler: TextScaler.linear(scale),
            disableAnimations: reduced,
          ),
          child: child!,
        ),
        home: Scaffold(
            body: SingleChildScrollView(
          padding: const EdgeInsets.all(16),
          child: Builder(builder: scope.read(productSettingsProvider)!),
        )),
      ),
    ));
    await tester.pumpAndSettle();
    return scope;
  }

  Future<void> tap(WidgetTester tester, Finder target) async {
    await tester.pumpAndSettle();
    await Scrollable.ensureVisible(tester.element(target), alignment: .45);
    await tester.pump();
    expect(target.hitTestable(), findsOneWidget);
    await tester.tap(target);
    await tester.pumpAndSettle();
  }

  for (final (host, reason) in [
    (DshHostStatus.missing, '此安装包未包含端内 DSH'),
    (DshHostStatus.unsupported, '此设备不支持端内 DSH'),
    (DshHostStatus.invalid, '端内 DSH 文件校验失败'),
  ]) {
    testWidgets(
        'Labs explains ${host.name} while remote setup remains available',
        (tester) async {
      await pumpLabs(tester, host: host);
      expect(find.text(reason), findsOneWidget);
      expect(find.text('本地 Agent'), findsOneWidget);
      await tap(tester, overview);
      expect(tester.widget<AppCompactSwitch>(toggle).onChanged, isNull);
      expect(start, findsNothing);
      expect(find.text('DeepSeek API Key'), findsNothing);
      await tap(tester, find.text('DSH 调试连接'));
      await tester.enterText(
          find.byType(TextField), 'https://invalid.example/');
      await tap(tester, find.text('应用'));
      expect(find.text('请输入含启动令牌的 DSH 地址'), findsOneWidget);
      await tap(tester, find.text('取消'));
      await tap(tester, close);
      expect(find.text(reason), findsOneWidget);
    });
  }

  for (final (index, theme) in AppThemeSpec.builtInThemes().indexed) {
    testWidgets('Labs ${theme.id} handles long hosts, retry and limited motion',
        (tester) async {
      var requests = 0;
      final retry = Completer<void>();
      final scope = await pumpLabs(tester,
          theme: theme,
          width: index.isEven ? 320 : 430,
          scale: 2,
          reduced: true, verify: () async {
        if (requests++ == 0) throw Exception('secret-error');
        await retry.future;
      });
      final draft = ChatGroup(title: '原草稿');
      scope.read(currentGroupProvider.notifier).state = draft;
      await tap(tester, overview);
      await tap(tester, find.text('DSH 调试连接'));
      const host = 'very-long-subdomain-used-by-a-managed-host.example.test';
      await tester.enterText(
          find.byType(TextField), 'https://$host/?token=secret-token');
      await tap(tester, find.text('应用'));
      expect(find.text('验证失败'), findsOneWidget);
      expect(find.textContaining('secret'), findsNothing);
      expect(tester.widget<AppCompactSwitch>(toggle).onChanged, isNull);
      await tap(tester, find.text('重试'));
      expect(find.text('正在验证'), findsOneWidget);
      expect(tester.binding.transientCallbackCount, 0);
      expect(scope.read(defaultChatBackendIdProvider), localAgentBackendId);
      await tap(tester, close);
      expect(find.text('远端 DSH · $host · 正在验证'), findsOneWidget);
      retry.complete();
      await tester.pumpAndSettle();
      expect(find.text('远端 DSH · $host · 已验证'), findsOneWidget);
      expect(scope.read(defaultChatBackendIdProvider), localAgentBackendId);
      await tap(tester, overview);
      await tap(tester, toggle);
      expect(scope.read(defaultChatBackendIdProvider), dshBackendId);
      expect(scope.read(currentGroupProvider), same(draft));
      expect(scope.read(sharedPreferencesProvider).getKeys(), isEmpty);
      await tap(tester, disconnect);
      expect(scope.read(defaultChatBackendIdProvider), localAgentBackendId);
      expect(scope.read(dshDefaultForNewChatsProvider), isFalse);
      expect(scope.read(currentGroupProvider), same(draft));
      expect(tester.takeException(), isNull);
    });
  }

  test('only a verified, current host refreshes its own selected history',
      () async {
    final first = Completer<void>();
    final second = Completer<void>();
    final history = _HistoryProbe();
    final scope = ProviderContainer(overrides: [
      ...labsOverrides(),
      chatControllerProvider.overrideWithValue(history),
      dshConnectionVerificationProvider.overrideWith((ref) {
        final host = ref.watch(dshDebugConnectionProvider)?.origin.host;
        return switch (host) {
          'first.example' => first.future,
          'second.example' => second.future,
          _ => Future<void>.value(),
        };
      }),
    ]);
    addTearDown(scope.dispose);
    final actions = scope.read(dshSettingsControllerProvider.notifier);
    final group = ChatGroup(
      id: 1,
      title: '原对话',
      backendId: dshBackendId,
      backendSessionId: '["https://first.example","session-1"]',
    );
    scope.read(currentGroupProvider.notifier).state = group;
    scope.read(groupsProvider.notifier).setGroups([group]);
    final original =
        DshDebugConnection.fromLaunchUrl('https://first.example/?token=sample');
    final pending = actions.connect(original);
    await actions.disconnect();
    final replacement = actions.connect(
      DshDebugConnection.fromLaunchUrl('https://second.example/?token=sample'),
    );
    first.complete();
    await Future<void>.delayed(Duration.zero);
    expect(scope.read(dshVerifiedProvider), isFalse);
    expect(history.refreshes, 0);
    second.complete();
    await Future.wait([pending, replacement]);
    expect(scope.read(dshVerifiedProvider), isTrue);
    expect(history.refreshes, 0);
    await actions.disconnect();
    await actions.connect(original);
    expect(history.refreshes, 1);
    expect(scope.read(currentGroupProvider), same(group));
    expect(scope.read(defaultChatBackendIdProvider), localAgentBackendId);
  });

  testWidgets('background DSH execution, question and approval hold the host',
      (tester) async {
    final scope = await pumpLabs(tester);
    final actions = scope.read(dshSettingsControllerProvider.notifier);
    final original =
        DshDebugConnection.fromLaunchUrl('https://one.test/?token=a');
    await actions.connect(original);
    scope.read(currentGroupProvider.notifier).state =
        ChatGroup(id: 9, title: '本地');
    scope.read(groupsProvider.notifier).setGroups([
      ChatGroup(id: 1, title: '后台 DSH', backendId: dshBackendId),
      ChatGroup(id: 2, title: '待处理 DSH', backendId: dshBackendId),
    ]);
    final sending = scope.read(chatSendStateForGroupProvider(1).notifier);
    sending.setPhase(ChatSendPhase.streamingResponse);
    await tap(tester, overview);
    expect(tester.widget<TextButton>(disconnect).onPressed, isNull);
    await actions.disconnect();
    expect(scope.read(dshDebugConnectionProvider), same(original));
    sending.setPhase(ChatSendPhase.idle);
    final pending = scope
        .read(chatBackendPendingInteractionsForSessionProvider(2).notifier);
    for (final kind in ['approval', 'question']) {
      pending.state = [
        ChatBackendPendingInteraction(
          reference: ChatBackendInteractionReference(
            backendId: dshBackendId,
            executionId: 'e',
            interactionId: 'i',
            kind: kind,
          ),
          title: kind,
          prompt: '请确认',
        )
      ];
      await tester.pumpAndSettle();
      expect(tester.widget<TextButton>(disconnect).onPressed, isNull);
      await actions.disconnect();
      expect(scope.read(dshDebugConnectionProvider), same(original));
    }
    pending.state = [];
    scope
        .read(chatSendStateForGroupProvider(9).notifier)
        .setPhase(ChatSendPhase.streamingResponse);
    await tester.pumpAndSettle();
    expect(tester.widget<TextButton>(disconnect).onPressed, isNotNull);
    await tap(tester, disconnect);
    expect(scope.read(dshDebugConnectionProvider), isNull);
  });

  testWidgets(
      'slow startup and verification keep one accessible pending action',
      (tester) async {
    const channel = MethodChannel('ai_chat/dsh_android_host');
    final messenger = tester.binding.defaultBinaryMessenger;
    final started = Completer<Map<String, String>>();
    final verified = Completer<void>();
    final calls = <String>[];
    messenger.setMockMethodCallHandler(channel, (call) async {
      calls.add(call.method);
      return started.future;
    });
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
    final scope = await pumpLabs(tester,
        host: DshHostStatus.ready, verify: () => verified.future);
    await tap(tester, overview);
    final progress = find.byKey(const ValueKey('dsh-settings-progress'));
    Future<void> expectPending(String label) async {
      for (final ms in [16, 160, 800]) {
        await tester.pump(Duration(milliseconds: ms));
        expect(find.bySemanticsLabel(RegExp(label)), findsWidgets);
        expect(progress, findsOneWidget);
        expect(calls, ['start']);
        expect(tester.widget<AppCompactSwitch>(toggle).onChanged, isNull);
        expect(scope.read(defaultChatBackendIdProvider), localAgentBackendId);
      }
    }

    // Both taps can reach the same button before its first disabled frame.
    await tester.tap(start);
    await tester.tap(start);
    await expectPending('正在启动端内 DSH');
    expect(tester.widget<TextButton>(start).onPressed, isNotNull);
    expect(
        find.descendant(of: start, matching: find.text('取消')), findsOneWidget);
    started.complete({
      'launchUrl': 'http://127.0.0.1/?token=private-launch-token',
      'hostId': 'test',
      'runId': 'run-test',
    });
    await tester.pump();
    await expectPending('正在验证');
    expect(find.bySemanticsLabel(RegExp('private-launch-token')), findsNothing);
    verified.complete();
    await tester.pumpAndSettle();
    expect(find.bySemanticsLabel(RegExp('已验证')), findsWidgets);
    expect(progress, findsNothing);
    expect(scope.read(dshDefaultForNewChatsProvider), isFalse);
  });

  testWidgets('cancelling startup ignores a late host response',
      (tester) async {
    const channel = MethodChannel('ai_chat/dsh_android_host');
    final messenger = tester.binding.defaultBinaryMessenger;
    final started = Completer<Map<String, String>>();
    final calls = <String>[];
    messenger.setMockMethodCallHandler(channel, (call) async {
      calls.add(call.method);
      if (call.method == 'start') return started.future;
      return null;
    });
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
    final scope = await pumpLabs(tester, host: DshHostStatus.ready);
    await tap(tester, overview);
    await tester.tap(start);
    await tester.pump();
    await tester.pump();
    expect(calls, ['start']);
    await tester.tap(start);
    await tester.pump();
    started.complete({
      'launchUrl': 'http://127.0.0.1/?token=test',
      'hostId': 'test',
      'runId': 'late-run',
    });
    await tester.pumpAndSettle();
    // cancelStart() issues the first stop; when the late start resolves, the
    // controller issues a follow-up stop so the newly spawned daemon is not
    // left orphaned.
    expect(calls, ['start', 'stop', 'stop']);
    expect(scope.read(dshDebugConnectionProvider), isNull);
    expect(scope.read(dshSettingsControllerProvider), DshSettingsAction.idle);
  });

  testWidgets('unreadable credentials can be retried or replaced in place',
      (tester) async {
    const channel = MethodChannel('ai_chat/dsh_android_host');
    final messenger = tester.binding.defaultBinaryMessenger;
    var reads = 0;
    var writes = 0;
    String? stored;
    messenger.setMockMethodCallHandler(channel, (call) async {
      if (call.method == 'readCredential') {
        reads++;
        if (stored == null) throw PlatformException(code: 'credential_failed');
        return stored;
      }
      expect(call.method, 'writeCredential');
      if (++writes == 1) throw PlatformException(code: 'credential_failed');
      stored = call.arguments as String;
      return null;
    });
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
    await pumpLabs(tester,
        host: DshHostStatus.ready, useNativeCredentialStore: true);
    await tap(tester, overview);
    expect(tester.widget<TextButton>(start).onPressed, isNull);
    await tap(tester, find.text('重试读取'));
    expect(reads, 2);
    await tap(tester, find.text('重新输入密钥'));
    final field = find.byType(TextField);
    expect(tester.widget<TextField>(field).controller?.text, isEmpty);
    expect(tester.widget<TextField>(field).obscureText, isTrue);
    await tap(tester, find.text('保存'));
    expect(find.text('请输入新密钥'), findsOneWidget);
    expect(writes, 0);
    await tester.enterText(field, ' replacement ');
    await tap(tester, find.text('保存'));
    expect(
        find.descendant(
          of: find.byType(AppBottomSheetScaffold),
          matching: find.text('密钥保存失败，请重试'),
        ),
        findsOneWidget);
    expect(tester.widget<TextField>(field).controller?.text, ' replacement ');
    await tap(tester, find.text('保存'));
    expect(stored, 'replacement');
    expect(find.text('已设置'), findsOneWidget);
    expect(tester.widget<TextButton>(start).onPressed, isNotNull);
  });

  testWidgets('key editing is separate from starting and stopping the host',
      (tester) async {
    const channel = MethodChannel('ai_chat/dsh_android_host');
    final messenger = tester.binding.defaultBinaryMessenger;
    final calls = <String>[];
    messenger.setMockMethodCallHandler(channel, (call) async {
      calls.add(call.method);
      if (call.method == 'stop') return null;
      expect(call.arguments, {'apiKey': 'test-key'});
      if (calls.length == 1) throw PlatformException(code: 'start_failed');
      return {
        'launchUrl': 'http://127.0.0.1/?token=test',
        'hostId': 'test',
        'runId': 'run-test'
      };
    });
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
    final scope = await pumpLabs(tester, host: DshHostStatus.ready);
    await tap(tester, overview);
    await tap(tester, find.text('DeepSeek API Key'));
    await tester.enterText(find.byType(TextField), ' test-key ');
    await tap(tester, find.text('保存'));
    expect(await scope.read(dshApiKeyProvider.future), 'test-key');
    expect(calls, isEmpty);
    await tap(tester, start);
    expect(find.text('端内 DSH 启动失败，请重试'), findsWidgets);
    expect(tester.widget<AppCompactSwitch>(toggle).onChanged, isNull);
    await tap(tester, start);
    expect(find.text('已验证'), findsOneWidget);
    await tap(tester, disconnect);
    expect(calls, ['start', 'start', 'stop']);
    expect(scope.read(dshDebugConnectionProvider), isNull);
    expect(await scope.read(dshApiKeyProvider.future), 'test-key');
  });
}

class _MemoryDshSettingsRepository implements DshSettingsRepository {
  String _key = '';

  @override
  Future<String> getDshApiKey() async => _key;

  @override
  Future<void> setDshApiKey(String apiKey) async => _key = apiKey;
}

class _HistoryProbe extends Fake implements ChatController {
  int refreshes = 0;

  @override
  Future<void> loadMessages() async {
    refreshes++;
  }
}
