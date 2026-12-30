import 'dart:async';

import 'package:ai_chat/bootstrap/app_bootstrap_state.dart';
import 'package:ai_chat/constants/route_constant.dart';
import 'package:ai_chat/models/agent/read_only_subagent.dart';
import 'package:ai_chat/models/debug/debug_cache_panel_projection.dart';
import 'package:ai_chat/models/llm/llm_provider_config.dart';
import 'package:ai_chat/models/llm/llm_provider_model.dart';
import 'package:ai_chat/models/skill/skill_descriptor.dart';
import 'package:ai_chat/models/tool/tool_policy.dart';
import 'package:ai_chat/pages/model_cache_page.dart';
import 'package:ai_chat/pages/settings_page.dart';
import 'package:ai_chat/pages/skill_catalog_page.dart';
import 'package:ai_chat/providers/chat_providers.dart';
import 'package:ai_chat/providers/deep_wiki_connection_provider.dart';
import 'package:ai_chat/providers/follow_up_mode_provider.dart';
import 'package:ai_chat/widgets/settings/settings_theme_selector.dart';
import 'package:ai_chat/theme/app_theme_spec.dart';
import 'package:ai_chat/theme/app_typography.dart';
import 'package:ai_chat/labs/dsh/dsh_connection_providers.dart';
import 'package:ai_chat/labs/labs_product.dart';
import 'package:ai_chat/widgets/shared/app_compact_switch.dart';
import 'package:ai_chat/providers/speech_recognition_providers.dart';
import 'package:ai_chat/repositories/app_settings_repository.dart';
import 'package:ai_chat/repositories/llm_local_defaults.dart';
import 'package:ai_chat/services/debug/llm_cache_stats_service.dart';
import 'package:ai_chat/services/mcp/deep_wiki_connection.dart';
import 'package:ai_chat/services/skills/skill_runtime_service.dart';
import 'package:ai_chat/services/skills/skill_storage_service.dart';
import 'package:ai_chat/theme/app_theme.dart';
import 'package:ai_chat/widgets/animations/action_mark.dart';
import 'package:ai_chat/widgets/debug/model_cache_panel.dart';
import 'package:ai_chat/widgets/shared/app_bottom_sheet.dart';
import 'package:ai_chat/widgets/settings/settings_row.dart';
import 'package:ai_chat/widgets/settings/settings_value_badge.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  testWidgets('subagent parallelism is saved from the inline preference',
      (tester) async {
    final repository = await _buildRepository();
    await _pumpSettingsPage(tester, repository: repository);
    await _settle(tester);
    final row = find.byKey(const ValueKey('settings-row-shell-子任务并行数'));
    expect(find.descendant(of: row, matching: find.text('最多 2 个')),
        findsOneWidget);
    await tester.tap(row);
    await _settle(tester);
    await tester.tap(find.text('最多 1 个'));
    await _settle(tester);
    expect(
        (await repository
            .getAdditionalConfig())[readOnlySubagentParallelismKey],
        '1');
    expect(find.descendant(of: row, matching: find.text('最多 1 个')),
        findsOneWidget);
    await tester.pumpWidget(const SizedBox.shrink());
    await _pumpSettingsPage(tester, repository: repository);
    await _settle(tester);
    expect(find.descendant(of: row, matching: find.text('最多 1 个')),
        findsOneWidget);
  });

  testWidgets('the inline follow-up default persists without a dialog',
      (tester) async {
    final repository = await _buildRepository();
    final preferences = await SharedPreferences.getInstance();
    await _pumpSettingsPage(tester, repository: repository, overrides: [
      sharedPreferencesProvider.overrideWithValue(preferences),
    ]);
    final scope =
        ProviderScope.containerOf(tester.element(find.byType(SettingsPage)));
    expect(scope.read(followUpModeProvider), SendMessageDispatchMode.queue);
    expect(find.byType(Divider), findsNothing);
    final row = find.byKey(const ValueKey('settings-row-shell-回答中发送'));
    expect(tester.getSize(row).height, inInclusiveRange(44, 56));
    expect(find.text('排队'), findsOneWidget);
    expect(find.text('立即引导'), findsNothing);
    await tester.tap(find.text('回答中发送'));
    await _settle(tester);
    expect(find.text('调整当前回答'), findsOneWidget);
    expect(find.text('答完后再处理'), findsOneWidget);
    await tester.tap(find.text('立即引导'));
    await _settle(tester);
    expect(find.byType(BottomSheet), findsNothing);
    expect(scope.read(followUpModeProvider), SendMessageDispatchMode.steer);
    expect(find.text('立即引导'), findsOneWidget);
    expect(find.text('调整当前回答'), findsNothing);
    await tester.pumpWidget(const SizedBox.shrink());
    await _pumpSettingsPage(tester, repository: repository, overrides: [
      sharedPreferencesProvider.overrideWithValue(preferences),
    ]);
    expect(find.text('立即引导'), findsOneWidget);
    await tester.tap(find.text('立即引导'));
    await _settle(tester);
    await tester.tap(find.text('排队'));
    await _settle(tester);
    expect(find.text('排队'), findsOneWidget);
    expect(find.text('立即引导'), findsNothing);
  });

  testWidgets('theme previews wrap for new palettes on narrow screens',
      (tester) async {
    final themes = AppThemeSpec.builtInThemes();
    final third =
        themes.first.copyWith(id: 'third', displayName: '第三套') as AppThemeSpec;
    String? selected;
    await tester.pumpWidget(MaterialApp(
      theme: AppTheme.dark(),
      home: Scaffold(
        body: SizedBox(
            width: 320,
            child: SettingsThemeSelector(
              themes: [...themes, third],
              activeTheme: themes.first,
              onThemeSelected: (id) => selected = id,
            )),
      ),
    ));
    final last = find.byKey(const ValueKey('theme-option-third'));
    final first = find.byKey(ValueKey('theme-option-${themes.first.id}'));
    expect(tester.getRect(last).top, greaterThan(tester.getRect(first).bottom));
    await tester.tap(last);
    await tester.pumpAndSettle();
    expect(selected, third.id);
    expect(tester.takeException(), isNull);
  });

  testWidgets('settings page uses immersive floating header shell',
      (tester) async {
    await tester.binding.setSurfaceSize(const Size(800, 1200));
    addTearDown(() => tester.binding.setSurfaceSize(null));

    final repository = await _buildRepository();

    await _pumpSettingsPage(tester, repository: repository);

    expect(
      find.byKey(const ValueKey('settings-top-overlay-veil')),
      findsOneWidget,
    );
    expect(
      find.byKey(const ValueKey('settings-floating-header')),
      findsOneWidget,
    );
  });

  testWidgets('debug tools live in settings and wait for an idle chat',
      (tester) async {
    await _pumpSettingsPage(tester, repository: await _buildRepository());
    final route = find.text('调试中心');
    await tester.ensureVisible(route);
    await _settle(tester);
    final scope = ProviderScope.containerOf(tester.element(route));
    final state = scope.read(selectedChatSendNotifierProvider);
    state.setPhase(ChatSendPhase.streamingResponse);
    await _settle(tester);
    expect(find.text('回答结束后可用'), findsOneWidget);
    await tester.tap(route);
    await _settle(tester);
    expect(find.text('debug destination'), findsNothing);
    state.setPhase(ChatSendPhase.idle);
    await _settle(tester);
    await tester.tap(route);
    await _settle(tester);
    expect(find.text('debug destination'), findsOneWidget);
  });

  testWidgets('settings page renders grouped overview with current values', (
    tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(800, 1200));
    addTearDown(() => tester.binding.setSurfaceSize(null));

    final repository = await _buildRepository();

    await _pumpSettingsPage(tester, repository: repository);

    expect(find.text('Agent 后端'), findsNothing);
    expect(find.byKey(const ValueKey('agent-backend-settings')), findsNothing);
    expect(find.text('模型与运行时'), findsOneWidget);
    expect(find.text('工具与安全'), findsOneWidget);
    expect(find.text('扩展能力'), findsOneWidget);
    expect(find.text('外观与兼容'), findsOneWidget);
    expect(find.text('模型提供方'), findsOneWidget);
    expect(find.text('主题'), findsOneWidget);
    expect(find.text('模型管理'), findsOneWidget);
    expect(find.text('精选组件'), findsOneWidget);
    expect(find.text('管理 Skills'), findsOneWidget);
    expect(find.text('测试'), findsOneWidget);

    final groupTitle = tester.widget<Text>(find.text('模型与运行时'));
    expect(groupTitle.style?.fontFamily, AppTypography.uiFontFamily);
    expect(groupTitle.style?.fontWeight, FontWeight.w500);
    expect(groupTitle.style?.fontSize, 13);
  });

  testWidgets('model cache is available when the host has a local log',
      (tester) async {
    await tester.binding.setSurfaceSize(const Size(390, 844));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    tester.platformDispatcher.textScaleFactorTestValue = 1.4;
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    final repository = await _buildRepository();
    await _pumpSettingsPage(tester, repository: repository, overrides: [
      modelCacheStatsServiceProvider.overrideWithValue(null),
    ]);
    expect(find.text('模型缓存'), findsNothing);

    await tester.pumpWidget(const SizedBox.shrink());
    final service = _PendingCacheStatsService();
    await _pumpSettingsPage(tester, repository: repository, overrides: [
      modelCacheStatsServiceProvider.overrideWithValue(service),
    ]);
    final entry = find.text('模型缓存');
    expect(service.reads, isEmpty);
    await tester.ensureVisible(entry);
    await _settle(tester);
    final row = find.byKey(const ValueKey('settings-row-shell-模型缓存'));
    final rowBackground =
        find.descendant(of: row, matching: find.byType(DecoratedBox)).first;
    double rowOpacity() =>
        (tester.widget<DecoratedBox>(rowBackground).decoration as BoxDecoration)
            .color!
            .a;
    final restingOpacity = rowOpacity();
    final press = await tester.startGesture(tester.getCenter(entry));
    await _settle(tester);
    expect(rowOpacity(), greaterThan(restingOpacity));
    await press.up();
    await _settle(tester);
    expect(find.byType(ModelCachePage), findsOneWidget);
    expect(find.text('正在读取缓存统计'), findsOneWidget);

    service.reads.single.completeError(StateError('read failed'));
    await _settle(tester);
    expect(find.text('读取本机缓存统计失败'), findsOneWidget);
    expect(find.textContaining('read failed'), findsNothing);
    await tester.tap(find.text('重试'));
    await _settle(tester);
    expect(service.reads, hasLength(2));

    const longModel = 'test-provider/agent-model-with-a-long-configured-name';
    final stats = await service.readFromLines([
      '2026-12-30T11:00:00.000+00:00 INFO [trace] [ConfigurableHttpLLM] '
          'llm.request.done purpose=planner apiStyle=chatCompletions '
          'inputTokens=2048 cachedInputTokens=1024',
      '2026-12-30T11:00:01.000+00:00 INFO [trace] [ConfigurableHttpLLM] '
          'llm.request.done purpose=planner apiStyle=chatCompletions '
          'model=$longModel inputTokens=3072 rawUsage={synthetic_opaque_data:0}',
    ]);
    service.reads.last.complete(stats);
    await _settle(tester);
    final panel = tester.widget<ModelCachePanel>(find.byType(ModelCachePanel));
    expect(panel.projection?.summary.hitInputTokens, 1024);
    final unknown = find.text('Agent 规划 · 未报告');
    await tester.scrollUntilVisible(unknown, 180);
    expect(unknown.hitTestable(), findsOneWidget);
    expect(find.textContaining(longModel).hitTestable(), findsOneWidget);
    expect(find.textContaining('synthetic_opaque_data'), findsNothing);

    await tester.tap(find.byTooltip('刷新缓存统计'));
    await _settle(tester);
    expect(service.reads, hasLength(3));
    expect(find.text('正在刷新缓存统计'), findsOneWidget);
    expect(find.byType(ModelCachePanel), findsOneWidget);
    service.reads.last.complete(await service.readFromLines([]));
    await _settle(tester);
    expect(find.text('暂无模型请求记录。完成一次本地对话后刷新查看。'), findsOneWidget);
    expect(tester.takeException(), isNull);
    await tester.tap(find.byTooltip('返回'));
    await _settle(tester);
    expect(entry.hitTestable(), findsOneWidget);
  });

  testWidgets('settings page leaves initial breathing room below header',
      (tester) async {
    await tester.binding.setSurfaceSize(const Size(430, 932));
    addTearDown(() => tester.binding.setSurfaceSize(null));

    final repository = await _buildRepository();

    await _pumpSettingsPage(tester, repository: repository);

    final headerBottom = tester
        .getRect(find.byKey(const ValueKey('settings-floating-header')))
        .bottom;
    final firstSectionTop = tester.getTopLeft(find.text('对话')).dy;

    expect(firstSectionTop, greaterThan(headerBottom + 12));
  });

  testWidgets(
      'settings opens Skills and the DeepWiki consent without connecting',
      (tester) async {
    await tester.binding.setSurfaceSize(const Size(390, 844));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final repository = await _buildRepository();
    var transports = 0;
    final connection = DeepWikiConnection(
      settings: repository,
      createClient: () {
        transports++;
        throw StateError('Only pressing Connect may create the client.');
      },
    );
    addTearDown(connection.close);
    await _pumpSettingsPage(tester, repository: repository, overrides: [
      deepWikiConnectionProvider.overrideWithValue(connection),
    ]);

    final entry = find.text('精选组件');
    await tester.ensureVisible(entry);
    await tester.pumpAndSettle();
    await tester.tap(entry);
    await tester.pumpAndSettle();
    expect(find.byType(SkillCatalogPage), findsOneWidget);
    expect(find.text('精选组件'), findsOneWidget);
    expect(find.text('资料提纲'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('skill-catalog-tab-mcp')));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('deep-wiki-connect')), findsNothing);
    await tester.tap(find.byKey(const ValueKey('deep-wiki-entry')));
    await tester.pumpAndSettle();
    expect(
        find.byKey(const ValueKey('deep-wiki-catalog-detail')), findsOneWidget);
    expect(find.text('核实仓库是否公开'), findsOneWidget);
    expect(find.text('连接'), findsOneWidget);
    expect(transports, 0);
  });

  testWidgets('speech recognition appears only with native iOS support',
      (tester) async {
    final repository = await _buildRepository();
    await _pumpSettingsPage(tester, repository: repository, overrides: [
      appleSpeechSupportedPlatformProvider.overrideWithValue(false),
    ]);
    expect(find.text('语音识别'), findsNothing);
    await tester.pumpWidget(const SizedBox.shrink());
    await _pumpSettingsPage(tester, repository: repository, overrides: [
      appleSpeechSupportedPlatformProvider.overrideWithValue(true),
      useAppleSpeechProvider.overrideWithValue(true),
    ]);
    expect(find.text('语音识别'), findsOneWidget);
    expect(find.text('仅本机'), findsOneWidget);
  });

  testWidgets('settings page keeps decorative hero copy removed',
      (tester) async {
    await tester.binding.setSurfaceSize(const Size(800, 1200));
    addTearDown(() => tester.binding.setSurfaceSize(null));

    final repository = await _buildRepository();

    await _pumpSettingsPage(tester, repository: repository);

    expect(find.text('Precision Settings'), findsNothing);
  });

  testWidgets(
      'settings page shows inline permission visibility on the overview page',
      (tester) async {
    await tester.binding.setSurfaceSize(const Size(800, 1200));
    addTearDown(() => tester.binding.setSurfaceSize(null));

    final repository = await _buildRepository();
    await repository.addTrustedToolName('create_reminder');
    await repository.addTrustedToolName('share_result');
    await repository.addBlockedToolName('delete');

    await _pumpSettingsPage(tester, repository: repository);

    expect(find.text('create_reminder'), findsOneWidget);
    expect(find.text('share_result'), findsOneWidget);
    expect(find.text('delete'), findsOneWidget);
    expect(find.text('长期授权工具'), findsOneWidget);
    expect(find.text('已阻止工具'), findsOneWidget);
  });

  testWidgets(
      'settings page supports inline theme switching without opening theme sheet',
      (tester) async {
    await tester.binding.setSurfaceSize(const Size(800, 1200));
    addTearDown(() => tester.binding.setSurfaceSize(null));

    SharedPreferences.setMockInitialValues({
      'appearance.theme_id': 'claude',
      'tool.execution_mode': ToolExecutionMode.balanced.name,
    });
    final repository = await _buildRepository();

    await _pumpSettingsPage(tester, repository: repository);

    expect(find.text('Claude'), findsWidgets);
    expect(find.text('Olive Paper'), findsOneWidget);

    await tester
        .ensureVisible(find.byKey(const ValueKey('theme-option-olive-paper')));
    await tester.tap(find.byKey(const ValueKey('theme-option-olive-paper')));
    await _settle(tester);

    expect(find.text('Olive Paper'), findsWidgets);
    expect(find.byKey(const ValueKey('theme-picker-sheet')), findsNothing);

    await tester.ensureVisible(find.text('执行模式').first);
    await tester.tap(find.text('执行模式').first);
    await _settle(tester);

    expect(
      find.byKey(const ValueKey('tool-execution-mode-picker-sheet')),
      findsOneWidget,
    );
  });

  testWidgets('settings page removes redundant group header CTAs',
      (tester) async {
    await tester.binding.setSurfaceSize(const Size(800, 1200));
    addTearDown(() => tester.binding.setSurfaceSize(null));

    final repository = await _buildRepository();

    await _pumpSettingsPage(tester, repository: repository);

    expect(find.text('进入管理'), findsNothing);
    expect(find.text('管理 Skills'), findsOneWidget);
    expect(find.text('工具与安全'), findsOneWidget);
    expect(find.text('外观与兼容'), findsOneWidget);
    expect(find.text('切换'), findsNothing);
  });

  testWidgets('settings page removes inactive keyboard and cache toggles', (
    tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(800, 1200));
    addTearDown(() => tester.binding.setSurfaceSize(null));

    final repository = await _buildRepository();

    await _pumpSettingsPage(tester, repository: repository);

    expect(find.text('自动显示键盘'), findsNothing);
    expect(find.text('清除缓存'), findsNothing);
  });

  testWidgets(
      'settings page renders provider value as plain display instead of badge',
      (tester) async {
    await tester.binding.setSurfaceSize(const Size(800, 1200));
    addTearDown(() => tester.binding.setSurfaceSize(null));

    final repository = await _buildRepository();

    await _pumpSettingsPage(tester, repository: repository);

    expect(
      find.descendant(
        of: find.byKey(const ValueKey('settings-row-display-模型提供方')),
        matching: find.byType(SettingsValueBadge),
      ),
      findsNothing,
    );
  });

  testWidgets('settings page renders current model value without badge styling',
      (tester) async {
    await tester.binding.setSurfaceSize(const Size(800, 1200));
    addTearDown(() => tester.binding.setSurfaceSize(null));

    final repository = await _buildRepository();

    await _pumpSettingsPage(tester, repository: repository);

    expect(
      find.descendant(
        of: find.byKey(const ValueKey('settings-row-display-默认模型')),
        matching: find.byType(SettingsValueBadge),
      ),
      findsNothing,
    );

    final providerText = tester.widget<Text>(find.text('AIGoCode').first);
    final modelText = tester.widget<Text>(find.text('gpt-5.4').first);
    final skillText = tester.widget<Text>(find.text('1/2 已启用').first);
    final executionModeText = tester.widget<Text>(find.text('平衡').first);
    expect(providerText.style?.fontSize, 12);
    expect(modelText.style?.fontSize, 12);
    expect(skillText.style?.fontSize, 13);
    expect(executionModeText.style?.fontSize, 12);
  });

  testWidgets('settings page keeps connectivity test row at standard height',
      (tester) async {
    await tester.binding.setSurfaceSize(const Size(800, 1200));
    addTearDown(() => tester.binding.setSurfaceSize(null));

    final repository = await _buildRepository();

    await _pumpSettingsPage(tester, repository: repository);

    final providerRowHeight = tester
        .getSize(find.byKey(const ValueKey('settings-row-display-模型提供方')))
        .height;
    final connectivityRowHeight = tester
        .getSize(find.byKey(const ValueKey('settings-row-display-连通测试')))
        .height;
    final connectivityButtonHeight = tester
        .getSize(find.byKey(const ValueKey('connectivity-test-button')))
        .height;

    expect(connectivityButtonHeight, greaterThanOrEqualTo(44));
    expect(connectivityRowHeight, closeTo(providerRowHeight, 5));
  });

  testWidgets('the model probe animates in place and clears on failure',
      (tester) async {
    await _pumpSettingsPage(tester, repository: await _buildRepository());
    final row = find.byKey(const ValueKey('settings-row-display-连通测试'));
    final button = find.byKey(const ValueKey('connectivity-test-button'));
    final idleHeight = tester.getSize(row).height;
    final response = Completer<http.Response>();
    http.runWithClient(
      tester.widget<TextButton>(button).onPressed!,
      () => MockClient((_) => response.future),
    );
    await tester.pump();
    expect(find.text('测试中'), findsOneWidget);
    expect(tester.widget<ActionMark>(find.byType(ActionMark)).running, isTrue);
    expect(tester.getSize(row).height, idleHeight);
    expect(tester.widget<TextButton>(button).onPressed, isNull);

    response.complete(http.Response('', 503));
    await _settle(tester);
    expect(find.byType(ActionMark), findsNothing);
    expect(tester.widget<TextButton>(button).onPressed, isNotNull);
  });

  testWidgets('DSH startup and verification animate only their active row',
      (tester) async {
    const channel = MethodChannel('ai_chat/dsh_android_host');
    final messenger = tester.binding.defaultBinaryMessenger;
    final start = Completer<void>();
    final verified = Completer<void>();
    messenger.setMockMethodCallHandler(channel, (call) async {
      if (call.method == 'readCredential') return '';
      expect(call.method, 'start');
      await start.future;
      return {
        'launchUrl': 'http://127.0.0.1/?token=test',
        'hostId': 'test',
        'runId': 'run-test'
      };
    });
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
    await _pumpSettingsPage(
      tester,
      repository: await _buildRepository(),
      overrides: [
        ...labsOverrides(),
        sharedPreferencesProvider.overrideWithValue(
          await SharedPreferences.getInstance(),
        ),
        dshAndroidHostStatusProvider
            .overrideWith((ref) async => DshHostStatus.ready),
        dshConnectionVerificationProvider
            .overrideWith((ref) => verified.future),
      ],
    );
    final summary = find.byKey(const ValueKey('agent-backend-settings'));
    await Scrollable.ensureVisible(tester.element(summary), alignment: .45);
    await _settle(tester);
    await tester.tap(summary);
    await _settle(tester);
    final startButton = find.byKey(const ValueKey('dsh-embedded-start'));
    await tester.ensureVisible(startButton);
    await tester.tap(startButton);
    await tester.pump();
    final mark = find.byType(ActionMark);
    final toggle = find.byKey(const ValueKey('dsh-new-chat-switch'));
    Future<Uint8List> frame() async {
      final boundary = tester.renderObject<RenderRepaintBoundary>(
        find.byKey(const ValueKey('dsh-settings-progress')),
      );
      return (await tester.runAsync(() async {
        final image = await boundary.toImage();
        final pixels = await image.toByteData();
        image.dispose();
        return pixels!.buffer.asUint8List();
      }))!;
    }

    Future<void> expectRunning(String title) async {
      final row = find.ancestor(of: mark, matching: find.byType(SettingsRow));
      expect(tester.widget<ActionMark>(mark).running, isTrue);
      expect(tester.widget<SettingsRow>(row).title, title);
      expect(tester.widget<AppCompactSwitch>(toggle).onChanged, isNull);
      await tester.ensureVisible(mark);
      await tester.pump(const Duration(milliseconds: 320));
      final first = await frame();
      await tester.pump(const Duration(milliseconds: 360));
      final next = await frame();
      expect(next, isNot(orderedEquals(first)));
      await tester.pump(const Duration(milliseconds: 530));
      expect(await frame(), isNot(orderedEquals(next)));
    }

    expect(tester.widget<TextButton>(startButton).onPressed, isNotNull);
    await expectRunning('端内 DSH');

    start.complete();
    await _settle(tester);
    expect(find.text('正在启动端内 DSH'), findsNothing);
    await expectRunning('正在验证');

    verified.complete();
    await _settle(tester);
    expect(mark, findsNothing);
    expect(find.text('已验证'), findsOneWidget);
    expect(tester.widget<AppCompactSwitch>(toggle).onChanged, isNotNull);
    await tester.ensureVisible(toggle);
    await tester.tap(toggle);
    await _settle(tester);
    await tester.tap(find.byTooltip('关闭'));
    await _settle(tester);
    expect(find.text('DSH'), findsOneWidget);
    expect(find.text('端内 DSH · 已验证'), findsOneWidget);
  });

  testWidgets(
      'settings page renders execution mode action without badge styling',
      (tester) async {
    await tester.binding.setSurfaceSize(const Size(800, 1200));
    addTearDown(() => tester.binding.setSurfaceSize(null));

    final repository = await _buildRepository();

    await _pumpSettingsPage(tester, repository: repository);

    expect(
      find.descendant(
        of: find.byKey(const ValueKey('settings-row-action-执行模式')),
        matching: find.byType(SettingsValueBadge),
      ),
      findsNothing,
    );
  });

  testWidgets('settings page removes redundant helper subtitles',
      (tester) async {
    await tester.binding.setSurfaceSize(const Size(800, 1200));
    addTearDown(() => tester.binding.setSurfaceSize(null));

    final repository = await _buildRepository();

    await _pumpSettingsPage(tester, repository: repository);

    expect(find.text('用于主对话的默认模型'), findsNothing);
    expect(find.text('默认 side task 模型'), findsNothing);
    expect(find.text('对当前模型执行快速连通验证'), findsNothing);
    expect(find.text('当前自动化策略'), findsNothing);
    expect(find.text('当前可参与运行时匹配的技能目录'), findsNothing);
    expect(find.text('在当前页直接预览并切换主题'), findsNothing);
    expect(find.text('当前模型可用'), findsNothing);
    expect(find.text('读取类工具自动执行，副作用工具默认先确认。'), findsNothing);
    expect(find.text('共享首页语法，兼容项作为高阶配置收口。'), findsNothing);
    expect(find.text('当前没有长期授权项'), findsNothing);
    expect(find.text('当前没有阻止项'), findsNothing);
  });

  testWidgets('settings page aligns permission overview typography with rows',
      (tester) async {
    await tester.binding.setSurfaceSize(const Size(800, 1200));
    addTearDown(() => tester.binding.setSurfaceSize(null));

    final repository = await _buildRepository();

    await _pumpSettingsPage(tester, repository: repository);

    final trustedTitle = tester.widget<Text>(find.text('长期授权工具'));
    final blockedTitle = tester.widget<Text>(find.text('已阻止工具'));
    final countTexts = tester.widgetList<Text>(find.text('0 项')).toList();

    expect(trustedTitle.style?.fontWeight, FontWeight.w400);
    expect(blockedTitle.style?.fontWeight, FontWeight.w400);
    expect(trustedTitle.style?.fontSize, 14);
    expect(blockedTitle.style?.fontSize, 14);
    expect(countTexts, isNotEmpty);
    for (final countText in countTexts) {
      expect(countText.style?.fontWeight, FontWeight.w400);
      expect(countText.style?.fontSize, 12);
    }
  });

  testWidgets(
      'settings page does not expand provider base url as multi-line copy',
      (tester) async {
    await tester.binding.setSurfaceSize(const Size(800, 1200));
    addTearDown(() => tester.binding.setSurfaceSize(null));

    final repository = await _buildRepository();

    await _pumpSettingsPage(tester, repository: repository);

    expect(find.textContaining('https://api.deepseek.com/'), findsNothing);
    expect(find.textContaining('anthropic/v1/messages'), findsNothing);
  });

  testWidgets('settings page promotes model management to a row action',
      (tester) async {
    await tester.binding.setSurfaceSize(const Size(800, 1200));
    addTearDown(() => tester.binding.setSurfaceSize(null));

    final repository = await _buildRepository();

    await _pumpSettingsPage(tester, repository: repository);

    expect(
        find.byKey(const ValueKey('settings-row-shell-模型管理')), findsOneWidget);
  });

  testWidgets('settings manages image models independently of the chat model',
      (tester) async {
    await tester.binding.setSurfaceSize(const Size(390, 844));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final repository = await _buildRepository();
    await repository.getProviders();
    await repository.appendProviderModels(
        providerId: 'aigocode',
        buildAdditions: (_) => const [
              LlmProviderModel(
                  id: 'gpt-image-2', name: '', supportsImageGeneration: true),
            ]);
    await _pumpSettingsPage(tester, repository: repository);
    await tester.ensureVisible(find.text('生图模型'));
    await tester.tap(find.text('生图模型'));
    await _settle(tester);
    expect(find.text('gpt-image-2'), findsOneWidget);
    expect(find.text('gpt-5.4'), findsNothing);
    await tester.tap(find.text('gpt-image-2'));
    await _settle(tester);
    expect(find.text('编辑生图模型'), findsOneWidget);
    expect(find.text('生图质量'), findsOneWidget);
    expect(find.text('推理强度'), findsNothing);
    expect(find.text('连接与鉴权'), findsNothing);
    await repository.appendProviderModels(
        providerId: 'aigocode',
        buildAdditions: (_) =>
            const [LlmProviderModel(id: 'new-chat-model', name: '')]);
    final useModel = find.text('设为全局生图模型');
    await tester.ensureVisible(useModel);
    await tester.tap(useModel);
    await _settle(tester);
    expect((await repository.getSelectionState()).selectedModelId, 'gpt-5.4');
    expect(
        (await repository
            .getAdditionalConfig())['image_generation.default_model_id'],
        'gpt-image-2');
    expect((await repository.getProviders()).single.models.map((m) => m.id),
        ['gpt-5.4', 'gpt-5-mini', 'gpt-image-2', 'new-chat-model']);
    await tester.binding.handlePopRoute();
    await _settle(tester);
    expect(find.text('当前使用'), findsOneWidget);
    await tester.tap(find.text('添加生图模型'));
    await _settle(tester);
    final selector = find.byType(AppBottomSheetScaffold);
    await tester
        .tap(find.descendant(of: selector, matching: find.text('AIGoCode')));
    await _settle(tester);
    await tester.enterText(
        find.widgetWithText(TextFormField, '模型 ID'), 'custom-image');
    await tester.testTextInput.receiveAction(TextInputAction.done);
    await _settle(tester);
    final save = find.text('保存');
    await tester.ensureVisible(save);
    await tester.tap(save);
    await _settle(tester);
    expect(find.text('custom-image'), findsOneWidget);
    expect(
        (await repository.getProviders())
            .single
            .models
            .last
            .supportsImageGeneration,
        isTrue);
  });

  testWidgets(
      'settings page removes low-signal overview rows from level-1 groups',
      (tester) async {
    await tester.binding.setSurfaceSize(const Size(800, 1200));
    addTearDown(() => tester.binding.setSurfaceSize(null));

    final repository = await _buildRepository();

    await _pumpSettingsPage(tester, repository: repository);

    expect(find.text('当前 Side Model'), findsNothing);
    expect(find.text('当前生图模型'), findsNothing);
    expect(find.text('启用状态'), findsNothing);
    expect(find.text('最近安装来源'), findsNothing);
  });

  testWidgets('settings page merges skill status into one compact overview row',
      (tester) async {
    await tester.binding.setSurfaceSize(const Size(800, 1200));
    addTearDown(() => tester.binding.setSurfaceSize(null));

    final repository = await _buildRepository();

    await _pumpSettingsPage(tester, repository: repository);

    expect(find.text('已安装 Skills'), findsNothing);
    expect(find.text('重复调用时重载'), findsNothing);
    final management =
        find.byKey(const ValueKey('settings-row-shell-管理 Skills'));
    expect(find.descendant(of: management, matching: find.text('1/2 已启用')),
        findsOneWidget);
    final title = tester.getTopLeft(find.text('管理 Skills'));
    final status = tester.getTopLeft(find.text('1/2 已启用'));
    expect(status.dx, title.dx);
    expect(status.dy, greaterThan(title.dy));
  });

  testWidgets(
      'settings page hides compatibility adapter row when using default sdk mode',
      (tester) async {
    await tester.binding.setSurfaceSize(const Size(800, 1200));
    addTearDown(() => tester.binding.setSurfaceSize(null));

    final repository = await _buildRepository();

    await _pumpSettingsPage(tester, repository: repository);

    expect(find.text('兼容适配器'), findsNothing);
    expect(find.text('SDK'), findsNothing);
  });

  testWidgets('settings rows use lighter item title weight', (tester) async {
    await tester.binding.setSurfaceSize(const Size(800, 1200));
    addTearDown(() => tester.binding.setSurfaceSize(null));

    final repository = await _buildRepository();

    await _pumpSettingsPage(tester, repository: repository);

    final providerTitle = tester.widget<Text>(find.text('模型提供方'));
    final modelTitle = tester.widget<Text>(find.text('默认模型'));
    expect(providerTitle.style?.fontWeight, FontWeight.w400);
    expect(modelTitle.style?.fontWeight, FontWeight.w400);
    expect(providerTitle.style?.fontSize, 14);
    expect(modelTitle.style?.fontSize, 14);
  });

  testWidgets('settings page removes redundant trailing copy from action rows',
      (tester) async {
    await tester.binding.setSurfaceSize(const Size(800, 1200));
    addTearDown(() => tester.binding.setSurfaceSize(null));

    final repository = await _buildRepository();

    await _pumpSettingsPage(tester, repository: repository);

    expect(find.text('Provider 与模型'), findsNothing);
    expect(find.text('安装与启用'), findsNothing);
    expect(find.text('测试当前模型'), findsNothing);
  });

  testWidgets('permission groups expose every tool in place on narrow screens',
      (tester) async {
    await tester.binding.setSurfaceSize(const Size(320, 800));
    addTearDown(() => tester.binding.setSurfaceSize(null));

    tester.platformDispatcher.accessibilityFeaturesTestValue =
        const FakeAccessibilityFeatures(disableAnimations: true);
    addTearDown(tester.platformDispatcher.clearAccessibilityFeaturesTestValue);
    final repository = await _buildRepository();
    const longName =
        'zz_very_long_tool_name_that_must_remain_fully_identifiable';
    for (final name in ['a', 'b', 'c', longName]) {
      await repository.addTrustedToolName(name);
      await repository.addBlockedToolName('blocked_$name');
    }
    await _pumpSettingsPage(tester, repository: repository);
    final trusted = find.text('长期授权工具');
    final blocked = find.text('已阻止工具');
    expect(find.text(longName), findsNothing);
    expect(find.text('blocked_$longName'), findsNothing);
    expect(find.text('4 项'), findsNWidgets(2));

    await tester.ensureVisible(trusted);
    await tester.tap(trusted);
    await _settle(tester);
    expect(find.text(longName), findsOneWidget);
    expect(find.text('blocked_$longName'), findsNothing);
    expect(tester.takeException(), isNull);

    final remove = find.byKey(const ValueKey('remove-trusted-$longName'));
    await tester.ensureVisible(remove);
    expect(tester.getSize(remove).shortestSide, greaterThanOrEqualTo(44));
    expect(find.byTooltip('撤销 $longName 的长期授权'), findsOneWidget);
    await tester.tap(remove);
    await _settle(tester);
    expect(await repository.getTrustedToolNames(), {'a', 'b', 'c'});
    expect(await repository.getBlockedToolNames(), hasLength(4));
    expect(
        tester
            .widget<SettingsRow>(
                find.ancestor(of: trusted, matching: find.byType(SettingsRow)))
            .onTap,
        isNull);

    await tester.ensureVisible(blocked);
    await tester.tap(blocked);
    await _settle(tester);
    expect(find.byTooltip('解除对 blocked_$longName 的阻止'), findsOneWidget);
    await tester.tap(blocked);
    await _settle(tester);
    expect(find.text('blocked_$longName'), findsNothing);
    expect(await repository.getBlockedToolNames(), hasLength(4));
  });

  testWidgets('settings page removes trusted and blocked tools inline', (
    tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(800, 1200));
    addTearDown(() => tester.binding.setSurfaceSize(null));

    final repository = await _buildRepository();
    await repository.addTrustedToolName('create_reminder');
    await repository.addBlockedToolName('delete');

    await _pumpSettingsPage(tester, repository: repository);

    await tester.ensureVisible(
        find.byKey(const ValueKey('remove-trusted-create_reminder')));
    await tester
        .tap(find.byKey(const ValueKey('remove-trusted-create_reminder')));
    await _settle(tester);

    expect(find.text('create_reminder'), findsNothing);

    await tester
        .ensureVisible(find.byKey(const ValueKey('remove-blocked-delete')));
    await tester.tap(find.byKey(const ValueKey('remove-blocked-delete')));
    await _settle(tester);

    expect(find.text('delete'), findsNothing);
  });

  testWidgets('settings page waits for bootstrap ready before loading content',
      (tester) async {
    await tester.binding.setSurfaceSize(const Size(800, 1200));
    addTearDown(() => tester.binding.setSurfaceSize(null));

    final repository = await _buildRepository();
    final container = ProviderContainer(
      overrides: [
        appSettingsRepositoryProvider.overrideWithValue(repository),
        skillRuntimeServiceProvider.overrideWithValue(
          _FakeSkillRuntimeService(
            skills: const [
              SkillDescriptor(
                id: 'flutter-ui-design',
                name: 'Flutter UI Design',
                description: 'UI direction helper',
                bodyText: 'body',
                skillRootPath: '/skills/flutter-ui-design',
                entryFilePath: '/skills/flutter-ui-design/SKILL.md',
                sourceType: SkillSourceType.localInstalled,
                isEnabled: true,
              ),
            ],
          ),
        ),
      ],
    );
    container.read(appBootstrapStateNotifierProvider.notifier).update(
          const AppBootstrapState<Object?>.booting(),
        );
    addTearDown(container.dispose);

    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp(
          theme: AppTheme.light(),
          home: const SettingsPage(),
        ),
      ),
    );
    await tester.pump();

    expect(find.bySemanticsLabel('正在载入设置'), findsOneWidget);
    expect(find.byType(ActionMark), findsOneWidget);
    expect(find.text('模型与运行时'), findsNothing);
    expect(tester.takeException(), isNull);

    container.read(appBootstrapStateNotifierProvider.notifier).update(
          const AppBootstrapState<Object?>.ready(null),
        );
    await _settle(tester);

    expect(find.text('模型与运行时'), findsOneWidget);
    expect(find.text('工具与安全'), findsOneWidget);
    expect(find.text('正在载入设置'), findsNothing);
  });
}

