import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../models/artifact/artifact_turn_projection.dart';
import '../../models/chat_message.dart';
import '../../models/response/message_content_type.dart';
import '../../models/tool/tool_result.dart';
import '../../pages/application_page.dart';
import '../../providers/chat_providers.dart';
import '../../providers/conversation_files_provider.dart';
import '../../services/application/application_creation_projection.dart';
import '../../services/application/capabilities.dart';
import '../markdown/reader_link.dart';

/// Bind Markdown links to earlier, successful creations in this local answer.
/// The lifecycle is shared with application cards and checked again on tap.
ValueChanged<String>? answerApplicationLinkAction({
  required BuildContext context,
  required WidgetRef ref,
  required int groupId,
  required ChatMessage? answer,
  required List<ChatMessage> turnResults,
}) {
  final turnId = answer?.payloadJson?['agentTurnId'];
  if (answer == null ||
      (answer.id ?? 0) <= 0 ||
      !answer.isAssistant ||
      answer.status != MessageStatus.completed ||
      answer.payloadJson?['isFinalAnswer'] != true ||
      turnId is! int ||
      turnId <= 0 ||
      !ApplicationCapabilities.platformSupported) {
    return null;
  }

  final applications = <ArtifactTurnProjection>[];
  for (final receipt in turnResults) {
    final payload = receipt.payloadJson;
    if ((receipt.id ?? 0) <= 0 ||
        receipt.contentType != MessageContentType.toolResult ||
        receipt.status != MessageStatus.completed ||
        payload?['agentTurnId'] != turnId ||
        payload?['toolName'] != 'create_application' ||
        compareChatMessagesForTimeline(receipt, answer) >= 0) {
      continue;
    }
    final application = ApplicationCreationProjection.savedApplication(
      message: receipt,
      result: ToolResult.fromJson(payload!),
      groupId: groupId,
      turnId: '$turnId',
    );
    if (application != null) applications.add(application);
  }
  if (applications.isEmpty) return null;

  final lifecycleProvider = applicationLifecycleProvider(groupId);
  ref.watch(lifecycleProvider);
  return (href) {
    if (!context.mounted || ModalRoute.isCurrentOf(context) != true) return;
    final owner = ref.read(currentGroupProvider);
    if (owner?.id != groupId || owner?.isLocal != true) return;

    // Match the original parsed link target, before URI path normalization.
    final matches = applications
        .where((app) =>
            Uri(scheme: sandboxLinkScheme, path: app.sourcePath).toString() ==
            href)
        .take(2)
        .toList();
    if (matches.length != 1) {
      showUnavailableLocalLink(context);
      return;
    }
    final original = matches.single;
    final history = ref.read(lifecycleProvider);
    if (history.isLoading) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('正在检查应用状态，请稍后再点一次。')),
      );
      return;
    }
    final current = history.asData?.value?.instances[original.instanceId];
    if (current == null ||
        current.groupId != groupId ||
        current.sourcePath != original.sourcePath ||
        current.applicationState != ApplicationEntryState.current) {
      showUnavailableLocalLink(context);
      return;
    }

    Navigator.of(context).push<void>(
      MaterialPageRoute(builder: (_) => ApplicationPage(projection: current)),
    );
  };
}
