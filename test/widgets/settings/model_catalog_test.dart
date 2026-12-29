import 'dart:async';

import 'package:ai_chat/models/llm/llm_provider_model.dart';
import 'package:ai_chat/theme/app_theme.dart';
import 'package:ai_chat/widgets/settings/model_catalog.dart';
import 'package:ai_chat/widgets/settings/settings_activity.dart';
import 'package:ai_chat/widgets/shared/app_bottom_sheet.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  testWidgets('recommendation captions are readable and search keeps focus',
      (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(320, 740);
    addTearDown(tester.view.reset);
    const caption = '主模型 · 支持图像输入，适合处理带有截图的对话。';
    await _openPicker(
      tester,
      ModelDiscoverySheet(
        models: List.generate(
          8,
          (i) => LlmProviderModel(id: 'candidate-$i', name: '候选模型 $i'),
        ),
        existingIds: const {'candidate-0'},
        notes: const {'candidate-1': caption},
        summary: const Text('优先展示已确认的关键能力。'),
      ),
      scale: 2,
    );
    final input = find.byType(TextField);
    expect(
      tester.getBottomLeft(find.text('优先展示已确认的关键能力。')).dy,
      lessThan(tester.getTopLeft(input).dy),
    );
    await tester.enterText(input, 'candidate-1');
    await tester.pumpAndSettle();
    final editor = tester.widget<EditableText>(find.byType(EditableText));
    expect(editor.controller.text, 'candidate-1');
    expect(editor.focusNode.hasFocus, isTrue);
    final row = find.byKey(const ValueKey('discovered-candidate-1'));
    expect(
        tester.getSemantics(row),
        containsSemantics(
          label: '候选模型 1，candidate-1，$caption',
          isChecked: false,
        ));
    expect(tester.getSize(row).height, greaterThanOrEqualTo(44));
    await tester.tap(row);
    await tester.pumpAndSettle();
    expect(tester.getSemantics(row), containsSemantics(isChecked: true));

    tester.view.physicalSize = const Size(700, 390);
    tester.view.viewInsets = const FakeViewPadding(bottom: 240);
    await tester.pumpAndSettle();
    final compactEditor =
        tester.widget<EditableText>(find.byType(EditableText));
    expect(compactEditor.controller.text, 'candidate-1');
    expect(compactEditor.focusNode.hasFocus, isTrue);
    expect(tester.takeException(), isNull);
  });

  testWidgets('restores only previously selected models still available to add',
      (tester) async {
    List<LlmProviderModel>? result;
    await _openPicker(
      tester,
      const ModelDiscoverySheet(
        models: [
          LlmProviderModel(id: 'selected', name: '已勾选'),
          LlmProviderModel(id: 'available', name: '可勾选'),
          LlmProviderModel(id: 'existing', name: '已有模型'),
        ],
        existingIds: {'existing'},
        initialSelection: {'selected', 'existing', 'missing'},
      ),
      onClosed: (value) => result = value,
    );
    expect(find.text('添加 1'), findsOneWidget);
    expect(
      tester.getSemantics(find.byKey(const ValueKey('discovered-selected'))),
      containsSemantics(isChecked: true, isEnabled: true),
    );
    expect(
      tester.getSemantics(find.byKey(const ValueKey('discovered-existing'))),
      containsSemantics(isChecked: true, isEnabled: false),
    );
    await tester.tap(find.text('添加 1'));
    await tester.pumpAndSettle();
    expect(result!.map((model) => model.id), ['selected']);
  });

  testWidgets(
      'pending confirmation is single-use and failed saves keep choices',
      (tester) async {
    final pending = <Completer<bool>>[];
    final choices = <List<String>>[];
    List<LlmProviderModel>? result;
    await _openPicker(
      tester,
      ModelDiscoverySheet(
        models: const [
          LlmProviderModel(id: 'first', name: '首选'),
          LlmProviderModel(id: 'second', name: '备选'),
        ],
        existingIds: const {},
        confirmLabel: '应用',
        onConfirm: (models) {
          choices.add(models.map((model) => model.id).toList());
          final outcome = Completer<bool>();
          pending.add(outcome);
          return outcome.future;
        },
      ),
      onClosed: (value) => result = value,
    );
    await tester.tap(find.text('首选'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('应用 1'));
    await tester.pump();
    expect(find.byType(SettingsActivity), findsOneWidget);
    expect(tester.widget<FilledButton>(find.byType(FilledButton)).onPressed,
        isNull);
    await tester.tap(find.text('备选'));
    await tester.pump();
    expect(choices, [
      ['first']
    ]);

    pending.first.complete(false);
    await tester.pumpAndSettle();
    expect(find.byType(SettingsActivity), findsNothing);
    expect(result, isNull);
    expect(find.text('应用 1'), findsOneWidget);
    await tester.tap(find.text('应用 1'));
    await tester.pump();
    expect(choices, [
      ['first'],
      ['first']
    ]);
    pending.last.complete(true);
    await tester.pumpAndSettle();
    expect(find.byType(ModelDiscoverySheet), findsNothing);
    expect(result!.map((model) => model.id), ['first']);
  });
}

Future<void> _openPicker(
  WidgetTester tester,
  ModelDiscoverySheet sheet, {
  double scale = 1,
  ValueChanged<List<LlmProviderModel>?>? onClosed,
}) async {
  await tester.pumpWidget(MaterialApp(
    theme: AppTheme.light(),
    builder: (context, child) => MediaQuery(
      data:
          MediaQuery.of(context).copyWith(textScaler: TextScaler.linear(scale)),
      child: child!,
    ),
    home: Scaffold(
      body: Builder(builder: (context) {
        return TextButton(
          child: const Text('打开'),
          onPressed: () async {
            final result = await showAppBottomSheet<List<LlmProviderModel>>(
              context: context,
              mode: AppBottomSheetMode.fixed80,
              title: '模型推荐',
              body: sheet,
            );
            onClosed?.call(result);
          },
        );
      }),
    ),
  ));
  await tester.tap(find.text('打开'));
  await tester.pumpAndSettle();
}
