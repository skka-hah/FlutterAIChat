import 'dart:convert';

import 'package:answer_ui/answer_ui_core.dart';

import '../../models/chat/answer_geo.dart';
import '../../models/chat_message.dart';
import '../../models/response/message_content_type.dart';
import '../../models/tool/tool_result.dart';
import '../location/geo_coord_transform.dart';

/// Extracts turn-verified geographic places (`pl_current`, `pl_1`, ...) and
/// routes (`rt_1`, ...) from successful local tool receipts.
///
/// Enforces strict coordinate validation, bounded asset counts, polyline
/// simplification, and fault-tolerant parsing so malformed tool output never
/// throws or injects unverified coordinates into Answer UI renderers.
class GeoReceiptProjector {
  const GeoReceiptProjector();

  static const int maxPlacesPerTurn = 50;
  static const int maxRoutesPerTurn = 10;
  static const int maxRoutePoints = 200;
  static const int _maxParseChars = 1024 * 1024;
  static const int _maxJsonDepth = 5;
  static const int _maxRawPolylinePoints = 4000;
  static const double _nullIslandEpsilon = 1e-6;

  static final RegExp _fencedJsonPattern = RegExp(
    r'```(?:json)?[ \t]*\r?\n([\s\S]*?)```',
    caseSensitive: false,
  );

  /// Returns whether [toolName] can contribute verified geo receipts.
  static bool isGeoReceiptTool(String toolName) =>
      toolName == 'get_current_location' || toolName.startsWith('mcp__');

  /// Instance convenience wrapper around [projectFromReceipts].
  ResolvedAnswerGeo project(Iterable<ChatMessage> receipts) =>
      projectFromReceipts(receipts);

  /// Projects verified places and routes from completed, successful tool
  /// receipts belonging to one turn.
  static ResolvedAnswerGeo projectFromReceipts(
    Iterable<ChatMessage> receipts,
  ) {
    final state = _GeoExtractionState();
    for (final message in receipts) {
      try {
        _processMessage(message, state);
      } catch (_) {
        // Fault-tolerant boundary: never throw on malformed receipts.
      }
    }
    return state.build();
  }

  static void _processMessage(
    ChatMessage message,
    _GeoExtractionState state,
  ) {
    if (!message.isAssistant ||
        message.status != MessageStatus.completed ||
        message.contentType != MessageContentType.toolResult) {
      return;
    }
    final payload = message.payloadJson;
    if (payload == null ||
        payload['status'] != ToolExecutionStatus.success.name) {
      return;
    }
    final toolName = payload['toolName'];
    final data = payload['data'];
    if (toolName is! String || data is! Map) {
      return;
    }
    if (toolName == 'get_current_location') {
      _extractCurrentLocation(data, state);
    } else if (toolName.startsWith('mcp__')) {
      _extractMcpGeo(toolName, data, state);
    }
  }

  static void _extractCurrentLocation(
    Map<dynamic, dynamic> data,
    _GeoExtractionState state,
  ) {
    final lat = _asDouble(data['latitude'] ?? data['lat']);
    final lng = _asDouble(data['longitude'] ?? data['lng'] ?? data['lon']);
    if (!_isAcceptableLatLng(lat, lng)) {
      return;
    }
    final crs =
        _parseCoordSystem(data['coordSystem'] ?? data['crs']) ??
            GeoCoordSystem.wgs84;
    final address = _formatCurrentLocationAddress(data);
    final effectivePrecision =
        _asNonEmptyString(data['effectivePrecision'])?.toLowerCase();
    final category = effectivePrecision == 'coarse' ? '大致位置' : '当前位置';

    state.setCurrentLocation(
      AnswerUiPlaceAsset(
        id: 'pl_current',
        name: '当前位置',
        lat: lat,
        lng: lng,
        coordSystem: _toAnswerUiCoordSystem(crs),
        address: address,
        category: category,
        sourceLabel: '本机定位',
        verified: true,
      ),
    );
  }

  static String _formatCurrentLocationAddress(Map<dynamic, dynamic> data) {
    final direct =
        _asNonEmptyString(data['address'] ?? data['formattedAddress']);
    if (direct != null) {
      return direct;
    }
    final admin = data['adminArea'];
    if (admin is! Map) {
      return '';
    }
    final formatted = _asNonEmptyString(admin['formattedAddress']);
    if (formatted != null) {
      return formatted;
    }
    final parts = <String>[];
    void addPart(Object? value) {
      final s = _asNonEmptyString(value);
      if (s == null) return;
      if (parts.isNotEmpty && parts.last == s) return;
      parts.add(s);
    }

    addPart(admin['province']);
    addPart(admin['city']);
    addPart(admin['district']);
    addPart(admin['street']);
    if (parts.isEmpty) {
      addPart(admin['country']);
    }
    return parts.join();
  }

  static void _extractMcpGeo(
    String toolName,
    Map<dynamic, dynamic> data,
    _GeoExtractionState state,
  ) {
    final mcpServerName = _asNonEmptyString(data['mcpServerName']);
    final mcpServerId = _asNonEmptyString(data['mcpServerId']);
    final mcpServerOrigin = _asNonEmptyString(data['mcpServerOrigin']);
    final remoteToolName = _asNonEmptyString(data['remoteToolName']);

    final providerHint = [
      toolName,
      if (mcpServerId != null) mcpServerId,
      if (mcpServerName != null) mcpServerName,
      if (mcpServerOrigin != null) mcpServerOrigin,
      if (remoteToolName != null) remoteToolName,
    ].join(' ').toLowerCase();

    final explicitReceiptCrs = _parseCoordSystem(
      data['defaultCoordSystem'] ?? data['coordSystem'] ?? data['crs'],
    );
    final defaultCrs =
        explicitReceiptCrs ?? _inferDefaultCoordSystem(providerHint);
    final sourceLabel =
        mcpServerName ?? _inferSourceLabel(providerHint, fallback: toolName);
    final inferredMode = _inferModeFromHint(remoteToolName ?? toolName);

    final ctx = _McpParseContext(
      defaultCrs: defaultCrs,
      sourceLabel: sourceLabel,
      inferredMode: inferredMode,
    );

    final content = data['content'];
    if (content is String) {
      final parsedValues = _extractJsonValuesFromText(content);
      for (final value in parsedValues) {
        if (state.isFull) break;
        _extractJsonNode(value, ctx, state, depth: 0);
      }
    } else if (content is Map || content is List) {
      _extractJsonNode(content, ctx, state, depth: 0);
    }

    // Also allow structured geo fields attached directly on data when present.
    if (!state.isFull && _looksLikeStructuredGeoContainer(data)) {
      _extractJsonNode(data, ctx, state, depth: 0);
    }
  }

