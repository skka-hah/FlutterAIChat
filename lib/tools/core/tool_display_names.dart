/// Resolves stable user-facing labels for built-in tool names.
String resolveToolDisplayName(String toolName) {
  switch (toolName.trim()) {
    case 'search_chat_history':
      return '搜索聊天记录';
    case 'generate_image':
      return '生成图片';
    case 'web_search':
      return '联网搜索';
    case 'image_search':
      return '搜索图片';
    case 'fetch_webpage':
      return '读取网页';
    case 'deepwiki_read_structure':
      return '读取仓库文档目录';
    case 'LS':
      return '列出目录';
    case 'Glob':
      return '查找文件';
    case 'Grep':
      return '搜索文件内容';
    case 'Read':
      return '读取文件';
    case 'delegate_readonly':
      return '委派只读子任务';
    case 'delegate_assistant_task':
      return '交办任务';
    case 'continue_assistant_task':
      return '接续任务';
    case 'list_assistant_tasks':
      return '查看交办任务';
    case 'get_assistant_task_result':
      return '读取任务结果';
    case 'update_assistant_personality':
      return '更新性格';
    case 'Write':
      return '写入文件';
    case 'Edit':
      return '编辑文件';
    case 'Delete':
      return '删除文件';
    case 'skill':
      return '读取技能';
    case 'create_skill':
      return '创建 Skill';
    case 'create_personal_task':
      return '安排个人任务';
    case 'create_visualization__guideline':
      return '读取可视化指南';
    case 'create_visualization':
      return '创建可视化';
    case 'create_application__guideline':
      return '读取应用指南';
    case 'create_application':
      return '创建应用';
    case 'inspect_application':
      return '检验应用';
    case 'ask_user_question':
      return '询问用户';
    case 'create_reminder':
      return '创建提醒';
    case 'list_calendar_events':
      return '查看日历日程';
    case 'create_calendar_event':
      return '创建日历事件';
    case 'share_result':
      return '分享结果';
    case 'extract_image_text':
      return '识别图片文字';
    case 'scan_image_code':
      return '扫描二维码/条码';
    case 'get_current_location':
      return '获取当前位置';
    case 'tool_search':
      return '搜索扩展工具';
    case 'call_tool':
      return '调用扩展工具';
    case 'inspect_document':
      return '深度查阅文档';
    case 'export_document':
      return '导出文档';
    case 'inspect_video':
      return '查看视频';
    default:
      final trimmed = toolName.trim();
      if (trimmed.startsWith('mcp__')) {
        final parts = trimmed.split('__');
        if (parts.length >= 3 && parts.last.isNotEmpty) {
          return 'MCP · ${parts.last}';
        }
      }
      return trimmed;
  }
}
