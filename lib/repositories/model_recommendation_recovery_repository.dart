import 'dart:convert';
import 'dart:math';

import 'package:shared_preferences/shared_preferences.dart';

import '../utils/logger.dart';
import '../utils/serial_operations.dart';

/// Editable task inputs and a revision for matching completion or dismissal.
/// This checkpoint has no executable request, connection data or authorization.
class ModelRecommendationCheckpoint {
  const ModelRecommendationCheckpoint._({
    required this.revision,
    required this.purpose,
    required this.analystProviderId,
    required this.analystModelId,
  });

  /// Captures the safe inputs of a newly accepted attempt.
  factory ModelRecommendationCheckpoint.start({
    required String purpose,
    required String analystProviderId,
    required String analystModelId,
  }) {
    final random = Random.secure();
    return ModelRecommendationCheckpoint._(
      revision: base64UrlEncode(List.generate(16, (_) => random.nextInt(256))),
      purpose: purpose,
      analystProviderId: analystProviderId,
      analystModelId: analystModelId,
    );
  }

  /// Opaque identity of the accepted attempt.
  final String revision;

  /// User-entered purpose, used only to reopen an editable form.
  final String purpose;

  /// Identities used to find the analyst in the current saved configuration.
  final String analystProviderId;
  final String analystModelId;
}

/// App-private, best-effort recovery state keyed by saved catalog provider.
class ModelRecommendationRecoveryRepository {
  ModelRecommendationRecoveryRepository(this._preferences);

  final SharedPreferences _preferences;
  static final _writesByPreferences = Expando<SerialOperations>();

  SerialOperations get _writes =>
      _writesByPreferences[_preferences] ??= SerialOperations();

  String _key(String providerId) => 'model.recommendation.recovery.$providerId';

  /// Ignores malformed data independently for each provider.
  ModelRecommendationCheckpoint? read(String providerId) {
    try {
      final raw = _preferences.getString(_key(providerId));
      if (raw == null) return null;
      if (jsonDecode(raw)
          case {
            'revision': final String revision,
            'purpose': final String purpose,
            'analystProviderId': final String analystProviderId,
            'analystModelId': final String analystModelId,
          }
          when revision.isNotEmpty &&
              purpose.trim().isNotEmpty &&
              analystProviderId.isNotEmpty &&
              analystModelId.isNotEmpty) {
        return ModelRecommendationCheckpoint._(
          revision: revision,
          purpose: purpose,
          analystProviderId: analystProviderId,
          analystModelId: analystModelId,
        );
      }
    } on Object {
      Logger.w('ModelRecommendationRecovery', 'Ignored malformed checkpoint');
    }
    return null;
  }

  /// Acknowledges the local checkpoint write before the task can dispatch.
  Future<bool> write(String providerId, ModelRecommendationCheckpoint draft) =>
      _writes.run(() async {
        try {
          return await _preferences.setString(
            _key(providerId),
            jsonEncode({
              'revision': draft.revision,
              'purpose': draft.purpose,
              'analystProviderId': draft.analystProviderId,
              'analystModelId': draft.analystModelId,
            }),
          );
        } on Object {
          Logger.w('ModelRecommendationRecovery', 'Could not save checkpoint');
          return false;
        }
      });

  /// Clears only the matching revision unless the provider itself was deleted.
  Future<bool> clear(String providerId, {String? revision}) =>
      _writes.run(() async {
        if (revision != null && read(providerId)?.revision != revision) {
          return false;
        }
        try {
          final key = _key(providerId);
          return _preferences.containsKey(key) &&
              await _preferences.remove(key);
        } on Object {
          Logger.w('ModelRecommendationRecovery', 'Could not clear checkpoint');
          return false;
        }
      });
}