Future<AppSettingsRepository> _buildRepository() async {
  SharedPreferences.setMockInitialValues({});
  final repository = AppSettingsRepository(
    await SharedPreferences.getInstance(),
    localDefaultsLoader: () async => const LlmLocalDefaults(
      defaultProviderId: 'aigocode',
      defaultModelId: 'gpt-5.4',
      providers: [
        LlmProviderConfig(
          id: 'aigocode',
          name: 'AIGoCode',
          apiKey: 'test-key',
          baseUrl: 'https://example.com/v1',
          models: [
            LlmProviderModel(id: 'gpt-5.4', name: ''),
            LlmProviderModel(id: 'gpt-5-mini', name: ''),
          ],
          sideModelId: 'gpt-5-mini',
        ),
      ],
      additionalConfig: {
        'image_generation.default_provider_id': 'aigocode',
        'image_generation.default_model_id': 'gpt-5.4',
      },
    ),
  );
  await repository.saveAdditionalConfigValue(
    key: 'image_generation.default_provider_id',
    value: 'aigocode',
  );
  await repository.saveAdditionalConfigValue(
    key: 'image_generation.default_model_id',
    value: 'gpt-5.4',
  );
  await repository.setChatCompletionsAdapterType('sdk');
  return repository;
}

Future<void> _pumpSettingsPage(
  WidgetTester tester, {
  required AppSettingsRepository repository,
  List<Override> overrides = const [],
}) async {
  await tester.pumpWidget(
    ProviderScope(
      overrides: [
        ...overrides,
        appSettingsRepositoryProvider.overrideWithValue(repository),
        skillRuntimeServiceProvider.overrideWithValue(
          _FakeSkillRuntimeService(
            skills: const [
              SkillDescriptor(
                id: 'flutter-ui-design',
                name: 'Flutter UI Design',
                description: 'UI direction helper',
                bodyText: 'body',
                skillRootPath: '/skills/flutter-ui-design',
                entryFilePath: '/skills/flutter-ui-design/SKILL.md',
                sourceType: SkillSourceType.localInstalled,
                isEnabled: true,
              ),
              SkillDescriptor(
                id: 'playwright',
                name: 'Playwright',
                description: 'Browser automation',
                bodyText: 'body',
                skillRootPath: '/skills/playwright',
                entryFilePath: '/skills/playwright/SKILL.md',
                sourceType: SkillSourceType.githubInstalled,
                isEnabled: false,
              ),
            ],
          ),
        ),
      ],
      child: MaterialApp(
        theme: AppTheme.light(),
        home: const SettingsPage(),
        routes: {
          RouteConstant.debugHubPage: (_) =>
              const Scaffold(body: Text('debug destination')),
        },
      ),
    ),
  );
  await _settle(tester);
  // Ignore any remaining scheduled frames from theme restoration or overlay
  // animation; assertions below target visible steady-state content.
  tester.binding.scheduleWarmUpFrame();
}

Future<void> _settle(WidgetTester tester) async {
  await tester.pump();
  for (var i = 0; i < 8; i++) {
    await tester.pump(const Duration(milliseconds: 120));
  }
}

class _PendingCacheStatsService extends LlmCacheStatsService {
  final reads = <Completer<DebugCachePanelProjection>>[];

  @override
  Future<DebugCachePanelProjection> readRecentStats({int sampleSize = 100}) {
    final read = Completer<DebugCachePanelProjection>();
    reads.add(read);
    return read.future;
  }
}

class _FakeSkillRuntimeService extends SkillRuntimeService {
  _FakeSkillRuntimeService({required this.skills})
      : super(
          storageService: SkillStorageService(
            rootDirectoryProvider: () async =>
                throw UnimplementedError('not used in test'),
          ),
        );

  final List<SkillDescriptor> skills;

  @override
  Future<List<SkillDescriptor>> listInstalledSkills() async => skills;
}
