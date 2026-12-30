import 'dart:async';

import 'package:ai_chat/models/chat_group.dart';
import 'package:ai_chat/models/chat_turn.dart';
import 'package:ai_chat/models/debug/debug_cache_panel_projection.dart';
import 'package:ai_chat/models/debug/llm_cache_stats_summary.dart';
import 'package:ai_chat/models/llm/llm_provider_config.dart';
import 'package:ai_chat/models/llm/llm_provider_model.dart';
import 'package:ai_chat/models/llm/model_capability_override.dart';
import 'package:ai_chat/models/llm/model_features.dart';
import 'package:ai_chat/models/session/context_window_snapshot.dart';
import 'package:ai_chat/models/session/session_runtime_config.dart';
import 'package:ai_chat/providers/chat_model_selection_provider.dart';
import 'package:ai_chat/providers/chat_providers.dart';
import 'package:ai_chat/providers/context_window_cache_provider.dart';
import 'package:ai_chat/repositories/app_settings_repository.dart';
import 'package:ai_chat/repositories/llm_local_defaults.dart';
import 'package:ai_chat/services/assistant_profile_store.dart';
import 'package:ai_chat/services/models_dev_catalog.dart';
import 'package:ai_chat/services/session_runtime_config_service.dart';
import 'package:ai_chat/storage/web_chat_storage.dart';
import 'package:ai_chat/theme/app_theme.dart';
import 'package:ai_chat/widgets/assistant_settings_sheet.dart';
import 'package:ai_chat/widgets/chat_top_navigation.dart';
import 'package:ai_chat/widgets/shared/app_choice_tile.dart';
import 'package:ai_chat/widgets/shared/model_search_field.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';

const _models = LlmLocalDefaults(
  defaultProviderId: 'claude',
  defaultModelId: 'sonnet',
  providers: [
    LlmProviderConfig(
      id: 'claude',
      name: 'Claude',
      apiKey: 'test',
      baseUrl: 'https://example.com/v1/messages',
      models: [
        LlmProviderModel(id: 'sonnet', name: ''),
        LlmProviderModel(id: 'pro', name: '', supportsImageInput: true),
      ],
    ),
    LlmProviderConfig(
      id: 'openai',
      name: 'OpenAI',
      apiKey: 'test',
      baseUrl: 'https://api.openai.com/v1',
      models: [
        LlmProviderModel(id: 'sonnet', name: '同名模型'),
        LlmProviderModel(id: 'gpt-4.1', name: ''),
      ],
    ),
  ],
);

class _RetryRepository extends AppSettingsRepository {
  _RetryRepository(super.preferences)
      : super(localDefaultsLoader: () async => _models);
  int calls = 0;

  @override
  Future<List<LlmProviderConfig>> getProviders() async {
    if (calls++ == 0) throw StateError('unavailable');
    return super.getProviders();
  }
}

final _picker = find.byKey(const ValueKey('chat-top-model-chip'));
final _sheet = find.byKey(const ValueKey('chat-top-model-menu'));
final _effortSlider = find.byKey(const ValueKey('chat-model-reasoning-slider'));
final _usageButton =
    find.byKey(const ValueKey('context-window-usage-indicator'));
final _usageDetails = find.byKey(const ValueKey('context-window-bottom-sheet'));

const _usage = ContextWindowSnapshot(
  modelName: 'sonnet',
  maxContextTokens: 128000,
  effectiveInputBudget: 104000,
  autoCompactTriggerTokens: 91000,
  totalEstimatedInputTokens: 70000,
  plannerInputUsageRatio: 0.0,
  totalWindowUsageRatio: .54,
  effectiveInputUsageRatio: 0.0,
  didCompactHistory: false,
  recentCompletedTurnCount: 0,
  segments: [],
);

const _cacheUsage = DebugCachePanelProjection(
  sampleSize: 100,
  sourceLogPath: null,
  summary: LlmCacheStatsSummary(
    totalRequests: 1,
    requestsWithCacheUsage: 1,
    hitRequests: 1,
    totalInputTokens: 100,
    hitInputTokens: 75,
  ),
  bucketsByApiStyle: [],
  bucketsByPurpose: [],
  recentRequests: [],
);

