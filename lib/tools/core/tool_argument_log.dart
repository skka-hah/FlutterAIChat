/// Never print application source, user text or unvalidated arguments in the
/// execution log. The original provider call remains intact for replay.
String toolArgumentsForLog(String name, Map<String, dynamic> arguments) {
  if (name.trim() != 'create_application') return arguments.toString();
  final source = arguments['source'];
  return 'application(sourceChars=${source is String ? source.length : 0})';
}
