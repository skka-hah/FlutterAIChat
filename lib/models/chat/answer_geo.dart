import 'package:answer_ui/answer_ui_core.dart';

/// Immutable turn-verified geographic places and routes extracted from
/// successful local tool receipts for one assistant answer.
final class ResolvedAnswerGeo {
  const ResolvedAnswerGeo({
    this.placesById = const <String, AnswerUiPlaceAsset>{},
    this.routesById = const <String, AnswerUiRouteAsset>{},
  });

  /// Empty geographic projection when a turn has no verified geo receipts.
  static const ResolvedAnswerGeo empty = ResolvedAnswerGeo();

  /// Turn-verified places indexed by canonical ID (`pl_current`, `pl_1`, ...)
  /// and safe upstream POI ID aliases.
  final Map<String, AnswerUiPlaceAsset> placesById;

  /// Turn-verified routes indexed by canonical ID (`rt_1`, ...) and safe
  /// upstream route ID aliases.
  final Map<String, AnswerUiRouteAsset> routesById;

  bool get isEmpty => placesById.isEmpty && routesById.isEmpty;

  bool get isNotEmpty => !isEmpty;

  AnswerUiPlaceAsset? resolvePlace(String placeId) {
    final trimmed = placeId.trim();
    if (trimmed.isEmpty) return null;
    return placesById[trimmed];
  }

  AnswerUiRouteAsset? resolveRoute(String routeId) {
    final trimmed = routeId.trim();
    if (trimmed.isEmpty) return null;
    return routesById[trimmed];
  }
}
