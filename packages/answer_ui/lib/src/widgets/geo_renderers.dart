import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../contract/answer_ui_ports.dart';
import '../runtime/evaluator.dart';
import '../theme/answer_ui_theme.dart';
import 'renderer_context.dart';
import 'shared_ui_primitives.dart';

const int _kMaxMapPlaces = 30;
const int _kMaxMapRoutes = 8;
const int _kMaxPlaceMeta = 4;

/// Builds native Flutter renderers for Layer A geo components (`MapView`, `PlaceCard`).
Map<String, AnswerUiNodeRenderer> buildGeoRenderers() =>
    <String, AnswerUiNodeRenderer>{
      'MapView': _renderMapView,
      'PlaceCard': _renderPlaceCard,
    };

// ─────────────────────────────────────────────────────────────────────────────
// Resolved Internal View Models
// ─────────────────────────────────────────────────────────────────────────────

class _MapPlaceItem {
  const _MapPlaceItem({
    required this.key,
    required this.tag,
    required this.name,
    this.placeId,
    this.address = '',
    this.category = '',
    this.rating = '',
    this.openHours = '',
    this.phone = '',
    this.day = '',
    this.note = '',
    this.sourceLabel = '',
    this.asset,
    this.point,
  });

  final String key;
  final String tag;
  final String name;
  final String? placeId;
  final String address;
  final String category;
  final String rating;
  final String openHours;
  final String phone;
  final String day;
  final String note;
  final String sourceLabel;
  final AnswerUiPlaceAsset? asset;
  final AnswerUiGeoPoint? point;

  bool get hasVerifiedCoordinates =>
      asset?.verified == true && point != null && point!.isValid;

  AnswerUiPlaceAsset toPlaceAsset() {
    if (asset != null) {
      return AnswerUiPlaceAsset(
        id: asset!.id,
        name: name,
        lat: hasVerifiedCoordinates ? point!.lat : null,
        lng: hasVerifiedCoordinates ? point!.lng : null,
        coordSystem: point?.coordSystem ?? asset!.coordSystem,
        address: address,
        category: category,
        rating: rating,
        openHours: openHours,
        phone: phone,
        day: day,
        note: note,
        sourceLabel: sourceLabel,
        verified: asset!.verified,
      );
    }
    return AnswerUiPlaceAsset(
      id: placeId ?? key,
      name: name,
      address: address,
      category: category,
      rating: rating,
      openHours: openHours,
      phone: phone,
      day: day,
      note: note,
      sourceLabel: sourceLabel,
      verified: false,
    );
  }
}

class _MapRouteItem {
  const _MapRouteItem({
    required this.id,
    required this.label,
    required this.day,
    required this.mode,
    required this.points,
    required this.stopIds,
    this.distanceMeters,
    this.durationSeconds,
    this.sourceLabel = '',
  });

  final String id;
  final String label;
  final String day;
  final AnswerUiNavigationMode mode;
  final List<AnswerUiGeoPoint> points;
  final List<String> stopIds;
  final int? distanceMeters;
  final int? durationSeconds;
  final String sourceLabel;

  AnswerUiRouteAsset toRouteAsset() => AnswerUiRouteAsset(
        id: id,
        label: label,
        day: day,
        mode: mode,
        distanceMeters: distanceMeters,
        durationSeconds: durationSeconds,
        points: points,
        stopIds: stopIds,
        sourceLabel: sourceLabel,
      );
}

// ─────────────────────────────────────────────────────────────────────────────
// 1. MapView
// ─────────────────────────────────────────────────────────────────────────────

Widget _renderMapView(
  BuildContext context,
  UiResolvedElement element,
  AnswerUiRenderContext ctx,
) {
  final theme = ctx.theme;
  final strings = theme.strings;
  final title = _asNonEmptyString(element.props['title']);
  final heightToken = _asNonEmptyString(element.props['height']) ?? 'standard';
  final canvasHeight = switch (heightToken) {
    'compact' => 180.0,
    'tall' => 300.0,
    _ => 240.0,
  };

  final parsedPlaces = _parseMapPlaces(
    element.props['places'],
    ctx.host.geoResolver,
  );
  final places = parsedPlaces.items;
  final truncated = parsedPlaces.truncated;

  if (places.isEmpty) {
    return UiSurfaceBox(
      surface: 'subtle',
      padding: EdgeInsets.all(theme.spacingMd),
      child: Row(
        children: [
          Icon(
            resolveUiIcon('map-pin'),
            size: 18,
            color: theme.textTertiary,
          ),
          SizedBox(width: theme.spacingSm),
          Expanded(
            child: Text(
              strings.emptyMap,
              style: theme.uiStyle(13.5, color: theme.textSecondary),
            ),
          ),
        ],
      ),
    );
  }

  final routes = _parseMapRoutes(
    element.props['routes'],
    places,
    ctx.host.geoResolver,
  );

  // Day filter (usually bound to $day, e.g. "Day 1" or "all" / "全部").
  final activeDay = _normalizeActiveDay(element.props['day']);

  // Selection state ($selected binding or local node fallback).
  final selectedBinding = element.props['selected'] is UiStateBinding
      ? element.props['selected'] as UiStateBinding
      : null;
  final selectedLocalKey = '${element.path}:selected';
  final rawSelected = selectedBinding != null
      ? ctx.session.readState(selectedBinding.name)?.toString().trim()
      : ctx.session.readLocal<String>(selectedLocalKey);

  void selectPlace(String key) {
    if (selectedBinding != null) {
      ctx.session.setState(selectedBinding.name, key);
    } else {
      ctx.session.writeLocal(selectedLocalKey, key);
    }
  }

  void openMapNavigation(_MapPlaceItem item, {AnswerUiNavigationMode? mode}) {
    final effectiveMode = mode ?? _inferRouteModeForPlace(item, routes);
    ctx.host.actions?.handleAction(
      context,
      AnswerUiOpenMapAction(
        name: item.name,
        placeId: item.placeId,
        address: item.address,
        lat: item.hasVerifiedCoordinates ? item.point!.lat : null,
        lng: item.hasVerifiedCoordinates ? item.point!.lng : null,
        coordSystem: item.point?.coordSystem ?? AnswerUiCoordSystem.wgs84,
        mode: effectiveMode,
        place: item.asset,
      ),
    );
  }

  void openPlaceDetail(_MapPlaceItem item) {
    ctx.host.actions?.handleAction(
      context,
      AnswerUiOpenPlaceAction(
        name: item.name,
        placeId: item.placeId,
        address: item.address,
        lat: item.hasVerifiedCoordinates ? item.point!.lat : null,
        lng: item.hasVerifiedCoordinates ? item.point!.lng : null,
        coordSystem: item.point?.coordSystem ?? AnswerUiCoordSystem.wgs84,
        place: item.asset,
      ),
    );
  }

  final dayColorMap = _buildDayColorMap(places, routes, theme.chartPalette);
  final geoPlaces =
      places.where((p) => p.hasVerifiedCoordinates).toList(growable: false);
  final hasGeo = geoPlaces.isNotEmpty;

  final listModeKey = '${element.path}:listMode';
  final forceListMode = ctx.session.readLocal<bool>(listModeKey) ?? false;
  final showCanvas = hasGeo && !forceListMode;

  final selectedItem = _resolveSelectedPlace(
    places,
    rawSelected,
    activeDay: activeDay,
  );

  // Deduplicated verified source attribution.
  final sources = <String>{
    for (final p in places)
      if (p.sourceLabel.isNotEmpty) p.sourceLabel,
    for (final r in routes)
      if (r.sourceLabel.isNotEmpty) r.sourceLabel,
  };

  final visibleRoutes = activeDay == null
      ? routes
      : routes
          .where((r) => r.day.isEmpty || _dayMatches(r.day, activeDay))
          .toList(growable: false);

  Widget? hostCanvas;
  if (showCanvas && ctx.host.mapPort != null) {
    hostCanvas = ctx.host.mapPort!.buildMapCanvas(
      context,
      AnswerUiMapCanvasRequest(
        places: [for (final p in geoPlaces) p.toPlaceAsset()],
        routes: [for (final r in routes) r.toRouteAsset()],
        activeDay: activeDay,
        selectedPlaceId: selectedItem.placeId ?? selectedItem.key,
        onSelectPlace: selectPlace,
        onNavigatePlace: (asset) {
          final matched = places.firstWhere(
            (p) => p.placeId == asset.id || p.key == asset.id,
            orElse: () => selectedItem,
          );
          openMapNavigation(matched);
        },
        theme: theme,
        strings: strings,
      ),
    );
  }

  final headerTitle = title ?? strings.mapDefaultTitle;

  return Semantics(
    container: true,
    label: strings.mapSummarySemantic(headerTitle, places.length, routes.length),
    child: UiSurfaceBox(
      surface: 'paper',
      tone: 'default',
      borderRadius: BorderRadius.circular(theme.radiusMd),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: [
          // Top compact header bar
          Padding(
            padding: EdgeInsets.fromLTRB(
              theme.spacingMd,
              theme.spacingSm + 2,
              theme.spacingSm,
              theme.spacingSm,
            ),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.center,
              children: [
                Icon(
                  resolveUiIcon('map-pin'),
                  size: 16,
                  color: theme.accent,
                ),
                SizedBox(width: theme.spacingXs + 2),
                Expanded(
                  child: Wrap(
                    spacing: theme.spacingSm,
                    runSpacing: theme.spacingXs,
                    crossAxisAlignment: WrapCrossAlignment.center,
                    children: [
                      Text(
                        headerTitle,
                        style: theme.uiStyle(
                          14.5,
                          weight: FontWeight.w600,
                          color: theme.textPrimary,
                        ),
                      ),
                      if (activeDay != null)
                        _GeoPill(
                          label: activeDay,
                          color: dayColorMap[activeDay.toLowerCase()] ??
                              theme.accent,
                          theme: theme,
                        ),
                    ],
                  ),
                ),
                if (hasGeo)
                  _MapIconButton(
                    icon: resolveUiIcon(showCanvas ? 'list' : 'map'),
                    tooltip: showCanvas
                        ? strings.mapListViewLabel
                        : strings.mapCanvasViewLabel,
                    theme: theme,
                    onTap: () =>
                        ctx.session.writeLocal(listModeKey, !forceListMode),
                  ),
              ],
            ),
          ),

          // Route pills (if any)
          if (visibleRoutes.isNotEmpty)
            Padding(
              padding: EdgeInsets.fromLTRB(
                theme.spacingMd,
                0,
                theme.spacingMd,
                theme.spacingSm,
              ),
              child: Wrap(
                spacing: theme.spacingXs + 2,
                runSpacing: theme.spacingXs,
                children: [
                  for (var i = 0; i < visibleRoutes.length; i++)
                    _RouteSummaryPill(
                      route: visibleRoutes[i],
                      color: _routeColor(
                        visibleRoutes[i],
                        i,
                        dayColorMap,
                        theme,
                      ),
                      theme: theme,
                    ),
                ],
              ),
            ),

          Divider(height: 1, thickness: 1, color: theme.subtleBorder),

          // Body: Mode A (host port) / Mode B (offline vector canvas) / Mode C (topology list)
          if (showCanvas)
            SizedBox(
              height: canvasHeight,
              child: hostCanvas ??
                  _OfflineVectorMapCanvas(
                    key: ValueKey('vec_map:${element.path}'),
                    places: geoPlaces,
                    routes: routes,
                    activeDay: activeDay,
                    selectedKey: selectedItem.key,
                    dayColorMap: dayColorMap,
                    theme: theme,
                    onSelectPlace: selectPlace,
                  ),
            )
          else
            _TopologyStopList(
              places: places,
              activeDay: activeDay,
              selectedKey: selectedItem.key,
              dayColorMap: dayColorMap,
              showFallbackNotice: !hasGeo,
              theme: theme,
              onSelectPlace: selectPlace,
              onNavigatePlace: openMapNavigation,
            ),

          // Bottom compact selected place summary bar (in canvas mode)
          if (showCanvas) ...[
            Divider(height: 1, thickness: 1, color: theme.subtleBorder),
            _SelectedPlaceFooter(
              place: selectedItem,
              color: _placeColor(selectedItem, dayColorMap, theme),
              theme: theme,
              onNavigate: () => openMapNavigation(selectedItem),
              onOpenPlace: () => openPlaceDetail(selectedItem),
            ),
          ],

          // Optional truncation / verified source footer
          if (truncated || sources.isNotEmpty) ...[
            Divider(height: 1, thickness: 1, color: theme.subtleBorder),
            Padding(
              padding: EdgeInsets.symmetric(
                horizontal: theme.spacingMd,
                vertical: theme.spacingXs + 2,
              ),
              child: Wrap(
                spacing: theme.spacingMd,
                runSpacing: theme.spacingXs,
                children: [
                  if (sources.isNotEmpty)
                    Text(
                      '${strings.placeSourcePrefix}${sources.join(' / ')}',
                      style: theme.uiStyle(11.5, color: theme.textTertiary),
                    ),
                  if (truncated)
                    Text(
                      strings.mapTruncatedNotice,
                      style: theme.uiStyle(11.5, color: theme.textTertiary),
                    ),
                ],
              ),
            ),
          ],
        ],
      ),
    ),
  );
}

