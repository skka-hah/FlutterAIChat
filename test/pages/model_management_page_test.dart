import 'dart:async';
import 'dart:convert';

import 'package:ai_chat/models/llm/api_protocol_resolver.dart';
import 'package:ai_chat/models/llm/llm_provider_config.dart';
import 'package:ai_chat/models/llm/llm_provider_model.dart';
import 'package:ai_chat/models/llm/llm_selection_state.dart';
import 'package:ai_chat/pages/image_model_management_page.dart';
import 'package:ai_chat/pages/model_management_page.dart';
import 'package:ai_chat/repositories/app_settings_repository.dart';
import 'package:ai_chat/repositories/model_recommendation_recovery_repository.dart';
import 'package:ai_chat/services/agent_run_manager.dart';
import 'package:ai_chat/services/llm_model_discovery_service.dart';
import 'package:ai_chat/services/llm_model_test_service.dart';
import 'package:ai_chat/services/model_recommendation_controller.dart';
import 'package:ai_chat/theme/app_theme.dart';
import 'package:ai_chat/theme/app_theme_spec.dart';
import 'package:ai_chat/widgets/settings/model_recommendation_sheet.dart';
import 'package:ai_chat/widgets/shared/app_settings_row.dart';
import 'package:ai_chat/widgets/shared/app_bottom_sheet.dart';
import 'package:ai_chat/widgets/shared/model_search_field.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _DeleteRepository extends AppSettingsRepository {
  _DeleteRepository(super.preferences)
      : super(localDefaultsLoader: () async => null);

  final pending = Completer<void>();
  int calls = 0;

  @override
  Future<void> deleteProvider(String providerId) async {
    calls++;
    await pending.future;
    await super.deleteProvider(providerId);
  }
}