  static bool _looksLikeStructuredGeoContainer(Map<dynamic, dynamic> map) {
    const geoKeys = <String>[
      'pois',
      'results',
      'features',
      'places',
      'routes',
      'route',
      'paths',
      'geocodes',
    ];
    for (final key in geoKeys) {
      if (map.containsKey(key)) return true;
    }
    return false;
  }

  static GeoCoordSystem _inferDefaultCoordSystem(String providerHint) {
    if (providerHint.contains('amap') ||
        providerHint.contains('gaode') ||
        providerHint.contains('autonavi') ||
        providerHint.contains('高德')) {
      return GeoCoordSystem.gcj02;
    }
    if (providerHint.contains('baidu') ||
        providerHint.contains('bmap') ||
        providerHint.contains('百度')) {
      return GeoCoordSystem.bd09;
    }
    if (providerHint.contains('tencent') ||
        providerHint.contains('qqmap') ||
        providerHint.contains('腾讯')) {
      return GeoCoordSystem.gcj02;
    }
    return GeoCoordSystem.wgs84;
  }

  static String _inferSourceLabel(
    String providerHint, {
    required String fallback,
  }) {
    if (providerHint.contains('amap') ||
        providerHint.contains('gaode') ||
        providerHint.contains('autonavi') ||
        providerHint.contains('高德')) {
      return '高德地图 MCP';
    }
    if (providerHint.contains('baidu') ||
        providerHint.contains('bmap') ||
        providerHint.contains('百度')) {
      return '百度地图 MCP';
    }
    return fallback;
  }

  static AnswerUiNavigationMode _inferModeFromHint(String hint) {
    final lower = hint.toLowerCase();
    if (lower.contains('walk') || lower.contains('foot')) {
      return AnswerUiNavigationMode.walking;
    }
    if (lower.contains('driv') || lower.contains('car')) {
      return AnswerUiNavigationMode.driving;
    }
    if (lower.contains('bicycl') ||
        lower.contains('cycl') ||
        lower.contains('bike') ||
        lower.contains('ride')) {
      return AnswerUiNavigationMode.cycling;
    }
    if (lower.contains('transit') ||
        lower.contains('bus') ||
        lower.contains('subway')) {
      return AnswerUiNavigationMode.transit;
    }
    return AnswerUiNavigationMode.auto;
  }

  static List<Object?> _extractJsonValuesFromText(String rawText) {
    final trimmed = rawText.trim();
    if (trimmed.isEmpty) return const <Object?>[];
    final bounded = trimmed.length > _maxParseChars
        ? trimmed.substring(0, _maxParseChars)
        : trimmed;

    // 1. Direct JSON document fast path.
    if (bounded.startsWith('{') || bounded.startsWith('[')) {
      final decoded = _tryJsonDecode(bounded);
      if (decoded != null) {
        return <Object?>[decoded];
      }
    }

    final results = <Object?>[];

    // 2. Markdown-fenced ```json ... ``` blocks.
    for (final match in _fencedJsonPattern.allMatches(bounded)) {
      final body = match.group(1)?.trim();
      if (body == null || body.isEmpty) continue;
      final decoded = _tryJsonDecode(body);
      if (decoded != null) {
        results.add(decoded);
      }
      if (results.length >= 16) {
        return results;
      }
    }
    if (results.isNotEmpty) {
      return results;
    }

    // 3. Balanced top-level JSON objects / arrays embedded in text.
    var cursor = 0;
    while (cursor < bounded.length && results.length < 16) {
      final openIndex = _findNextJsonStart(bounded, cursor);
      if (openIndex < 0) break;
      final closeIndex = _findBalancedJsonEnd(bounded, openIndex);
      if (closeIndex < 0) {
        cursor = openIndex + 1;
        continue;
      }
      final slice = bounded.substring(openIndex, closeIndex + 1);
      final decoded = _tryJsonDecode(slice);
      if (decoded != null) {
        results.add(decoded);
        cursor = closeIndex + 1;
      } else {
        cursor = openIndex + 1;
      }
    }
    return results;
  }

  static Object? _tryJsonDecode(String source) {
    try {
      return jsonDecode(source);
    } catch (_) {
      return null;
    }
  }

  static int _findNextJsonStart(String text, int from) {
    for (var i = from; i < text.length; i++) {
      final code = text.codeUnitAt(i);
      if (code == 0x7B /* { */ || code == 0x5B /* [ */) {
        return i;
      }
    }
    return -1;
  }

  static int _findBalancedJsonEnd(String text, int start) {
    final open = text.codeUnitAt(start);
    final close = open == 0x7B ? 0x7D : 0x5D;
    var depth = 0;
    var inString = false;
    var escaped = false;
    for (var i = start; i < text.length; i++) {
      final code = text.codeUnitAt(i);
      if (inString) {
        if (escaped) {
          escaped = false;
        } else if (code == 0x5C /* \ */) {
          escaped = true;
        } else if (code == 0x22 /* " */) {
          inString = false;
        }
        continue;
      }
      if (code == 0x22 /* " */) {
        inString = true;
      } else if (code == open) {
        depth++;
      } else if (code == close) {
        depth--;
        if (depth == 0) {
          return i;
        }
      }
    }
    return -1;
  }

