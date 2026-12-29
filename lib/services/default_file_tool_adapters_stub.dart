import 'file_tools/file_tool_host_adapters.dart';

/// Non-native runtimes have no host file adapters.
Future<FileToolHostAdapters?> buildPlatformFileToolHostAdapters(
    String root) async {
  return null;
}
