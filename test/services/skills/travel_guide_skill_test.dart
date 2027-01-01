import 'package:ai_chat/models/chat/tool_workflow_step.dart';
import 'package:ai_chat/models/skill/bundled_skill.dart';
import 'package:ai_chat/models/tool/tool_result.dart';
import 'package:ai_chat/services/skills/skill_frontmatter_parser.dart';
import 'package:ai_chat/theme/app_theme.dart';
import 'package:ai_chat/widgets/shared/app_icon.dart';
import 'package:ai_chat/widgets/tool_renderers/compact_tool_row_renderer.dart';
import 'package:ai_chat/widgets/tool_renderers/tool_activity_line.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

void main() {
  group('travel-local-guide bundled skill', () {
    test('registers as an optional catalog skill with valid frontmatter', () {
      final matches = bundledSkills
          .where((skill) => skill.id == 'travel-local-guide')
          .toList();
      expect(matches, hasLength(1));

      final skill = matches.single;
      expect(skill.id, matchesRegExp(r'^[a-z0-9-]+$'));
      expect(skill.title.trim(), isNotEmpty);
      expect(skill.description.trim(), isNotEmpty);
      expect(skill.category.trim(), isNotEmpty);
      expect(skill.version.trim(), isNotEmpty);

      // Must remain an optional catalog skill and never claim a preinstalled ID.
      expect(skill.preinstalled, isFalse);
      expect(isPreinstalledSkillId(skill.id), isFalse);
      expect(isPreinstalledSkillId(skillCreatorId), isTrue);
      expect(isPreinstalledSkillId(personalTaskSkillId), isTrue);

      final parsed = const SkillFrontmatterParser().parse(skill.contents);
      expect(parsed.name, 'travel-local-guide');
      expect(parsed.description.trim(), isNotEmpty);
      expect(parsed.body.trim(), isNotEmpty);
    });

    test('instructions enforce location, map fallback, and calendar guardrails',
        () {
      final skill = bundledSkills
          .singleWhere((item) => item.id == 'travel-local-guide');
      final body = const SkillFrontmatterParser().parse(skill.contents).body;

      // Clarification guardrail.
      expect(body, contains('AskUserQuestion'));

      // On-demand location + coarse default + ephemeral memory guardrail.
      expect(body, contains('get_current_location'));
      expect(body, contains('coarse'));
      expect(body, contains('precise'));
      expect(body, contains('长期记忆'));

      // Map MCP verified receipts + no-MCP degradation + no coordinate fabrication.
      expect(body, contains('地图 MCP'));
      expect(body, contains('MapView'));
      expect(body, contains('PlaceCard'));
      expect(body, contains('Timeline'));
      expect(body, contains('@Navigate'));
      expect(body, contains('编造经纬度'));

      // Explicit-only calendar/reminder guardrail.
      expect(body, contains('create_calendar_event'));
      expect(body, contains('create_reminder'));
      expect(body, contains('绝不静默写入日程'));
    });
  });

  group('host capability compact tool presentation', () {
    test('maps Lucide icons for location and vision tools only', () {
      expect(toolActivityLucideIcon('get_current_location'), LucideIcons.mapPin);
      expect(toolActivityLucideIcon('extract_image_text'), LucideIcons.scanText);
      expect(toolActivityLucideIcon('scan_image_code'), LucideIcons.qrCode);
      expect(toolActivityLucideIcon('Read'), isNull);
    });

    testWidgets('get_current_location compact row omits raw coordinates',
        (tester) async {
      final renderer = hostCapabilityCompactToolRenderers
          .singleWhere((item) => item.supportsResult('get_current_location'));

      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.light(),
          home: Scaffold(
            body: Builder(
              builder: (context) => renderer.buildResult(
                context,
                result: const ToolResult(
                  toolName: 'get_current_location',
                  status: ToolExecutionStatus.success,
                  summary: '已获取当前大致位置：上海市 黄浦区',
                  data: {
                    'status': 'ok',
                    'ephemeral': true,
                    'requestedPrecision': 'coarse',
                    'effectivePrecision': 'coarse',
                    'latitude': 31.230412,
                    'longitude': 121.473701,
                    'adminArea': {
                      'country': '中国',
                      'province': '上海市',
                      'city': '上海市',
                      'district': '黄浦区',
                    },
                  },
                ),
                sourceMessage: null,
              )!,
            ),
          ),
        ),
      );

      expect(find.byType(CompactToolRow), findsOneWidget);
      final icon = tester.widget<AppIcon>(find.byType(AppIcon));
      expect(icon.icon, LucideIcons.mapPin);
      expect(find.text('定位'), findsOneWidget);
      expect(find.text('上海市 黄浦区 · 大致位置'), findsOneWidget);
      expect(find.textContaining('31.23'), findsNothing);
      expect(find.textContaining('121.47'), findsNothing);
    });

    test('get_current_location workflow row sanitizes coordinate-like reasons',
        () {
      final sanitized = buildGetCurrentLocationWorkflowRow(const [
        ToolWorkflowStep(
          stepId: 's1',
          turnId: 'turn-1',
          toolName: 'get_current_location',
          title: '获取当前位置',
          summary: '',
          status: ToolWorkflowStepStatus.running,
          requiresConfirmation: true,
          details: {
            'precision': 'precise',
            'reason': '31.230412, 121.473701 附近咖啡馆',
          },
        ),
      ]);
      expect(sanitized.actionLabel, '定位');
      expect(sanitized.primaryText, '精确位置');
      expect(sanitized.isRunning, isTrue);

      final failed = buildGetCurrentLocationResultRow(
        const ToolResult(
          toolName: 'get_current_location',
          status: ToolExecutionStatus.failure,
          errorMessage: 'permission_denied',
          data: {'status': 'permission_denied'},
        ),
      );
      expect(failed.primaryText, '未获得定位权限');
      expect(failed.status, CompactToolRowStatus.warning);
    });

    testWidgets(
        'extract_image_text compact row shows counts instead of full OCR text',
        (tester) async {
      final renderer = hostCapabilityCompactToolRenderers
          .singleWhere((item) => item.supportsResult('extract_image_text'));

      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.light(),
          home: Scaffold(
            body: Builder(
              builder: (context) => renderer.buildResult(
                context,
                result: const ToolResult(
                  toolName: 'extract_image_text',
                  status: ToolExecutionStatus.success,
                  summary: '已识别图片文字（已截断）',
                  data: {
                    'status': 'ok',
                    'imagePath': '/workspaces/ws-1/attachments/receipt.jpg',
                    'text': '保密账单正文第一行\n保密账单正文第二行',
                    'lines': ['保密账单正文第一行', '保密账单正文第二行'],
                    'lineCount': 2,
                    'truncated': true,
                  },
                ),
                sourceMessage: null,
              )!,
            ),
          ),
        ),
      );

      final icon = tester.widget<AppIcon>(find.byType(AppIcon));
      expect(icon.icon, LucideIcons.scanText);
      expect(find.text('识别文字'), findsOneWidget);
      expect(find.text('识别 19 字 · 2 行（已截断）'), findsOneWidget);
      expect(find.textContaining('保密账单'), findsNothing);
    });

    testWidgets(
        'scan_image_code compact row shows format and length without raw payload',
        (tester) async {
      final renderer = hostCapabilityCompactToolRenderers
          .singleWhere((item) => item.supportsResult('scan_image_code'));

      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.light(),
          home: Scaffold(
            body: Builder(
              builder: (context) => renderer.buildResult(
                context,
                result: const ToolResult(
                  toolName: 'scan_image_code',
                  status: ToolExecutionStatus.success,
                  summary: '已识别图片条码（qr）',
                  data: {
                    'status': 'ok',
                    'imagePath': '/workspaces/ws-1/attachments/ticket.png',
                    'format': 'qr',
                    'value': 'https://untrusted.example/secret-token-12345',
                  },
                ),
                sourceMessage: null,
              )!,
            ),
          ),
        ),
      );

      final icon = tester.widget<AppIcon>(find.byType(AppIcon));
      expect(icon.icon, LucideIcons.qrCode);
      expect(find.text('识别条码'), findsOneWidget);
      expect(find.text('二维码 · 44 字符'), findsOneWidget);
      expect(find.textContaining('untrusted.example'), findsNothing);
    });

    test('vision compact mappers handle not_found and workflow filenames', () {
      final ocrWorkflow = buildExtractImageTextWorkflowRow(const [
        ToolWorkflowStep(
          stepId: 's2',
          turnId: 'turn-1',
          toolName: 'extract_image_text',
          title: '识别图片文字',
          summary: '',
          status: ToolWorkflowStepStatus.running,
          requiresConfirmation: false,
          details: {
            'image_path': '/workspaces/ws-1/attachments/persisted/menu.webp',
          },
        ),
      ]);
      expect(ocrWorkflow.primaryText, 'menu.webp');
      expect(ocrWorkflow.targetHint, 'attachments/persisted/menu.webp');

      final ocrEmpty = buildExtractImageTextResultRow(
        const ToolResult(
          toolName: 'extract_image_text',
          status: ToolExecutionStatus.success,
          data: {'status': 'not_found', 'text': '', 'lineCount': 0},
        ),
      );
      expect(ocrEmpty.primaryText, '未识别到文字');

      final barcodeEmpty = buildScanImageCodeResultRow(
        const ToolResult(
          toolName: 'scan_image_code',
          status: ToolExecutionStatus.success,
          data: {'status': 'not_found'},
        ),
      );
      expect(barcodeEmpty.primaryText, '未识别到二维码或条码');
    });
  });
}

Matcher matchesRegExp(String pattern) => matches(RegExp(pattern));
