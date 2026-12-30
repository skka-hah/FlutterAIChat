import 'dart:async';

import 'package:ai_chat/models/llm/image_generation_preferences.dart';
import 'package:ai_chat/models/llm/llm_provider_config.dart';
import 'package:ai_chat/models/llm/llm_provider_model.dart';
import 'package:ai_chat/models/llm/model_capability_override.dart';
import 'package:ai_chat/pages/provider_form_page.dart';
import 'package:ai_chat/repositories/app_settings_repository.dart';
import 'package:ai_chat/services/image_generation_config_resolver.dart';
import 'package:ai_chat/services/llm_model_discovery_service.dart';
import 'package:ai_chat/services/llm_model_test_service.dart';
import 'package:ai_chat/theme/app_theme.dart';
import 'package:ai_chat/widgets/animations/action_mark.dart';
import 'package:ai_chat/widgets/settings/model_catalog.dart';
import 'package:ai_chat/widgets/shared/app_choice_tile.dart';
import 'package:ai_chat/widgets/shared/model_search_field.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

final _providerNameInput = find.byKey(
  const ValueKey('provider-form-name-input'),
);
final _providerBaseUrlInput = find.byKey(
  const ValueKey('provider-form-base-url-input'),
);
final _providerApiKeyInput = find.byKey(
  const ValueKey('provider-form-api-key-input'),
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('provider preset fills the connection and saves with a key',
      (tester) async {
    final repository = await _createRepository();
    final discovery = _FakeDiscoveryService(models: const [
      LlmProviderModel(id: 'new-model', name: 'New model'),
    ]);
    await tester.pumpWidget(MaterialApp(
      theme: AppTheme.light(),
      home: ProviderFormPage(
        repository: repository,
        discoveryService: discovery,
        testService: _FakeModelTestService(),
      ),
    ));
    final preset = find.byKey(const ValueKey('provider-form-preset'));
    final presetButton =
        find.descendant(of: preset, matching: find.byType(InkWell));
    Future<void> openPreset() async {
      FocusManager.instance.primaryFocus?.unfocus();
      await tester.pumpAndSettle();
      await Scrollable.ensureVisible(tester.element(presetButton),
          alignment: .5);
      await tester.pumpAndSettle();
      await tester.tap(presetButton);
      await tester.pumpAndSettle();
    }

    await openPreset();
    await tester.tap(find.text('OpenAI'));
    await tester.pumpAndSettle();
    expect(tester.widget<TextFormField>(_providerNameInput).controller!.text,
        'OpenAI');
    expect(tester.widget<TextFormField>(_providerBaseUrlInput).controller!.text,
        'https://api.openai.com/v1/responses');
    await tester.ensureVisible(_providerApiKeyInput);
    await tester.enterText(_providerApiKeyInput, 'openai-key');
    final addModel = find.text('手动新增模型');
    await tester.ensureVisible(addModel);
    await tester.tap(addModel);
    await tester.pumpAndSettle();
    final modelId = find.widgetWithText(TextFormField, '模型 ID');
    await tester.ensureVisible(modelId);
    await tester.enterText(modelId, 'old-draft');
    await openPreset();
    await tester.tap(find.text('Anthropic'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('取消'));
    await tester.pumpAndSettle();
    expect(find.text('old-draft'), findsWidgets);
    expect(tester.widget<TextFormField>(_providerBaseUrlInput).controller!.text,
        'https://api.openai.com/v1/responses');
    await openPreset();
    await tester.tap(find.text('Anthropic'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('切换'));
    await tester.pumpAndSettle();
    expect(find.text('old-draft'), findsNothing);
    expect(tester.widget<TextFormField>(_providerApiKeyInput).controller!.text,
        isEmpty);
    await tester.enterText(_providerApiKeyInput, 'anthropic-key');
    FocusManager.instance.primaryFocus?.unfocus();
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.text('保存'));
    await tester.tap(find.text('保存'));
    await tester.pumpAndSettle();
    final provider = (await repository.getProviders()).single;
    expect(provider.name, 'Anthropic');
    expect(provider.baseUrl, 'https://api.anthropic.com/v1/messages');
    expect(provider.apiKey, 'anthropic-key');
    expect(provider.models.single.id, 'new-model');
    expect(discovery.callCount, 1);
  });

  group('model settings drafts on a phone', () {
    Future<AppSettingsRepository> open(
        WidgetTester tester, LlmProviderModel model,
        {_FakeDiscoveryService? discovery,
        List<LlmProviderModel> additionalModels = const []}) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(390, 844);
      addTearDown(tester.view.reset);
      final repository = await _createRepository();
      await tester.pumpWidget(MaterialApp(
        theme: AppTheme.light(),
        home: ProviderFormPage(
          initialProvider: LlmProviderConfig(
            id: 'reviewed-provider',
            name: 'Provider',
            apiKey: 'test',
            baseUrl: 'https://example.test/v1',
            models: [model, ...additionalModels],
          ),
          repository: repository,
          discoveryService: discovery ?? _FakeDiscoveryService(),
          testService: _FakeModelTestService(),
        ),
      ));
      await tester.pumpAndSettle();
      return repository;
    }

    Future<void> tap(WidgetTester tester, Finder target) async {
      FocusManager.instance.primaryFocus?.unfocus();
      await tester.pumpAndSettle();
      await Scrollable.ensureVisible(tester.element(target), alignment: .5);
      await tester.pumpAndSettle();
      expect(target.hitTestable(), findsOneWidget);
      await tester.tap(target);
      await tester.pumpAndSettle();
    }

    const configuredModel = LlmProviderModel(
      id: 'custom-model',
      name: 'Custom',
      supportsImageGeneration: true,
      supportsImageInput: true,
      reasoningEffort: 'high',
      capabilityOverride: ModelCapabilityOverride(contextWindowTotal: 120000),
      discoveredMetadata: ModelCapabilityOverride(maxOutputTokens: 24000),
      imagePreferences: ImageGenerationPreferences(format: 'webp'),
    );

    void expectRefreshInHeader(WidgetTester tester) {
      final header = find.byKey(const ValueKey('settings-floating-header'));
      final label = find.text('正在刷新资料');
      expect(label, findsOneWidget);
      expect(find.descendant(of: header, matching: label), findsOneWidget);
      expect(find.bySemanticsLabel('正在刷新资料'), findsOneWidget);
      expect(find.text('正在探测模型'), findsNothing);
      expect(find.byType(ActionMark), findsOneWidget);
      expect(find.descendant(of: header, matching: find.byType(ActionMark)),
          findsOneWidget);
      final bounds = tester.getRect(header);
      final text = tester.getRect(label);
      final mark = tester.getRect(find.byType(ActionMark));
      expect(bounds.contains(text.topLeft), isTrue);
      expect(bounds.contains(text.bottomRight), isTrue);
      expect(mark.overlaps(tester.getRect(find.byTooltip('返回'))), isFalse);
    }

    testWidgets(
        'capability refresh disables its button and restores it on failure',
        (tester) async {
      final pending = Completer<List<LlmProviderModel>>();
      final discovery = _FakeDiscoveryService(pending: pending);
      await open(tester, configuredModel, discovery: discovery);
      await tap(tester, find.text('模型能力与参数'));
      final refresh = find.text('刷新供应商资料');
      await Scrollable.ensureVisible(tester.element(refresh), alignment: .5);
      await tester.pumpAndSettle();
      await tester.tap(refresh);
      await tester.pump();
      expectRefreshInHeader(tester);
      final button = find.widgetWithText(TextButton, '刷新供应商资料');
      expect(tester.widget<TextButton>(button).onPressed, isNull);
      await tester.tap(refresh);
      await tester.pump();
      expect(discovery.callCount, 1);
      pending.complete([]);
      await tester.pumpAndSettle();
      expect(find.text('刷新失败，请检查模型列表和连接配置'), findsOneWidget);
      expect(refresh.hitTestable(), findsOneWidget);
      expect(tester.widget<TextButton>(button).onPressed, isNotNull);
      expect(find.byType(ActionMark), findsNothing);
      expect(find.text('编辑 Provider'), findsOneWidget);
    });

    testWidgets('capability refresh survives collapse and catalog filtering',
        (tester) async {
      final pending = Completer<List<LlmProviderModel>>();
      final discovery = _FakeDiscoveryService(pending: pending);
      await open(tester, configuredModel,
          discovery: discovery,
          additionalModels: List.generate(modelSearchThreshold - 1,
              (i) => LlmProviderModel(id: 'other-$i', name: 'Other $i')));
      await tap(tester, find.text('Custom'));
      final section = find.text('模型能力与参数');
      await tap(tester, section);
      final refresh = find.text('刷新供应商资料');
      await Scrollable.ensureVisible(tester.element(refresh), alignment: .5);
      await tester.pumpAndSettle();
      await tester.tap(refresh);
      await tester.pump();
      expectRefreshInHeader(tester);

      await Scrollable.ensureVisible(tester.element(section), alignment: .5);
      await tester.pump();
      await tester.tap(section);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 350));
      expect(refresh, findsNothing);
      expectRefreshInHeader(tester);
      await tester.tap(section);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 350));
      expect(refresh, findsOneWidget);
      expectRefreshInHeader(tester);

      final search = find.descendant(
          of: find.byType(ModelSearchField), matching: find.byType(TextField));
      await Scrollable.ensureVisible(tester.element(search), alignment: .5);
      await tester.pump();
      await tester.enterText(search, 'other');
      await tester.pump();
      expect(section, findsNothing);
      expectRefreshInHeader(tester);
      await tester.enterText(search, '');
      await tester.pump();
      expect(section, findsOneWidget);
      expectRefreshInHeader(tester);
      expect(discovery.callCount, 1);
      pending.complete([configuredModel]);
      await tester.pumpAndSettle();
      expect(find.text('模型资料已刷新，请保存配置'), findsOneWidget);
      expect(find.byType(ActionMark), findsNothing);
      expect(find.text('编辑 Provider'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets(
        'capability refresh stays readable on a narrow reduced-motion screen',
        (tester) async {
      final pending = Completer<List<LlmProviderModel>>();
      await open(tester, configuredModel,
          discovery: _FakeDiscoveryService(pending: pending));
      tester.view.physicalSize = const Size(320, 740);
      tester.platformDispatcher.textScaleFactorTestValue = 2;
      tester.platformDispatcher.accessibilityFeaturesTestValue =
          const FakeAccessibilityFeatures(disableAnimations: true);
      addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
      addTearDown(
          tester.platformDispatcher.clearAccessibilityFeaturesTestValue);
      await tester.pumpAndSettle();
      await tap(tester, find.text('模型能力与参数'));
      await tap(tester, find.text('刷新供应商资料'));
      expectRefreshInHeader(tester);
      pending.complete([configuredModel]);
      await tester.pumpAndSettle();
      expect(find.byType(ActionMark), findsNothing);
      expect(find.text('编辑 Provider'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    for (final restore in [true, false]) {
      testWidgets(
          restore
              ? 'restoring the original ID restores its settings'
              : 'saving a different ID does not carry old model settings',
          (tester) async {
        final repository = await open(tester, configuredModel);
        final id = find.widgetWithText(TextFormField, '模型 ID');
        await tester.ensureVisible(id);
        await tester.enterText(id, 'new-model');
        await tester.pumpAndSettle();
        if (restore) {
          await tester.enterText(id, configuredModel.id);
          await tester.pumpAndSettle();
        }
        await tap(tester, find.text('保存'));
        final saved = (await repository.getProviders()).single.models.single;
        expect(saved.id, restore ? configuredModel.id : 'new-model');
        expect(saved.reasoningEffort, restore ? 'high' : null);
        expect(saved.supportsImageGeneration, restore);
        expect(saved.supportsImageInput, restore);
        expect(saved.capabilityOverride?.contextWindowTotal,
            restore ? 120000 : null);
        expect(
            saved.discoveredMetadata?.maxOutputTokens, restore ? 24000 : null);
        expect(saved.imagePreferences?.format, restore ? 'webp' : null);
      });
    }

    testWidgets('a closed capability section still validates typed limits',
        (tester) async {
      final repository = await open(tester, configuredModel);
      final capabilities = find.text('模型能力与参数');
      await tap(tester, capabilities);
      final limit = find.widgetWithText(TextFormField, '总上下文上限覆盖');
      await tester.ensureVisible(limit);
      await tester.enterText(limit, '0');
      await tap(tester, capabilities);
      expect(limit, findsNothing);
      await tap(tester, find.text('保存'));
      expect(await repository.getProviders(), isEmpty);
      expect(find.text('请输入正整数'), findsOneWidget);
      await tester.ensureVisible(limit);
      await tester.enterText(limit, '150000');
      await tap(tester, find.text('保存'));
      final saved = (await repository.getProviders()).single.models.single;
      expect(saved.capabilityOverride?.contextWindowTotal, 150000);
    });

    testWidgets('image choices prevent incompatible JPEG and transparency',
        (tester) async {
      final repository = await open(
          tester,
          const LlmProviderModel(
            id: 'gpt-image-1',
            name: '',
            supportsImageGeneration: true,
          ));
      Finder choice(String label) => find.widgetWithText(AppChoiceTile, label);
      await tap(tester, find.text('模型能力与参数'));
      await tap(tester, find.text('输出格式'));
      await tap(tester, choice('jpeg'));
      await tap(tester, find.text('背景'));
      expect(
          tester.widget<AppChoiceTile>(choice('transparent')).onSelect, isNull);
      expect(find.text('JPEG 不支持透明背景'), findsOneWidget);
      await tap(tester, choice('opaque'));
      await tap(tester, find.text('输出格式'));
      await tap(tester, choice('webp'));
      await tap(tester, find.text('背景'));
      await tap(tester, choice('transparent'));
      await tap(tester, find.text('输出格式'));
      expect(tester.widget<AppChoiceTile>(choice('jpeg')).onSelect, isNull);
      await tap(tester, choice('webp'));
      await tap(tester, find.text('保存'));
      final saved = (await repository.getProviders()).single.models.single;
      expect(saved.imagePreferences?.format, 'webp');
      expect(saved.imagePreferences?.background, 'transparent');
    });

    testWidgets(
        'saving a legacy incompatible image pair opens the model details',
        (tester) async {
      final repository = await open(
          tester,
          const LlmProviderModel(
            id: 'gpt-image-1',
            name: '',
            supportsImageGeneration: true,
            imagePreferences: ImageGenerationPreferences(
              format: 'jpeg',
              background: 'transparent',
            ),
          ));
      await tap(tester, find.text('保存'));
      expect(await repository.getProviders(), isEmpty);
      expect(find.text('透明背景需要 PNG 或 WebP'), findsOneWidget);
      expect(find.text('输出格式'), findsOneWidget);
    });
  });

  group('local model catalog', () {
    const initial = LlmProviderModel(
      id: 'model-00',
      name: '自定义',
      supportsImageInput: true,
      supportsImageGeneration: true,
    );
    final results = [
      for (var i = 0; i < 30; i++)
        LlmProviderModel(
          id: 'model-${i.toString().padLeft(2, '0')}',
          name: i == 29
              ? 'Moon Alpha'
              : i == 28
                  ? 'Moon Beta'
                  : '',
        ),
      // Duplicates from the service must not be selectable twice.
      const LlmProviderModel(id: 'model-01', name: 'duplicate'),
    ];
    late _FakeDiscoveryService service;
    late AppSettingsRepository repository;
    final picker = find.byType(ModelDiscoverySheet);
    final search =
        find.descendant(of: picker, matching: find.byType(TextField));
    Finder item(String id) => find.byKey(ValueKey('discovered-$id'));
    Future<void> open(WidgetTester tester, {double scale = 1}) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize =
          Size(scale == 1 ? 390 : 320, scale == 1 ? 844 : 740);
      addTearDown(tester.view.reset);
      repository = await _createRepository();
      service = _FakeDiscoveryService(models: results);
      await tester.pumpWidget(MaterialApp(
        theme: AppTheme.light(),
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(context)
              .copyWith(textScaler: TextScaler.linear(scale)),
          child: child!,
        ),
        home: ProviderFormPage(
          initialProvider: const LlmProviderConfig(
              id: 'demo',
              name: 'Provider',
              apiKey: 'sample',
              baseUrl: 'https://example.org/v1',
              models: [initial],
              sideModelId: 'model-00'),
          discoveryService: service,
          repository: repository,
          testService: _FakeModelTestService(),
        ),
      ));
      await tester.pumpAndSettle();
      await tester.enterText(
          find.widgetWithText(TextFormField, '模型名称 1'), '保留草稿');
      await Scrollable.ensureVisible(tester.element(find.text('探测模型')),
          alignment: .5);
      await tester.tap(find.text('探测模型'));
      await tester.pumpAndSettle();
      expect(find.text('探测结果 · 30'), findsOneWidget);
    }

    testWidgets(
        '30 results are dense, searchable and merge only marked models in provider order',
        (tester) async {
      await open(tester);
      expect(tester.getSemantics(item('model-00')),
          containsSemantics(isChecked: true, isEnabled: false));
      expect(tester.getSize(item('model-01')).height, greaterThanOrEqualTo(44));
      expect(find.byType(ModelCatalogRow).hitTestable().evaluate().length,
          greaterThanOrEqualTo(9));
      await tester.tap(item('model-00'));
      expect(find.text('添加 1'), findsNothing);
      await tester.enterText(search, '  mOoN  ');
      await tester.pumpAndSettle();
      expect(item('model-29'), findsOneWidget);
      await tester.tap(find.text('全选结果'));
      await tester.pumpAndSettle();
      expect(find.text('添加 2'), findsOneWidget);
      await tester.enterText(search, 'MODEL-01');
      await tester.pumpAndSettle();
      await tester.tap(item('model-01'));
      await tester.pumpAndSettle();
      expect(find.text('添加 3'), findsOneWidget);
      await tester.enterText(search, 'not-found');
      await tester.pumpAndSettle();
      expect(find.text('没有匹配的模型'), findsOneWidget);
      await tester.tap(find.byTooltip('清除搜索'));
      await tester.pumpAndSettle();
      expect(tester.getSemantics(item('model-01')),
          containsSemantics(isChecked: true));
      expect(service.callCount, 1);
      await tester.tap(find.text('添加 3'));
      await tester.pumpAndSettle();
      expect(await repository.getProviders(), isEmpty);
      expect(
          find.descendant(
              of: find.byType(ModelCatalogRow), matching: find.text('保留草稿')),
          findsOneWidget);
      expect(find.text('模型 ID'), findsNothing);
      await tester.ensureVisible(find.text('保存'));
      await tester.tap(find.text('保存'));
      await tester.pumpAndSettle();
      final provider = (await repository.getProviders()).single;
      expect(provider.models.map((m) => m.id),
          ['model-00', 'model-01', 'model-28', 'model-29']);
      expect(provider.models.first.name, '保留草稿');
      expect(provider.models.first.supportsImageGeneration, isTrue);
      expect(provider.models.first.supportsImageInput, isTrue);
      expect(provider.sideModelId, 'model-00');
    });

    testWidgets(
        'cancel preserves the expanded draft and does not persist any choices',
        (tester) async {
      await open(tester);
      await tester.tap(find.text('全选'));
      await tester.pumpAndSettle();
      expect(find.text('添加 29'), findsOneWidget);
      await tester.tap(find.byTooltip('关闭'));
      await tester.pumpAndSettle();
      expect(picker, findsNothing);
      expect(find.widgetWithText(TextFormField, '保留草稿'), findsOneWidget);
      expect(find.text('model-01'), findsNothing);
      expect(await repository.getProviders(), isEmpty);
    });

    testWidgets(
        'all results can be filtered again in the form and side model selector',
        (tester) async {
      await open(tester);
      await tester.tap(find.text('全选'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('添加 29'));
      await tester.pumpAndSettle();
      final field = find.descendant(
          of: find.byType(ModelSearchField), matching: find.byType(TextField));
      await tester.ensureVisible(field);
      await tester.enterText(field, 'ALPHA');
      await tester.pumpAndSettle();
      expect(find.byType(ModelCatalogRow), findsOneWidget);
      await tester.ensureVisible(find.text('Moon Alpha'));
      await tester.tap(find.text('Moon Alpha'));
      await tester.pumpAndSettle();
      expect(find.text('模型 ID'), findsOneWidget);
      final side =
          find.byKey(const ValueKey('provider-form-side-model-select'));
      await tester.ensureVisible(side);
      await tester.tap(side);
      await tester.pumpAndSettle();
      await tester.enterText(field.last, 'MODEL-28');
      await tester.pumpAndSettle();
      await tester.tap(find.text('Moon Beta'));
      await tester.pumpAndSettle();
      expect(find.descendant(of: side, matching: find.text('Moon Beta')),
          findsOneWidget);
      expect(service.callCount, 1);
    });

    testWidgets(
        'double text size and keyboard keep filtered results actionable',
        (tester) async {
      await open(tester, scale: 2);
      tester.view.viewInsets = const FakeViewPadding(bottom: 310);
      await tester.enterText(search, 'MOON ALPHA');
      await tester.pumpAndSettle();
      await tester.ensureVisible(item('model-29'));
      await tester.tap(item('model-29'));
      await tester.pumpAndSettle();
      await tester.ensureVisible(find.text('添加 1'));
      await tester.tap(find.text('添加 1'));
      await tester.pumpAndSettle();
      expect(picker, findsNothing);
      expect(find.text('Moon Alpha'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  });

  testWidgets('provider controls wrap at double size and mask short keys',
      (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(320, 740);
    addTearDown(tester.view.reset);
    final repository = await _createRepository();
    await tester.pumpWidget(MaterialApp(
        theme: AppTheme.light(),
        builder: (context, child) => MediaQuery(
            data: MediaQuery.of(context).copyWith(
                textScaler: const TextScaler.linear(2),
                disableAnimations: true),
            child: child!),
        home: ProviderFormPage(
            initialProvider: const LlmProviderConfig(
                id: 'demo',
                name: '示例',
                apiKey: 'short',
                baseUrl: 'https://example.org/v1',
                models: [LlmProviderModel(id: 'image', name: '')]),
            repository: repository,
            discoveryService: _FakeDiscoveryService())));
    await tester.pumpAndSettle();
    expect(find.text('short'), findsNothing);
    expect(find.text('••••••••'), findsOneWidget);
    expect(find.byType(CheckboxListTile), findsNothing);
    await tester.ensureVisible(find.text('支持生图'));
    await tester.tap(find.text('支持生图'));
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.text('测试生图'));
    expect(find.text('测试生图').hitTestable(), findsOneWidget);
    expect(tester.takeException(), isNull);
    expect(await repository.getProviders(), isEmpty);
  });

  testWidgets('provider form page uses immersive editor header',
      (tester) async {
    await tester.binding.setSurfaceSize(const Size(900, 1200));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final repository = await _createRepository();

    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.light(),
        home: ProviderFormPage(
          repository: repository,
          discoveryService: _FakeDiscoveryService(),
          testService: _FakeModelTestService(),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(
      find.byKey(const ValueKey('settings-floating-header')),
      findsOneWidget,
    );
    expect(find.text('新增 Provider'), findsWidgets);
  });

  testWidgets(
      'provider form shows speed test in connection section and model actions',
      (tester) async {
    await tester.binding.setSurfaceSize(const Size(900, 1200));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final repository = await _createRepository();

    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.light(),
        home: ProviderFormPage(
          repository: repository,
          discoveryService: _FakeDiscoveryService(),
          testService: _FakeModelTestService(),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('连接与鉴权'), findsOneWidget);
    expect(find.text('模型目录'), findsOneWidget);
    expect(find.text('测速'), findsOneWidget);
    expect(find.byIcon(Icons.bolt_rounded), findsNothing);
    expect(tester.getSize(find.widgetWithText(OutlinedButton, '测速')).height,
        greaterThanOrEqualTo(44));
    expect(find.text('探测模型'), findsOneWidget);
    expect(find.text('Ping'), findsNothing);
    expect(find.text('Pong'), findsNothing);

    expect(find.text('用于展示（例如：OpenAI）'), findsOneWidget);
  });

  testWidgets('provider form removes decorative hero and uses grouped editor',
      (tester) async {
    await tester.binding.setSurfaceSize(const Size(900, 1200));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final repository = await _createRepository();

    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.light(),
        home: ProviderFormPage(
          repository: repository,
          discoveryService: _FakeDiscoveryService(),
          testService: _FakeModelTestService(),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('配置新的模型连接'), findsNothing);
    expect(find.text('新增 Provider'), findsOneWidget);
    expect(find.text('连接与鉴权'), findsOneWidget);
    expect(find.text('模型目录'), findsOneWidget);
    expect(find.text('高级运行时'), findsNothing);
  });

  testWidgets('provider form uses custom field shells for primary controls',
      (tester) async {
    await tester.binding.setSurfaceSize(const Size(900, 1200));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final repository = await _createRepository();

    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.light(),
        home: ProviderFormPage(
          initialProvider: const LlmProviderConfig(
            id: 'openai',
            name: 'OpenAI',
            apiKey: 'test-key',
            baseUrl: 'https://api.openai.com/v1/responses',
            models: [
              LlmProviderModel(id: 'gpt-4o-mini', name: 'GPT-4o mini'),
            ],
            sideModelId: 'gpt-4o-mini',
          ),
          repository: repository,
          discoveryService: _FakeDiscoveryService(),
          testService: _FakeModelTestService(),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(
        find.byKey(const ValueKey('provider-form-name-field')), findsOneWidget);
    expect(find.byKey(const ValueKey('provider-form-base-url-field')),
        findsOneWidget);
    expect(find.byKey(const ValueKey('provider-form-api-key-field')),
        findsOneWidget);
    expect(find.byKey(const ValueKey('provider-form-api-style-select')),
        findsOneWidget);
    expect(find.byKey(const ValueKey('provider-form-side-model-select')),
        findsOneWidget);
    expect(find.text('OpenAI Responses'), findsOneWidget);
    expect(find.text('GPT-4o mini'), findsWidgets);
  });

  testWidgets('saving with empty model list auto-discovers and runs speed test',
      (tester) async {
    await tester.binding.setSurfaceSize(const Size(900, 1200));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final repository = await _createRepository();
    final discoveryService = _FakeDiscoveryService(
      models: const [
        LlmProviderModel(id: 'gpt-4o-mini', name: ''),
        LlmProviderModel(id: 'gpt-4.1', name: ''),
      ],
    );
    final testService = _FakeModelTestService();

    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.light(),
        home: ProviderFormPage(
          repository: repository,
          discoveryService: discoveryService,
          testService: testService,
        ),
      ),
    );
    await tester.pumpAndSettle();

    await tester.enterText(
      _providerNameInput,
      'OpenAI',
    );
    await tester.enterText(
      _providerBaseUrlInput,
      'https://api.openai.com/v1',
    );
    await tester.enterText(
      _providerApiKeyInput,
      'test-key',
    );

    await tester.ensureVisible(find.text('保存'));
    await tester.tap(find.text('保存'));
    await tester.pumpAndSettle();

    expect(discoveryService.callCount, 1);
    expect(testService.speedTestCallCount, 1);
    expect(testService.lastSpeedModelId, 'gpt-4o-mini');

    final providers = await repository.getProviders();
    final selection = await repository.getSelectionState();
    expect(providers, hasLength(1));
    expect(providers.single.models.map((item) => item.id), [
      'gpt-4o-mini',
      'gpt-4.1',
    ]);
    expect(providers.single.models.map((item) => item.name), [
      'gpt-4o-mini',
      'gpt-4.1',
    ]);
    expect(providers.single.apiKey, 'test-key');
    expect(selection.selectedModelId, 'gpt-4o-mini');
  });

  testWidgets('saving with existing models skips auto-discovery',
      (tester) async {
    await tester.binding.setSurfaceSize(const Size(900, 1200));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final repository = await _createRepository();
    final discoveryService = _FakeDiscoveryService(
      models: const [LlmProviderModel(id: 'should-not-run', name: '')],
    );
    final testService = _FakeModelTestService();

    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.light(),
        home: ProviderFormPage(
          initialProvider: const LlmProviderConfig(
            id: 'openai',
            name: 'OpenAI',
            apiKey: 'test-key',
            baseUrl: 'https://api.openai.com/v1',
            models: [
              LlmProviderModel(id: 'gpt-4o-mini', name: ''),
            ],
          ),
          repository: repository,
          discoveryService: discoveryService,
          testService: testService,
        ),
      ),
    );
    await tester.pumpAndSettle();

    await tester.ensureVisible(find.text('保存'));
    await tester.tap(find.text('保存'));
    await tester.pumpAndSettle();

    expect(discoveryService.callCount, 0);
    expect(testService.speedTestCallCount, 0);

    final providers = await repository.getProviders();
    expect(providers.single.models.map((item) => item.id), ['gpt-4o-mini']);
    expect(providers.single.models.map((item) => item.name), ['gpt-4o-mini']);
  });

  testWidgets('speed test feedback avoids exposing ping pong wording',
      (tester) async {
    await tester.binding.setSurfaceSize(const Size(900, 1200));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final repository = await _createRepository();

    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.light(),
        home: ProviderFormPage(
          initialProvider: const LlmProviderConfig(
            id: 'openai',
            name: 'OpenAI',
            apiKey: 'test-key',
            baseUrl: 'https://api.openai.com/v1',
            models: [
              LlmProviderModel(id: 'gpt-4o-mini', name: ''),
            ],
          ),
          repository: repository,
          discoveryService: _FakeDiscoveryService(),
          testService: _FakeModelTestService(),
        ),
      ),
    );
    await tester.pumpAndSettle();

    await tester.ensureVisible(find.text('测速'));
    await tester.tap(find.text('测速'));
    await tester.pump();

    expect(find.textContaining('测速完成，连接正常：首次响应 120ms · 再次响应 180ms'),
        findsOneWidget);
    expect(find.textContaining('Ping'), findsNothing);
    expect(find.textContaining('Pong'), findsNothing);
  });

  testWidgets('api key masks when unfocused and reveals full value on focus',
      (tester) async {
    await tester.binding.setSurfaceSize(const Size(900, 1200));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final repository = await _createRepository();

    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.light(),
        home: ProviderFormPage(
          initialProvider: const LlmProviderConfig(
            id: 'openai',
            name: 'OpenAI',
            apiKey: 'abcd1234wxyz',
            baseUrl: 'https://api.openai.com/v1',
            models: [
              LlmProviderModel(id: 'gpt-4o-mini', name: ''),
            ],
          ),
          repository: repository,
          discoveryService: _FakeDiscoveryService(),
          testService: _FakeModelTestService(),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('abcd*****wxyz'), findsOneWidget);
    expect(find.text('abcd1234wxyz'), findsNothing);

    await tester.ensureVisible(_providerApiKeyInput);
    await tester.tap(_providerApiKeyInput);
    await tester.pumpAndSettle();

    expect(find.text('abcd1234wxyz'), findsOneWidget);
    expect(find.text('abcd*****wxyz'), findsNothing);

    await tester.ensureVisible(_providerNameInput);
    await tester.tap(_providerNameInput);
    await tester.pumpAndSettle();

    expect(find.text('abcd*****wxyz'), findsOneWidget);
  });

  testWidgets('model name defaults to model id for manual rows',
      (tester) async {
    await tester.binding.setSurfaceSize(const Size(900, 1200));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final repository = await _createRepository();

    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.light(),
        home: ProviderFormPage(
          repository: repository,
          discoveryService: _FakeDiscoveryService(),
          testService: _FakeModelTestService(),
        ),
      ),
    );
    await tester.pumpAndSettle();

    await tester.ensureVisible(find.text('手动新增模型'));
    await tester.tap(find.text('手动新增模型'));
    await tester.pumpAndSettle();
    await tester.enterText(
      find.widgetWithText(TextFormField, '模型 ID'),
      'gpt-4o-mini',
    );
    await tester.pumpAndSettle();

    final modelNameField = tester.widget<TextFormField>(
      find.widgetWithText(TextFormField, '模型名称 1'),
    );
    expect(modelNameField.controller?.text, 'gpt-4o-mini');
  });

  testWidgets('model effort selection is saved with its capability profile',
      (tester) async {
    await tester.binding.setSurfaceSize(const Size(900, 1200));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final repository = await _createRepository();
    await tester.pumpWidget(MaterialApp(
      theme: AppTheme.light(),
      home: ProviderFormPage(
        initialProvider: const LlmProviderConfig(
          id: 'p',
          name: 'Provider',
          apiKey: 'test',
          baseUrl: 'https://example.test/v1/responses',
          models: [LlmProviderModel(id: 'gpt-5.4', name: '')],
        ),
        repository: repository,
        discoveryService: _FakeDiscoveryService(),
        testService: _FakeModelTestService(),
      ),
    ));
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.text('推理强度'));
    await tester.tap(find.text('推理强度'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('high'));
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.text('保存'));
    await tester.tap(find.text('保存'));
    await tester.pumpAndSettle();
    expect(
        (await repository.getProviders()).single.models.single.reasoningEffort,
        'high');
  });

  testWidgets('model row saves image generation capability checkbox',
      (tester) async {
    await tester.binding.setSurfaceSize(const Size(900, 1200));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final repository = await _createRepository();

    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.light(),
        home: ProviderFormPage(
          repository: repository,
          discoveryService: _FakeDiscoveryService(),
          testService: _FakeModelTestService(),
        ),
      ),
    );
    await tester.pumpAndSettle();

    await tester.enterText(
      _providerNameInput,
      'Beehears',
    );
    await tester.enterText(
      _providerBaseUrlInput,
      'https://ai.beehears.com/v1',
    );
    await tester.enterText(
      _providerApiKeyInput,
      'image-key',
    );
    await tester.ensureVisible(find.text('手动新增模型'));
    await tester.tap(find.text('手动新增模型'));
    await tester.pumpAndSettle();
    await tester.enterText(
      find.widgetWithText(TextFormField, '模型 ID'),
      'gpt-image-2',
    );
    await tester.ensureVisible(find.text('支持生图'));
    await tester.tap(find.text('支持生图'));
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.text('保存'));
    await tester.tap(find.text('保存'));
    await tester.pumpAndSettle();

    final providers = await repository.getProviders();
    expect(providers.single.models.single.supportsImageGeneration, isTrue);
  });

  testWidgets('image generation test requires confirmation and debounces taps',
      (tester) async {
    await tester.binding.setSurfaceSize(const Size(900, 1200));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final repository = await _createRepository();
    final testService = _FakeModelTestService();
    final imageTestCompleter = testService.holdNextImageGenerationTest();

    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.light(),
        home: ProviderFormPage(
          initialProvider: const LlmProviderConfig(
            id: 'beehears',
            name: 'Beehears',
            apiKey: 'image-key',
            baseUrl: 'https://ai.beehears.com/v1',
            models: [
              LlmProviderModel(id: 'gpt-image-2', name: 'GPT Image 2'),
            ],
          ),
          repository: repository,
          discoveryService: _FakeDiscoveryService(),
          testService: testService,
        ),
      ),
    );
    await tester.pumpAndSettle();

    await tester.ensureVisible(find.text('测试生图'));
    await tester.tap(find.text('测试生图'));
    await tester.pumpAndSettle();
    expect(find.textContaining('可能较慢且产生费用'), findsOneWidget);

    await tester.ensureVisible(find.text('取消'));
    await tester.tap(find.text('取消'));
    await tester.pumpAndSettle();
    expect(testService.imageGenerationTestCallCount, 0);

    await tester.ensureVisible(find.text('测试生图'));
    await tester.tap(find.text('测试生图'));
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.text('确认测试'));
    await tester.tap(find.text('确认测试'));
    await tester.pump();
    expect(testService.imageGenerationTestCallCount, 1);

    await tester.ensureVisible(find.text('测试中'));
    await tester.tap(find.text('测试中'));
    await tester.pump();
    expect(testService.imageGenerationTestCallCount, 1);

    imageTestCompleter.complete(
      const LlmImageGenerationProbeResult(
        modelId: 'gpt-image-2',
        latency: Duration(milliseconds: 900),
      ),
    );
    await tester.pumpAndSettle();

    expect(testService.imageGenerationTestCallCount, 1);
    expect(find.text('支持生图'), findsOneWidget);
    final additionalConfig = await repository.getAdditionalConfig();
    expect(
      additionalConfig['image_generation.default_provider_id'],
      'beehears',
    );
    expect(
      additionalConfig['image_generation.default_model_id'],
      'gpt-image-2',
    );
  });

  testWidgets(
      'saving a backup from the image editor keeps the active image model',
      (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(390, 844);
    addTearDown(tester.view.reset);
    final repository = await _createRepository();
    const provider = LlmProviderConfig(
      id: 'images',
      name: 'Images',
      apiKey: 'test-key',
      baseUrl: 'https://images.example/v1',
      models: [
        LlmProviderModel(
          id: 'original-image',
          name: 'Original',
          supportsImageGeneration: true,
        ),
      ],
    );
    await repository.saveProvider(provider);
    Future<ImageGenerationRuntimeConfig?> resolveImageModel() async =>
        const ImageGenerationConfigResolver().resolve(
          providers: await repository.getProviders(),
          additionalConfig: await repository.getAdditionalConfig(),
        );
    expect((await resolveImageModel())?.model, 'original-image');
    expect(await repository.getAdditionalConfig(), isEmpty);

    await tester.pumpWidget(MaterialApp(
      theme: AppTheme.light(),
      home: ProviderFormPage(
        repository: repository,
        discoveryService: _FakeDiscoveryService(),
        testService: _FakeModelTestService(),
        initialProvider: provider,
        imageModelOnly: true,
      ),
    ));
    await tester.pumpAndSettle();
    await tester.enterText(
        find.widgetWithText(TextFormField, '模型 ID'), 'backup-image');
    await tester.ensureVisible(find.text('保存'));
    await tester.tap(find.text('保存'));
    await tester.pumpAndSettle();

    final saved = (await repository.getProviders()).single;
    expect(saved.models.map((model) => model.id),
        ['original-image', 'backup-image']);
    expect((await resolveImageModel())?.model, 'original-image');
  });

  testWidgets(
      'set as global image generation model persists independent config',
      (tester) async {
    await tester.binding.setSurfaceSize(const Size(900, 1200));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final repository = await _createRepository();

    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.light(),
        home: ProviderFormPage(
          initialProvider: const LlmProviderConfig(
            id: 'beehears',
            name: 'Beehears',
            apiKey: 'image-key',
            baseUrl: 'https://ai.beehears.com/v1',
            models: [
              LlmProviderModel(id: 'gpt-image-2', name: 'GPT Image 2'),
            ],
          ),
          repository: repository,
          discoveryService: _FakeDiscoveryService(),
          testService: _FakeModelTestService(),
        ),
      ),
    );
    await tester.pumpAndSettle();

    await tester.ensureVisible(find.text('设为全局生图模型'));
    await tester.tap(find.text('设为全局生图模型'));
    await tester.pumpAndSettle();

    final providers = await repository.getProviders();
    expect(providers.single.models.single.supportsImageGeneration, isTrue);
    final additionalConfig = await repository.getAdditionalConfig();
    expect(
      additionalConfig['image_generation.default_provider_id'],
      'beehears',
    );
    expect(
      additionalConfig['image_generation.default_model_id'],
      'gpt-image-2',
    );
  });

  testWidgets('base url with explicit endpoint auto-selects matching api style',
      (tester) async {
    await tester.binding.setSurfaceSize(const Size(900, 1200));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final repository = await _createRepository();

    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.light(),
        home: ProviderFormPage(
          repository: repository,
          discoveryService: _FakeDiscoveryService(),
          testService: _FakeModelTestService(),
        ),
      ),
    );
    await tester.pumpAndSettle();

    await tester.enterText(
      _providerBaseUrlInput,
      'https://api.example.com/v1/messages',
    );
    await tester.pumpAndSettle();

    expect(find.text('API Style'), findsOneWidget);
    expect(find.text('Anthropic Messages'), findsOneWidget);
  });

  testWidgets('api style picker uses product titles and protocol subtitles',
      (tester) async {
    await tester.binding.setSurfaceSize(const Size(900, 1200));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final repository = await _createRepository();

    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.light(),
        home: ProviderFormPage(
          initialProvider: const LlmProviderConfig(
            id: 'openai',
            name: 'OpenAI',
            apiKey: 'test-key',
            baseUrl: 'https://api.openai.com/v1/responses',
            models: [
              LlmProviderModel(id: 'gpt-4o-mini', name: ''),
            ],
          ),
          repository: repository,
          discoveryService: _FakeDiscoveryService(),
          testService: _FakeModelTestService(),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('API Style'), findsOneWidget);
    expect(find.text('如果粘贴了完整 endpoint，会自动识别；也可以手动切换。'), findsNothing);

    await tester.ensureVisible(find.text('OpenAI Responses'));
    await tester.tap(find.text('OpenAI Responses'));
    await tester.pumpAndSettle();

    expect(find.text('OpenAI Responses'), findsWidgets);
    expect(find.text('OpenAI Chat Completions'), findsOneWidget);
    expect(find.text('Anthropic Messages'), findsOneWidget);
    final choices = find.byType(AppChoiceTile);
    expect(choices, findsNWidgets(3));
    expect(tester.getSemantics(choices.first),
        containsSemantics(isSelected: true));
    expect(find.text('responses'), findsOneWidget);
    expect(find.text('chat_completions'), findsOneWidget);
    expect(find.text('anthropic_messages'), findsOneWidget);
    expect(find.text('Responses API'), findsNothing);
    expect(find.text('Chat Completions'), findsNothing);
    expect(find.text('适合 OpenAI Responses 兼容接口。'), findsNothing);
  });

  testWidgets('side model marks the current choice without repeating its id',
      (tester) async {
    await tester.binding.setSurfaceSize(const Size(390, 844));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await tester.pumpWidget(MaterialApp(
      theme: AppTheme.light(),
      home: ProviderFormPage(
        initialProvider: const LlmProviderConfig(
          id: 'example',
          name: '示例',
          apiKey: 'test-key',
          baseUrl: 'https://api.example.com/v1/responses',
          models: [
            LlmProviderModel(id: 'fallback-id', name: ''),
            LlmProviderModel(id: 'separate-id', name: '辅助模型'),
            LlmProviderModel(
              id: 'google/gemini-nano-banana-3',
              name: '专用生图模型',
            ),
          ],
          sideModelId: 'fallback-id',
        ),
        repository: await _createRepository(),
        discoveryService: _FakeDiscoveryService(),
        testService: _FakeModelTestService(),
      ),
    ));
    await tester.pumpAndSettle();
    final field = find.byKey(const ValueKey('provider-form-side-model-select'));
    await tester.ensureVisible(field);
    await tester.tap(field);
    await tester.pumpAndSettle();
    final choices = find.byType(AppChoiceTile);
    expect(choices, findsNWidgets(3));
    expect(find.descendant(of: choices, matching: find.text('fallback-id')),
        findsOneWidget);
    expect(find.descendant(of: choices, matching: find.text('separate-id')),
        findsOneWidget);
    expect(find.descendant(of: choices, matching: find.text('专用生图模型')),
        findsNothing);
    expect(find.text('默认缺省'), findsNothing);
    expect(tester.getSemantics(choices.at(1)),
        containsSemantics(isSelected: true));
    await tester.tap(choices.at(2));
    await tester.pumpAndSettle();
    expect(find.descendant(of: field, matching: find.text('辅助模型')),
        findsOneWidget);
    await tester.tap(field);
    await tester.pumpAndSettle();
    expect(tester.getSemantics(choices.at(2)),
        containsSemantics(isSelected: true));
    await tester.tap(choices.first);
    await tester.pumpAndSettle();
    expect(find.descendant(of: field, matching: find.text('与主模型一致')),
        findsOneWidget);
    final image = find.text('专用生图模型');
    await tester.ensureVisible(image);
    await tester.tap(image);
    await tester.pumpAndSettle();
    expect(find.text('用于当前会话'), findsNothing);
    expect(find.text('设为全局生图模型'), findsOneWidget);
  });

  testWidgets('manual api style selection rewrites base url before save',
      (tester) async {
    await tester.binding.setSurfaceSize(const Size(900, 1200));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final repository = await _createRepository();

    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.light(),
        home: ProviderFormPage(
          repository: repository,
          discoveryService: _FakeDiscoveryService(
            models: const [LlmProviderModel(id: 'gpt-4o-mini', name: '')],
          ),
          testService: _FakeModelTestService(),
        ),
      ),
    );
    await tester.pumpAndSettle();

    await tester.enterText(
      _providerNameInput,
      'Example',
    );
    await tester.enterText(
      _providerBaseUrlInput,
      'https://api.example.com/v1/messages',
    );
    await tester.enterText(
      _providerApiKeyInput,
      'test-key',
    );

    await tester.ensureVisible(find.text('Anthropic Messages'));
    await tester.tap(find.text('Anthropic Messages'));
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.text('OpenAI Responses').last);
    await tester.tap(find.text('OpenAI Responses').last);
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.text('保存'));
    await tester.tap(find.text('保存'));
    await tester.pumpAndSettle();

    final providers = await repository.getProviders();
    expect(providers.single.baseUrl, 'https://api.example.com/v1/responses');
  });
}

