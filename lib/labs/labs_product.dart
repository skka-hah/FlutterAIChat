import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../bootstrap/product_composition.dart';
import '../models/chat_group.dart';
import '../providers/chat_providers.dart';
import '../theme/app_theme_context.dart';
import 'dsh/dsh_connection_providers.dart';
import 'dsh/dsh_settings.dart';
import 'phone/labs_phone_providers.dart';
import 'phone/labs_phone_settings.dart';
import 'phone/labs_phone_tool_handlers.dart';
import 'scheduling/labs_scheduling_settings.dart';

/// The only production composition that imports optional Labs capabilities
/// (Android OS Agent phone control, DSH client, and Labs scheduling).
List<Override> labsOverrides() => [
      productSettingsProvider.overrideWithValue(
        (context) => const _LabsProductSettings(),
      ),
      productToolHandlersProvider.overrideWith((ref) {
        final channel = ref.watch(labsPhoneChannelProvider);
        // Hydrate initial native phone control status during app bootstrap so
        // cold-start chat turns immediately see whether Phone Control is enabled.
        ref.read(labsPhoneStatusProvider);
        return ({
          required int groupId,
          required String sessionId,
          required String runId,
          required bool Function() ownerActive,
          required Future<void> ownerCancellation,
        }) {
          final enabled = ref.read(labsPhoneStatusProvider).status.enabled;
          if (!enabled) {
            return const [];
          }
          return buildLabsPhoneToolHandlers(
            channel: channel,
            sessionId: sessionId,
            runId: runId,
            ownerActive: ownerActive,
            ownerCancellation: ownerCancellation,
          );
        };
      }),
      productTurnCleanupProvider.overrideWith((ref) {
        final channel = ref.watch(labsPhoneChannelProvider);
        return ({
          required String sessionId,
          required String runId,
          bool cancelled = false,
        }) async {
          await channel.endRun(
            sessionId: sessionId,
            runId: runId,
            cancelled: cancelled,
          );
        };
      }),
      productRuntimeContextProvider.overrideWith((ref) {
        return (int? groupId) async {
          final status = ref.read(labsPhoneStatusProvider).status;
          if (!status.supported || !status.enabled) {
            return const <String>[];
          }
          return <String>[buildLabsPhoneRuntimeContextSection(status)];
        };
      }),
      additionalBackendIdsProvider.overrideWithValue(const {dshBackendId}),
      additionalBackendProvider(dshBackendId)
          .overrideWith((ref) => ref.watch(dshSessionBackendProvider)),
      defaultChatBackendIdProvider.overrideWith((ref) =>
          ref.watch(dshDefaultForNewChatsProvider) &&
                  ref.watch(dshVerifiedProvider)
              ? dshBackendId
              : localAgentBackendId),
    ];

class _LabsProductSettings extends StatelessWidget {
  const _LabsProductSettings();

  @override
  Widget build(BuildContext context) {
    final gap = context.appThemeSpec.core.spacing;
    return Column(
      mainAxisSize: MainAxisSize.min,
      spacing: gap.xl,
      children: const [
        LabsPhoneSettings(),
        DshSettings(),
        LabsSchedulingSettings(),
      ],
    );
  }
}
