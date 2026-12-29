/// Never print application source, user text or unvalidated arguments in the
/// execution log. The original provider call remains intact for replay.
String toolArgumentsForLog(String name, Map<String, dynamic> arguments) {
  if (name == 'create_skill' || name == 'create_personal_task') {
    return '(private creation arguments)';
  }
  if (name == 'search_chat_history' && arguments['range'] == 'sources') {
    return '(saved web source lookup)';
  }
  if (name.trim() == 'delegate_readonly') {
    final tasks = arguments['tasks'];
    return 'delegation(taskCount=${tasks is List ? tasks.length : 0})';
  }
  if (name.trim() != 'create_application') return arguments.toString();
  final source = arguments['source'];
  return 'application(sourceChars=${source is String ? source.length : 0})';
}
