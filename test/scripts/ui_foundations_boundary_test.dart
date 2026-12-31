import 'dart:io';

import 'package:ai_chat/widgets/shared/app_icon.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

/// Guards the converged UI foundation boundaries across production code:
/// - Single Flutter icon family (`LucideIcons`), no mixed Material/Cupertino glyphs.
/// - No reintroduction of retired legacy settings/markdown wrappers.
/// - No ad-hoc decimal UI font sizes in production widgets/pages.
/// - `AppIcon` keeps fixed layout slots while applying optical scale calibration.
void main() {
  const excludedLabFiles = <String>{
    'lib/pages/button_lab_page.dart',
    'lib/pages/home_top_buttons_lab_page.dart',
    'lib/pages/input_select_lab_page.dart',
    'lib/pages/liquid_glass_lab_page.dart',
    'lib/pages/test_page.dart',
    'lib/widgets/chat_glass_button.dart',
    'lib/widgets/chat_header_button.dart',
    'lib/widgets/home_header_button.dart',
  };

  List<File> productionDartFiles() {
    final files = <File>[];
    for (final entity in Directory('lib').listSync(recursive: true)) {
      if (entity is! File || !entity.path.endsWith('.dart')) continue;
      final normalized = entity.path.replaceAll('\\', '/');
      if (excludedLabFiles.contains(normalized)) continue;
      files.add(entity);
    }
    return files;
  }

  test('production Flutter code uses LucideIcons without Material/Cupertino icon mixing',
      () {
    final iconPattern = RegExp(r'\b(?:Icons|CupertinoIcons)\.\w+');
    final violations = <String>[];
    for (final file in productionDartFiles()) {
      final path = file.path.replaceAll('\\', '/');
      final content = file.readAsStringSync();
      final matches = iconPattern.allMatches(content).map((m) => m.group(0)!).toSet();
      if (matches.isNotEmpty) {
        violations.add('$path: ${matches.join(', ')}');
      }
    }
    expect(violations, isEmpty,
        reason: 'Use LucideIcons (via AppIcon / AppChatIcon) in production UI.');
  });

  test('retired legacy UI wrappers and old markdown engine stay removed', () {
    const retired = <String>[
      'lib/widgets/settings/settings_row.dart',
      'lib/widgets/settings/settings_summary_group.dart',
      'lib/widgets/settings/settings_group_section.dart',
      'lib/widgets/settings/settings_value_badge.dart',
      'lib/widgets/settings/settings_segmented_control.dart',
      'lib/widgets/settings/immersive_settings_scaffold.dart',
      'lib/widgets/markdown/markdown_widget_impl.dart',
    ];
    for (final path in retired) {
      expect(File(path).existsSync(), isFalse, reason: '$path should stay deleted');
    }
  });

  test('production UI widgets avoid ad-hoc decimal font sizes', () {
    final decimalFont = RegExp(r'(?:fontSize:|uiType\()\s*\d+\.\d+');
    final violations = <String>[];
    for (final file in productionDartFiles()) {
      final path = file.path.replaceAll('\\', '/');
      if (!path.startsWith('lib/widgets/') && !path.startsWith('lib/pages/')) {
        continue;
      }
      final content = file.readAsStringSync();
      final matches = decimalFont.allMatches(content).map((m) => m.group(0)!).toList();
      if (matches.isNotEmpty) {
        violations.add('$path: ${matches.join(', ')}');
      }
    }
    expect(violations, isEmpty,
        reason: 'Use AppTextRole / integer scale values in production UI.');
  });

  testWidgets('AppIcon preserves fixed layout slot while applying optical scale',
      (tester) async {
    await tester.pumpWidget(
      const MaterialApp(
        home: Scaffold(
          body: Row(
            children: [
              AppIcon(LucideIcons.square, size: AppIconSize.md),
              AppIcon(LucideIcons.search, size: AppIconSize.md),
              AppIcon(LucideIcons.chevronRight, size: AppIconSize.md),
            ],
          ),
        ),
      ),
    );

    final boxes = tester.widgetList<AppIcon>(find.byType(AppIcon)).toList();
    expect(boxes, hasLength(3));
    for (final finder in [
      find.byType(AppIcon).at(0),
      find.byType(AppIcon).at(1),
      find.byType(AppIcon).at(2),
    ]) {
      expect(tester.getSize(finder), const Size.square(AppIconSize.md));
    }

    final compactIcon = tester.widget<Icon>(find.byIcon(LucideIcons.square));
    final regularIcon = tester.widget<Icon>(find.byIcon(LucideIcons.search));
    final narrowIcon = tester.widget<Icon>(find.byIcon(LucideIcons.chevronRight));
    expect(compactIcon.size, lessThan(regularIcon.size!));
    expect(regularIcon.size, equals(AppIconSize.md));
    expect(narrowIcon.size, greaterThan(regularIcon.size!));
  });

  test('native iOS Liquid Glass controls route exclusively through AppNativeGlassButton',
      () {
    const allowedFiles = <String>{
      'lib/widgets/shared/app_native_glass.dart',
    };
    final platformViewPattern =
        RegExp(r'\bUiKitView\b|ai_chat/navigation/button');
    final violations = <String>[];
    for (final file in productionDartFiles()) {
      final path = file.path.replaceAll('\\', '/');
      if (allowedFiles.contains(path)) continue;
      final content = file.readAsStringSync();
      if (platformViewPattern.hasMatch(content)) {
        violations.add(path);
      }
    }
    expect(
      violations,
      isEmpty,
      reason:
          'Route native iOS glass controls through AppNativeGlassButton so bleed clipping and transparent container rules are preserved.',
    );
  });
}