  static void _extractJsonNode(
    Object? node,
    _McpParseContext ctx,
    _GeoExtractionState state, {
    required int depth,
  }) {
    if (node == null || depth > _maxJsonDepth || state.isFull) {
      return;
    }

    if (node is List) {
      for (final item in node) {
        if (state.isFull) break;
        if (item is Map) {
          _extractJsonNode(item, ctx, state, depth: depth + 1);
        }
      }
      return;
    }

    if (node is! Map) {
      return;
    }

    final scopedCrs = _extractExplicitCoordSystem(node) ?? ctx.defaultCrs;
    final scopedCtx = scopedCrs == ctx.defaultCrs
        ? ctx
        : ctx.withDefaultCrs(scopedCrs);

    // 1. GeoJSON FeatureCollection / Feature.
    final geoJsonType = _asNonEmptyString(node['type'])?.toLowerCase();
    if (geoJsonType == 'featurecollection') {
      final features = node['features'];
      if (features is List) {
        for (final feature in features) {
          if (state.isFull) break;
          if (feature is Map) {
            _extractGeoJsonFeature(feature, scopedCtx, state);
          }
        }
      }
      return;
    }
    if (geoJsonType == 'feature') {
      _extractGeoJsonFeature(node, scopedCtx, state);
      return;
    }

    var handledCollection = false;

    // 2. Amap / Baidu / Generic place arrays.
    for (final key in const ['pois', 'places', 'results', 'geocodes']) {
      final list = node[key];
      if (list is List) {
        handledCollection = true;
        for (final item in list) {
          if (state.placesFull) break;
          if (item is Map) {
            _extractPlaceMap(item, scopedCtx, state);
          }
        }
      }
    }

    // Single POI wrapper (`poi`).
    final singlePoi = node['poi'];
    if (singlePoi is Map) {
      handledCollection = true;
      _extractPlaceMap(singlePoi, scopedCtx, state);
    }

    // 3. Amap `route` container (`route.paths[]` / `route.transits[]`).
    final routeObj = node['route'];
    if (routeObj is Map) {
      handledCollection = true;
      _extractRouteContainer(routeObj, scopedCtx, state);
    }

    // Direct `paths[]` or `routes[]` or `transits[]`.
    final paths = node['paths'];
    if (paths is List) {
      handledCollection = true;
      for (final path in paths) {
        if (state.routesFull) break;
        if (path is Map) {
          _extractRouteMap(path, scopedCtx, state);
        }
      }
    }
    final routes = node['routes'];
    if (routes is List) {
      handledCollection = true;
      for (final route in routes) {
        if (state.routesFull) break;
        if (route is Map) {
          _extractRouteMap(route, scopedCtx, state);
        }
      }
    }
    final transits = node['transits'];
    if (transits is List) {
      handledCollection = true;
      for (final transit in transits) {
        if (state.routesFull) break;
        if (transit is Map) {
          _extractTransitMap(transit, scopedCtx, state);
        }
      }
    }

    // 4. Common response envelopes (`data`, `result`, `response`, `payload`).
    for (final key in const ['data', 'result', 'response', 'payload']) {
      final nested = node[key];
      if (nested is Map || nested is List) {
        handledCollection = true;
        _extractJsonNode(nested, scopedCtx, state, depth: depth + 1);
      }
    }

    // 5. Direct single place or single route object fallback.
    if (!handledCollection) {
      if (_looksLikeRouteMap(node)) {
        _extractRouteMap(node, scopedCtx, state);
      } else {
        _extractPlaceMap(node, scopedCtx, state);
      }
    }
  }

