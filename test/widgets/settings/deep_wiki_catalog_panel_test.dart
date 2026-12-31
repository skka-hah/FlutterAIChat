import 'dart:async';

import 'package:ai_chat/theme/app_theme.dart';
import 'package:ai_chat/widgets/settings/deep_wiki_catalog_panel.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

Finder _key(String value) => find.byKey(ValueKey(value));

void main() {
  testWidgets('discloses both recipients before an explicit connection',
      (tester) async {
    await tester.binding.setSurfaceSize(const Size(390, 844));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    var connected = false;
    var connectCount = 0;
    var disconnectCount = 0;
    final firstAttempt = Completer<void>();
    await _pump(
      tester,
      DeepWikiCatalogPanel(
        loadConnected: () async => connected,
        onConnect: () async {
          if (++connectCount == 1) await firstAttempt.future;
          connected = true;
        },
        onDisconnect: () async {
          disconnectCount++;
          connected = false;
        },
      ),
    );

    expect(find.text('DeepWiki'), findsOneWidget);
    expect(_key('deep-wiki-connect'), findsNothing);
    expect(connectCount, 0);
    await _openDetail(tester);
    expect(find.text('DeepWiki'), findsNWidgets(2));
    expect(find.byIcon(LucideIcons.bookOpen), findsOneWidget);
    final emblem = tester.getRect(find.byIcon(LucideIcons.bookOpen));
    final purpose = tester.getRect(find.text('查询公开仓库的文档目录'));
    final state = tester.getRect(find.text('未连接'));
    expect(emblem.right, lessThan(purpose.left));
    expect(emblem.top, lessThan(state.bottom));
    expect(emblem.bottom, greaterThan(purpose.top));
    expect(find.text('连接时验证服务，查询时发送仓库名。'), findsOneWidget);
    expect(find.text('GitHub'), findsOneWidget);
    expect(find.text('核实仓库是否公开'), findsOneWidget);
    expect(find.text('接收已核实的公开仓库名称'), findsOneWidget);
    expect(find.text('未连接'), findsOneWidget);
    expect(connectCount, 0);
    final connect = _key('deep-wiki-connect');
    expect(tester.getSize(connect).shortestSide, greaterThanOrEqualTo(44));
    await tester.tap(connect);
    await tester.pump();
    expect(find.text('正在连接'), findsOneWidget);
    expect(tester.widget<FilledButton>(connect).onPressed, isNull);
    firstAttempt.completeError(StateError('private callback detail'));
    await tester.pumpAndSettle();
    expect(find.text('重试连接'), findsOneWidget);
    expect(find.textContaining('private callback detail'), findsNothing);
    await tester.tap(connect);
    await tester.pumpAndSettle();
    expect(find.text('已连接'), findsOneWidget);
    expect(connect, findsNothing);
    expect(connectCount, 2);
    expect(disconnectCount, 0);
    await tester.tap(find.byTooltip('返回'));
    await tester.pumpAndSettle();
    expect(find.text('已连接'), findsOneWidget);
    expect(_key('deep-wiki-disconnect'), findsNothing);
    await _openDetail(tester);
    expect(connectCount, 2);
    await tester.tap(_key('deep-wiki-disconnect'));
    await tester.pumpAndSettle();
    expect(find.text('未连接'), findsOneWidget);
    expect(disconnectCount, 1);
  });

  testWidgets('retrying a read after connecting does not connect again',
      (tester) async {
    var connected = false;
    var failedRead = false;
    var connects = 0;
    await _pump(
      tester,
      DeepWikiCatalogPanel(
        loadConnected: () async {
          if (failedRead) {
            failedRead = false;
            throw StateError('temporarily unavailable');
          }
          return connected;
        },
        onConnect: () async {
          connects++;
          connected = true;
          failedRead = true;
        },
        onDisconnect: () async => fail('Reading status cannot disconnect'),
      ),
    );
    await _openDetail(tester);
    await tester.tap(_key('deep-wiki-connect'));
    await tester.pumpAndSettle();
    expect(find.text('状态未知'), findsOneWidget);
    expect(find.text('重试连接'), findsNothing);
    await tester.tap(_key('deep-wiki-retry-status'));
    await tester.pumpAndSettle();
    expect(find.text('已连接'), findsOneWidget);
    expect(connects, 1);
  });

  testWidgets(
      'failed disconnect persistence can be retried after blocking work',
      (tester) async {
    var connected = true;
    var disconnects = 0;
    await _pump(
      tester,
      DeepWikiCatalogPanel(
        loadConnected: () async => connected,
        onConnect: () async => fail('A retry must not reconnect'),
        onDisconnect: () async {
          connected = false;
          if (++disconnects == 1) throw StateError('preference write failed');
        },
      ),
    );

    await _openDetail(tester);
    final disconnect = _key('deep-wiki-disconnect');
    await tester.tap(disconnect);
    await tester.pumpAndSettle();
    expect(find.text('断开待保存'), findsOneWidget);
    expect(find.text('重试断开'), findsOneWidget);
    expect(_key('deep-wiki-connect'), findsNothing);
    await tester.tap(find.byTooltip('返回'));
    await tester.pumpAndSettle();
    expect(find.text('断开待保存'), findsOneWidget);
    await _openDetail(tester);
    expect(find.text('重试断开'), findsOneWidget);
    await tester.tap(disconnect);
    await tester.pumpAndSettle();
    expect(find.text('未连接'), findsOneWidget);
    expect(_key('deep-wiki-connect'), findsOneWidget);
    expect(disconnects, 2);
  });
}

Future<void> _openDetail(WidgetTester tester) async {
  final entry = _key('deep-wiki-entry');
  expect(tester.getSize(entry).height, greaterThanOrEqualTo(44));
  await tester.tap(entry);
  await tester.pumpAndSettle();
  expect(_key('deep-wiki-catalog-detail'), findsOneWidget);
  expect(entry, findsNothing);
}

Future<void> _pump(WidgetTester tester, DeepWikiCatalogPanel panel) async {
  await tester.pumpWidget(MaterialApp(
    theme: AppTheme.light(),
    home: Scaffold(body: panel),
  ));
  await tester.pumpAndSettle();
}