// ─────────────────────────────────────────────────────────────────────────────
// Mode B: Offline Vector Map Canvas (Zero Network, Pure CustomPainter)
// ─────────────────────────────────────────────────────────────────────────────

class _ProjectedPoint {
  const _ProjectedPoint(this.x, this.y);
  final double x;
  final double y;
}

class _MercatorProjection {
  _MercatorProjection({
    required this.minX,
    required this.maxX,
    required this.minY,
    required this.maxY,
    required this.centerLat,
  });

  final double minX;
  final double maxX;
  final double minY;
  final double maxY;
  final double centerLat;

  static _ProjectedPoint projectLatLng(double lat, double lng) {
    final clampedLat = lat.clamp(-85.0, 85.0);
    final x = lng * math.pi / 180.0;
    final latRad = clampedLat * math.pi / 180.0;
    final y = -math.log(math.tan(math.pi / 4.0 + latRad / 2.0));
    return _ProjectedPoint(x, y);
  }

  factory _MercatorProjection.fromPoints(List<AnswerUiGeoPoint> points) {
    var minX = double.infinity;
    var maxX = -double.infinity;
    var minY = double.infinity;
    var maxY = -double.infinity;
    var sumLat = 0.0;

    for (final p in points) {
      if (!p.isValid) continue;
      final proj = projectLatLng(p.lat, p.lng);
      if (proj.x < minX) minX = proj.x;
      if (proj.x > maxX) maxX = proj.x;
      if (proj.y < minY) minY = proj.y;
      if (proj.y > maxY) maxY = proj.y;
      sumLat += p.lat;
    }

    if (!minX.isFinite) {
      return _MercatorProjection(
        minX: -0.002,
        maxX: 0.002,
        minY: -0.002,
        maxY: 0.002,
        centerLat: 0,
      );
    }

    const minSpan = 0.0005; // ~55 meters minimum span for single/coincident pins
    if ((maxX - minX) < minSpan) {
      final mid = (minX + maxX) / 2;
      minX = mid - minSpan / 2;
      maxX = mid + minSpan / 2;
    }
    if ((maxY - minY) < minSpan) {
      final mid = (minY + maxY) / 2;
      minY = mid - minSpan / 2;
      maxY = mid + minSpan / 2;
    }

    final centerLat = points.isEmpty ? 0.0 : sumLat / points.length;
    return _MercatorProjection(
      minX: minX,
      maxX: maxX,
      minY: minY,
      maxY: maxY,
      centerLat: centerLat,
    );
  }

  /// Maps a geographic point into canvas coordinates preserving 1:1 aspect ratio.
  Offset toCanvas(AnswerUiGeoPoint point, Size size, EdgeInsets padding) {
    final availW = math.max(1.0, size.width - padding.horizontal);
    final availH = math.max(1.0, size.height - padding.vertical);
    final spanX = math.max(1e-9, maxX - minX);
    final spanY = math.max(1e-9, maxY - minY);
    final scale = math.min(availW / spanX, availH / spanY);

    final usedW = spanX * scale;
    final usedH = spanY * scale;
    final offsetX = padding.left + (availW - usedW) / 2.0;
    final offsetY = padding.top + (availH - usedH) / 2.0;

    final p = projectLatLng(point.lat, point.lng);
    return Offset(
      offsetX + (p.x - minX) * scale,
      offsetY + (p.y - minY) * scale,
    );
  }

  /// Ground meters represented by 1 logical pixel at the current fit scale.
  double metersPerPixel(Size size, EdgeInsets padding) {
    final availW = math.max(1.0, size.width - padding.horizontal);
    final availH = math.max(1.0, size.height - padding.vertical);
    final spanX = math.max(1e-9, maxX - minX);
    final spanY = math.max(1e-9, maxY - minY);
    final scale = math.min(availW / spanX, availH / spanY);
    const earthRadius = 6378137.0;
    final cosLat = math.cos(centerLat.clamp(-85.0, 85.0) * math.pi / 180.0);
    return (earthRadius * cosLat) / math.max(1e-6, scale);
  }
}

class _OfflineVectorMapCanvas extends StatefulWidget {
  const _OfflineVectorMapCanvas({
    super.key,
    required this.places,
    required this.routes,
    required this.activeDay,
    required this.selectedKey,
    required this.dayColorMap,
    required this.theme,
    required this.onSelectPlace,
  });

  final List<_MapPlaceItem> places;
  final List<_MapRouteItem> routes;
  final String? activeDay;
  final String selectedKey;
  final Map<String, Color> dayColorMap;
  final AnswerUiThemeData theme;
  final ValueChanged<String> onSelectPlace;

  @override
  State<_OfflineVectorMapCanvas> createState() =>
      _OfflineVectorMapCanvasState();
}

class _OfflineVectorMapCanvasState extends State<_OfflineVectorMapCanvas> {
  final TransformationController _transform = TransformationController();
  double _currentZoom = 1.0;

  @override
  void initState() {
    super.initState();
    _transform.addListener(_onTransformChanged);
  }

