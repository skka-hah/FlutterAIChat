import 'package:ai_chat/models/chat/tool_workflow_step.dart';
import 'package:ai_chat/models/tool/tool_result.dart';
import 'package:ai_chat/services/tool_card_presentation_mapper.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('ToolCardPresentationMapper', () {
    test('presents tool paths without rewriting content or stored metadata', () {
      const raw = '/workspaces/ref/notes/a.md';
      const result = ToolResult(
        toolName: 'Delete',
        status: ToolExecutionStatus.success,
        summary: '已删除路径：$raw',
        data: {
          'filePath': raw,
          'workspaceId': 'ref',
          'workspaceChangeReminder': 'New files go under /workspaces/ref.',
          'message': '已删除 $raw',
          'content': '正文引用 $raw',
        },
      );
      final model = ToolCardPresentationMapper.mapResult(result);
      expect(model.summary, '已删除路径：notes/a.md');
      expect(model.primaryFields, {
        'filePath': 'notes/a.md',
        'message': '已删除 notes/a.md',
        'content': '正文引用 $raw',
      });
      expect(result.data['filePath'], raw);
      expect(result.data['workspaceId'], 'ref');
      expect(result.summary, '已删除路径：$raw');
    });

    test('maps web_search success to inlineStep', () {
      const result = ToolResult(
        toolName: 'web_search',
        status: ToolExecutionStatus.success,
        summary: '已执行联网搜索',
        data: {
          'query': 'planner',
          'results': [],
        },
      );

      final model = ToolCardPresentationMapper.mapResult(result);

      expect(model.variant.name, 'inlineStep');
      expect(model.title, '联网搜索');
      expect(model.summary, '已执行联网搜索');
    });

    test('maps create_reminder success to inlineStep', () {
      const result = ToolResult(
        toolName: 'create_reminder',
        status: ToolExecutionStatus.success,
        summary: '已发起提醒创建：设计评审',
        data: {
          'title': '设计评审',
          'dueAt': '2026-04-18T09:00:00Z',
        },
      );

      final model = ToolCardPresentationMapper.mapResult(result);

      expect(model.variant.name, 'inlineStep');
      expect(model.title, '创建提醒');
      expect(model.statusLabel, '未确认');
      expect(model.primaryFields['title'], '设计评审');
      expect(model.primaryFields['dueAt'], '2026-04-18T09:00:00Z');
    });

    test('a completed workflow can carry a dismissed share result', () {
      const step = ToolWorkflowStep(
        stepId: 'step-share',
        turnId: 'turn-share',
        toolName: 'share_result',
        title: '分享',
        summary: '已取消分享',
        status: ToolWorkflowStepStatus.completed,
        requiresConfirmation: false,
        details: {'shareStatus': 'dismissed'},
      );
      expect(ToolCardPresentationMapper.mapStep(step).statusLabel, '已取消');
    });

    test('maps awaiting confirmation workflow step to confirmationStep', () {
      const step = ToolWorkflowStep(
        stepId: 'step-1',
        turnId: 'turn-1',
        toolName: 'create_calendar_event',
        title: '准备创建日历事件',
        summary: '将创建设计评审日程',
        status: ToolWorkflowStepStatus.awaitingConfirmation,
        requiresConfirmation: true,
        details: {
          'title': '设计评审',
          'startAt': '2026-04-18T09:00:00Z',
        },
      );

      final model = ToolCardPresentationMapper.mapStep(step);

      expect(model.variant.name, 'confirmationStep');
      expect(model.title, '准备创建日历事件');
      expect(model.primaryFields['title'], '设计评审');
      expect(model.primaryFields['startAt'], '2026-04-18T09:00:00Z');
    });

    test('maps running fetch_webpage workflow step to focusedActiveStep', () {
      const step = ToolWorkflowStep(
        stepId: 'step-2',
        turnId: 'turn-2',
        toolName: 'fetch_webpage',
        title: '正在读取网页',
        summary: '正在读取 OpenAI 帮助文档',
        status: ToolWorkflowStepStatus.running,
        requiresConfirmation: false,
        details: {
          'url': 'https://example.com/help',
          'extractMode': 'readable_text',
        },
      );

      final model = ToolCardPresentationMapper.mapStep(step);

      expect(model.variant.name, 'focusedActiveStep');
      expect(model.primaryFields['url'], 'https://example.com/help');
      expect(model.statusLabel, '执行中');
    });

    test('maps Write success to inlineStep', () {
      const result = ToolResult(
        toolName: 'Write',
        status: ToolExecutionStatus.success,
        summary: '已写入文件：notes/architecture.md',
        data: {
          'filePath': 'notes/architecture.md',
        },
      );

      final model = ToolCardPresentationMapper.mapResult(result);

      expect(model.variant.name, 'inlineStep');
      expect(model.title, '写入文件');
      expect(model.primaryFields['filePath'], 'notes/architecture.md');
    });

    test('maps missing_api_key web search failure to inlineStep', () {
      const result = ToolResult(
        toolName: 'web_search',
        status: ToolExecutionStatus.failure,
        summary: '联网搜索失败',
        data: {
          'query': 'latest openai',
          'reason': 'missing_api_key',
        },
        errorMessage: 'missing_api_key',
      );

      final model = ToolCardPresentationMapper.mapResult(result);

      expect(model.variant.name, 'inlineStep');
      expect(model.statusLabel, '失败');
    });
  });
}
