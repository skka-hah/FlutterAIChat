/// Never print application source, file contents, user text, secrets or
/// unvalidated arguments in the execution log. The original provider call
/// remains intact for replay.
String toolArgumentsForLog(String name, Map<String, dynamic> arguments) {
  final trimmedName = name.trim();
  if (trimmedName == 'call_tool') {
    final targetName = arguments['name'];
    final targetArgs = arguments['arguments'];
    if (targetName is String && targetName.trim().isNotEmpty) {
      final resolvedArgs = targetArgs is Map<String, dynamic>
          ? targetArgs
          : targetArgs is Map
              ? Map<String, dynamic>.from(targetArgs)
              : const <String, dynamic>{};
      return 'call_tool(name=${targetName.trim()}, '
          'args=${toolArgumentsForLog(targetName, resolvedArgs)})';
    }
    return '(invalid call_tool arguments)';
  }
  if (trimmedName == 'create_skill' ||
      trimmedName == 'create_personal_task' ||
      trimmedName == 'delegate_assistant_task' ||
      trimmedName == 'continue_assistant_task' ||
      trimmedName == 'update_assistant_personality') {
    return '(private creation arguments)';
  }
  if (trimmedName == 'get_assistant_task_result') {
    final taskId = arguments['taskId'];
    return taskId is int
        ? 'assistant_task_result(taskId=$taskId)'
        : '(assistant task result lookup)';
  }
  if (trimmedName == 'search_chat_history' && arguments['range'] == 'sources') {
    return '(saved web source lookup)';
  }
  if (trimmedName == 'delegate_readonly') {
    final tasks = arguments['tasks'];
    return 'delegation(taskCount=${tasks is List ? tasks.length : 0})';
  }
  if (trimmedName == 'create_application') {
    final source = arguments['source'];
    return 'application(sourceChars=${source is String ? source.length : 0})';
  }
  if (trimmedName == 'Write') {
    final filePath = arguments['file_path'];
    final content = arguments['content'];
    final pathPart = filePath is String ? 'file_path=$filePath, ' : '';
    return 'Write(${pathPart}contentChars=${content is String ? content.length : 0})';
  }
  if (trimmedName == 'Edit') {
    final filePath = arguments['file_path'];
    final oldString = arguments['old_string'];
    final newString = arguments['new_string'];
    final replaceAll = arguments['replace_all'];
    final pathPart = filePath is String ? 'file_path=$filePath, ' : '';
    final replaceAllPart =
        replaceAll is bool ? ', replace_all=$replaceAll' : '';
    return 'Edit(${pathPart}oldChars=${oldString is String ? oldString.length : 0}, '
        'newChars=${newString is String ? newString.length : 0}$replaceAllPart)';
  }
  if (trimmedName == 'phone_type') {
    final text = arguments['text'];
    final submit = arguments['submit'];
    final submitPart = submit is bool ? ', submit=$submit' : '';
    return 'phone_type(textChars=${text is String ? text.length : 0}$submitPart)';
  }
  if (trimmedName == 'phone_run') {
    final steps = arguments['steps'];
    return 'phone_run(stepCount=${steps is List ? steps.length : 0})';
  }
  if (trimmedName.startsWith('mcp__')) {
    final keys = arguments.keys.toList()..sort();
    return '$trimmedName(redactedKeys=[${keys.join(', ')}])';
  }
  return arguments.toString();
}