void main() {
  testWidgets('missing catalog key leads to editing the target connection',
      (tester) async {
    SharedPreferences.setMockInitialValues({});
    final repository = AppSettingsRepository(
        await SharedPreferences.getInstance(),
        localDefaultsLoader: () async => null);
    await repository.saveProvider(const LlmProviderConfig(
      id: 'deepseek',
      name: 'DeepSeek',
      apiKey: '',
      baseUrl: 'https://api.deepseek.com',
      models: [],
    ));
    await repository.saveProvider(const LlmProviderConfig(
      id: 'openai',
      name: 'OpenAI',
      apiKey: 'test-key',
      baseUrl: 'https://example.test/v1',
      models: [LlmProviderModel(id: 'gpt-5.4', name: '')],
    ));
    final controller = ModelRecommendationController(
        repository: repository,
        runManager: AgentRunManager(),
        createClient: () => throw StateError('Unexpected request'));
    addTearDown(controller.dispose);
    await tester.pumpWidget(MaterialApp(
        theme: AppTheme.light(),
        home: ModelManagementPage(
            repository: repository, recommendations: controller)));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('DeepSeek 的更多操作'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('AI 推荐模型'));
    await tester.pumpAndSettle();
    expect(find.textContaining('请先为 DeepSeek 填写 API Key'), findsOneWidget);
    expect(find.text('开始推荐'), findsNothing);
    await tester.tap(find.text('编辑连接'));
    await tester.pumpAndSettle();
    expect(find.text('编辑 Provider'), findsOneWidget);
    expect(find.widgetWithText(TextFormField, 'DeepSeek'), findsOneWidget);
  });

  testWidgets('recommendation panel can cancel a queued attempt and edit it',
      (tester) async {
    SharedPreferences.setMockInitialValues({});
    final repository = AppSettingsRepository(
      await SharedPreferences.getInstance(),
      localDefaultsLoader: () async => null,
    );
    await repository.saveProvider(const LlmProviderConfig(
      id: 'demo',
      name: '示例',
      apiKey: 'mock-key',
      baseUrl: 'https://api.example.org/v1/chat/completions',
      apiStyle: ApiStyle.chatCompletions,
      models: [LlmProviderModel(id: 'analyst', name: '分析模型')],
    ));
    final manager = AgentRunManager(maxConcurrentRuns: 1);
    final active = Completer<AgentRunOutcome>();
    final chat = manager.start(groupId: 1, execute: (_) => active.future)!;
    addTearDown(() {
      if (!active.isCompleted) active.complete(AgentRunOutcome.completed);
    });
    final controller = ModelRecommendationController(
      repository: repository,
      runManager: manager,
      createClient: () => fail('The queued attempt should be cancelled'),
    );
    addTearDown(controller.dispose);
    await tester.pumpWidget(MaterialApp(
      theme: AppTheme.light(),
      home: Scaffold(
        body: ModelRecommendationSheet(
          controller: controller,
          providerId: 'demo',
          existingIds: const {'analyst'},
          onApplied: () async {},
        ),
      ),
    ));
    await tester.pumpAndSettle();

    await tester.enterText(find.byType(TextField), '分析截图和长文档');
    await tester.tap(find.text('开始推荐'));
    await tester.pumpAndSettle();
    expect(find.text('等待执行额度'), findsOneWidget);
    expect(find.text('正在分析模型目录'), findsNothing);

    await tester.tap(find.text('取消排队'));
    await tester.pumpAndSettle();
    expect(find.text('分析截图和长文档'), findsOneWidget);
    expect(find.text('开始推荐'), findsOneWidget);
    expect(find.text('等待执行额度'), findsNothing);
    expect(chat.isCancellationRequested, isFalse);
    active.complete(AgentRunOutcome.completed);
    await chat.done;
  });

  testWidgets(
      'recommendation previews model and parameter updates before confirmation',
      (tester) async {
    await tester.binding.setSurfaceSize(const Size(390, 844));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    SharedPreferences.setMockInitialValues({});
    final repository = AppSettingsRepository(
      await SharedPreferences.getInstance(),
      localDefaultsLoader: () async => null,
    );
    await repository.saveProvider(const LlmProviderConfig(
      id: 'demo',
      name: '示例',
      apiKey: 'mock-key',
      baseUrl: 'https://api.example.org/v1/chat/completions',
      apiStyle: ApiStyle.chatCompletions,
      models: [
        LlmProviderModel(id: 'analyst', name: '分析模型 A'),
        LlmProviderModel(id: 'backup', name: '分析模型 B'),
      ],
    ));
    await repository.saveModelRecommendationCheckpoint(
      'demo',
      ModelRecommendationCheckpoint.start(
        purpose: '用来理解截图',
        analystProviderId: 'demo',
        analystModelId: 'analyst',
      ),
    );
    final catalog = Completer<http.Response>();
    var catalogRequests = 0;
    var modelRequests = 0;
    final controller = ModelRecommendationController(
      repository: repository,
      runManager: AgentRunManager(),
      createClient: () => MockClient((request) async {
        if (request.url.path == '/v1/models') {
          catalogRequests++;
          return catalog.future;
        }
        expect(request.url.path, '/v1/chat/completions');
        modelRequests++;
        return _recommendationDecision(modelRequests);
      }),
    );
    addTearDown(controller.dispose);

    Future<void> showPage() async {
      await tester.pumpWidget(MaterialApp(
        theme: AppTheme.light(),
        home: ModelManagementPage(
          repository: repository,
          recommendations: controller,
        ),
      ));
      await tester.pumpAndSettle();
    }

    Future<void> openRecommendations() async {
      await tester.tap(find.byTooltip('示例 的更多操作'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('AI 推荐模型'));
      await tester.pumpAndSettle();
    }

    await showPage();
    await openRecommendations();
    expect(find.text('已恢复上次的推荐草稿。'), findsOneWidget);
    expect(find.text('用来理解截图'), findsOneWidget);
    expect(find.text('分析模型 A · 示例'), findsOneWidget);
    expect(catalogRequests, 0);
    expect(modelRequests, 0);
    final sheet = find.byType(AppBottomSheetScaffold);
    await tester.tap(find.text('分析模型 A · 示例'));
    await tester.pumpAndSettle();
    expect(sheet, findsOneWidget);
    expect(find.text('分析模型 B'), findsOneWidget);
    await tester.tap(find.descendant(of: sheet, matching: find.text('分析模型 A')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('开始推荐'));
    await tester.pump();
    expect(find.text('正在分析模型目录'), findsOneWidget);
    expect(find.text('停止推荐'), findsOneWidget);

    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pumpAndSettle();
    catalog.complete(http.Response(
      jsonEncode({
        'data': [
          {'id': 'analyst'},
          {'id': 'vision-model', 'context_window': 8192},
          {'id': 'luna-model'},
          {'id': 'gpt-image-2.6-sunburst'},
          for (var i = 1; i <= 4; i++) {'id': 'catalog-model-$i'},
        ],
      }),
      200,
    ));
    for (var i = 0;
        i < 20 &&
            controller.stateFor('demo').phase ==
                ModelRecommendationPhase.running;
        i++) {
      await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 10)));
      await tester.pump(const Duration(milliseconds: 25));
    }
    expect(controller.stateFor('demo').phase, ModelRecommendationPhase.ready);
    expect((await repository.getProviders()).single.models, hasLength(2));

    await showPage();
    await openRecommendations();
    expect(find.textContaining('主模型候选 / 辅助模型候选'), findsOneWidget);
    expect(find.textContaining('Luna · 用途待核实'), findsOneWidget);
    expect(find.text('对话推荐'), findsOneWidget);
    expect(find.text('生图推荐'), findsOneWidget);
    expect(find.text('gpt-image-2.6-sunburst'), findsOneWidget);
    final search = find.descendant(of: sheet, matching: find.byType(TextField));
    await tester.enterText(search, 'vision');
    await tester.pumpAndSettle();
    expect(find.text('luna-model'), findsNothing);
    await tester.tap(find.text('vision-model'));
    await tester.pumpAndSettle();
    expect((await repository.getProviders()).single.models, hasLength(2));
    await tester.tap(find.text('预览更新 1'));
    await tester.pumpAndSettle();
    expect(sheet, findsOneWidget);
    expect(find.text('将保存的目录参数'), findsOneWidget);
    expect(find.text('总上下文上限 · 8192 tokens'), findsOneWidget);
    expect((await repository.getProviders()).single.models, hasLength(2));

    await tester.tap(find.text('返回选择'));
    await tester.pumpAndSettle();
    expect(tester.widget<TextField>(search).controller!.text, 'vision');
    expect(find.text('luna-model'), findsNothing);
    expect(
      tester
          .getSemantics(find.byKey(const ValueKey('discovered-vision-model'))),
      containsSemantics(isChecked: true),
    );
    await tester.tap(find.byTooltip('清除搜索'));
    await tester.pumpAndSettle();
    expect(tester.widget<TextField>(search).controller!.text, isEmpty);
    expect(find.text('luna-model'), findsOneWidget);
    await tester.tap(find.text('预览更新 1'));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('关闭'));
    await tester.pumpAndSettle();
    expect((await repository.getProviders()).single.models, hasLength(2));

    await openRecommendations();
    await tester.tap(find.text('vision-model'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('预览更新 1'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('确认更新'));
    await tester.pumpAndSettle();
    expect(sheet, findsNothing);
    expect(find.text('3 个模型'), findsOneWidget);
    final saved = (await repository.getProviders()).single.models;
    expect(saved.map((m) => m.id), ['analyst', 'backup', 'vision-model']);
    expect(saved.last.discoveredMetadata?.contextWindowTotal, 8192);
    expect(modelRequests, 2);
  });

  testWidgets('image model search survives returning from the editor',
      (tester) async {
    await tester.binding.setSurfaceSize(const Size(390, 844));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    SharedPreferences.setMockInitialValues({});
    final repository = AppSettingsRepository(
      await SharedPreferences.getInstance(),
      localDefaultsLoader: () async => null,
    );
    await repository.saveProvider(LlmProviderConfig(
      id: 'demo',
      name: '示例',
      apiKey: 'mock-key',
      baseUrl: 'https://api.example.org/v1',
      models: [
        for (var i = 1; i <= 9; i++)
          LlmProviderModel(
            id: 'image-model-$i',
            name: '',
            supportsImageGeneration: true,
          ),
      ],
    ));
    await tester.pumpWidget(MaterialApp(
      theme: AppTheme.light(),
      home: ImageModelManagementPage(repository: repository),
    ));
    await tester.pumpAndSettle();

    final search = find.descendant(
      of: find.byType(ModelSearchField),
      matching: find.byType(TextField),
    );
    final first = find.widgetWithText(AppSettingsRow, 'image-model-1');
    final last = find.widgetWithText(AppSettingsRow, 'image-model-9');
    await tester.enterText(search, 'image-model-9');
    await tester.testTextInput.receiveAction(TextInputAction.search);
    await tester.pumpAndSettle();
    expect(first, findsNothing);
    await tester.tap(last);
    await tester.pumpAndSettle();
    expect(find.text('编辑生图模型'), findsOneWidget);
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();

    expect(tester.widget<TextField>(search).controller!.text, 'image-model-9');
    expect(last, findsOneWidget);
    expect(first, findsNothing);
    await tester.tap(find.byTooltip('清除搜索'));
    await tester.pumpAndSettle();
    expect(tester.widget<TextField>(search).controller!.text, isEmpty);
    expect(first, findsOneWidget);
  });

  testWidgets(
      'provider summaries show origins and never echo errors or credentials',
      (tester) async {
    SharedPreferences.setMockInitialValues({});
    final repository = AppSettingsRepository(
      await SharedPreferences.getInstance(),
      localDefaultsLoader: () async => null,
    );
    const endpoint =
        'https://name:password@api.example.org:9000/private/path?token=secret#fragment';
    await repository.saveProvider(const LlmProviderConfig(
        id: 'demo',
        name: '示例',
        apiKey: '123',
        baseUrl: endpoint,
        models: [LlmProviderModel(id: 'model', name: '')]));
    await tester.pumpWidget(MaterialApp(
        theme: AppTheme.light(),
        home: ModelManagementPage(
            repository: repository, testService: _FailingTestService())));
    await tester.pumpAndSettle();
    expect(find.text('https://api.example.org:9000'), findsOneWidget);
    expect(find.textContaining('password'), findsNothing);
    expect(
        find.bySemanticsLabel(
            RegExp('password|private/path|token=secret|fragment')),
        findsNothing);
    await tester.tap(find.text('测试当前模型'));
    await tester.pumpAndSettle();
    expect(find.textContaining('连接失败'), findsOneWidget);
    expect(find.textContaining('secret'), findsNothing);
    expect((await repository.getProviders()).single.baseUrl, endpoint);
  });
  testWidgets('model management page uses immersive nested header',
      (tester) async {
    await tester.binding.setSurfaceSize(const Size(900, 1200));
    addTearDown(() => tester.binding.setSurfaceSize(null));

    SharedPreferences.setMockInitialValues({});
    final repository = AppSettingsRepository(
      await SharedPreferences.getInstance(),
      localDefaultsLoader: () async => null,
    );

    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.light(),
        home: ModelManagementPage(repository: repository),
      ),
    );
    await tester.pumpAndSettle();

    expect(
      find.byKey(const ValueKey('settings-floating-header')),
      findsOneWidget,
    );
    expect(find.text('模型配置'), findsOneWidget);
    expect(find.text('新增 Provider'), findsOneWidget);
    final header = find.byKey(const ValueKey('settings-floating-header'));
    expect(find.descendant(of: header, matching: find.byType(BackdropFilter)),
        findsNothing);
    expect(tester.getSize(find.byTooltip('返回')).shortestSide,
        greaterThanOrEqualTo(44));
  });

  testWidgets(
      'model management renders provider-first list with management sections',
      (tester) async {
    await tester.binding.setSurfaceSize(const Size(900, 1200));
    addTearDown(() => tester.binding.setSurfaceSize(null));

    SharedPreferences.setMockInitialValues({});
    final repository = AppSettingsRepository(
      await SharedPreferences.getInstance(),
      localDefaultsLoader: () async => null,
    );
    await repository.saveProvider(
      const LlmProviderConfig(
        id: 'aigocode',
        name: 'AIGoCode',
        apiKey: 'key',
        baseUrl: 'https://api.aigocode.com/v1',
        models: [
          LlmProviderModel(id: 'gpt-5.4', name: ''),
          LlmProviderModel(id: 'gpt-5-mini', name: ''),
        ],
      ),
    );
    await repository.saveSelectionState(
      const LlmSelectionState(
        selectedProviderId: 'aigocode',
        selectedModelId: 'gpt-5.4',
      ),
    );

    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.light(),
        home: ModelManagementPage(repository: repository),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('当前接入'), findsOneWidget);
    expect(find.text('Provider 列表'), findsOneWidget);
    expect(find.text('gpt-5.4'), findsOneWidget);
    expect(find.text('新增 Provider'), findsOneWidget);
    expect(find.text('AIGoCode'), findsWidgets);
    expect(find.text('2 个模型'), findsOneWidget);
    expect(tester.getSize(find.text('2 个模型')).height, greaterThan(12));
    expect(find.text('删除'), findsNothing);
    await tester.tap(find.byTooltip('AIGoCode 的更多操作'));
    await tester.pumpAndSettle();
    expect(find.text('编辑'), findsOneWidget);
    await tester.tap(find.text('删除'));
    await tester.pumpAndSettle();
    expect(find.text('确定删除 AIGoCode 吗？'), findsOneWidget);
    await tester.tap(find.text('取消'));
    await tester.pumpAndSettle();
    expect(find.text('2 个模型'), findsOneWidget);
    expect(find.text('当前选中模型'), findsNothing);
    expect(find.text('用于当前会话'), findsNothing);
  });

  testWidgets(
      'provider deletion cancels by default and rejects stale or repeated confirmation',
      (tester) async {
    SharedPreferences.setMockInitialValues({});
    final repository = _DeleteRepository(await SharedPreferences.getInstance());
    const source = LlmProviderConfig(
      id: 'test',
      name: '测试连接',
      apiKey: 'fake-private',
      baseUrl: 'https://example.test/v1',
      models: [LlmProviderModel(id: 'one', name: 'M')],
    );
    await repository.saveProvider(source);
    await tester.pumpWidget(MaterialApp(
      theme: AppTheme.dark(),
      home: ModelManagementPage(repository: repository),
    ));
    await tester.pumpAndSettle();
    Future<void> start() async {
      await tester.tap(find.byTooltip('测试连接 的更多操作'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('删除'));
      await tester.pumpAndSettle();
      expect(find.textContaining('连接配置和 1 个模型'), findsOneWidget);
      expect(find.textContaining('https://example.test/v1'), findsNothing);
      expect(find.textContaining('fake-private'), findsNothing);
    }

    await start();
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pumpAndSettle();
    expect(repository.calls, 0);
    await start();
    await repository.saveProvider(LlmProviderConfig.fromJson(
        {...source.toJson(), 'apiKey': 'replacement'}));
    await tester.tap(find.text('删除'));
    await tester.pumpAndSettle();
    expect(repository.calls, 0);
    expect(find.text('配置已变更，请重新核对后再删除。'), findsOneWidget);
    expect(find.textContaining('replacement'), findsNothing);
    await start();
    final confirm = tester
        .widget<FilledButton>(find.widgetWithText(FilledButton, '删除'))
        .onPressed!;
    confirm();
    confirm();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 480));
    expect(repository.calls, 1);
    expect(find.bySemanticsLabel(RegExp('正在删除连接配置')), findsOneWidget);
    repository.pending.complete();
    await tester.pumpAndSettle();
    expect(repository.calls, 1);
    expect(await repository.getProviders(), isEmpty);
    expect(find.text('模型配置'), findsOneWidget);
    expect(find.bySemanticsLabel(RegExp('正在删除连接配置')), findsNothing);
  });

  testWidgets(
      'narrow provider rows keep counts readable and edit the tapped entry',
      (tester) async {
    await tester.binding.setSurfaceSize(const Size(320, 720));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    SharedPreferences.setMockInitialValues({});
    final repository = AppSettingsRepository(
      await SharedPreferences.getInstance(),
      localDefaultsLoader: () async => null,
    );
    for (final id in ['first', 'second']) {
      await repository.saveProvider(
        LlmProviderConfig(
          id: id,
          name: 'A long provider name for a narrow display $id',
          apiKey: '',
          baseUrl: 'https://example.com/very/long/provider/address/$id',
          models: id == 'first'
              ? const [
                  LlmProviderModel(
                      id: 'long-model-identifier-with-many-parts', name: ''),
                ]
              : const [],
        ),
      );
    }
    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.fromSpec(AppThemeSpec.olivePaper()),
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(context).copyWith(
            textScaler: const TextScaler.linear(1.6),
            disableAnimations: true,
          ),
          child: child!,
        ),
        home: ModelManagementPage(repository: repository),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('未填写 API Key'), findsNWidgets(2));
    expect(find.text('1 个模型'), findsOneWidget);
    final count = find.text('0 个模型');
    await tester.ensureVisible(count);
    await tester.tap(count);
    await tester.pumpAndSettle();
    expect(find.text('编辑 Provider'), findsOneWidget);
    expect(find.text('https://example.com/very/long/provider/address/second'),
        findsOneWidget);
  });

  testWidgets('model management removes overview hero copy', (tester) async {
    await tester.binding.setSurfaceSize(const Size(900, 1200));
    addTearDown(() => tester.binding.setSurfaceSize(null));

    SharedPreferences.setMockInitialValues({});
    final repository = AppSettingsRepository(
      await SharedPreferences.getInstance(),
      localDefaultsLoader: () async => null,
    );
    await repository.saveProvider(
      const LlmProviderConfig(
        id: 'aigocode',
        name: 'AIGoCode',
        apiKey: 'key',
        baseUrl: 'https://api.aigocode.com/v1',
        models: [
          LlmProviderModel(id: 'gpt-5.4', name: ''),
        ],
      ),
    );

    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.light(),
        home: ModelManagementPage(repository: repository),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('当前会话候选'), findsNothing);
    expect(find.text('准备接入'), findsNothing);
  });

  testWidgets(
      'provider detail promotes discover models and fallback manual add',
      (tester) async {
    await tester.binding.setSurfaceSize(const Size(900, 1200));
    addTearDown(() => tester.binding.setSurfaceSize(null));

    SharedPreferences.setMockInitialValues({});
    final repository = AppSettingsRepository(
      await SharedPreferences.getInstance(),
      localDefaultsLoader: () async => null,
    );
    await repository.saveProvider(
      const LlmProviderConfig(
        id: 'openai',
        name: 'OpenAI',
        apiKey: 'key',
        baseUrl: 'https://api.openai.com/v1',
        models: [],
      ),
    );

    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.light(),
        home: ModelManagementPage(repository: repository),
      ),
    );
    await tester.pumpAndSettle();

    await tester.ensureVisible(find.text('https://api.openai.com'));
    await tester.tap(find.text('https://api.openai.com'));
    await tester.pumpAndSettle();

    expect(find.text('探测模型'), findsOneWidget);
    expect(find.text('手动新增模型'), findsOneWidget);
    expect(find.text('Provider 名称'), findsOneWidget);
    expect(find.text('模型目录'), findsOneWidget);
    expect(find.text('用于当前会话'), findsNothing);
  });

  testWidgets(
      'discovered models are persisted and can become current session selection',
      (tester) async {
    await tester.binding.setSurfaceSize(const Size(900, 1200));
    addTearDown(() => tester.binding.setSurfaceSize(null));

    SharedPreferences.setMockInitialValues({});
    final repository = AppSettingsRepository(
      await SharedPreferences.getInstance(),
      localDefaultsLoader: () async => null,
    );
    await repository.saveProvider(
      const LlmProviderConfig(
        id: 'openai',
        name: 'OpenAI',
        apiKey: 'key',
        baseUrl: 'https://api.openai.com/v1',
        models: [],
      ),
    );

    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.light(),
        home: ModelManagementPage(
          repository: repository,
          discoveryService: _FakeDiscoveryService(
            models: const [
              LlmProviderModel(id: 'gpt-4o-mini', name: ''),
              LlmProviderModel(id: 'gpt-4.1', name: ''),
            ],
          ),
          testService: _FakeModelTestService(),
        ),
      ),
    );
    await tester.pumpAndSettle();

    await tester.ensureVisible(find.text('https://api.openai.com'));
    await tester.tap(find.text('https://api.openai.com'));
    await tester.pumpAndSettle();

    await tester.ensureVisible(find.text('探测模型'));
    await tester.tap(find.text('探测模型'));
    await tester.pumpAndSettle();

    expect(find.text('gpt-4o-mini'), findsWidgets);
    expect(find.text('gpt-4.1'), findsWidgets);

    await tester.tap(find.text('全选'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('添加 2'));
    await tester.pumpAndSettle();
    expect(await repository.getProviders().then((list) => list.single.models),
        isEmpty);
    await tester.ensureVisible(find.text('gpt-4o-mini'));
    await tester.tap(find.text('gpt-4o-mini'));
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.text('用于当前会话').first);
    await tester.tap(find.text('用于当前会话').first);
    await tester.pumpAndSettle();

    final providers = await repository.getProviders();
    final selection = await repository.getSelectionState();
    expect(providers.single.models, hasLength(2));
    expect(selection.selectedModelId, 'gpt-4o-mini');
  });
}

