import 'package:flutter/widgets.dart';

import '../runtime/session.dart';
import '../theme/answer_ui_theme.dart';
import 'answer_ui_core_types.dart';

export 'answer_ui_core_types.dart';

/// Verified visualization artifact created in the same turn.
final class AnswerUiVisualizationAsset extends AnswerUiMediaAsset {
  const AnswerUiVisualizationAsset({
    required this.id,
    required this.builder,
    this.title = '',
  });

  final String id;
  final String title;
  final WidgetBuilder builder;
}

/// Port 4: Resolves host-verified media references (`photoId` / `artifactId`).
abstract interface class AnswerUiMediaPort implements AnswerUiPhotoResolver {
  @override
  AnswerUiPhotoAsset? resolvePhoto(String photoId);
  AnswerUiVisualizationAsset? resolveVisualization(
    String artifactId, {
    String? slotKey,
  });
}

/// Optional host port resolving turn-verified geographic assets (`placeId` / `routeId`).
abstract interface class AnswerUiGeoPort implements AnswerUiGeoResolver {
  @override
  AnswerUiPlaceAsset? resolvePlace(String placeId);
  @override
  AnswerUiRouteAsset? resolveRoute(String routeId);
}

/// Request payload supplied to an optional host-provided [AnswerUiMapPort].
class AnswerUiMapCanvasRequest {
  const AnswerUiMapCanvasRequest({
    required this.places,
    required this.routes,
    required this.theme,
    required this.strings,
    this.activeDay,
    this.selectedPlaceId,
    this.onSelectPlace,
    this.onNavigatePlace,
  });

  final List<AnswerUiPlaceAsset> places;
  final List<AnswerUiRouteAsset> routes;
  final String? activeDay;
  final String? selectedPlaceId;
  final ValueChanged<String>? onSelectPlace;
  final ValueChanged<AnswerUiPlaceAsset>? onNavigatePlace;
  final AnswerUiThemeData theme;
  final AnswerUiStrings strings;
}

/// Optional host-supplied map canvas renderer (e.g. tile or native preview).
///
/// Return `null` from [buildMapCanvas] to fall back seamlessly to the built-in
/// offline vector map canvas.
abstract interface class AnswerUiMapPort {
  Widget? buildMapCanvas(
    BuildContext context,
    AnswerUiMapCanvasRequest request,
  );
}

/// Port 5: Handles explicit user actions originating inside rendered UI blocks.
abstract interface class AnswerUiActionPort {
  void handleAction(BuildContext context, AnswerUiHostAction action);
}

/// Port 6: Projects an Answer UI source block into readable plain text.
abstract interface class AnswerUiTextProjectionPort {
  String projectReadableText(
    String source, {
    AnswerUiPhotoResolver? media,
    AnswerUiGeoResolver? geo,
  });
}

/// Host services passed into a rendered Answer UI block (Port 3 context).
class AnswerUiHostServices {
  const AnswerUiHostServices({
    this.media,
    this.actions,
    this.markdownBuilder,
    this.sessionStore,
    AnswerUiGeoResolver? geoResolver,
    AnswerUiGeoResolver? geo,
    AnswerUiMapPort? mapPort,
    AnswerUiMapPort? map,
  })  : geoResolver = geoResolver ?? geo,
        mapPort = mapPort ?? map;

  final AnswerUiMediaPort? media;
  final AnswerUiActionPort? actions;

  /// Optional host Markdown builder for embedded prose inside UI blocks.
  final Widget Function(BuildContext context, String markdown)? markdownBuilder;

  /// Optional ancestor-owned session store surviving Markdown chunk reparenting.
  final AnswerUiSessionStore? sessionStore;

  /// Optional resolver for turn-verified geographic places and routes.
  final AnswerUiGeoResolver? geoResolver;

  /// Optional host-provided map canvas renderer overriding the built-in offline canvas.
  final AnswerUiMapPort? mapPort;

  /// Spec alias for [geoResolver].
  AnswerUiGeoResolver? get geo => geoResolver;

  /// Spec alias for [mapPort].
  AnswerUiMapPort? get map => mapPort;
}

/// Top-level swappable engine contract between the host chat app and Answer UI.
abstract interface class AnswerUiEngine
    implements
        AnswerUiPromptPort,
        AnswerUiFencePort,
        AnswerUiTextProjectionPort {
  /// Unique identifier for telemetry, testing, or A/B comparison.
  String get engineId;

  /// Builds the native widget subtree for one fenced block.
  ///
  /// [blockKey] must stay stable across streaming updates and final takeover
  /// so interactive `$state` and transient UI choices are preserved.
  Widget buildBlock({
    required String blockKey,
    required String source,
    required bool streaming,
    required AnswerUiHostServices host,
  });
}