Future<AppSettingsRepository> _createRepository() async {
  SharedPreferences.setMockInitialValues({});
  return AppSettingsRepository(
    await SharedPreferences.getInstance(),
    localDefaultsLoader: () async => null,
  );
}

class _FakeDiscoveryService extends LlmModelDiscoveryService {
  _FakeDiscoveryService({this.models = const [], this.pending});

  final Completer<List<LlmProviderModel>>? pending;

  final List<LlmProviderModel> models;
  int callCount = 0;

  @override
  Future<List<LlmProviderModel>> discoverModels({
    required LlmProviderConfig provider,
  }) async {
    callCount += 1;
    if (pending != null) return pending!.future;
    return models;
  }
}

class _FakeModelTestService extends LlmModelTestService {
  int speedTestCallCount = 0;
  int imageGenerationTestCallCount = 0;
  String? lastSpeedModelId;
  String? lastImageGenerationModelId;
  final List<LlmModelProbeType> probeCallTypes = <LlmModelProbeType>[];
  final List<String> probeCallModelIds = <String>[];
  Completer<LlmImageGenerationProbeResult>? _heldImageGenerationTest;

  Completer<LlmImageGenerationProbeResult> holdNextImageGenerationTest() {
    final completer = Completer<LlmImageGenerationProbeResult>();
    _heldImageGenerationTest = completer;
    return completer;
  }

