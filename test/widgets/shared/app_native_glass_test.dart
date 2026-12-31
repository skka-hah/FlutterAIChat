import 'package:ai_chat/theme/app_theme.dart';
import 'package:ai_chat/widgets/chat_top_bar_button.dart';
import 'package:ai_chat/widgets/shared/app_bottom_sheet.dart';
import 'package:ai_chat/widgets/shared/app_chat_icons.dart';
import 'package:ai_chat/widgets/shared/app_native_glass.dart';
import 'package:ai_chat/widgets/shared/app_page_scaffold.dart';
import 'package:ai_chat/widgets/shared/app_toolbar_button.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

void main() {
  tearDown(() => AppNativeGlass.debugSetSupportedForTest(null));

  test('AppNativeGlass maps floating chrome Lucide icons to SF Symbols', () {
    expect(AppNativeGlass.sfSymbolFor(LucideIcons.arrowLeft),
        'chevron.backward');
    expect(AppNativeGlass.sfSymbolFor(LucideIcons.x), 'xmark');
    expect(AppNativeGlass.sfSymbolFor(LucideIcons.plus), 'plus');
    expect(AppNativeGlass.sfSymbolFor(LucideIcons.refreshCw),
        'arrow.clockwise');
    expect(AppNativeGlass.sfSymbolFor(LucideIcons.copy), 'doc.on.doc');
    expect(AppNativeGlass.sfSymbolFor(LucideIcons.code),
        'chevron.left.forwardslash.chevron.right');
    expect(AppNativeGlass.sfSymbolFor(LucideIcons.eye), 'eye');
    expect(AppNativeGlass.sfSymbolFor(null), isNull);
  });

  testWidgets(
      'AppPageScaffold upgrades floating header toolbar buttons to native glass when supported',
      (tester) async {
    AppNativeGlass.debugSetSupportedForTest(true);
    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.light(),
        home: AppPageScaffold(
          title: '详情',
          trailing: AppToolbarButton(
            tooltip: '刷新',
            icon: LucideIcons.refreshCw,
            onPressed: () {},
          ),
          body: AppToolbarButton(
            tooltip: '正文按钮',
            icon: LucideIcons.plus,
            onPressed: () {},
          ),
        ),
      ),
    );

    // Leading back + trailing refresh inside the floating header upgrade to
    // native Liquid Glass; body-level toolbar button stays standard Flutter.
    final glassButtons =
        tester.widgetList<AppNativeGlassButton>(find.byType(AppNativeGlassButton)).toList();
    expect(glassButtons, hasLength(2));
    expect(glassButtons[0].symbol, 'chevron.backward');
    expect(glassButtons[1].symbol, 'arrow.clockwise');
    expect(find.byType(UiKitView), findsNWidgets(2));
    expect(find.byTooltip('正文按钮'), findsOneWidget);

    // Floating header Stack must not hard-clip the native glass press bleed.
    final headerStack = tester.widget<Stack>(
      find.descendant(
        of: find.byKey(const ValueKey('settings-floating-header')),
        matching: find.byType(Stack),
      ),
    );
    expect(headerStack.clipBehavior, Clip.none);
  });

  testWidgets(
      'AppPageScaffold falls back to Flutter toolbar buttons when native glass is unavailable',
      (tester) async {
    AppNativeGlass.debugSetSupportedForTest(false);
    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.light(),
        home: AppPageScaffold(
          title: '详情',
          trailing: AppToolbarButton(
            tooltip: '刷新',
            icon: LucideIcons.refreshCw,
            onPressed: () {},
          ),
          body: const SizedBox.shrink(),
        ),
      ),
    );

    expect(find.byType(AppNativeGlassButton), findsNothing);
    expect(find.byTooltip('返回'), findsOneWidget);
    expect(find.byTooltip('刷新'), findsOneWidget);
  });

  testWidgets(
      'AppSheetCloseButton upgrades to native Liquid Glass xmark when supported',
      (tester) async {
    AppNativeGlass.debugSetSupportedForTest(true);
    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.light(),
        home: const Scaffold(body: Center(child: AppSheetCloseButton())),
      ),
    );

    final glass =
        tester.widget<AppNativeGlassButton>(find.byType(AppNativeGlassButton));
    expect(glass.symbol, 'xmark');
    expect(glass.tooltip, '关闭');
    expect(glass.extent, 44);
    expect(find.byType(UiKitView), findsOneWidget);
  });

  testWidgets('ChatTopBarButton delegates native glass rendering to shared control',
      (tester) async {
    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.light(),
        home: Scaffold(
          body: ChatTopBarButton(
            tooltip: '新对话',
            action: AppChatIcon.newChat,
            nativeGlass: true,
            onPressed: () {},
          ),
        ),
      ),
    );

    final glass =
        tester.widget<AppNativeGlassButton>(find.byType(AppNativeGlassButton));
    expect(glass.symbol, AppChatIcon.newChat.sfSymbol);
    expect(glass.tooltip, '新对话');
    final uiKitView = tester.widget<UiKitView>(find.byType(UiKitView));
    final params = uiKitView.creationParams as Map<Object?, Object?>;
    expect(params['bleed'], AppNativeGlassButton.glassBleed);
    expect(tester.getSize(find.byType(AppNativeGlassButton)),
        const Size(44, 44));
    expect(
      tester.getSize(find.byType(UiKitView)),
      const Size(
        44 + AppNativeGlassButton.glassBleed * 2,
        44 + AppNativeGlassButton.glassBleed * 2,
      ),
    );
  });
}
