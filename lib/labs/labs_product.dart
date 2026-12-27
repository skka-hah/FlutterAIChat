import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../bootstrap/product_composition.dart';
import '../models/chat_group.dart';
import '../providers/chat_providers.dart';
import 'dsh/dsh_connection_providers.dart';
import 'dsh/dsh_settings.dart';

/// The only production composition that imports the optional DSH client.
List<Override> labsOverrides() => [
      isLabsProductProvider.overrideWithValue(true),
      productSettingsProvider
          .overrideWithValue((context) => const DshSettings()),
      additionalBackendIdsProvider.overrideWithValue(const {dshBackendId}),
      additionalBackendProvider(dshBackendId)
          .overrideWith((ref) => ref.watch(dshSessionBackendProvider)),
      defaultChatBackendIdProvider.overrideWith((ref) =>
          ref.watch(dshDefaultForNewChatsProvider) &&
                  ref.watch(dshVerifiedProvider)
              ? dshBackendId
              : localAgentBackendId),
    ];