Future<ProviderContainer> _pump(
  WidgetTester tester, {
  LlmLocalDefaults? defaults = _models,
  ChatGroup? group,
  SessionRuntimeConfig? runtime,
  bool dark = false,
  bool debug = false,
  bool failOnce = false,
  bool showFiles = false,
  int? assistantHomeId,
  AssistantProfileStore? profileStore,
  double width = 390,
  ModelsDevCatalog? referenceCatalog,
  Future<ContextWindowSnapshot?> Function(ContextWindowInspection)? loadUsage,
  Future<DebugCachePanelProjection> Function(int)? loadCacheUsage,
}) async {
  tester.view.devicePixelRatio = 1;
  tester.view.physicalSize = Size(width, 740);
  addTearDown(tester.view.resetDevicePixelRatio);
  addTearDown(tester.view.resetPhysicalSize);
  SharedPreferences.setMockInitialValues({});
  final preferences = await SharedPreferences.getInstance();
  final repository = failOnce
      ? _RetryRepository(preferences)
      : AppSettingsRepository(preferences,
          modelsDevCatalog: referenceCatalog,
          localDefaultsLoader: () async => defaults);
  final scope = ProviderContainer(overrides: [
    sharedPreferencesProvider.overrideWithValue(preferences),
    appSettingsRepositoryProvider.overrideWithValue(repository),
    if (assistantHomeId != null)
      databaseProvider.overrideWithValue(WebChatStorage(preferences)),
    if (loadUsage != null)
      contextWindowSnapshotProvider
          .overrideWith((_, inspection) => loadUsage(inspection)),
    if (loadCacheUsage != null)
      contextWindowCacheStatsProvider
          .overrideWith((_, groupId) => loadCacheUsage(groupId)),
  ]);
  addTearDown(scope.dispose);
  scope.read(currentGroupProvider.notifier).state = group;
  scope.read(currentSessionRuntimeConfigProvider.notifier).state = runtime;
  await tester.pumpWidget(UncontrolledProviderScope(
    container: scope,
    child: MaterialApp(
      theme: dark ? AppTheme.dark() : AppTheme.light(),
      home: Scaffold(body: Consumer(builder: (context, ref, _) {
        final isAssistant = assistantHomeId != null &&
            ref.watch(currentGroupProvider)?.id == assistantHomeId;
        return Column(children: [
          ChatTopNavigation(
            scrollController: ref.watch(scrollControllerProvider),
            onMenuPressed: () {},
            onNewChatPressed: () {},
            onAssistantSettingsPressed: isAssistant
                ? () => showAssistantSettingsSheet(
                      context,
                      store: profileStore ?? _AssistantProfileFixture(),
                      canWrite: () => true,
                    )
                : null,
            onConversationFilesPressed: showFiles ? () {} : null,
            onDebugCasesPressed: debug ? () {} : null,
          ),
          TextField(
            controller: ref.watch(textControllerProvider),
            focusNode: ref.watch(focusNodeProvider),
          ),
        ]);
      })),
    ),
  ));
  await tester.pumpAndSettle();
  return scope;
}

Future<void> _tap(WidgetTester tester, Finder finder) async {
  await tester.tap(finder);
  await tester.pumpAndSettle();
}

Future<void> _tapEffortEnd(WidgetTester tester, {required bool high}) async {
  final slider = tester.getRect(_effortSlider);
  await tester.tapAt(
      Offset(high ? slider.right - 4 : slider.left + 4, slider.center.dy));
  await tester.pumpAndSettle();
}