  static void _extractGeoJsonFeature(
    Map<dynamic, dynamic> feature,
    _McpParseContext ctx,
    _GeoExtractionState state,
  ) {
    final geometry = feature['geometry'];
    if (geometry is! Map) return;
    final properties = feature['properties'] is Map
        ? feature['properties'] as Map<dynamic, dynamic>
        : const <dynamic, dynamic>{};
    final crs = _extractExplicitCoordSystem(feature) ??
        _extractExplicitCoordSystem(geometry) ??
        _extractExplicitCoordSystem(properties) ??
        ctx.defaultCrs;
    final geomType = _asNonEmptyString(geometry['type'])?.toLowerCase();
    final coordinates = geometry['coordinates'];
    final upstreamId = _asNonEmptyString(
      feature['id'] ??
          properties['id'] ??
          properties['poiId'] ??
          properties['uid'] ??
          properties['placeId'],
    );

    if (geomType == 'point' && coordinates is List && coordinates.length >= 2) {
      final lng = _asDouble(coordinates[0]);
      final lat = _asDouble(coordinates[1]);
      if (!_isAcceptableLatLng(lat, lng)) return;
      final name = _asNonEmptyString(
        properties['name'] ??
            properties['title'] ??
            properties['label'] ??
            properties['address'],
      );
      if (name == null) return;
      state.addPlace(
        name: name,
        lat: lat!,
        lng: lng!,
        coordSystem: crs,
        address: _asNonEmptyString(properties['address']) ?? '',
        category: _extractCategory(properties),
        rating: _extractRating(properties),
        openHours: _extractOpenHours(properties),
        phone: _extractPhone(properties),
        day: _asNonEmptyString(properties['day']) ?? '',
        note: _asNonEmptyString(properties['note'] ?? properties['summary']) ??
            '',
        sourceLabel: ctx.sourceLabel,
        upstreamId: upstreamId,
      );
    } else if (geomType == 'linestring' && coordinates is List) {
      final points = _parseCoordinateList(coordinates, crs);
      if (points.length < 2) return;
      final mode = _parseRouteMode(
        properties['mode'] ?? properties['travelMode'],
        fallback: ctx.inferredMode,
      );
      state.addRoute(
        label: _asNonEmptyString(
              properties['label'] ??
                  properties['name'] ??
                  properties['title'],
            ) ??
            _defaultRouteLabel(mode),
        day: _asNonEmptyString(properties['day']) ?? '',
        mode: mode,
        distanceMeters: _asInt(
          properties['distanceMeters'] ??
              properties['distance_meters'] ??
              properties['distance'],
        ),
        durationSeconds: _asInt(
          properties['durationSeconds'] ??
              properties['duration_seconds'] ??
              properties['duration'],
        ),
        rawPoints: points,
        stopIds: _parseStopIds(properties['stopIds'] ?? properties['stops']),
        sourceLabel: ctx.sourceLabel,
        upstreamId: upstreamId,
      );
    } else if (geomType == 'multilinestring' && coordinates is List) {
      final points = <GeoCoordinate>[];
      for (final segment in coordinates) {
        if (segment is List) {
          points.addAll(_parseCoordinateList(segment, crs));
          if (points.length >= _maxRawPolylinePoints) break;
        }
      }
      if (points.length < 2) return;
      final mode = _parseRouteMode(
        properties['mode'] ?? properties['travelMode'],
        fallback: ctx.inferredMode,
      );
      state.addRoute(
        label: _asNonEmptyString(
              properties['label'] ??
                  properties['name'] ??
                  properties['title'],
            ) ??
            _defaultRouteLabel(mode),
        day: _asNonEmptyString(properties['day']) ?? '',
        mode: mode,
        distanceMeters: _asInt(
          properties['distanceMeters'] ??
              properties['distance_meters'] ??
              properties['distance'],
        ),
        durationSeconds: _asInt(
          properties['durationSeconds'] ??
              properties['duration_seconds'] ??
              properties['duration'],
        ),
        rawPoints: points,
        stopIds: _parseStopIds(properties['stopIds'] ?? properties['stops']),
        sourceLabel: ctx.sourceLabel,
        upstreamId: upstreamId,
      );
    }
  }

  static void _extractPlaceMap(
    Map<dynamic, dynamic> map,
    _McpParseContext ctx,
    _GeoExtractionState state,
  ) {
    if (state.placesFull) return;
    final crs = _extractExplicitCoordSystem(map) ?? ctx.defaultCrs;
    final parsed = _extractLatLngFromPlaceMap(map);
    if (parsed == null) return;
    final (lat, lng) = parsed;
    if (!_isAcceptableLatLng(lat, lng)) return;

    final address = _extractAddress(map);
    final name = _asNonEmptyString(
          map['name'] ?? map['title'] ?? map['label'] ?? map['formatted_address'],
        ) ??
        (address.isNotEmpty ? address : null);
    if (name == null) return;

    final upstreamId = _asNonEmptyString(
      map['poiId'] ??
          map['poi_id'] ??
          map['uid'] ??
          map['id'] ??
          map['placeId'] ??
          map['place_id'],
    );

    state.addPlace(
      name: name,
      lat: lat,
      lng: lng,
      coordSystem: crs,
      address: address,
      category: _extractCategory(map),
      rating: _extractRating(map),
      openHours: _extractOpenHours(map),
      phone: _extractPhone(map),
      day: _asNonEmptyString(map['day']) ?? '',
      note: _asNonEmptyString(map['note'] ?? map['summary']) ?? '',
      sourceLabel: ctx.sourceLabel,
      upstreamId: upstreamId,
    );
  }

  static void _extractRouteContainer(
    Map<dynamic, dynamic> routeContainer,
    _McpParseContext ctx,
    _GeoExtractionState state,
  ) {
    final crs = _extractExplicitCoordSystem(routeContainer) ?? ctx.defaultCrs;
    final scopedCtx =
        crs == ctx.defaultCrs ? ctx : ctx.withDefaultCrs(crs);
    final origin = _parseSingleCoord(routeContainer['origin'], crs);
    final destination = _parseSingleCoord(routeContainer['destination'], crs);

    final paths = routeContainer['paths'];
    if (paths is List) {
      for (final path in paths) {
        if (state.routesFull) break;
        if (path is Map) {
          _extractRouteMap(
            path,
            scopedCtx,
            state,
            fallbackOrigin: origin,
            fallbackDestination: destination,
          );
        }
      }
    }

    final routes = routeContainer['routes'];
    if (routes is List) {
      for (final route in routes) {
        if (state.routesFull) break;
        if (route is Map) {
          _extractRouteMap(
            route,
            scopedCtx,
            state,
            fallbackOrigin: origin,
            fallbackDestination: destination,
          );
        }
      }
    }

    final transits = routeContainer['transits'];
    if (transits is List) {
      for (final transit in transits) {
        if (state.routesFull) break;
        if (transit is Map) {
          _extractTransitMap(
            transit,
            scopedCtx,
            state,
            fallbackOrigin: origin,
            fallbackDestination: destination,
          );
        }
      }
    }
  }

  static bool _looksLikeRouteMap(Map<dynamic, dynamic> map) {
    return map['steps'] is List ||
        map['polyline'] != null ||
        map['points'] is List ||
        map['segments'] is List;
  }