  @override
  Future<LlmModelSpeedTestResult> speedTestModel({
    required LlmProviderConfig provider,
    required LlmProviderModel model,
  }) async {
    speedTestCallCount += 1;
    lastSpeedModelId = model.id;
    return LlmModelSpeedTestResult(
      ping: LlmModelProbeResult(
        probeType: LlmModelProbeType.ping,
        modelId: model.id,
        responseText: 'ping',
        latency: const Duration(milliseconds: 120),
      ),
      pong: LlmModelProbeResult(
        probeType: LlmModelProbeType.pong,
        modelId: model.id,
        responseText: 'pong',
        latency: const Duration(milliseconds: 180),
      ),
    );
  }

  @override
  Future<LlmModelProbeResult> probeModel({
    required LlmProviderConfig provider,
    required LlmProviderModel model,
    required LlmModelProbeType probeType,
  }) async {
    probeCallTypes.add(probeType);
    probeCallModelIds.add(model.id);
    return LlmModelProbeResult(
      probeType: probeType,
      modelId: model.id,
      responseText: probeType == LlmModelProbeType.ping ? 'ping' : 'pong',
      latency: const Duration(milliseconds: 90),
    );
  }

  @override
  Future<LlmImageGenerationProbeResult> testImageGenerationModel({
    required LlmProviderConfig provider,
    required LlmProviderModel model,
  }) async {
    imageGenerationTestCallCount += 1;
    lastImageGenerationModelId = model.id;
    final held = _heldImageGenerationTest;
    if (held != null) {
      _heldImageGenerationTest = null;
      return held.future;
    }
    return LlmImageGenerationProbeResult(
      modelId: model.id,
      latency: const Duration(milliseconds: 900),
    );
  }
}
