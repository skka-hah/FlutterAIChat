import 'package:ai_chat/theme/app_theme.dart';
import 'package:ai_chat/widgets/shared/app_section_group.dart';
import 'package:ai_chat/widgets/shared/app_settings_row.dart';
import 'package:ai_chat/widgets/shared/app_surface.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  testWidgets('section group renders section title above panel', (
    tester,
  ) async {
    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.light(),
        home: const Scaffold(
          body: AppSectionGroup(
            title: '模型与运行时',
            children: [
              AppSettingsRow(
                title: '当前 Provider',
                trailing: AppBadge(label: 'Claude'),
              ),
            ],
          ),
        ),
      ),
    );

    expect(find.text('模型与运行时'), findsOneWidget);
    expect(find.text('Claude'), findsOneWidget);
  });

  testWidgets('section group does not require summary copy', (
    tester,
  ) async {
    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.light(),
        home: const Scaffold(
          body: AppSectionGroup(
            title: '工具与安全',
            children: [
              AppSettingsRow(
                title: '执行模式',
                trailing: AppBadge(label: '平衡'),
              ),
            ],
          ),
        ),
      ),
    );

    expect(find.text('工具与安全'), findsOneWidget);
    expect(find.text('进入管理'), findsNothing);
    expect(find.text('读取类工具自动执行，副作用工具默认先确认。'), findsNothing);
  });
}