  static void _extractRouteMap(
    Map<dynamic, dynamic> map,
    _McpParseContext ctx,
    _GeoExtractionState state, {
    GeoCoordinate? fallbackOrigin,
    GeoCoordinate? fallbackDestination,
  }) {
    if (state.routesFull) return;
    final crs = _extractExplicitCoordSystem(map) ?? ctx.defaultCrs;
    final points = <GeoCoordinate>[];

    // 1. Direct polyline / path / points / coordinates on the route object.
    _appendPointsFromDynamic(
      map['polyline'] ?? map['path'] ?? map['points'] ?? map['coordinates'],
      crs,
      points,
    );

    // 2. Step-level polylines (Amap `steps[].polyline`, Baidu `steps[].path`).
    final steps = map['steps'];
    if (points.length < 2 && steps is List) {
      for (final step in steps) {
        if (points.length >= _maxRawPolylinePoints) break;
        if (step is! Map) continue;
        final beforeCount = points.length;
        _appendPointsFromDynamic(
          step['polyline'] ?? step['path'] ?? step['points'],
          crs,
          points,
        );
        if (points.length == beforeCount) {
          final start =
              _parseSingleCoord(step['start_location'] ?? step['start'], crs);
          final end =
              _parseSingleCoord(step['end_location'] ?? step['end'], crs);
          if (start != null) points.add(start);
          if (end != null) points.add(end);
        }
      }
    }

    // 3. Fallback to origin -> destination when steps omit geometry.
    if (points.length < 2) {
      final origin = _parseSingleCoord(map['origin'], crs) ?? fallbackOrigin;
      final destination =
          _parseSingleCoord(map['destination'], crs) ?? fallbackDestination;
      if (origin != null && destination != null) {
        points
          ..clear()
          ..add(origin)
          ..add(destination);
      }
    }

    final stopIds = _parseStopIds(map['stopIds'] ?? map['stops']);
    if (points.length < 2 && stopIds.length < 2) {
      return;
    }

    final mode = _parseRouteMode(
      map['mode'] ?? map['travelMode'] ?? map['type'],
      fallback: ctx.inferredMode,
    );
    final label = _asNonEmptyString(
          map['label'] ?? map['title'] ?? map['name'] ?? map['strategy'],
        ) ??
        _defaultRouteLabel(mode);
    final upstreamId =
        _asNonEmptyString(map['routeId'] ?? map['route_id'] ?? map['id']);

    state.addRoute(
      label: label,
      day: _asNonEmptyString(map['day']) ?? '',
      mode: mode,
      distanceMeters: _asInt(
        map['distanceMeters'] ?? map['distance_meters'] ?? map['distance'],
      ),
      durationSeconds: _asInt(
        map['durationSeconds'] ?? map['duration_seconds'] ?? map['duration'],
      ),
      rawPoints: points,
      stopIds: stopIds,
      sourceLabel: ctx.sourceLabel,
      upstreamId: upstreamId,
    );
  }

  static void _extractTransitMap(
    Map<dynamic, dynamic> transit,
    _McpParseContext ctx,
    _GeoExtractionState state, {
    GeoCoordinate? fallbackOrigin,
    GeoCoordinate? fallbackDestination,
  }) {
    if (state.routesFull) return;
    final crs = _extractExplicitCoordSystem(transit) ?? ctx.defaultCrs;
    final points = <GeoCoordinate>[];
    final segments = transit['segments'];
    if (segments is List) {
      for (final seg in segments) {
        if (points.length >= _maxRawPolylinePoints) break;
        if (seg is! Map) continue;
        final walking = seg['walking'];
        if (walking is Map && walking['steps'] is List) {
          for (final step in walking['steps'] as List) {
            if (points.length >= _maxRawPolylinePoints) break;
            if (step is Map) {
              _appendPointsFromDynamic(
                step['polyline'] ?? step['path'],
                crs,
                points,
              );
            }
          }
        }
        final bus = seg['bus'];
        if (bus is Map && bus['buslines'] is List) {
          for (final line in bus['buslines'] as List) {
            if (points.length >= _maxRawPolylinePoints) break;
            if (line is Map) {
              _appendPointsFromDynamic(
                line['polyline'] ?? line['path'],
                crs,
                points,
              );
            }
          }
        }
      }
    }
    if (points.length < 2 &&
        fallbackOrigin != null &&
        fallbackDestination != null) {
      points
        ..clear()
        ..add(fallbackOrigin)
        ..add(fallbackDestination);
    }
    if (points.length < 2) return;

    state.addRoute(
      label: _asNonEmptyString(transit['label'] ?? transit['title']) ?? '公交路线',
      day: _asNonEmptyString(transit['day']) ?? '',
      mode: AnswerUiNavigationMode.transit,
      distanceMeters: _asInt(
        transit['distanceMeters'] ?? transit['distance'],
      ),
      durationSeconds: _asInt(
        transit['durationSeconds'] ?? transit['duration'],
      ),
      rawPoints: points,
      stopIds: _parseStopIds(transit['stopIds'] ?? transit['stops']),
      sourceLabel: ctx.sourceLabel,
      upstreamId: _asNonEmptyString(transit['routeId'] ?? transit['id']),
    );
  }

  static (double, double)? _extractLatLngFromPlaceMap(
    Map<dynamic, dynamic> map,
  ) {
    // 1. Direct lat/lng fields.
    final directLat = _asDouble(map['lat'] ?? map['latitude']);
    final directLng = _asDouble(map['lng'] ?? map['lon'] ?? map['longitude']);
    if (directLat != null && directLng != null) {
      return (directLat, directLng);
    }

    // 2. `location` or `point` field (Amap `"lng,lat"` or Baidu `{lat, lng}`).
    final location = map['location'] ?? map['point'] ?? map['coordinate'];
    final fromLocation = _parseSingleLatLng(location);
    if (fromLocation != null) {
      return fromLocation;
    }

    // 3. `coordinates` array (`[lng, lat]`).
    final coords = map['coordinates'];
    if (coords is List && coords.length >= 2) {
      final lng = _asDouble(coords[0]);
      final lat = _asDouble(coords[1]);
      if (lat != null && lng != null) {
        return (lat, lng);
      }
    }
    return null;
  }