  @override
  void didUpdateWidget(_OfflineVectorMapCanvas oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.activeDay != widget.activeDay) {
      _resetView();
    }
  }

  @override
  void dispose() {
    _transform.removeListener(_onTransformChanged);
    _transform.dispose();
    super.dispose();
  }

  void _onTransformChanged() {
    final nextZoom = _transform.value.getMaxScaleOnAxis().clamp(0.5, 6.0);
    if ((nextZoom - _currentZoom).abs() > 0.05 && mounted) {
      setState(() => _currentZoom = nextZoom);
    }
  }

  void _resetView() {
    _transform.value = Matrix4.identity();
    if (_currentZoom != 1.0 && mounted) {
      setState(() => _currentZoom = 1.0);
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = widget.theme;
    final strings = theme.strings;
    const canvasPadding = EdgeInsets.fromLTRB(34, 40, 34, 42);

    // Focus bounding box on active day when filtered, falling back to all points.
    final focusPoints = <AnswerUiGeoPoint>[];
    for (final p in widget.places) {
      if (!p.hasVerifiedCoordinates) continue;
      if (widget.activeDay == null || _dayMatches(p.day, widget.activeDay!)) {
        focusPoints.add(p.point!);
      }
    }
    for (final r in widget.routes) {
      if (widget.activeDay == null ||
          r.day.isEmpty ||
          _dayMatches(r.day, widget.activeDay!)) {
        focusPoints.addAll(r.points.where((pt) => pt.isValid));
      }
    }
    if (focusPoints.isEmpty) {
      for (final p in widget.places) {
        if (p.hasVerifiedCoordinates) focusPoints.add(p.point!);
      }
      for (final r in widget.routes) {
        focusPoints.addAll(r.points.where((pt) => pt.isValid));
      }
    }

    final projection = _MercatorProjection.fromPoints(focusPoints);

    return LayoutBuilder(
      builder: (context, constraints) {
        final size = Size(
          constraints.maxWidth.isFinite ? constraints.maxWidth : 320,
          constraints.maxHeight.isFinite ? constraints.maxHeight : 240,
        );

        final scaleSpec = _computeScaleBar(
          projection.metersPerPixel(size, canvasPadding) / _currentZoom,
        );

        // Compute exact projected coordinates and gently declutter tightly
        // clustered pins so 44x44 touch targets never overlap each other.
        final geoOffsets = <String, Offset>{
          for (final p in widget.places)
            if (p.hasVerifiedCoordinates)
              p.key: projection.toCanvas(p.point!, size, canvasPadding),
        };
        final pinOffsets = _declutterPinPositions(
          geoOffsets,
          canvasSize: size,
          minSeparation: 46.0,
        );

        // Sort pins so inactive ones paint beneath active ones and selected paints on top.
        final orderedPlaces = List<_MapPlaceItem>.of(widget.places)
          ..sort((a, b) {
            int rank(_MapPlaceItem p) {
              if (p.key == widget.selectedKey) return 2;
              if (widget.activeDay == null ||
                  _dayMatches(p.day, widget.activeDay!)) {
                return 1;
              }
              return 0;
            }

            return rank(a).compareTo(rank(b));
          });

        final showAllLabels = widget.places.length <= 5;

        return ClipRect(
          child: ColoredBox(
            color: theme.surfaceSubtle,
            child: Stack(
              children: [
                // Interactive pannable / zoomable vector layer + pins
                Positioned.fill(
                  child: InteractiveViewer(
                    transformationController: _transform,
                    minScale: 0.9,
                    maxScale: 4.0,
                    boundaryMargin: const EdgeInsets.all(48),
                    child: SizedBox(
                      width: size.width,
                      height: size.height,
                      child: Stack(
                        clipBehavior: Clip.none,
                        children: [
                          Positioned.fill(
                            child: CustomPaint(
                              painter: _OfflineVectorMapPainter(
                                projection: projection,
                                padding: canvasPadding,
                                routes: widget.routes,
                                activeDay: widget.activeDay,
                                dayColorMap: widget.dayColorMap,
                                theme: theme,
                                geoOffsets: geoOffsets,
                                pinOffsets: pinOffsets,
                              ),
                            ),
                          ),
                          for (final place in orderedPlaces)
                            if (place.hasVerifiedCoordinates &&
                                pinOffsets.containsKey(place.key))
                              _buildPinOverlay(
                                context: context,
                                place: place,
                                pos: pinOffsets[place.key]!,
                                canvasSize: size,
                                isSelected: place.key == widget.selectedKey,
                                dimmed: widget.activeDay != null &&
                                    place.day.isNotEmpty &&
                                    !_dayMatches(place.day, widget.activeDay!),
                                showLabel: place.key == widget.selectedKey ||
                                    (showAllLabels &&
                                        (widget.activeDay == null ||
                                            _dayMatches(
                                                place.day, widget.activeDay!))),
                                pinColor: _placeColor(
                                  place,
                                  widget.dayColorMap,
                                  theme,
                                ),
                              ),
                        ],
                      ),
                    ),
                  ),
                ),

                // Top-left subtle compass badge (non-overlapping with controls)
                Positioned(
                  left: theme.spacingSm,
                  top: theme.spacingSm,
                  child: IgnorePointer(
                    child: ExcludeSemantics(
                      child: DecoratedBox(
                        decoration: BoxDecoration(
                          color: theme.paper.withValues(alpha: 0.9),
                          borderRadius: BorderRadius.circular(999),
                          border: Border.all(color: theme.subtleBorder),
                        ),
                        child: Padding(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 8,
                            vertical: 4,
                          ),
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Icon(
                                resolveUiIcon('compass'),
                                size: 12,
                                color: theme.textSecondary,
                              ),
                              const SizedBox(width: 3),
                              Text(
                                'N',
                                style: theme.uiStyle(
                                  10.5,
                                  weight: FontWeight.w600,
                                  color: theme.textSecondary,
                                  tabular: true,
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                    ),
                  ),
                ),

                // Top-right Reset View button (>= 44x44 touch target)
                Positioned(
                  right: theme.spacingXs,
                  top: theme.spacingXs,
                  child: DecoratedBox(
                    decoration: BoxDecoration(
                      color: theme.paper.withValues(alpha: 0.92),
                      borderRadius: BorderRadius.circular(theme.radiusMd),
                      border: Border.all(color: theme.subtleBorder),
                    ),
                    child: _MapIconButton(
                      icon: resolveUiIcon('locate-fixed'),
                      tooltip: strings.mapResetViewLabel,
                      theme: theme,
                      onTap: _resetView,
                    ),
                  ),
                ),

                // Bottom-left dynamic ground scale bar
                Positioned(
                  left: theme.spacingSm,
                  bottom: theme.spacingSm,
                  child: IgnorePointer(
                    child: ExcludeSemantics(
                      child: DecoratedBox(
                        decoration: BoxDecoration(
                          color: theme.paper.withValues(alpha: 0.88),
                          borderRadius: BorderRadius.circular(theme.radiusSm),
                          border: Border.all(color: theme.subtleBorder),
                        ),
                        child: Padding(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 8,
                            vertical: 4,
                          ),
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Container(
                                width: scaleSpec.pixelWidth,
                                height: 3,
                                decoration: BoxDecoration(
                                  color: theme.chartAxis,
                                  borderRadius: BorderRadius.circular(2),
                                ),
                              ),
                              const SizedBox(width: 6),
                              Text(
                                scaleSpec.label,
                                style: theme.uiStyle(
                                  10.5,
                                  weight: FontWeight.w500,
                                  color: theme.textSecondary,
                                  tabular: true,
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
              ],
            ),
          ),
        );
      },
    );
  }

  Widget _buildPinOverlay({
    required BuildContext context,
    required _MapPlaceItem place,
    required Offset pos,
    required Size canvasSize,
    required bool isSelected,
    required bool dimmed,
    required bool showLabel,
    required Color pinColor,
  }) {
    final theme = widget.theme;
    const hitSize = 44.0;
    final circleSize = isSelected ? 30.0 : 26.0;
    final effectiveColor = isSelected ? theme.accent : pinColor;
    final duration = theme.motion(context, theme.motionQuick);
    final placeAbove = pos.dy > canvasSize.height - 54;

    return Positioned(
      left: pos.dx - hitSize / 2,
      top: pos.dy - hitSize / 2,
      child: Opacity(
        opacity: dimmed ? 0.28 : 1.0,
        child: Stack(
          clipBehavior: Clip.none,
          alignment: Alignment.center,
          children: [
            if (showLabel)
              Positioned(
                top: placeAbove ? -22 : hitSize - 4,
                child: IgnorePointer(
                  child: ConstrainedBox(
                    constraints: const BoxConstraints(maxWidth: 116),
                    child: DecoratedBox(
                      decoration: BoxDecoration(
                        color: theme.paper.withValues(alpha: 0.94),
                        borderRadius: BorderRadius.circular(6),
                        border: Border.all(
                          color: isSelected
                              ? effectiveColor
                              : theme.subtleBorder,
                        ),
                      ),
                      child: Padding(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 6,
                          vertical: 2,
                        ),
                        child: Text(
                          place.name,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: theme.uiStyle(
                            11,
                            weight:
                                isSelected ? FontWeight.w600 : FontWeight.w500,
                            color: theme.textPrimary,
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            SizedBox(
              width: hitSize,
              height: hitSize,
              child: UiPressable(
                pressedScale: 0.97,
                borderRadius: BorderRadius.circular(999),
                selected: isSelected,
                semanticLabel: theme.strings.mapPinSemantic(
                  place.tag,
                  place.name,
                  day: place.day,
                  selected: isSelected,
                ),
                onTap: () => widget.onSelectPlace(place.key),
                child: Center(
                  child: AnimatedContainer(
                    duration: duration,
                    curve: Curves.easeOut,
                    width: circleSize,
                    height: circleSize,
                    decoration: BoxDecoration(
                      color: effectiveColor,
                      shape: BoxShape.circle,
                      border: Border.all(
                        color: theme.paper,
                        width: isSelected ? 2.5 : 2.0,
                      ),
                    ),
                    alignment: Alignment.center,
                    child: Text(
                      place.tag,
                      maxLines: 1,
                      style: theme.uiStyle(
                        isSelected ? 12 : 11,
                        weight: FontWeight.w700,
                        color: theme.textInverse,
                        tabular: true,
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _OfflineVectorMapPainter extends CustomPainter {
  const _OfflineVectorMapPainter({
    required this.projection,
    required this.padding,
    required this.routes,
    required this.activeDay,
    required this.dayColorMap,
    required this.theme,
    required this.geoOffsets,
    required this.pinOffsets,
  });

  final _MercatorProjection projection;
  final EdgeInsets padding;
  final List<_MapRouteItem> routes;
  final String? activeDay;
  final Map<String, Color> dayColorMap;
  final AnswerUiThemeData theme;
  final Map<String, Offset> geoOffsets;
  final Map<String, Offset> pinOffsets;

  @override
  void paint(Canvas canvas, Size size) {
    // 1. Subtle coordinate grid lines
    final gridPaint = Paint()
      ..color = theme.chartGrid.withValues(alpha: 0.85)
      ..strokeWidth = 1.0
      ..style = PaintingStyle.stroke;

    const step = 44.0;
    for (double x = step; x < size.width; x += step) {
      canvas.drawLine(Offset(x, 0), Offset(x, size.height), gridPaint);
    }
    for (double y = step; y < size.height; y += step) {
      canvas.drawLine(Offset(0, y), Offset(size.width, y), gridPaint);
    }

    // 2. Routes (inactive days first, active day on top)
    final indexedRoutes = [
      for (var i = 0; i < routes.length; i++) (i, routes[i]),
    ]..sort((a, b) {
        final aActive =
            activeDay == null || a.$2.day.isEmpty || _dayMatches(a.$2.day, activeDay!);
        final bActive =
            activeDay == null || b.$2.day.isEmpty || _dayMatches(b.$2.day, activeDay!);
        if (aActive == bActive) return a.$1.compareTo(b.$1);
        return aActive ? 1 : -1;
      });

    for (final (index, route) in indexedRoutes) {
      if (route.points.length < 2) continue;
      final offsets = [
        for (final pt in route.points)
          if (pt.isValid) projection.toCanvas(pt, size, padding),
      ];
      if (offsets.length < 2) continue;

      final isDimmed = activeDay != null &&
          route.day.isNotEmpty &&
          !_dayMatches(route.day, activeDay!);
      final baseColor = _routeColor(
        route,
        index,
        dayColorMap,
        theme,
      );
      final lineColor = baseColor.withValues(alpha: isDimmed ? 0.28 : 0.9);
      final isDashed = route.mode == AnswerUiNavigationMode.walking ||
          route.mode == AnswerUiNavigationMode.cycling;

      // Soft paper halo underneath active routes for crisp legibility over grid
      if (!isDimmed) {
        final haloPaint = Paint()
          ..color = theme.paper.withValues(alpha: 0.72)
          ..strokeWidth = 5.5
          ..strokeCap = StrokeCap.round
          ..strokeJoin = StrokeJoin.round
          ..style = PaintingStyle.stroke;
        _drawPolyline(canvas, offsets, haloPaint, dashed: false);
      }

      final routePaint = Paint()
        ..color = lineColor
        ..strokeWidth = isDimmed ? 2.0 : 2.8
        ..strokeCap = StrokeCap.round
        ..strokeJoin = StrokeJoin.round
        ..style = PaintingStyle.stroke;
      _drawPolyline(canvas, offsets, routePaint, dashed: isDashed);

      if (!isDimmed) {
        _drawDirectionChevrons(canvas, offsets, lineColor);
      }
    }

    // 3. Subtle leader stems for decluttered pins pointing to exact geo anchor
    final leaderPaint = Paint()
      ..color = theme.chartAxis.withValues(alpha: 0.55)
      ..strokeWidth = 1.4
      ..strokeCap = StrokeCap.round
      ..style = PaintingStyle.stroke;
    final anchorPaint = Paint()
      ..color = theme.accent
      ..style = PaintingStyle.fill;
    final anchorHaloPaint = Paint()
      ..color = theme.paper
      ..style = PaintingStyle.fill;

    for (final entry in geoOffsets.entries) {
      final displaced = pinOffsets[entry.key];
      if (displaced == null) continue;
      if ((displaced - entry.value).distance > 6.0) {
        canvas.drawLine(entry.value, displaced, leaderPaint);
        canvas.drawCircle(entry.value, 4.0, anchorHaloPaint);
        canvas.drawCircle(entry.value, 2.5, anchorPaint);
      }
    }
  }

  void _drawPolyline(
    Canvas canvas,
    List<Offset> points,
    Paint paint, {
    required bool dashed,
  }) {
    if (!dashed) {
      final path = Path()..moveTo(points.first.dx, points.first.dy);
      for (var i = 1; i < points.length; i++) {
        path.lineTo(points[i].dx, points[i].dy);
      }
      canvas.drawPath(path, paint);
      return;
    }

    const dashLength = 7.0;
    const gapLength = 5.0;
    for (var i = 0; i < points.length - 1; i++) {
      final a = points[i];
      final b = points[i + 1];
      final dist = (b - a).distance;
      if (dist < 1) continue;
      final dir = (b - a) / dist;
      var cursor = 0.0;
      while (cursor < dist) {
        final next = math.min(cursor + dashLength, dist);
        canvas.drawLine(a + dir * cursor, a + dir * next, paint);
        cursor += dashLength + gapLength;
      }
    }
  }

  void _drawDirectionChevrons(
    Canvas canvas,
    List<Offset> points,
    Color color,
  ) {
    final arrowPaint = Paint()
      ..color = color
      ..strokeWidth = 2.0
      ..strokeCap = StrokeCap.round
      ..style = PaintingStyle.stroke;

    for (var i = 0; i < points.length - 1; i++) {
      final a = points[i];
      final b = points[i + 1];
      final delta = b - a;
      final dist = delta.distance;
      if (dist < 42) continue;
      final mid = Offset((a.dx + b.dx) / 2, (a.dy + b.dy) / 2);
      final angle = math.atan2(delta.dy, delta.dx);
      const wing = 5.0;
      const spread = 2.55;
      final left = Offset(
        mid.dx + wing * math.cos(angle + spread),
        mid.dy + wing * math.sin(angle + spread),
      );
      final right = Offset(
        mid.dx + wing * math.cos(angle - spread),
        mid.dy + wing * math.sin(angle - spread),
      );
      canvas.drawLine(left, mid, arrowPaint);
      canvas.drawLine(right, mid, arrowPaint);
    }
  }

  @override
  bool shouldRepaint(_OfflineVectorMapPainter oldDelegate) =>
      oldDelegate.activeDay != activeDay ||
      oldDelegate.routes != routes ||
      oldDelegate.theme != theme ||
      oldDelegate.pinOffsets != pinOffsets;
}

/// Deterministic screen-space decluttering so 44x44 pin touch targets never overlap
/// when multiple real-world POIs cluster tightly relative to the overall bbox.
Map<String, Offset> _declutterPinPositions(
  Map<String, Offset> original, {
  required Size canvasSize,
  required double minSeparation,
}) {
  if (original.length <= 1) return original;
  final keys = original.keys.toList(growable: false);
  final positions = [for (final k in keys) original[k]!];

  final minX = math.min(26.0, canvasSize.width / 2);
  final maxX = math.max(minX, canvasSize.width - 26.0);
  final minY = math.min(34.0, canvasSize.height / 2);
  final maxY = math.max(minY, canvasSize.height - 34.0);

  for (var iter = 0; iter < 16; iter++) {
    var moved = false;
    for (var i = 0; i < positions.length; i++) {
      for (var j = i + 1; j < positions.length; j++) {
        final delta = positions[j] - positions[i];
        var dist = delta.distance;
        if (dist >= minSeparation) continue;
        moved = true;
        final Offset dir;
        if (dist < 1e-3) {
          final angle = (i + j) * 0.78539816339; // 45 deg deterministic spread
          dir = Offset(math.cos(angle), math.sin(angle));
          dist = 0;
        } else {
          dir = delta / dist;
        }
        final push = (minSeparation - dist) * 0.52;
        positions[i] = Offset(
          (positions[i].dx - dir.dx * push).clamp(minX, maxX),
          (positions[i].dy - dir.dy * push).clamp(minY, maxY),
        );
        positions[j] = Offset(
          (positions[j].dx + dir.dx * push).clamp(minX, maxX),
          (positions[j].dy + dir.dy * push).clamp(minY, maxY),
        );
      }
    }
    if (!moved) break;
  }

  return <String, Offset>{
    for (var i = 0; i < keys.length; i++) keys[i]: positions[i],
  };
}

({double pixelWidth, String label}) _computeScaleBar(double metersPerPixel) {
  const candidates = <int>[
    50,
    100,
    200,
    500,
    1000,
    2000,
    5000,
    10000,
    20000,
    50000,
    100000,
  ];
  final safeMpp =
      metersPerPixel.isFinite && metersPerPixel > 0 ? metersPerPixel : 10.0;
  var chosenMeters = candidates.first;
  for (final m in candidates) {
    final px = m / safeMpp;
    chosenMeters = m;
    if (px >= 34 && px <= 76) break;
    if (px > 76) break;
  }
  final px = (chosenMeters / safeMpp).clamp(24.0, 76.0);
  final label = chosenMeters >= 1000
      ? '${chosenMeters ~/ 1000} km'
      : '$chosenMeters m';
  return (pixelWidth: px, label: label);
}

// ─────────────────────────────────────────────────────────────────────────────
// Mode C: Ordered Stop Topology / List Fallback
// ─────────────────────────────────────────────────────────────────────────────

class _TopologyStopList extends StatelessWidget {
  const _TopologyStopList({
    required this.places,
    required this.activeDay,
    required this.selectedKey,
    required this.dayColorMap,
    required this.showFallbackNotice,
    required this.theme,
    required this.onSelectPlace,
    required this.onNavigatePlace,
  });

  final List<_MapPlaceItem> places;
  final String? activeDay;
  final String selectedKey;
  final Map<String, Color> dayColorMap;
  final bool showFallbackNotice;
  final AnswerUiThemeData theme;
  final ValueChanged<String> onSelectPlace;
  final void Function(_MapPlaceItem item) onNavigatePlace;

  @override
  Widget build(BuildContext context) {
    final strings = theme.strings;
    final visible = activeDay == null
        ? places
        : places
            .where((p) => p.day.isEmpty || _dayMatches(p.day, activeDay!))
            .toList(growable: false);
    final items = visible.isNotEmpty ? visible : places;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: [
        if (showFallbackNotice)
          Container(
            color: theme.surfaceSubtle,
            padding: EdgeInsets.symmetric(
              horizontal: theme.spacingMd,
              vertical: theme.spacingSm,
            ),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Padding(
                  padding: const EdgeInsets.only(top: 2),
                  child: Icon(
                    resolveUiIcon('route'),
                    size: 15,
                    color: theme.textSecondary,
                  ),
                ),
                SizedBox(width: theme.spacingSm),
                Expanded(
                  child: Text(
                    strings.mapTopologyFallbackNotice,
                    style: theme.uiStyle(12, color: theme.textSecondary),
                  ),
                ),
              ],
            ),
          ),
        for (var i = 0; i < items.length; i++) ...[
          if (i > 0 || showFallbackNotice)
            Divider(height: 1, thickness: 1, color: theme.subtleBorder),
          _TopologyStopRow(
            item: items[i],
            isSelected: items[i].key == selectedKey,
            isFirst: i == 0,
            isLast: i == items.length - 1,
            color: _placeColor(items[i], dayColorMap, theme),
            theme: theme,
            onSelect: () => onSelectPlace(items[i].key),
            onNavigate: () => onNavigatePlace(items[i]),
          ),
        ],
      ],
    );
  }
}

class _TopologyStopRow extends StatelessWidget {
  const _TopologyStopRow({
    required this.item,
    required this.isSelected,
    required this.isFirst,
    required this.isLast,
    required this.color,
    required this.theme,
    required this.onSelect,
    required this.onNavigate,
  });

  final _MapPlaceItem item;
  final bool isSelected;
  final bool isFirst;
  final bool isLast;
  final Color color;
  final AnswerUiThemeData theme;
  final VoidCallback onSelect;
  final VoidCallback onNavigate;

  @override
  Widget build(BuildContext context) {
    final strings = theme.strings;
    final subtitleParts = <String>[
      if (item.address.isNotEmpty) item.address,
      if (item.note.isNotEmpty) item.note,
    ];
    final navLabel = item.hasVerifiedCoordinates
        ? strings.mapNavigateLabel
        : strings.mapSearchInMapsLabel;

    return ColoredBox(
      color: isSelected
          ? theme.toneTintSurface('accent')
          : Colors.transparent,
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.center,
        children: [
          Expanded(
            child: UiPressable(
              pressedScale: 1.0,
              borderRadius: BorderRadius.zero,
              selected: isSelected,
              semanticLabel: strings.mapPinSemantic(
                item.tag,
                item.name,
                day: item.day,
                selected: isSelected,
              ),
              onTap: onSelect,
              child: ConstrainedBox(
                constraints: const BoxConstraints(minHeight: 48),
                child: Padding(
                  padding: EdgeInsets.fromLTRB(
                    theme.spacingMd,
                    theme.spacingSm,
                    theme.spacingSm,
                    theme.spacingSm,
                  ),
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      // Numbered stop node with subtle connector feel
                      Padding(
                        padding: const EdgeInsets.only(top: 1),
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Container(
                              width: 24,
                              height: 24,
                              decoration: BoxDecoration(
                                color: isSelected ? theme.accent : color,
                                shape: BoxShape.circle,
                              ),
                              alignment: Alignment.center,
                              child: Text(
                                item.tag,
                                style: theme.uiStyle(
                                  11.5,
                                  weight: FontWeight.w700,
                                  color: theme.textInverse,
                                  tabular: true,
                                ),
                              ),
                            ),
                            if (!isLast)
                              Container(
                                width: 2,
                                height: 10,
                                margin: const EdgeInsets.only(top: 2),
                                color: theme.subtleBorder,
                              ),
                          ],
                        ),
                      ),
                      SizedBox(width: theme.spacingSm + 2),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Wrap(
                              spacing: theme.spacingXs + 2,
                              runSpacing: 2,
                              crossAxisAlignment: WrapCrossAlignment.center,
                              children: [
                                Text(
                                  item.name,
                                  style: theme.uiStyle(
                                    14,
                                    weight: FontWeight.w600,
                                    color: theme.textPrimary,
                                  ),
                                ),
                                if (item.day.isNotEmpty)
                                  _GeoPill(
                                    label: item.day,
                                    color: color,
                                    theme: theme,
                                  ),
                              ],
                            ),
                            if (subtitleParts.isNotEmpty) ...[
                              const SizedBox(height: 2),
                              Text(
                                subtitleParts.join(' · '),
                                maxLines: 2,
                                overflow: TextOverflow.ellipsis,
                                style: theme.uiStyle(
                                  12.5,
                                  color: theme.textSecondary,
                                ),
                              ),
                            ],
                          ],
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
          Padding(
            padding: EdgeInsets.only(right: theme.spacingXs),
            child: _MapIconButton(
              icon: resolveUiIcon('navigation'),
              tooltip: '$navLabel：${item.name}',
              color: theme.accent,
              theme: theme,
              onTap: onNavigate,
            ),
          ),
        ],
      ),
    );
  }
}

// ─────────────────────────────────────────────────────────────────────────────
// Bottom Compact Selected Place Summary Bar
// ─────────────────────────────────────────────────────────────────────────────

class _SelectedPlaceFooter extends StatelessWidget {
  const _SelectedPlaceFooter({
    required this.place,
    required this.color,
    required this.theme,
    required this.onNavigate,
    required this.onOpenPlace,
  });

  final _MapPlaceItem place;
  final Color color;
  final AnswerUiThemeData theme;
  final VoidCallback onNavigate;
  final VoidCallback onOpenPlace;

  @override
  Widget build(BuildContext context) {
    final strings = theme.strings;
    final details = <String>[
      if (place.category.isNotEmpty) place.category,
      if (place.rating.isNotEmpty) place.rating,
      if (place.address.isNotEmpty) place.address,
      if (place.openHours.isNotEmpty)
        '${strings.mapHoursPrefix}${place.openHours}',
      if (place.note.isNotEmpty) place.note,
    ];
    final navLabel = place.hasVerifiedCoordinates
        ? strings.mapNavigateLabel
        : strings.mapSearchInMapsLabel;

    return Padding(
      padding: EdgeInsets.all(theme.spacingMd),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Container(
                width: 24,
                height: 24,
                margin: const EdgeInsets.only(top: 1),
                decoration: BoxDecoration(
                  color: color,
                  shape: BoxShape.circle,
                ),
                alignment: Alignment.center,
                child: Text(
                  place.tag,
                  style: theme.uiStyle(
                    11.5,
                    weight: FontWeight.w700,
                    color: theme.textInverse,
                    tabular: true,
                  ),
                ),
              ),
              SizedBox(width: theme.spacingSm),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                      place.name,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: theme.uiStyle(
                        14.5,
                        weight: FontWeight.w600,
                        color: theme.textPrimary,
                      ),
                    ),
                    if (details.isNotEmpty) ...[
                      const SizedBox(height: 2),
                      Text(
                        details.join(' · '),
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: theme.uiStyle(12.5, color: theme.textSecondary),
                      ),
                    ],
                  ],
                ),
              ),
            ],
          ),
          SizedBox(height: theme.spacingSm + 2),
          Wrap(
            spacing: theme.spacingSm,
            runSpacing: theme.spacingSm,
            children: [
              _GeoActionButton(
                label: navLabel,
                icon: resolveUiIcon('navigation'),
                primary: true,
                theme: theme,
                onTap: onNavigate,
              ),
              _GeoActionButton(
                label: strings.mapOpenPlaceLabel,
                icon: resolveUiIcon('map-pin'),
                primary: false,
                theme: theme,
                onTap: onOpenPlace,
              ),
            ],
          ),
        ],
      ),
    );
  }
}

// ─────────────────────────────────────────────────────────────────────────────
// 2. PlaceCard
// ─────────────────────────────────────────────────────────────────────────────

Widget _renderPlaceCard(
  BuildContext context,
  UiResolvedElement element,
  AnswerUiRenderContext ctx,
) {
  final theme = ctx.theme;
  final strings = theme.strings;
  final inlineTitle = _asNonEmptyString(element.props['title']) ?? '';
  final placeId = _asNonEmptyString(element.props['place']);
  final inlineAddress = _asNonEmptyString(element.props['address']);
  final inlineCategory = _asNonEmptyString(element.props['category']);
  final photoId = _asNonEmptyString(element.props['photo']);
  final inlineSummary = _asNonEmptyString(element.props['summary']);
  final rawMeta = _parseMetaPairs(element.props['meta']);
  final actions = _asNodeList(element.props['actions']);

  final resolvedPlace =
      placeId != null ? ctx.host.geoResolver?.resolvePlace(placeId) : null;
  final resolvedPhoto = _resolveValidPhoto(ctx, photoId);

  final title = inlineTitle.isNotEmpty
      ? inlineTitle
      : (resolvedPlace?.name ?? '');
  if (title.isEmpty) return const SizedBox.shrink();

  final hasVerifiedCoords =
      resolvedPlace?.verified == true && resolvedPlace!.hasValidCoordinates;

  final address =
      (resolvedPlace?.verified == true && resolvedPlace!.address.isNotEmpty)
          ? resolvedPlace.address
          : inlineAddress;

  final category = inlineCategory ??
      () {
        final parts = <String>[
          if ((resolvedPlace?.category ?? '').isNotEmpty)
            resolvedPlace!.category,
          if ((resolvedPlace?.rating ?? '').isNotEmpty) resolvedPlace!.rating,
        ];
        return parts.isEmpty ? null : parts.join(' · ');
      }();

  final meta = <(String, String)>[
    ...rawMeta.take(_kMaxPlaceMeta),
  ];
  if (meta.isEmpty && resolvedPlace != null) {
    if (resolvedPlace.openHours.isNotEmpty) {
      meta.add((
        strings.mapHoursPrefix.replaceAll(RegExp(r'[:：]\s*$'), ''),
        resolvedPlace.openHours,
      ));
    }
    if (resolvedPlace.phone.isNotEmpty && meta.length < _kMaxPlaceMeta) {
      meta.add(('Tel', resolvedPlace.phone));
    }
  }

  final summary = inlineSummary ??
      ((resolvedPlace?.note ?? '').trim().isNotEmpty
          ? resolvedPlace!.note.trim()
          : null);

  final sourceLabel = resolvedPlace?.sourceLabel.trim() ?? '';

  void emitNavigate() {
    ctx.host.actions?.handleAction(
      context,
      AnswerUiOpenMapAction(
        name: title,
        placeId: resolvedPlace?.id ?? placeId,
        address: address ?? '',
        lat: hasVerifiedCoords ? resolvedPlace.lat : null,
        lng: hasVerifiedCoords ? resolvedPlace.lng : null,
        coordSystem: resolvedPlace?.coordSystem ?? AnswerUiCoordSystem.wgs84,
        place: resolvedPlace,
      ),
    );
  }

  void emitOpenPlace() {
    ctx.host.actions?.handleAction(
      context,
      AnswerUiOpenPlaceAction(
        name: title,
        placeId: resolvedPlace?.id ?? placeId,
        address: address ?? '',
        lat: hasVerifiedCoords ? resolvedPlace.lat : null,
        lng: hasVerifiedCoords ? resolvedPlace.lng : null,
        coordSystem: resolvedPlace?.coordSystem ?? AnswerUiCoordSystem.wgs84,
        place: resolvedPlace,
      ),
    );
  }

  void emitCopyAddress() {
    final text = address ?? title;
    if (text.trim().isEmpty) return;
    ctx.host.actions?.handleAction(context, AnswerUiCopyAction(text));
  }

  return UiSurfaceBox(
    surface: 'paper',
    tone: 'default',
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: [
        if (resolvedPhoto != null) ...[
          AspectRatio(
            aspectRatio: 16 / 9,
            child: _PlacePhotoBanner(
              asset: resolvedPhoto,
              title: title,
              ctx: ctx,
            ),
          ),
          Divider(height: 1, thickness: 1, color: theme.subtleBorder),
        ],
        Padding(
          padding: EdgeInsets.all(theme.spacingLg),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            mainAxisSize: MainAxisSize.min,
            children: [
              Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Container(
                    width: 32,
                    height: 32,
                    decoration: BoxDecoration(
                      color: theme.toneTintSurface('accent'),
                      borderRadius: BorderRadius.circular(theme.radiusSm),
                    ),
                    alignment: Alignment.center,
                    child: Icon(
                      resolveUiIcon('map-pin'),
                      size: 17,
                      color: theme.accent,
                    ),
                  ),
                  SizedBox(width: theme.spacingSm + 2),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Text(
                          title,
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          style: theme.uiStyle(
                            15.5,
                            weight: FontWeight.w600,
                            color: theme.textPrimary,
                          ),
                        ),
                        if (category != null) ...[
                          SizedBox(height: theme.spacingXs),
                          _GeoPill(
                            label: category,
                            color: theme.textSecondary,
                            theme: theme,
                            neutral: true,
                          ),
                        ],
                      ],
                    ),
                  ),
                ],
              ),
              if (address != null) ...[
                SizedBox(height: theme.spacingSm),
                Text(
                  address,
                  style: theme.uiStyle(13, color: theme.textSecondary),
                ),
              ],
              if (summary != null) ...[
                SizedBox(height: theme.spacingSm),
                Text(
                  summary,
                  style: theme.documentStyle(14, color: theme.textPrimary),
                ),
              ],
              if (meta.isNotEmpty) ...[
                SizedBox(height: theme.spacingMd),
                _PlaceMetaList(meta: meta, theme: theme),
              ],
              if (sourceLabel.isNotEmpty) ...[
                SizedBox(height: theme.spacingSm),
                Text(
                  '${strings.placeSourcePrefix}$sourceLabel',
                  style: theme.uiStyle(11.5, color: theme.textTertiary),
                ),
              ],
              SizedBox(height: theme.spacingMd),
              Wrap(
                spacing: theme.spacingSm,
                runSpacing: theme.spacingSm,
                children: actions.isNotEmpty
                    ? [for (final action in actions) ctx.renderNode(action)]
                    : [
                        _GeoActionButton(
                          label: hasVerifiedCoords
                              ? strings.mapNavigateLabel
                              : strings.mapSearchInMapsLabel,
                          icon: resolveUiIcon('navigation'),
                          primary: true,
                          theme: theme,
                          onTap: emitNavigate,
                        ),
                        if (resolvedPlace != null)
                          _GeoActionButton(
                            label: strings.mapOpenPlaceLabel,
                            icon: resolveUiIcon('map-pin'),
                            primary: false,
                            theme: theme,
                            onTap: emitOpenPlace,
                          )
                        else if (address != null)
                          _GeoActionButton(
                            label: strings.mapCopyAddressLabel,
                            icon: resolveUiIcon('copy'),
                            primary: false,
                            theme: theme,
                            onTap: emitCopyAddress,
                          ),
                      ],
              ),
            ],
          ),
        ),
      ],
    ),
  );
}

class _PlaceMetaList extends StatelessWidget {
  const _PlaceMetaList({
    required this.meta,
    required this.theme,
  });

  final List<(String, String)> meta;
  final AnswerUiThemeData theme;

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (context, constraints) {
        final scaled = MediaQuery.textScalerOf(context).scale(13.5);
        final stacked =
            (constraints.hasBoundedWidth && constraints.maxWidth < 250) ||
                scaled > 19;

        return DecoratedBox(
          decoration: BoxDecoration(
            color: theme.surfaceSubtle,
            borderRadius: BorderRadius.circular(theme.radiusMd),
          ),
          child: Padding(
            padding: EdgeInsets.symmetric(
              horizontal: theme.spacingMd,
              vertical: theme.spacingXs,
            ),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                for (var i = 0; i < meta.length; i++) ...[
                  if (i > 0)
                    Divider(height: 1, thickness: 1, color: theme.subtleBorder),
                  Padding(
                    padding: EdgeInsets.symmetric(vertical: theme.spacingXs + 2),
                    child: stacked
                        ? Column(
                            crossAxisAlignment: CrossAxisAlignment.stretch,
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Text(
                                meta[i].$1,
                                style: theme.uiStyle(
                                  12,
                                  color: theme.textSecondary,
                                ),
                              ),
                              const SizedBox(height: 2),
                              Text(
                                meta[i].$2,
                                style: theme.uiStyle(
                                  13,
                                  weight: FontWeight.w500,
                                  color: theme.textPrimary,
                                  tabular: true,
                                ),
                              ),
                            ],
                          )
                        : Row(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Expanded(
                                flex: 2,
                                child: Text(
                                  meta[i].$1,
                                  style: theme.uiStyle(
                                    12.5,
                                    color: theme.textSecondary,
                                  ),
                                ),
                              ),
                              SizedBox(width: theme.spacingSm),
                              Expanded(
                                flex: 3,
                                child: Text(
                                  meta[i].$2,
                                  textAlign: TextAlign.end,
                                  style: theme.uiStyle(
                                    13,
                                    weight: FontWeight.w500,
                                    color: theme.textPrimary,
                                    tabular: true,
                                  ),
                                ),
                              ),
                            ],
                          ),
                  ),
                ],
              ],
            ),
          ),
        );
      },
    );
  }
}

class _PlacePhotoBanner extends StatelessWidget {
  const _PlacePhotoBanner({
    required this.asset,
    required this.title,
    required this.ctx,
  });

  final AnswerUiPhotoAsset asset;
  final String title;
  final AnswerUiRenderContext ctx;

  @override
  Widget build(BuildContext context) {
    final theme = ctx.theme;
    final image = ColoredBox(
      color: theme.surfaceSubtle,
      child: Image.network(
        asset.url,
        fit: BoxFit.cover,
        gaplessPlayback: true,
        webHtmlElementStrategy: WebHtmlElementStrategy.fallback,
        errorBuilder: (context, error, stackTrace) => Center(
          child: Icon(
            resolveUiIcon('photo'),
            size: 22,
            color: theme.textTertiary,
          ),
        ),
      ),
    );

    if (ctx.host.actions == null) {
      return Semantics(image: true, label: title, child: image);
    }

    return UiPressable(
      pressedScale: 1.0,
      borderRadius: BorderRadius.zero,
      semanticLabel: title,
      onTap: () => ctx.host.actions?.handleAction(
        context,
        AnswerUiOpenPhotoAction(asset),
      ),
      child: image,
    );
  }
}

// ─────────────────────────────────────────────────────────────────────────────
// Reusable Geo UI Controls (>= 44x44 touch targets, theme-only colors)
// ─────────────────────────────────────────────────────────────────────────────

class _GeoActionButton extends StatelessWidget {
  const _GeoActionButton({
    required this.label,
    required this.icon,
    required this.primary,
    required this.theme,
    required this.onTap,
  });

  final String label;
  final IconData icon;
  final bool primary;
  final AnswerUiThemeData theme;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final radius = BorderRadius.circular(theme.radiusMd);
    final bg = primary ? theme.textPrimary : theme.paper;
    final fg = primary ? theme.textInverse : theme.textPrimary;
    final border = primary ? null : Border.all(color: theme.border);

    return UiPressable(
      pressedScale: 0.97,
      borderRadius: radius,
      tintColor: fg,
      semanticLabel: label,
      onTap: onTap,
      child: DecoratedBox(
        decoration: BoxDecoration(
          color: bg,
          borderRadius: radius,
          border: border,
        ),
        child: ConstrainedBox(
          constraints: const BoxConstraints(minHeight: 44, minWidth: 44),
          child: Padding(
            padding: EdgeInsets.symmetric(
              horizontal: theme.spacingMd + 2,
              vertical: theme.spacingSm,
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(icon, size: 16, color: fg),
                SizedBox(width: theme.spacingXs + 2),
                Flexible(
                  child: Text(
                    label,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: theme.uiStyle(
                      13.5,
                      weight: FontWeight.w500,
                      color: fg,
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _MapIconButton extends StatelessWidget {
  const _MapIconButton({
    required this.icon,
    required this.tooltip,
    required this.theme,
    required this.onTap,
    this.color,
  });

  final IconData icon;
  final String tooltip;
  final AnswerUiThemeData theme;
  final VoidCallback onTap;
  final Color? color;

  @override
  Widget build(BuildContext context) {
    return Tooltip(
      message: tooltip,
      child: SizedBox(
        width: 44,
        height: 44,
        child: UiPressable(
          pressedScale: 0.97,
          borderRadius: BorderRadius.circular(theme.radiusMd),
          semanticLabel: tooltip,
          onTap: onTap,
          child: Center(
            child: Icon(
              icon,
              size: 18,
              color: color ?? theme.textSecondary,
            ),
          ),
        ),
      ),
    );
  }
}

class _GeoPill extends StatelessWidget {
  const _GeoPill({
    required this.label,
    required this.color,
    required this.theme,
    this.neutral = false,
  });

  final String label;
  final Color color;
  final AnswerUiThemeData theme;
  final bool neutral;

  @override
  Widget build(BuildContext context) {
    final bg = neutral
        ? theme.surfaceSubtle
        : Color.alphaBlend(
            color.withValues(
              alpha: theme.brightness == Brightness.dark ? 0.2 : 0.1,
            ),
            theme.paper,
          );
    return DecoratedBox(
      decoration: BoxDecoration(
        color: bg,
        borderRadius: BorderRadius.circular(999),
      ),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
        child: Text(
          label,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: theme.uiStyle(
            11.5,
            weight: FontWeight.w500,
            color: neutral ? theme.textSecondary : color,
          ),
        ),
      ),
    );
  }
}

class _RouteSummaryPill extends StatelessWidget {
  const _RouteSummaryPill({
    required this.route,
    required this.color,
    required this.theme,
  });

  final _MapRouteItem route;
  final Color color;
  final AnswerUiThemeData theme;

  @override
  Widget build(BuildContext context) {
    final strings = theme.strings;
    final parts = <String>[
      if (route.label.isNotEmpty) route.label,
      if (strings.formatNavMode(route.mode).isNotEmpty)
        strings.formatNavMode(route.mode),
      if (strings.formatDistance(route.distanceMeters).isNotEmpty)
        strings.formatDistance(route.distanceMeters),
      if (strings.formatDuration(route.durationSeconds).isNotEmpty)
        strings.formatDuration(route.durationSeconds),
    ];
    if (parts.isEmpty) return const SizedBox.shrink();

    return DecoratedBox(
      decoration: BoxDecoration(
        color: theme.surfaceSubtle,
        borderRadius: BorderRadius.circular(999),
      ),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Container(
              width: 8,
              height: 8,
              decoration: BoxDecoration(color: color, shape: BoxShape.circle),
            ),
            const SizedBox(width: 5),
            Flexible(
              child: Text(
                parts.join(' · '),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: theme.uiStyle(
                  11.5,
                  weight: FontWeight.w500,
                  color: theme.textSecondary,
                  tabular: true,
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

// ─────────────────────────────────────────────────────────────────────────────
// Parsing & Selection Helpers
// ─────────────────────────────────────────────────────────────────────────────

({List<_MapPlaceItem> items, bool truncated}) _parseMapPlaces(
  Object? raw,
  AnswerUiGeoResolver? resolver,
) {
  if (raw is! List<Object?>) {
    return (items: const <_MapPlaceItem>[], truncated: false);
  }
  final items = <_MapPlaceItem>[];
  var truncated = false;

  for (var i = 0; i < raw.length; i++) {
    if (items.length >= _kMaxMapPlaces) {
      truncated = true;
      break;
    }
    final entry = raw[i];
    if (entry == null) continue;

    AnswerUiPlaceAsset? resolved;
    String? placeId;
    String name = '';
    String tag = '';
    String day = '';
    String address = '';
    String category = '';
    String rating = '';
    String openHours = '';
    String phone = '';
    String note = '';

    if (entry is String) {
      final trimmed = entry.trim();
      if (trimmed.isEmpty) continue;
      resolved = resolver?.resolvePlace(trimmed);
      if (resolved != null) {
        placeId = resolved.id;
        name = resolved.name;
      } else {
        if (trimmed.startsWith('pl_')) placeId = trimmed;
        name = trimmed;
      }
    } else if (entry is Map<Object?, Object?>) {
      placeId = _asNonEmptyString(
        entry['id'] ?? entry['placeId'] ?? entry['place'],
      );
      if (placeId != null) {
        resolved = resolver?.resolvePlace(placeId);
      }
      name = _asNonEmptyString(
            entry['title'] ?? entry['name'] ?? entry['label'],
          ) ??
          resolved?.name ??
          '';
      tag = _asNonEmptyString(entry['tag']) ?? '';
      day = _asNonEmptyString(entry['day']) ?? resolved?.day ?? '';
      // Prefer verified host address when available.
      address = (resolved?.verified == true && resolved!.address.isNotEmpty)
          ? resolved.address
          : (_asNonEmptyString(entry['address']) ?? '');
      category = _asNonEmptyString(entry['category']) ?? resolved?.category ?? '';
      rating = _asNonEmptyString(entry['rating']) ?? resolved?.rating ?? '';
      openHours =
          _asNonEmptyString(entry['openHours']) ?? resolved?.openHours ?? '';
      phone = _asNonEmptyString(entry['phone']) ?? resolved?.phone ?? '';
      note = _asNonEmptyString(entry['note']) ?? resolved?.note ?? '';
    } else {
      continue;
    }

    if (resolved != null) {
      if (address.isEmpty) address = resolved.address;
      if (day.isEmpty) day = resolved.day;
      if (category.isEmpty) category = resolved.category;
      if (rating.isEmpty) rating = resolved.rating;
      if (openHours.isEmpty) openHours = resolved.openHours;
      if (phone.isEmpty) phone = resolved.phone;
      if (note.isEmpty) note = resolved.note;
    }

    if (name.isEmpty) continue;
    final idxTag = tag.isNotEmpty ? tag : '${items.length + 1}';
    final key = placeId ?? 'stop_${items.length}';

    // Anti-hallucination: only verified coordinates from resolver are trusted.
    final verifiedPoint =
        (resolved?.verified == true && resolved!.hasValidCoordinates)
            ? resolved.point
            : null;

    items.add(
      _MapPlaceItem(
        key: key,
        tag: idxTag,
        name: name,
        placeId: resolved?.id ?? placeId,
        address: address,
        category: category,
        rating: rating,
        openHours: openHours,
        phone: phone,
        day: day,
        note: note,
        sourceLabel: resolved?.sourceLabel.trim() ?? '',
        asset: resolved,
        point: verifiedPoint,
      ),
    );
  }

  return (items: items, truncated: truncated);
}

List<_MapRouteItem> _parseMapRoutes(
  Object? raw,
  List<_MapPlaceItem> places,
  AnswerUiGeoResolver? resolver,
) {
  if (raw is! List<Object?>) return const <_MapRouteItem>[];
  final routes = <_MapRouteItem>[];

  final placeByKey = <String, _MapPlaceItem>{
    for (final p in places) ...{
      p.key: p,
      if (p.placeId != null) p.placeId!: p,
      p.name: p,
    },
  };

  for (var i = 0; i < raw.length && routes.length < _kMaxMapRoutes; i++) {
    final entry = raw[i];
    if (entry == null) continue;

    AnswerUiRouteAsset? resolved;
    String id = 'route_$i';
    String label = '';
    String day = '';
    AnswerUiNavigationMode mode = AnswerUiNavigationMode.auto;
    final stopIds = <String>[];

    if (entry is String && entry.trim().isNotEmpty) {
      id = entry.trim();
      resolved = resolver?.resolveRoute(id);
      if (resolved != null) {
        label = resolved.label;
        day = resolved.day;
        mode = resolved.mode;
        stopIds.addAll(resolved.stopIds);
      }
    } else if (entry is Map<Object?, Object?>) {
      final rawId = _asNonEmptyString(entry['id'] ?? entry['routeId']);
      if (rawId != null) {
        id = rawId;
        resolved = resolver?.resolveRoute(rawId);
      }
      label = _asNonEmptyString(entry['label'] ?? entry['title']) ??
          resolved?.label ??
          '';
      day = _asNonEmptyString(entry['day']) ?? resolved?.day ?? '';
      final rawMode = _asNonEmptyString(entry['mode']);
      mode = rawMode != null
          ? AnswerUiNavigationMode.parse(rawMode)
          : (resolved?.mode ?? AnswerUiNavigationMode.auto);
      final rawStops = entry['stops'];
      if (rawStops is List<Object?>) {
        for (final s in rawStops) {
          final stopStr = _asNonEmptyString(s);
          if (stopStr != null) stopIds.add(stopStr);
        }
      } else if (resolved != null) {
        stopIds.addAll(resolved.stopIds);
      }
    } else {
      continue;
    }

    // Prefer verified polyline points from resolver; otherwise connect verified stops.
    var points = <AnswerUiGeoPoint>[
      if (resolved != null)
        for (final pt in resolved.points)
          if (pt.isValid) pt,
    ];
    if (points.length < 2 && stopIds.length >= 2) {
      points = [
        for (final sid in stopIds)
          if (placeByKey[sid]?.hasVerifiedCoordinates == true)
            placeByKey[sid]!.point!,
      ];
    }
    if (points.length < 2 && day.isNotEmpty) {
      // Connect verified places belonging to the same day in order if route gave no polyline.
      final dayPts = [
        for (final p in places)
          if (p.hasVerifiedCoordinates && _dayMatches(p.day, day)) p.point!,
      ];
      if (dayPts.length >= 2) points = dayPts;
    }

    if (label.isEmpty && points.isEmpty && resolved == null) continue;
    routes.add(
      _MapRouteItem(
        id: id,
        label: label,
        day: day,
        mode: mode,
        points: points,
        stopIds: stopIds,
        distanceMeters: resolved?.distanceMeters,
        durationSeconds: resolved?.durationSeconds,
        sourceLabel: resolved?.sourceLabel.trim() ?? '',
      ),
    );
  }

  return routes;
}

String? _normalizeActiveDay(Object? raw) {
  final s = _asNonEmptyString(raw);
  if (s == null) return null;
  final lower = s.toLowerCase();
  if (lower == 'all' || lower == '全部' || lower == '*') return null;
  return s;
}

bool _dayMatches(String a, String b) =>
    a.trim().toLowerCase() == b.trim().toLowerCase();

_MapPlaceItem _resolveSelectedPlace(
  List<_MapPlaceItem> places,
  String? selectedKey, {
  String? activeDay,
}) {
  if (selectedKey != null && selectedKey.isNotEmpty) {
    for (final p in places) {
      if (p.key == selectedKey ||
          p.placeId == selectedKey ||
          p.name == selectedKey) {
        return p;
      }
    }
  }
  if (activeDay != null) {
    for (final p in places) {
      if (_dayMatches(p.day, activeDay)) return p;
    }
  }
  return places.first;
}

AnswerUiNavigationMode _inferRouteModeForPlace(
  _MapPlaceItem place,
  List<_MapRouteItem> routes,
) {
  for (final r in routes) {
    if (r.mode == AnswerUiNavigationMode.auto) continue;
    if (place.placeId != null && r.stopIds.contains(place.placeId)) {
      return r.mode;
    }
    if (place.day.isNotEmpty && _dayMatches(r.day, place.day)) {
      return r.mode;
    }
  }
  return AnswerUiNavigationMode.auto;
}

Map<String, Color> _buildDayColorMap(
  List<_MapPlaceItem> places,
  List<_MapRouteItem> routes,
  List<Color> palette,
) {
  final map = <String, Color>{};
  if (palette.isEmpty) return map;
  var idx = 0;
  void register(String day) {
    final normalized = day.trim().toLowerCase();
    if (normalized.isEmpty || map.containsKey(normalized)) return;
    map[normalized] = palette[idx % palette.length];
    idx++;
  }

  for (final p in places) {
    register(p.day);
  }
  for (final r in routes) {
    register(r.day);
  }
  return map;
}

Color _placeColor(
  _MapPlaceItem place,
  Map<String, Color> dayColorMap,
  AnswerUiThemeData theme,
) {
  final key = place.day.trim().toLowerCase();
  if (key.isNotEmpty && dayColorMap.containsKey(key)) {
    return dayColorMap[key]!;
  }
  return theme.chartPalette.isNotEmpty ? theme.chartPalette.first : theme.accent;
}

Color _routeColor(
  _MapRouteItem route,
  int index,
  Map<String, Color> dayColorMap,
  AnswerUiThemeData theme,
) {
  final key = route.day.trim().toLowerCase();
  if (key.isNotEmpty && dayColorMap.containsKey(key)) {
    return dayColorMap[key]!;
  }
  final palette = theme.chartPalette;
  if (palette.isEmpty) return theme.accent;
  return palette[index % palette.length];
}

AnswerUiPhotoAsset? _resolveValidPhoto(
  AnswerUiRenderContext ctx,
  String? photoId,
) {
  if (photoId == null || photoId.trim().isEmpty) return null;
  final asset = ctx.host.media?.resolvePhoto(photoId.trim());
  if (asset == null || asset.url.trim().isEmpty) return null;
  return asset;
}

String? _asNonEmptyString(Object? value) {
  if (value == null) return null;
  final s = value is String ? value.trim() : value.toString().trim();
  return s.isEmpty ? null : s;
}

List<UiResolvedNode> _asNodeList(Object? value) {
  if (value is! List<Object?>) return const <UiResolvedNode>[];
  return [
    for (final item in value)
      if (item is UiResolvedNode) item,
  ];
}

List<(String, String)> _parseMetaPairs(Object? raw) {
  if (raw is! List<Object?>) return const <(String, String)>[];
  final pairs = <(String, String)>[];
  for (final item in raw) {
    if (item is List<Object?> && item.length >= 2) {
      final k = _asNonEmptyString(item[0]);
      final v = item[1] is num
          ? formatUiNumber(item[1] as num)
          : (_asNonEmptyString(item[1]) ?? '—');
      if (k != null) pairs.add((k, v));
    } else if (item is Map<Object?, Object?>) {
      final k = _asNonEmptyString(
        item['label'] ?? item['key'] ?? item['k'] ?? item['name'],
      );
      final rawV = item['value'] ?? item['v'];
      final v = rawV is num
          ? formatUiNumber(rawV)
          : (_asNonEmptyString(rawV) ?? '—');
      if (k != null) pairs.add((k, v));
    }
  }
  return pairs;
}