void main() {
  testWidgets(
      'assistant personality retries reads and saves above the keyboard',
      (tester) async {
    final store = _AssistantProfileFixture()..failRead = true;
    await _pump(tester,
        group: ChatGroup(id: 7, title: '个人助手'),
        assistantHomeId: 7,
        profileStore: store);
    await _tap(
        tester, find.byKey(const ValueKey('header-assistant-settings-button')));
    final personality =
        find.byKey(const ValueKey('assistant-settings-personality'));
    expect(find.text('暂时无法读取性格。'), findsOneWidget);
    expect(personality, findsNothing);
    store.failRead = false;
    await _tap(tester, find.text('重试'));
    expect(find.descendant(of: personality, matching: find.text('先回答重点。')),
        findsOneWidget);
    await _tap(tester, personality);

    final editor = find.byKey(const ValueKey('assistant-personality-editor'));
    final save = find.byKey(const ValueKey('assistant-personality-save'));
    const draft = '先给建议，再解释原因。';
    await tester.enterText(editor, draft);
    addTearDown(tester.view.resetViewInsets);
    tester.view.viewInsets = const FakeViewPadding(bottom: 360);
    await tester.pumpAndSettle();
    final keyboardTop =
        tester.view.physicalSize.height - tester.view.viewInsets.bottom;
    expect(tester.getRect(save).bottom, lessThanOrEqualTo(keyboardTop));
    store.failSave = true;
    await _tap(tester, save.hitTestable());
    expect(find.text('暂时无法保存，请重试。').hitTestable(), findsOneWidget);
    expect(tester.widget<TextField>(editor).controller?.text, draft);
    expect(store.profile.text, '先回答重点。');
    expect(tester.getRect(save).bottom, lessThanOrEqualTo(keyboardTop));
    store.failSave = false;
    await _tap(tester, save.hitTestable());
    expect(editor, findsNothing);
    expect(store.profile.text, draft);
    expect(find.descendant(of: personality, matching: find.text(draft)),
        findsOneWidget);
  });

  testWidgets('assistant model changes only its persisted session runtime',
      (tester) async {
    final scope = await _pump(tester,
        group: ChatGroup(id: 7, title: '个人助手'),
        assistantHomeId: 7,
        runtime: SessionRuntimeConfig(
          groupId: 7,
          providerId: 'claude',
          modelId: 'sonnet',
          providerStyle: ChatTurnProviderStyle.anthropicMessages,
        ));
    final repository = scope.read(appSettingsRepositoryProvider);
    final previous = await repository.getSelectionState();
    final avatar = find.byKey(const ValueKey('header-assistant-avatar'));
    final settings =
        find.byKey(const ValueKey('header-assistant-settings-button'));
    expect(avatar, findsOneWidget);
    expect(_picker, findsNothing);
    await _tap(tester, settings);
    final modelRow = find.byKey(const ValueKey('assistant-settings-model'));
    Finder inRow(String text) =>
        find.descendant(of: modelRow, matching: find.text(text));
    final label = tester.getRect(inRow('模型'));
    final value = tester.getRect(inRow('sonnet'));
    expect(value.left, greaterThan(label.right));
    expect(value.center.dy, closeTo(label.center.dy, 1));
    await _tap(tester, modelRow);
    await _tap(tester, find.text('pro'));
    expect(inRow('pro'), findsOneWidget);
    await _tap(tester, find.byTooltip('关闭'));
    expect(modelRow, findsNothing);

    final after = await repository.getSelectionState();
    expect(after.selectedProviderId, previous.selectedProviderId);
    expect(after.selectedModelId, previous.selectedModelId);
    expect(scope.read(currentSessionRuntimeConfigProvider)?.modelId, 'pro');
    expect(
        (await scope.read(databaseProvider).getSessionRuntimeConfigByGroup(7))
            ?.modelId,
        'pro');
    expect(await scope.read(databaseProvider).getSessionRuntimeConfigByGroup(8),
        isNull);

    await _tap(tester, settings);
    expect(inRow('pro'), findsOneWidget);
    await _tap(tester, find.byTooltip('关闭'));
    scope.read(currentGroupProvider.notifier).state =
        ChatGroup(id: 8, title: '普通聊天');
    scope.read(currentSessionRuntimeConfigProvider.notifier).state = null;
    await tester.pumpAndSettle();
    expect(avatar, findsNothing);
    expect(settings, findsNothing);
    expect(_picker, findsOneWidget);
    expect(find.text('sonnet'), findsOneWidget);
  });

  testWidgets(
      'the file action leaves room for the centered model at 320 pixels',
      (tester) async {
    await _pump(tester, width: 320, showFiles: true);
    final menu =
        tester.getRect(find.byKey(const ValueKey('header-menu-button')));
    final picker = tester.getRect(_picker);
    final files =
        tester.getRect(find.byKey(const ValueKey('header-conversation-files')));
    expect(menu.width, greaterThanOrEqualTo(44));
    expect(menu.right, lessThanOrEqualTo(picker.left));
    expect(picker.right, lessThanOrEqualTo(files.left));
    expect(picker.center.dx, closeTo(160, 1));
    expect(find.byTooltip('通知'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
      'conversation picker excludes dedicated generators while keeping image chat',
      (tester) async {
    const defaults = LlmLocalDefaults(
      defaultProviderId: 'example',
      defaultModelId: 'google/gemini-nano-banana-3',
      providers: [
        LlmProviderConfig(
          id: 'example',
          name: 'Example',
          apiKey: 'test',
          baseUrl: 'https://example.com/v1/chat/completions',
          models: [
            LlmProviderModel(
                id: 'google/gemini-nano-banana-3', name: 'Nano Banana 3'),
            LlmProviderModel(
                id: 'vision-chat',
                name: 'Vision Chat',
                supportsImageInput: true),
          ],
        ),
      ],
    );
    final scope = await _pump(tester,
        defaults: defaults,
        runtime: SessionRuntimeConfig(
          groupId: SessionRuntimeConfigService.draftGroupId,
          providerId: 'example',
          modelId: 'google/gemini-nano-banana-3',
          providerStyle: ChatTurnProviderStyle.openaiChatCompletions,
        ));
    expect(find.text('google/gemini-nano-banana-3 · 不可用'), findsOneWidget);
    await _tap(tester, _picker);
    expect(find.widgetWithText(AppChoiceTile, 'Nano Banana 3'), findsNothing);
    await _tap(tester, find.widgetWithText(AppChoiceTile, 'Vision Chat'));
    expect(find.text('Vision Chat'), findsOneWidget);
    expect(scope.read(chatModelImageUnsupportedProvider), isFalse);
  });

  testWidgets('a compact model title opens the draft reasoning slider',
      (tester) async {
    const defaults = LlmLocalDefaults(
      defaultProviderId: 'openai',
      defaultModelId: 'gpt-5.4',
      providers: [
        LlmProviderConfig(
          id: 'openai',
          name: 'OpenAI',
          apiKey: 'test',
          baseUrl: 'https://api.openai.com/v1/responses',
          models: [
            LlmProviderModel(
                id: 'gpt-5.4', name: 'GPT-6 Luna', reasoningEffort: 'medium'),
            LlmProviderModel(
                id: 'gpt-5.4-2026-03-05',
                name: '备用模型',
                reasoningEffort: 'high'),
          ],
        ),
      ],
    );
    final scope = await _pump(tester, defaults: defaults, width: 320);
    final name =
        find.descendant(of: _picker, matching: find.text('GPT-6 Luna'));
    expect(tester.widget<Text>(name).style?.fontSize, 12);
    expect(
        tester.renderObject<RenderParagraph>(name).didExceedMaxLines, isFalse);
    await _tap(tester, _picker);
    expect(find.text('默认'), findsNothing);
    expect(find.text('中'), findsOneWidget);
    expect(tester.getSize(_effortSlider).height, greaterThanOrEqualTo(44));
    final slider = tester.getRect(_effortSlider);
    final gesture =
        await tester.startGesture(slider.centerLeft + const Offset(4, 0));
    await gesture.moveTo(slider.center);
    await gesture.moveTo(slider.centerRight - const Offset(4, 0));
    await tester.pump();
    expect(find.text('很高'), findsOneWidget);
    expect(scope.read(currentSessionRuntimeConfigProvider), isNull);
    await gesture.up();
    await tester.pumpAndSettle();
    expect(scope.read(currentSessionRuntimeConfigProvider)?.reasoningEffort,
        'xhigh');
    expect(_sheet, findsOneWidget);
    expect(find.text('很高'), findsOneWidget);
    await _tapEffortEnd(tester, high: false);
    expect(scope.read(currentSessionRuntimeConfigProvider)?.reasoningEffort,
        'none');
    expect(find.text('关'), findsOneWidget);
    tester.semantics.increase(find.semantics.byValue('关'));
    await tester.pumpAndSettle();
    expect(scope.read(currentSessionRuntimeConfigProvider)?.reasoningEffort,
        'auto');
    expect(find.text('自动'), findsOneWidget);

    await _tap(tester, find.text('备用模型'));
    expect(scope.read(currentSessionRuntimeConfigProvider)?.reasoningEffort,
        isNull);
    await _tap(tester, _picker);
    expect(find.text('高'), findsOneWidget);
  });

  testWidgets('an unsupported model effort falls back to automatic',
      (tester) async {
    const defaults = LlmLocalDefaults(providers: [
      LlmProviderConfig(
        id: 'example',
        name: 'Example',
        apiKey: 'test',
        baseUrl: 'https://example.test/v1',
        models: [
          LlmProviderModel(
            id: 'example-model',
            name: '',
            reasoningEffort: 'none',
            capabilityOverride: ModelCapabilityOverride(
                features: ModelFeatures(reasoningLevels: ['high', 'low'])),
          ),
        ],
      ),
    ]);
    final scope = await _pump(tester, defaults: defaults);
    await _tap(tester, _picker);
    expect(find.text('自动'), findsOneWidget);
    final slider = tester.widget<Slider>(_effortSlider);
    final label = slider.semanticFormatterCallback!;
    expect(slider.value, 0);
    expect(slider.divisions, 2);
    expect([label(0), label(1), label(2)], ['自动', '低', '高']);
    await _tapEffortEnd(tester, high: true);
    expect(scope.read(currentSessionRuntimeConfigProvider)?.reasoningEffort,
        'high');
  });

  testWidgets('cancelled slider drags restore the saved effort',
      (tester) async {
    final scope = await _pump(tester);
    await _tap(tester, _picker);
    expect(find.text('自动'), findsOneWidget);
    final slider = tester.getRect(_effortSlider);
    final gesture = await tester.startGesture(slider.center);
    await gesture.moveTo(slider.centerRight - const Offset(4, 0));
    await tester.pump();
    expect(find.text('最高'), findsOneWidget);
    expect(scope.read(currentSessionRuntimeConfigProvider), isNull);

    await gesture.cancel();
    await tester.pumpAndSettle();
    expect(find.text('自动'), findsOneWidget);
    expect(scope.read(currentSessionRuntimeConfigProvider), isNull);

    await _tapEffortEnd(tester, high: true);
    expect(scope.read(currentSessionRuntimeConfigProvider)?.reasoningEffort,
        'max');
    tester
        .widget<FocusableActionDetector>(find.descendant(
            of: _effortSlider, matching: find.byType(FocusableActionDetector)))
        .focusNode!
        .requestFocus();
    await tester.pump();
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowLeft);
    await tester.pumpAndSettle();
    expect(scope.read(currentSessionRuntimeConfigProvider)?.reasoningEffort,
        'xhigh');
  });

  testWidgets('a second touch does not discard a completed reasoning drag',
      (tester) async {
    final scope = await _pump(tester);
    await _tap(tester, _picker);
    final slider = tester.getRect(_effortSlider);
    final drag = await tester.startGesture(slider.center);
    await drag.moveTo(slider.centerRight - const Offset(4, 0));
    await tester.pump();
    expect(find.text('最高'), findsOneWidget);
    expect(scope.read(currentSessionRuntimeConfigProvider), isNull);

    final second =
        await tester.startGesture(slider.centerLeft + const Offset(4, 0));
    await drag.up();
    await tester.pump();
    expect(scope.read(currentSessionRuntimeConfigProvider), isNull);
    await second.up();
    await tester.pumpAndSettle();
    expect(scope.read(currentSessionRuntimeConfigProvider)?.reasoningEffort,
        'max');
  });

  testWidgets(
      'unknown effort still has a slider and a stale picker cannot change a new session',
      (tester) async {
    final scope = await _pump(tester);
    await _tap(tester, _picker);
    expect(_effortSlider, findsOneWidget);
    expect(find.text('自动'), findsOneWidget);
    expect(tester.widget<Slider>(_effortSlider).onChanged, isNotNull);
    scope.read(currentGroupProvider.notifier).state =
        ChatGroup(id: 19, title: '其他对话');
    await tester.pumpAndSettle();
    expect(tester.widget<Slider>(_effortSlider).onChanged, isNull);
    await _tapEffortEnd(tester, high: true);
    expect(scope.read(currentSessionRuntimeConfigProvider), isNull);
  });

  testWidgets('a failed model catalog allows retry without selecting a model',
      (tester) async {
    await _pump(tester, failOnce: true);
    expect(find.text('重试加载模型'), findsOneWidget);
    await _tap(tester, _picker);
    expect(find.text('sonnet'), findsOneWidget);
    expect(_sheet, findsNothing);
    await _tap(tester, _picker);
    expect(_sheet, findsOneWidget);
  });

  testWidgets('long model list keeps provider and close actions pinned',
      (tester) async {
    final scope = await _pump(tester,
        defaults: LlmLocalDefaults(
          defaultProviderId: 'claude',
          defaultModelId: 'id0',
          providers: [
            LlmProviderConfig(
                id: 'claude',
                name: 'Claude',
                apiKey: 'test',
                baseUrl: 'https://example.org',
                models: [
                  for (int i = 0; i < 30; i++)
                    LlmProviderModel(id: 'id$i', name: '模型 $i'),
                ]),
            _models.providers.last,
          ],
        ));
    await _tap(tester, _picker);
    final close = find.byTooltip('关闭');
    final provider = find.text('Claude');
    final origin = tester.getRect(close);
    final position = tester.getRect(provider);
    await tester.drag(find.byType(ListView), const Offset(0, -1100));
    await tester.pumpAndSettle();
    await tester.scrollUntilVisible(find.text('模型 29'), 250,
        scrollable: find.byType(Scrollable).last);
    await tester.pumpAndSettle();
    expect(find.text('模型 29').hitTestable(), findsOneWidget);
    expect(tester.getRect(close), origin);
    expect(tester.getRect(provider), position);
    final modelPosition = tester.getRect(find.text('模型 29'));
    await _tapEffortEnd(tester, high: true);
    expect(scope.read(currentSessionRuntimeConfigProvider)?.reasoningEffort,
        'max');
    expect(find.text('模型 29').hitTestable(), findsOneWidget);
    expect(tester.getRect(find.text('模型 29')), modelPosition);
    final filter = find.descendant(
        of: find.byType(ModelSearchField), matching: find.byType(TextField));
    await tester.enterText(filter, 'ID29');
    await tester.pumpAndSettle();
    expect(find.text('模型 29').hitTestable(), findsOneWidget);
    expect(find.text('模型 28'), findsNothing);
    expect(tester.getRect(close), origin);
    await _tapEffortEnd(tester, high: false);
    expect(scope.read(currentSessionRuntimeConfigProvider)?.reasoningEffort,
        'none');
    expect(tester.widget<TextField>(filter).controller?.text, 'ID29');
    expect(find.text('模型 29').hitTestable(), findsOneWidget);
    await tester.enterText(filter, '找不到');
    await tester.pumpAndSettle();
    expect(find.text('没有匹配的模型'), findsOneWidget);
    await _tap(tester, find.byTooltip('清除搜索'));
    expect(find.text('模型 1').hitTestable(), findsOneWidget);
    await tester.enterText(filter, '模型 29');
    await tester.pumpAndSettle();
    expect(
        find
            .descendant(
                of: find.byType(AppChoiceTile), matching: find.text('模型 29'))
            .hitTestable(),
        findsOneWidget);
    await _tap(tester, provider);
    await _tap(tester, find.text('OpenAI'));
    expect(find.text('gpt-4.1').hitTestable(), findsOneWidget);
    await _tap(tester, close);
    expect(_sheet, findsNothing);
    expect(find.text('模型 0'), findsOneWidget);
  });

  testWidgets(
      'top navigation only loads context usage when explicitly opening details',
      (tester) async {
    final inspections = <ContextWindowInspection>[];
    final cacheOwners = <int>[];
    await _pump(
      tester,
      group: ChatGroup(id: 7, title: '对话'),
      loadUsage: (inspection) async {
        inspections.add(inspection);
        return _usage;
      },
      loadCacheUsage: (groupId) async {
        cacheOwners.add(groupId);
        return _cacheUsage;
      },
    );
    expect(tester.getCenter(_picker).dx, 195);
    expect(find.text('sonnet'), findsOneWidget);
    expect(_usageButton, findsNothing);
    await _tap(tester, _picker);
    expect(_usageButton, findsOneWidget);
    expect(inspections, isEmpty);
    await _tap(tester, find.byTooltip('关闭').hitTestable());
    await _tap(tester, _picker);
    expect(inspections, isEmpty);
    expect(cacheOwners, isEmpty);
    await _tap(tester, _usageButton);
    expect(_usageDetails, findsOneWidget);
    expect(find.text('54%'), findsOneWidget);
    expect(find.text('缓存命中率'), findsOneWidget);
    expect(find.text('75.0%'), findsOneWidget);
    expect(cacheOwners, [7]);
    final inspection = inspections.single;
    expect(inspection.groupId, 7);
    expect(inspection.runtimeConfig?.model, 'sonnet');
    expect(inspection.runtimeConfig?.apiKey, isEmpty);
  });

  testWidgets('cache usage stays visible while the context estimate retries',
      (tester) async {
    var attempts = 0;
    var cacheReads = 0;
    final pendingEstimate = Completer<ContextWindowSnapshot?>();
    await _pump(
      tester,
      group: ChatGroup(id: 7, title: '对话'),
      loadUsage: (_) async {
        if (attempts++ == 0) return pendingEstimate.future;
        return _usage;
      },
      loadCacheUsage: (_) async {
        cacheReads++;
        return _cacheUsage;
      },
    );
    await _tap(tester, _picker);
    await tester.tap(_usageButton);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.text('正在计算上下文用量'), findsOneWidget);
    expect(find.text('75.0%').hitTestable(), findsOneWidget);
    pendingEstimate.completeError(StateError('offline'));
    await tester.pumpAndSettle();
    expect(find.text('暂时无法读取上下文用量'), findsOneWidget);
    expect(find.text('75.0%').hitTestable(), findsOneWidget);
    await _tap(tester, find.text('重试'));
    expect(_usageDetails, findsOneWidget);
    expect(find.text('75.0%').hitTestable(), findsOneWidget);
    expect(cacheReads, 1);
    await _tap(tester, find.byTooltip('关闭').hitTestable());
    expect(_sheet, findsOneWidget);
    expect(attempts, 2);
    await _tap(tester, _usageButton);
    expect(_usageDetails, findsOneWidget);
    expect(attempts, 3);
    expect(cacheReads, 2);
  });

  testWidgets(
      'context details hide late estimate and cache data after switching',
      (tester) async {
    final completer = Completer<ContextWindowSnapshot?>();
    final pendingCache = Completer<DebugCachePanelProjection>();
    final cacheOwners = <int>[];
    final scope = await _pump(
      tester,
      group: ChatGroup(id: 7, title: '原对话'),
      loadUsage: (_) => completer.future,
      loadCacheUsage: (groupId) {
        cacheOwners.add(groupId);
        return pendingCache.future;
      },
    );
    await _tap(tester, _picker);
    await tester.tap(_usageButton);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.text('正在计算上下文用量'), findsOneWidget);
    expect(find.text('缓存命中率'), findsOneWidget);
    scope.read(currentGroupProvider.notifier).state =
        ChatGroup(id: 8, title: '新对话');
    completer.complete(_usage);
    pendingCache.complete(_cacheUsage);
    await tester.pumpAndSettle();
    expect(_usageDetails, findsNothing);
    expect(find.text('缓存命中率'), findsNothing);
    expect(find.text('75.0%'), findsNothing);
    expect(find.text('当前会话已切换'), findsOneWidget);
    expect(cacheOwners, [7]);
  });

  testWidgets(
      'top navigation shows an unconfigured or remote model without inventing a local selection',
      (tester) async {
    final scope = await _pump(tester, defaults: null);
    expect(find.text('未配置模型'), findsOneWidget);
    scope.read(currentGroupProvider.notifier).state =
        ChatGroup(id: 4, title: '远程', backendId: 'dsh');
    await tester.pumpAndSettle();
    expect(find.text('DSH'), findsOneWidget);
    await _tap(tester, _picker);
    expect(_sheet, findsNothing);
  });

  testWidgets(
      'top navigation closes on outside tap, respects a dismissed keyboard and accepts scoped recovery',
      (tester) async {
    final scope = await _pump(tester);
    final editor = scope.read(focusNodeProvider);
    editor.requestFocus();
    await tester.pump();
    expect(editor.hasFocus, isTrue);
    await _tap(tester, _picker);
    expect(_sheet, findsOneWidget);
    expect(find.text('Claude'), findsOneWidget);
    await tester.tapAt(const Offset(8, 8));
    await tester.pumpAndSettle();
    expect(_sheet, findsNothing);
    expect(editor.hasFocus, isFalse);
    scope.read(modelPickerRequestProvider(52).notifier).state++;
    await tester.pumpAndSettle();
    expect(_sheet, findsNothing);
    scope.read(modelPickerRequestProvider(null).notifier).state++;
    await tester.pumpAndSettle();
    expect(_sheet, findsOneWidget);
    expect(scope.read(messagesProvider), isEmpty);
  });

  testWidgets(
      'dismissing model selection preserves the editing cursor with an active keyboard',
      (tester) async {
    final scope = await _pump(tester);
    tester.view.viewInsets = const FakeViewPadding(bottom: 280);
    addTearDown(tester.view.resetViewInsets);
    final editor = scope.read(focusNodeProvider);
    editor.requestFocus();
    final controller = scope.read(textControllerProvider);
    controller.value = const TextEditingValue(
        text: '13', selection: TextSelection.collapsed(offset: 1));
    await tester.pumpAndSettle();
    await _tap(tester, _picker);
    await tester.tapAt(const Offset(8, 8));
    await tester.pumpAndSettle();
    expect(editor.hasFocus, isTrue);
    expect(controller.selection.baseOffset, 1);
    controller.value = controller.value.replaced(controller.selection, '2');
    expect(controller.text, '123');
  });

  testWidgets(
      'catalog refresh updates image input and reasoning on an open chat',
      (tester) async {
    final catalog = ModelsDevCatalog(
        client: MockClient((_) async => http.Response(
            '{"openai":{"models":{"sonnet":{"id":"sonnet","modalities":'
            '{"input":["text","image"],"output":["text"]},"reasoning_options":'
            '[{"type":"effort","values":["low","high"]}]}}}}',
            200)));
    final scope = await _pump(tester,
        defaults: LlmLocalDefaults(
          defaultProviderId: 'openai',
          defaultModelId: 'sonnet',
          providers: _models.providers,
        ),
        referenceCatalog: catalog);
    expect(scope.read(chatModelImageUnsupportedProvider), isTrue);
    await tester.runAsync(catalog.refresh);
    await tester.pumpAndSettle();
    expect(scope.read(chatModelImageUnsupportedProvider), isFalse);
    final selection = scope.read(chatModelSelectionProvider).requireValue!;
    expect(selection.reasoningChoices, ['auto', 'low', 'high']);
  });

  testWidgets(
      'top navigation updates the model and image warning, never masking a retired runtime',
      (tester) async {
    final scope = await _pump(tester);
    expect(scope.read(chatModelImageUnsupportedProvider), isTrue);
    await _tap(tester, _picker);
    await _tap(tester, find.text('pro'));
    expect(find.text('pro'), findsOneWidget);
    expect(find.text('sonnet'), findsNothing);
    expect(scope.read(chatModelImageUnsupportedProvider), isFalse);
    scope.read(currentSessionRuntimeConfigProvider.notifier).state =
        SessionRuntimeConfig(
            groupId: 7,
            providerId: 'claude',
            modelId: 'retired-model',
            providerStyle: ChatTurnProviderStyle.anthropicMessages);
    await tester.pumpAndSettle();
    expect(find.text('retired-model · 不可用'), findsOneWidget);
    await _tap(tester, _picker);
    expect(find.byWidgetPredicate((w) => w is AppChoiceTile && w.selected),
        findsNothing);
  });

  testWidgets(
      'top navigation keeps provider selection distinct from a matching model ID',
      (tester) async {
    await _pump(tester, width: 320, dark: true);
    await _tap(tester, _picker);
    final width = tester.getSize(_sheet).width;
    expect(width, lessThanOrEqualTo(320));
    expect(find.byWidgetPredicate((w) => w is AppChoiceTile && w.selected),
        findsOneWidget);
    await _tap(tester, find.text('Claude'));
    await _tap(tester, find.text('OpenAI'));
    expect(find.text('同名模型'), findsOneWidget);
    expect(find.byWidgetPredicate((w) => w is AppChoiceTile && w.selected),
        findsNothing);
    expect(tester.getSize(_sheet).width, width);
    await _tap(tester, find.text('gpt-4.1'));
    expect(find.text('gpt-4.1'), findsOneWidget);
    expect(find.text('sonnet'), findsNothing);
  });

  testWidgets(
      'top navigation model menu opens on selected provider when it differs from default',
      (tester) async {
    await _pump(tester,
        runtime: SessionRuntimeConfig(
          groupId: SessionRuntimeConfigService.draftGroupId,
          providerId: 'openai',
          modelId: 'gpt-4.1',
          providerStyle: ChatTurnProviderStyle.openaiResponses,
        ));
    await _tap(tester, _picker);
    expect(_sheet, findsOneWidget);
    expect(find.text('OpenAI'), findsOneWidget);
    expect(find.text('gpt-4.1'), findsNWidgets(2));
    expect(find.text('pro'), findsNothing);
  });

  for (final groupId in [SessionRuntimeConfigService.draftGroupId, 1]) {
    final kind = groupId == 1 ? 'persisted' : 'draft';
    testWidgets(
        'top navigation syncs $kind session provider style after switching model provider',
        (tester) async {
      final scope = await _pump(tester,
          group: ChatGroup(id: groupId == 1 ? 1 : null, title: '对话'),
          runtime: SessionRuntimeConfig(
            groupId: groupId,
            providerId: 'claude',
            modelId: 'sonnet',
            providerStyle: ChatTurnProviderStyle.anthropicMessages,
          ));
      await _tap(tester, _picker);
      await _tap(tester, find.text('Claude'));
      await _tap(tester, find.text('OpenAI'));
      await _tap(tester, find.text('gpt-4.1'));
      expect(scope.read(currentSessionRuntimeConfigProvider)?.providerStyle,
          ChatTurnProviderStyle.openaiResponses);
      expect(scope.read(currentSessionRuntimeConfigProvider)?.groupId, groupId);
      final selection =
          await scope.read(appSettingsRepositoryProvider).getSelectionState();
      expect(selection.selectedModelId, 'gpt-4.1');
    });
  }

  testWidgets(
      'switching groups during model selection never mutates the new session',
      (tester) async {
    final scope = await _pump(tester);
    await _tap(tester, _picker);
    scope.read(currentGroupProvider.notifier).state =
        ChatGroup(id: 19, title: '其他对话');
    await tester.pumpAndSettle();
    await _tap(tester, find.text('pro'));
    expect(scope.read(currentSessionRuntimeConfigProvider), isNull);
    expect(find.text('sonnet'), findsOneWidget);
  });

  testWidgets(
      'narrow large text and debug tools retain three 44 point controls',
      (tester) async {
    tester.platformDispatcher.textScaleFactorTestValue = 2;
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    await _pump(tester, debug: true, width: 320);
    final menu = find.byKey(const ValueKey('header-menu-button'));
    final compose = find.byKey(const ValueKey('header-new-chat-button'));
    for (final button in [menu, _picker, compose]) {
      expect(tester.getSize(button).shortestSide, greaterThanOrEqualTo(44));
    }
    expect(tester.getCenter(_picker).dx, 160);
    expect(find.byTooltip('测试案例'), findsNothing);
    await tester.longPress(menu);
    await tester.pumpAndSettle();
    expect(find.byTooltip('测试案例'), findsOneWidget);
    await tester.tapAt(const Offset(8, 8));
    await tester.pumpAndSettle();
    await _tap(tester, _picker);
    expect(tester.takeException(), isNull);
  });
}

class _AssistantProfileFixture extends AssistantProfileStore {
  bool failRead = false;
  bool failSave = false;
  AssistantProfile profile =
      const AssistantProfile(text: '先回答重点。', revision: 'base');

  @override
  Future<AssistantProfile> read() async {
    if (failRead) throw StateError('read failed');
    return profile;
  }

  @override
  Future<AssistantProfile> save(
    String text, {
    required String expectedRevision,
    bool Function()? canWrite,
  }) async {
    if (canWrite?.call() != true) {
      throw const AssistantProfileOwnerUnavailable();
    }
    if (expectedRevision != profile.revision) {
      throw const AssistantProfileConflict();
    }
    if (failSave) throw StateError('save failed');
    return profile = AssistantProfile(text: text, revision: 'saved');
  }
}