  static (double, double)? _parseSingleLatLng(Object? raw) {
    if (raw is String) {
      final parts = raw.trim().split(',');
      if (parts.length == 2) {
        // Standard Amap/GeoJSON string order is "lng,lat".
        final lng = _asDouble(parts[0]);
        final lat = _asDouble(parts[1]);
        if (lat != null && lng != null) {
          return (lat, lng);
        }
      }
      return null;
    }
    if (raw is Map) {
      final lat = _asDouble(raw['lat'] ?? raw['latitude']);
      final lng = _asDouble(raw['lng'] ?? raw['lon'] ?? raw['longitude']);
      if (lat != null && lng != null) {
        return (lat, lng);
      }
      return null;
    }
    if (raw is List && raw.length >= 2) {
      final lng = _asDouble(raw[0]);
      final lat = _asDouble(raw[1]);
      if (lat != null && lng != null) {
        return (lat, lng);
      }
    }
    return null;
  }

  static GeoCoordinate? _parseSingleCoord(Object? raw, GeoCoordSystem crs) {
    final pair = _parseSingleLatLng(raw);
    if (pair == null) return null;
    final (lat, lng) = pair;
    if (!_isAcceptableLatLng(lat, lng)) return null;
    return GeoCoordinate(latitude: lat, longitude: lng, coordSystem: crs);
  }

  static void _appendPointsFromDynamic(
    Object? raw,
    GeoCoordSystem crs,
    List<GeoCoordinate> out,
  ) {
    if (raw == null || out.length >= _maxRawPolylinePoints) return;
    if (raw is String) {
      final segments = raw.split(';');
      for (final seg in segments) {
        if (out.length >= _maxRawPolylinePoints) break;
        final trimmed = seg.trim();
        if (trimmed.isEmpty) continue;
        final pair = _parseSingleLatLng(trimmed);
        if (pair == null) continue;
        final (lat, lng) = pair;
        if (!_isAcceptableLatLng(lat, lng)) continue;
        out.add(GeoCoordinate(latitude: lat, longitude: lng, coordSystem: crs));
      }
      return;
    }
    if (raw is List) {
      for (final item in raw) {
        if (out.length >= _maxRawPolylinePoints) break;
        final coord = _parseSingleCoord(item, crs);
        if (coord != null) {
          out.add(coord);
        }
      }
    }
  }

  static List<GeoCoordinate> _parseCoordinateList(
    List<dynamic> list,
    GeoCoordSystem crs,
  ) {
    final points = <GeoCoordinate>[];
    for (final entry in list) {
      if (points.length >= _maxRawPolylinePoints) break;
      final coord = _parseSingleCoord(entry, crs);
      if (coord != null) {
        points.add(coord);
      }
    }
    return points;
  }

  static GeoCoordSystem? _extractExplicitCoordSystem(
    Map<dynamic, dynamic> map,
  ) {
    for (final key in const [
      'coordSystem',
      'coord_system',
      'coordinate_system',
      'coordType',
      'coord_type',
      'ret_coordtype',
      'datum',
      'crs',
    ]) {
      final value = map[key];
      final parsed = _parseCoordSystem(value);
      if (parsed != null) return parsed;
    }
    return null;
  }

  static GeoCoordSystem? _parseCoordSystem(Object? raw) {
    if (raw is String) {
      final direct = GeoCoordSystem.tryParse(raw);
      if (direct != null) return direct;
      final lower = raw.trim().toLowerCase();
      if (lower.contains('crs84') ||
          lower.contains('4326') ||
          lower.contains('wgs84') ||
          lower.contains('wgs-84')) {
        return GeoCoordSystem.wgs84;
      }
      if (lower.contains('gcj02') || lower.contains('gcj-02')) {
        return GeoCoordSystem.gcj02;
      }
      if (lower.contains('bd09') || lower.contains('bd-09')) {
        return GeoCoordSystem.bd09;
      }
      return null;
    }
    if (raw is Map) {
      final props = raw['properties'];
      if (props is Map) {
        return _parseCoordSystem(props['name'] ?? props['code']);
      }
      return _parseCoordSystem(raw['name'] ?? raw['code']);
    }
    return null;
  }

  static String _extractAddress(Map<dynamic, dynamic> map) {
    final direct = _asNonEmptyString(
      map['address'] ?? map['formatted_address'] ?? map['formattedAddress'],
    );
    if (direct != null) {
      return direct;
    }
    final parts = <String>[];
    void addPart(Object? value) {
      final s = _asNonEmptyString(value);
      if (s == null) return;
      if (parts.isNotEmpty && parts.last == s) return;
      parts.add(s);
    }

    addPart(map['pname'] ?? map['province']);
    addPart(map['cityname'] ?? map['city']);
    addPart(map['adname'] ?? map['district'] ?? map['area']);
    return parts.join();
  }

  static String _extractCategory(Map<dynamic, dynamic> map) {
    final detail = map['detail_info'] is Map ? map['detail_info'] as Map : null;
    final raw = _asNonEmptyString(
      map['category'] ??
          map['type'] ??
          detail?['tag'] ??
          detail?['classified_poi_tag'],
    );
    if (raw == null) return '';
    // Keep the most readable leading tag when Amap/Baidu returns "A;B;C".
    final segments = raw
        .split(';')
        .map((s) => s.trim())
        .where((s) => s.isNotEmpty)
        .toList(growable: false);
    return segments.isEmpty ? '' : segments.first;
  }

  static String _extractRating(Map<dynamic, dynamic> map) {
    final business = map['business'] is Map ? map['business'] as Map : null;
    final bizExt = map['biz_ext'] is Map ? map['biz_ext'] as Map : null;
    final detail = map['detail_info'] is Map ? map['detail_info'] as Map : null;
    final raw = map['rating'] ??
        business?['rating'] ??
        bizExt?['rating'] ??
        detail?['overall_rating'];
    return _asNonEmptyString(raw) ?? '';
  }

