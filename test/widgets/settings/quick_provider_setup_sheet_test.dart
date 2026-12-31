import 'dart:async';

import 'package:ai_chat/models/llm/llm_provider_model.dart';
import 'package:ai_chat/repositories/app_settings_repository.dart';
import 'package:ai_chat/services/quick_provider_setup_service.dart';
import 'package:ai_chat/theme/app_theme.dart';
import 'package:ai_chat/widgets/settings/quick_provider_setup_sheet.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  late AppSettingsRepository repository;

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    repository = AppSettingsRepository(
      prefs,
      localDefaultsLoader: () async => null,
    );
  });

  Future<void> pumpHost(
    WidgetTester tester, {
    required QuickProviderSetupService service,
    required ValueChanged<QuickProviderSetupResult?> onResult,
    Size surfaceSize = const Size(390, 844),
    double textScale = 1.0,
    bool darkTheme = false,
    VoidCallback? onOpenAdvancedSetup,
  }) async {
    await tester.binding.setSurfaceSize(surfaceSize);
    addTearDown(() => tester.binding.setSurfaceSize(null));

    await tester.pumpWidget(
      MaterialApp(
        theme: darkTheme ? AppTheme.dark() : AppTheme.light(),
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(context).copyWith(
            textScaler: TextScaler.linear(textScale),
          ),
          child: child!,
        ),
        home: Builder(
          builder: (context) => Scaffold(
            body: Center(
              child: FilledButton(
                key: const ValueKey('open-quick-setup'),
                onPressed: () async {
                  final result = await openQuickProviderSetupPage(
                    context,
                    repository: repository,
                    setupService: service,
                    onOpenAdvancedSetup: onOpenAdvancedSetup,
                  );
                  onResult(result);
                },
                child: const Text('打开快捷配置'),
              ),
            ),
          ),
        ),
      ),
    );

    await tester.tap(find.byKey(const ValueKey('open-quick-setup')));
    await tester.pumpAndSettle();
  }

  testWidgets(
      'selects preset, enters obscured API key, shows busy state, and pops with result on 390x844',
      (tester) async {
    final discoveryGate = Completer<List<LlmProviderModel>>();
    QuickProviderSetupResult? poppedResult;

    final service = QuickProviderSetupService(
      repository: repository,
      discoverModels: (_) => discoveryGate.future,
      verifyModel: (_, __) async {},
    );

    await pumpHost(
      tester,
      service: service,
      onResult: (result) => poppedResult = result,
    );

    expect(find.text('一键快捷配置模型'), findsOneWidget);
    expect(find.text('OpenAI'), findsOneWidget);
    expect(find.text('Anthropic'), findsOneWidget);
    expect(find.text('DeepSeek'), findsOneWidget);
    expect(find.text('OpenRouter'), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('quick-provider-preset-anthropic')));
    await tester.pumpAndSettle();
    expect(find.text('Anthropic API Key'), findsOneWidget);

    final keyField = find.byKey(const ValueKey('quick-provider-api-key'));
    final editable = tester.widget<TextField>(
      find.descendant(of: keyField, matching: find.byType(TextField)),
    );
    expect(editable.obscureText, isTrue);
    expect(editable.autocorrect, isFalse);
    expect(editable.enableSuggestions, isFalse);

    await tester.enterText(keyField, 'sk-ant-ui-secret-12345');
    await tester.pump();

    final submitButton = find.byKey(const ValueKey('quick-provider-submit'));
    await tester.ensureVisible(submitButton);
    await tester.tap(submitButton);
    await tester.pump();

    expect(find.text('正在验证并发现模型…'), findsOneWidget);

    discoveryGate.complete(const [
      LlmProviderModel(id: 'claude-haiku-4-5', name: 'Claude Haiku 4.5'),
      LlmProviderModel(id: 'claude-sonnet-4-6', name: 'Claude Sonnet 4.6'),
    ]);
    await tester.pumpAndSettle();

    expect(poppedResult, isNotNull);
    expect(poppedResult!.preset, QuickProviderPreset.anthropic);
    expect(poppedResult!.selectedPrimaryModelId, 'claude-sonnet-4-6');
    expect(poppedResult!.selectedSideModelId, 'claude-haiku-4-5');
    expect(poppedResult!.discoveredModelCount, 2);

    final selection = await repository.getSelectionState();
    expect(selection.selectedProviderId, poppedResult!.provider.id);
    expect(selection.selectedModelId, 'claude-sonnet-4-6');
  });

  testWidgets(
      'error recovery preserves draft, retries cleanly, and never exposes API key in UI or semantics',
      (tester) async {
    const secret = 'sk-never-leak-in-ui-998877';
    var attempt = 0;
    QuickProviderSetupResult? poppedResult;

    final service = QuickProviderSetupService(
      repository: repository,
      discoverModels: (_) async {
        attempt++;
        if (attempt == 1) {
          throw Exception('401 Unauthorized for key $secret');
        }
        return const [
          LlmProviderModel(id: 'gpt-5.4', name: 'GPT-5.4'),
          LlmProviderModel(id: 'gpt-5.4-mini', name: 'GPT-5.4 Mini'),
        ];
      },
      verifyModel: (_, __) async {},
    );

    final semanticsHandle = tester.ensureSemantics();
    try {
      await pumpHost(
        tester,
        service: service,
        onResult: (result) => poppedResult = result,
      );

      final keyField = find.byKey(const ValueKey('quick-provider-api-key'));
      await tester.enterText(keyField, secret);
      await tester.pump();

      final submitButton = find.byKey(const ValueKey('quick-provider-submit'));
      await tester.ensureVisible(submitButton);
      await tester.tap(submitButton);
      await tester.pumpAndSettle();

      expect(find.byKey(const ValueKey('quick-provider-error')), findsOneWidget);
      expect(find.textContaining('401/403'), findsOneWidget);
      expect(
        find.byWidgetPredicate(
          (widget) =>
              widget is Text &&
              ((widget.data?.contains(secret) ?? false) ||
                  (widget.textSpan?.toPlainText().contains(secret) ?? false)),
        ),
        findsNothing,
      );

      final pageSemantics =
          tester.getSemantics(find.byType(QuickProviderSetupPage));
      expect(pageSemantics.toStringDeep(), isNot(contains(secret)));

      // Draft stays preserved so user can retry without re-typing.
      final textField = tester.widget<TextField>(
        find.descendant(of: keyField, matching: find.byType(TextField)),
      );
      expect(textField.controller?.text, secret);
      expect(await repository.getProviders(), isEmpty);

      await tester.ensureVisible(submitButton);
      await tester.tap(submitButton);
      await tester.pumpAndSettle();

      expect(poppedResult, isNotNull);
      expect(poppedResult!.selectedPrimaryModelId, 'gpt-5.4');
      expect(poppedResult!.selectedSideModelId, 'gpt-5.4-mini');
      expect(attempt, 2);
    } finally {
      semanticsHandle.dispose();
    }
  });

  testWidgets('protects unsaved API key draft on back navigation',
      (tester) async {
    var resultReceived = false;
    QuickProviderSetupResult? poppedResult;

    final service = QuickProviderSetupService(
      repository: repository,
      discoverModels: (_) async => const [],
      verifyModel: (_, __) async {},
    );

    await pumpHost(
      tester,
      service: service,
      onResult: (result) {
        resultReceived = true;
        poppedResult = result;
      },
    );

    // Without draft, back button pops immediately.
    await tester.tap(find.byTooltip('返回'));
    await tester.pumpAndSettle();
    expect(resultReceived, isTrue);
    expect(poppedResult, isNull);

    // Re-open, enter a draft key, and attempt back navigation.
    resultReceived = false;
    await tester.tap(find.byKey(const ValueKey('open-quick-setup')));
    await tester.pumpAndSettle();

    await tester.enterText(
      find.byKey(const ValueKey('quick-provider-api-key')),
      'sk-draft-protect',
    );
    await tester.pump();

    await tester.tap(find.byTooltip('返回'));
    await tester.pumpAndSettle();

    expect(find.text('放弃未保存的配置？'), findsOneWidget);
    await tester.tap(find.text('继续填写'));
    await tester.pumpAndSettle();
    expect(find.text('一键快捷配置模型'), findsOneWidget);

    await tester.tap(find.byTooltip('返回'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('放弃'));
    await tester.pumpAndSettle();

    expect(resultReceived, isTrue);
    expect(poppedResult, isNull);
    expect(await repository.getProviders(), isEmpty);
  });

  testWidgets(
      'renders cleanly on narrow 320px screen with 1.5x text scale and exposes advanced settings callback',
      (tester) async {
    var openedAdvanced = false;
    final service = QuickProviderSetupService(
      repository: repository,
      discoverModels: (_) async => const [],
      verifyModel: (_, __) async {},
    );

    await pumpHost(
      tester,
      service: service,
      onResult: (_) {},
      surfaceSize: const Size(320, 740),
      textScale: 1.5,
      darkTheme: true,
      onOpenAdvancedSetup: () => openedAdvanced = true,
    );

    expect(tester.takeException(), isNull);
    expect(find.text('一键快捷配置模型'), findsOneWidget);

    final advancedButton = find.byKey(const ValueKey('quick-provider-advanced'));
    await tester.scrollUntilVisible(
      advancedButton,
      200,
      scrollable: find.byType(Scrollable).first,
    );
    await tester.ensureVisible(advancedButton);
    await tester.pumpAndSettle();
    await tester.tap(advancedButton);
    await tester.pump();

    expect(openedAdvanced, isTrue);
    expect(tester.takeException(), isNull);
  });
}
