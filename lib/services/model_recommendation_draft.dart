import 'dart:convert';

import '../models/llm/llm_provider_config.dart';
import '../models/llm/llm_provider_model.dart';

/// Prepares explicit catalog additions without accessing stored settings.
class ModelRecommendationDraft {
  ModelRecommendationDraft._(
      this._providerBaseline, this._catalogRevision, this._modelsById);

  final String _providerBaseline;
  final String _catalogRevision;
  final Map<String, String> _modelsById;

  /// Binds the draft to a local configuration and an authoritative catalog.
  /// Catalog metadata may be retained. Recommendation inferences and user
  /// preferences belong to their original records.
  factory ModelRecommendationDraft.fromCatalog({
    required LlmProviderConfig provider,
    required String catalogRevision,
    required Iterable<LlmProviderModel> models,
  }) {
    final byId = <String, String>{};
    for (final model in models) {
      final id = model.id.trim();
      if (id.isEmpty) continue;
      byId.putIfAbsent(id, () {
        final catalogEntry = LlmProviderModel(
          id: id,
          name: model.name,
          discoveredMetadata: model.discoveredMetadata,
        );
        return jsonEncode(catalogEntry.toJson());
      });
    }
    return ModelRecommendationDraft._(
        jsonEncode(provider.toJson()), catalogRevision, Map.unmodifiable(byId));
  }

  /// Appends selected catalog entries in catalog order and keeps every
  /// existing model intact. The result is a preview for explicit saving.
  ///
  /// Throws [StateError] when the configuration or catalog changed, or
  /// [ArgumentError] when a selected ID is outside the captured catalog.
  LlmProviderConfig merge({
    required LlmProviderConfig current,
    required String catalogRevision,
    required Iterable<String> selectedModelIds,
  }) {
    if (catalogRevision != _catalogRevision ||
        jsonEncode(current.toJson()) != _providerBaseline) {
      throw StateError('Model recommendation draft is stale.');
    }

    final selected = selectedModelIds.toSet();
    if (selected.any((id) => !_modelsById.containsKey(id))) {
      throw ArgumentError('A selected model is outside the catalog.');
    }
    final existing = current.models.map((model) => model.id).toSet();
    final additions = [
      for (final entry in _modelsById.entries)
        if (selected.contains(entry.key) && !existing.contains(entry.key))
          LlmProviderModel.fromJson(
            jsonDecode(entry.value) as Map<String, dynamic>,
          ),
    ];
    if (additions.isEmpty) return current;
    return LlmProviderConfig(
      id: current.id,
      name: current.name,
      apiKey: current.apiKey,
      baseUrl: current.baseUrl,
      apiStyle: current.apiStyle,
      models: List.unmodifiable([...current.models, ...additions]),
      sideModelId: current.sideModelId,
    );
  }
}