  static String _extractOpenHours(Map<dynamic, dynamic> map) {
    final business = map['business'] is Map ? map['business'] as Map : null;
    final bizExt = map['biz_ext'] is Map ? map['biz_ext'] as Map : null;
    final detail = map['detail_info'] is Map ? map['detail_info'] as Map : null;
    final raw = map['openHours'] ??
        map['open_hours'] ??
        map['open_time'] ??
        business?['opentime_today'] ??
        business?['opentime_week'] ??
        bizExt?['open_time'] ??
        detail?['shop_hours'];
    return _asNonEmptyString(raw) ?? '';
  }

  static String _extractPhone(Map<dynamic, dynamic> map) {
    final business = map['business'] is Map ? map['business'] as Map : null;
    final raw = map['phone'] ??
        map['telephone'] ??
        map['tel'] ??
        business?['tel'];
    return _asNonEmptyString(raw) ?? '';
  }

  static List<String> _parseStopIds(Object? raw) {
    if (raw is! List) return const <String>[];
    final ids = <String>[];
    for (final item in raw) {
      final s = _asNonEmptyString(item);
      if (s != null) ids.add(s);
    }
    return ids;
  }

  static AnswerUiNavigationMode _parseRouteMode(
    Object? raw, {
    required AnswerUiNavigationMode fallback,
  }) {
    final s = _asNonEmptyString(raw);
    if (s == null) return fallback;
    final parsed = AnswerUiNavigationMode.parse(s);
    return parsed == AnswerUiNavigationMode.auto ? fallback : parsed;
  }

  static String _defaultRouteLabel(AnswerUiNavigationMode mode) =>
      switch (mode) {
        AnswerUiNavigationMode.walking => '步行路线',
        AnswerUiNavigationMode.driving => '驾车路线',
        AnswerUiNavigationMode.transit => '公交路线',
        AnswerUiNavigationMode.cycling => '骑行路线',
        AnswerUiNavigationMode.auto => '规划路线',
      };

  static bool _isAcceptableLatLng(double? lat, double? lng) {
    if (lat == null || lng == null) return false;
    if (!GeoCoordTransform.isValidLatLng(lat, lng)) return false;
    // Reject (0, 0) Null Island placeholder coordinates.
    if (lat.abs() < _nullIslandEpsilon && lng.abs() < _nullIslandEpsilon) {
      return false;
    }
    return true;
  }

  static double? _asDouble(Object? raw) {
    if (raw is num) {
      final v = raw.toDouble();
      return v.isFinite ? v : null;
    }
    if (raw is String) {
      final trimmed = raw.trim();
      if (trimmed.isEmpty) return null;
      final v = double.tryParse(trimmed);
      return v != null && v.isFinite ? v : null;
    }
    return null;
  }

  static int? _asInt(Object? raw) {
    if (raw is int) return raw >= 0 ? raw : null;
    if (raw is num && raw.isFinite) {
      final rounded = raw.round();
      return rounded >= 0 ? rounded : null;
    }
    if (raw is String) {
      final trimmed = raw.trim();
      if (trimmed.isEmpty) return null;
      final direct = int.tryParse(trimmed);
      if (direct != null) return direct >= 0 ? direct : null;
      final dbl = double.tryParse(trimmed);
      if (dbl != null && dbl.isFinite) {
        final rounded = dbl.round();
        return rounded >= 0 ? rounded : null;
      }
    }
    return null;
  }

  static String? _asNonEmptyString(Object? raw) {
    if (raw == null) return null;
    if (raw is List || raw is Map) return null;
    final trimmed = raw.toString().trim();
    return trimmed.isEmpty ? null : trimmed;
  }

  static AnswerUiCoordSystem _toAnswerUiCoordSystem(GeoCoordSystem crs) =>
      switch (crs) {
        GeoCoordSystem.wgs84 => AnswerUiCoordSystem.wgs84,
        GeoCoordSystem.gcj02 => AnswerUiCoordSystem.gcj02,
        GeoCoordSystem.bd09 => AnswerUiCoordSystem.bd09,
      };
}

final class _McpParseContext {
  const _McpParseContext({
    required this.defaultCrs,
    required this.sourceLabel,
    required this.inferredMode,
  });

  final GeoCoordSystem defaultCrs;
  final String sourceLabel;
  final AnswerUiNavigationMode inferredMode;

  _McpParseContext withDefaultCrs(GeoCoordSystem crs) => _McpParseContext(
        defaultCrs: crs,
        sourceLabel: sourceLabel,
        inferredMode: inferredMode,
      );
}

final class _GeoExtractionState {
  final Map<String, AnswerUiPlaceAsset> _placesById =
      <String, AnswerUiPlaceAsset>{};
  final Map<String, AnswerUiRouteAsset> _routesById =
      <String, AnswerUiRouteAsset>{};
  final Set<String> _canonicalPlaceIds = <String>{};
  final Set<String> _ambiguousPlaceAliases = <String>{};
  final Set<String> _canonicalRouteIds = <String>{};
  final Set<String> _ambiguousRouteAliases = <String>{};
  final Map<String, String> _placeDedupeIndex = <String, String>{};

  int _uniquePlaceCount = 0;
  int _nextPlaceNumber = 1;
  int _uniqueRouteCount = 0;
  int _nextRouteNumber = 1;

  bool get placesFull =>
      _uniquePlaceCount >= GeoReceiptProjector.maxPlacesPerTurn;

  bool get routesFull =>
      _uniqueRouteCount >= GeoReceiptProjector.maxRoutesPerTurn;

  bool get isFull => placesFull && routesFull;