http.Response _recommendationDecision(int round) {
  final submit = round == 1;
  final event = jsonEncode({
    'id': 'recommendation-$round',
    'object': 'chat.completion.chunk',
    'created': 1,
    'model': 'analyst',
    'choices': [
      {
        'index': 0,
        'delta': {
          'role': 'assistant',
          if (submit)
            'tool_calls': [
              {
                'index': 0,
                'id': 'recommendation-tool',
                'type': 'function',
                'function': {
                  'name': 'submit_model_recommendation',
                  'arguments': jsonEncode({
                    'recommendations': [
                      {
                        'modelId': 'vision-model',
                        'family': 'Vision',
                        'roles': ['primary', 'side'],
                        'reason': '适合本次用途',
                        'evidenceIds': [],
                      },
                      {
                        'modelId': 'luna-model',
                        'family': 'Luna',
                        'roles': [],
                        'reason': '当前系列候选',
                        'evidenceIds': [],
                      },
                      {
                        'modelId': 'gpt-image-2.6-sunburst',
                        'family': 'GPT Image',
                        'roles': ['imageGeneration'],
                        'reason': '当前生图模型',
                        'evidenceIds': [],
                      },
                    ],
                    'observations': [],
                  }),
                },
              },
            ]
          else
            'content': '已提交推荐。',
        },
        'finish_reason': submit ? 'tool_calls' : 'stop',
      },
    ],
  });
  return http.Response('data: $event\n\ndata: [DONE]\n\n', 200,
      headers: {'content-type': 'text/event-stream; charset=utf-8'});
}

class _FakeDiscoveryService extends LlmModelDiscoveryService {
  _FakeDiscoveryService({required this.models});

  final List<LlmProviderModel> models;

  @override
  Future<List<LlmProviderModel>> discoverModels({
    required LlmProviderConfig provider,
  }) async {
    return models;
  }
}

class _FakeModelTestService extends LlmModelTestService {
  @override
  Future<String> testModel({
    required LlmProviderConfig provider,
    required LlmProviderModel model,
  }) async {
    return 'pong';
  }
}

class _FailingTestService extends LlmModelTestService {
  @override
  Future<String> testModel({
    required LlmProviderConfig provider,
    required LlmProviderModel model,
  }) async {
    throw Exception(provider.baseUrl);
  }
}