  void setCurrentLocation(AnswerUiPlaceAsset asset) {
    final existed = _canonicalPlaceIds.contains('pl_current');
    if (!existed && placesFull) {
      return;
    }
    _placesById['pl_current'] = asset;
    _canonicalPlaceIds.add('pl_current');
    if (!existed) {
      _uniquePlaceCount++;
    }
  }

  void addPlace({
    required String name,
    required double lat,
    required double lng,
    required GeoCoordSystem coordSystem,
    required String address,
    required String category,
    required String rating,
    required String openHours,
    required String phone,
    required String day,
    required String note,
    required String sourceLabel,
    String? upstreamId,
  }) {
    final dedupeKey =
        '${name.trim().toLowerCase()}|${lat.toStringAsFixed(5)}|${lng.toStringAsFixed(5)}|${coordSystem.wireValue}';
    final existingCanonicalId = _placeDedupeIndex[dedupeKey];
    if (existingCanonicalId != null) {
      final existing = _placesById[existingCanonicalId];
      if (existing != null && upstreamId != null) {
        _registerPlaceAlias(upstreamId, existing);
      }
      return;
    }
    if (placesFull) return;

    final canonicalId = 'pl_${_nextPlaceNumber++}';
    final asset = AnswerUiPlaceAsset(
      id: canonicalId,
      name: name,
      lat: lat,
      lng: lng,
      coordSystem: GeoReceiptProjector._toAnswerUiCoordSystem(coordSystem),
      address: address,
      category: category,
      rating: rating,
      openHours: openHours,
      phone: phone,
      day: day,
      note: note,
      sourceLabel: sourceLabel,
      verified: true,
    );
    _placesById[canonicalId] = asset;
    _canonicalPlaceIds.add(canonicalId);
    _placeDedupeIndex[dedupeKey] = canonicalId;
    _uniquePlaceCount++;

    if (upstreamId != null) {
      _registerPlaceAlias(upstreamId, asset);
    }
  }

  void _registerPlaceAlias(String alias, AnswerUiPlaceAsset asset) {
    final trimmed = alias.trim();
    if (trimmed.isEmpty ||
        trimmed == asset.id ||
        _canonicalPlaceIds.contains(trimmed) ||
        _ambiguousPlaceAliases.contains(trimmed)) {
      return;
    }
    final existing = _placesById[trimmed];
    if (existing != null) {
      final samePoint = existing.lat == asset.lat &&
          existing.lng == asset.lng &&
          existing.coordSystem == asset.coordSystem;
      if (!samePoint) {
        _ambiguousPlaceAliases.add(trimmed);
        _placesById.remove(trimmed);
      }
      return;
    }
    _placesById[trimmed] = asset;
  }

  void addRoute({
    required String label,
    required String day,
    required AnswerUiNavigationMode mode,
    required int? distanceMeters,
    required int? durationSeconds,
    required List<GeoCoordinate> rawPoints,
    required List<String> stopIds,
    required String sourceLabel,
    String? upstreamId,
  }) {
    if (routesFull) return;

    final deduped = _dedupeAdjacentCoordinates(rawPoints);
    final simplified = deduped.length > 2
        ? GeoCoordTransform.simplifyPolyline(
            deduped,
            toleranceMeters: 5.0,
            maxPoints: GeoReceiptProjector.maxRoutePoints,
          )
        : deduped;

    final uiPoints = List<AnswerUiGeoPoint>.unmodifiable([
      for (final pt in simplified)
        AnswerUiGeoPoint(
          lat: pt.latitude,
          lng: pt.longitude,
          coordSystem: GeoReceiptProjector._toAnswerUiCoordSystem(
            pt.coordSystem,
          ),
        ),
    ]);

    if (uiPoints.length < 2 && stopIds.length < 2) {
      return;
    }

    final canonicalId = 'rt_${_nextRouteNumber++}';
    final asset = AnswerUiRouteAsset(
      id: canonicalId,
      label: label,
      day: day,
      mode: mode,
      distanceMeters: distanceMeters,
      durationSeconds: durationSeconds,
      points: uiPoints,
      stopIds: List<String>.unmodifiable(stopIds),
      sourceLabel: sourceLabel,
    );

    _routesById[canonicalId] = asset;
    _canonicalRouteIds.add(canonicalId);
    _uniqueRouteCount++;

    if (upstreamId != null) {
      _registerRouteAlias(upstreamId, asset);
    }
  }

  void _registerRouteAlias(String alias, AnswerUiRouteAsset asset) {
    final trimmed = alias.trim();
    if (trimmed.isEmpty ||
        trimmed == asset.id ||
        _canonicalRouteIds.contains(trimmed) ||
        _ambiguousRouteAliases.contains(trimmed)) {
      return;
    }
    if (_routesById.containsKey(trimmed)) {
      _ambiguousRouteAliases.add(trimmed);
      _routesById.remove(trimmed);
      return;
    }
    _routesById[trimmed] = asset;
  }

  static List<GeoCoordinate> _dedupeAdjacentCoordinates(
    List<GeoCoordinate> points,
  ) {
    if (points.length <= 1) return points;
    final out = <GeoCoordinate>[points.first];
    for (var i = 1; i < points.length; i++) {
      final prev = out.last;
      final curr = points[i];
      if ((prev.latitude - curr.latitude).abs() < 1e-7 &&
          (prev.longitude - curr.longitude).abs() < 1e-7 &&
          prev.coordSystem == curr.coordSystem) {
        continue;
      }
      out.add(curr);
    }
    return out;
  }

  ResolvedAnswerGeo build() {
    if (_placesById.isEmpty && _routesById.isEmpty) {
      return ResolvedAnswerGeo.empty;
    }
    return ResolvedAnswerGeo(
      placesById: Map<String, AnswerUiPlaceAsset>.unmodifiable(_placesById),
      routesById: Map<String, AnswerUiRouteAsset>.unmodifiable(_routesById),
    );
  }
}
