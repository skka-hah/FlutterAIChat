import 'dart:math' as math;

/// Supported geodetic coordinate reference systems used across host location,
/// map MCP sources, and external navigation apps.
enum GeoCoordSystem {
  wgs84('wgs84'),
  gcj02('gcj02'),
  bd09('bd09');

  const GeoCoordSystem(this.wireValue);

  final String wireValue;

  /// Parses common coordinate system identifiers such as `wgs84`, `WGS-84`,
  /// `gcj02`, `gcj-02`, `bd09`, `bd-09`, or `bd09ll`.
  static GeoCoordSystem? tryParse(String? raw) {
    if (raw == null) {
      return null;
    }
    final normalized =
        raw.trim().toLowerCase().replaceAll(RegExp(r'[\s_-]+'), '');
    switch (normalized) {
      case 'wgs84':
      case 'gps':
      case 'epsg4326':
        return GeoCoordSystem.wgs84;
      case 'gcj02':
      case 'mars':
      case 'amap':
      case 'gaode':
        return GeoCoordSystem.gcj02;
      case 'bd09':
      case 'bd09ll':
      case 'baidu':
        return GeoCoordSystem.bd09;
      default:
        return null;
    }
  }
}

/// Immutable geographic coordinate with explicit coordinate reference system.
class GeoCoordinate {
  const GeoCoordinate({
    required this.latitude,
    required this.longitude,
    this.coordSystem = GeoCoordSystem.wgs84,
  });

  final double latitude;
  final double longitude;
  final GeoCoordSystem coordSystem;

  /// Returns whether both latitude and longitude are finite and within WGS/Geo
  /// angular bounds (`[-90, 90]` and `[-180, 180]`).
  bool get isValid => GeoCoordTransform.isValidLatLng(latitude, longitude);

  /// Converts this coordinate to [target] coordinate system.
  GeoCoordinate convertTo(GeoCoordSystem target) =>
      GeoCoordTransform.convert(this, target);

  /// Returns a coarsened copy whose latitude and longitude are truncated to
  /// [fractionDigits] decimal places (default `2`, ~1.1 km granularity).
  GeoCoordinate toCoarse({int fractionDigits = 2}) {
    GeoCoordTransform.validateLatLng(latitude, longitude);
    return GeoCoordinate(
      latitude: GeoCoordTransform.truncateCoordinate(
        latitude,
        fractionDigits: fractionDigits,
      ),
      longitude: GeoCoordTransform.truncateCoordinate(
        longitude,
        fractionDigits: fractionDigits,
      ),
      coordSystem: coordSystem,
    );
  }

  Map<String, dynamic> toJson() => <String, dynamic>{
        'latitude': latitude,
        'longitude': longitude,
        'coordSystem': coordSystem.wireValue,
      };

  @override
  bool operator ==(Object other) {
    return identical(this, other) ||
        (other is GeoCoordinate &&
            other.latitude == latitude &&
            other.longitude == longitude &&
            other.coordSystem == coordSystem);
  }

  @override
  int get hashCode => Object.hash(latitude, longitude, coordSystem);

  @override
  String toString() =>
      'GeoCoordinate(lat: $latitude, lng: $longitude, crs: ${coordSystem.wireValue})';
}

/// Pure Dart geodesic utilities:
/// - `WGS-84 <-> GCJ-02 <-> BD-09` conversion with mainland China geofence
/// - Haversine surface distance in meters
/// - Douglas-Peucker polyline simplification
abstract final class GeoCoordTransform {
  /// Krasovsky 1940 semi-major axis (meters) used by GCJ-02.
  static const double _krasovskyA = 6378245.0;

  /// Krasovsky 1940 squared eccentricity used by GCJ-02.
  static const double _krasovskyEe = 0.00669342162296594323;

  /// Constant factor used by Baidu BD-09 polar offset.
  static const double _xPi = math.pi * 3000.0 / 180.0;

  /// IUGG mean Earth radius in meters.
  static const double earthRadiusMeters = 6371008.8;

  /// Checks whether ([lat], [lng]) are finite and within `[-90, 90] x [-180, 180]`.
  static bool isValidLatLng(double lat, double lng) {
    return lat.isFinite &&
        lng.isFinite &&
        lat >= -90.0 &&
        lat <= 90.0 &&
        lng >= -180.0 &&
        lng <= 180.0;
  }

  /// Throws an [ArgumentError] when ([lat], [lng]) is not a valid geographic point.
  static void validateLatLng(double lat, double lng) {
    if (!isValidLatLng(lat, lng)) {
      throw ArgumentError('Invalid geographic coordinate: ($lat, $lng)');
    }
  }

  /// Truncates a coordinate value toward zero to [fractionDigits] decimal places
  /// with IEEE-754 boundary protection (e.g. `39.91` stays `39.91`, `39.919` -> `39.91`).
  static double truncateCoordinate(double value, {int fractionDigits = 2}) {
    if (!value.isFinite) {
      throw ArgumentError.value(value, 'value', 'Coordinate must be finite');
    }
    if (fractionDigits < 0 || fractionDigits > 8) {
      throw RangeError.range(fractionDigits, 0, 8, 'fractionDigits');
    }
    final factor = math.pow(10, fractionDigits).toDouble();
    final scaled = value * factor;
    final truncated =
        scaled >= 0 ? (scaled + 1e-9).floor() : (scaled - 1e-9).ceil();
    final result = truncated / factor;
    return result == 0.0 ? 0.0 : result;
  }

  /// Returns `true` when ([lat], [lng]) lies inside the mainland China GCJ-02
  /// offset region.
  ///
  /// Excludes overseas regions as well as Taiwan, Hong Kong, and Macau, where
  /// international maps and WGS-84 coordinates are not GCJ-02 shifted.
  static bool isInMainlandChina(double lat, double lng) {
    if (!isValidLatLng(lat, lng)) {
      return false;
    }
    // Fast bounding-box rejection.
    if (lng < 73.4 || lng > 135.1 || lat < 18.1 || lat > 53.6) {
      return false;
    }
    // Explicit non-mainland exclusion zones (Taiwan, Hong Kong, Macau).
    if (_inRect(lat, lng, 21.8, 25.4, 119.3, 122.1) ||
        _inRect(lat, lng, 22.13, 22.45, 113.82, 114.45) ||
        _inRect(lat, lng, 22.10, 22.21, 113.52, 113.60)) {
      return false;
    }
    return _pointInPolygon(lat, lng, _mainlandChinaPolygon) ||
        _pointInPolygon(lat, lng, _hainanPolygon);
  }

  /// Converts [coord] into [target] coordinate system.
  static GeoCoordinate convert(GeoCoordinate coord, GeoCoordSystem target) {
    validateLatLng(coord.latitude, coord.longitude);
    if (coord.coordSystem == target) {
      return coord;
    }
    return switch ((coord.coordSystem, target)) {
      (GeoCoordSystem.wgs84, GeoCoordSystem.gcj02) =>
        wgs84ToGcj02(coord.latitude, coord.longitude),
      (GeoCoordSystem.gcj02, GeoCoordSystem.wgs84) =>
        gcj02ToWgs84(coord.latitude, coord.longitude),
      (GeoCoordSystem.gcj02, GeoCoordSystem.bd09) =>
        gcj02ToBd09(coord.latitude, coord.longitude),
      (GeoCoordSystem.bd09, GeoCoordSystem.gcj02) =>
        bd09ToGcj02(coord.latitude, coord.longitude),
      (GeoCoordSystem.wgs84, GeoCoordSystem.bd09) =>
        wgs84ToBd09(coord.latitude, coord.longitude),
      (GeoCoordSystem.bd09, GeoCoordSystem.wgs84) =>
        bd09ToWgs84(coord.latitude, coord.longitude),
      _ => coord,
    };
  }

  /// Converts WGS-84 to GCJ-02. Coordinates outside mainland China pass through
  /// unchanged without applying GCJ-02 offset.
  static GeoCoordinate wgs84ToGcj02(double lat, double lng) {
    validateLatLng(lat, lng);
    if (!isInMainlandChina(lat, lng)) {
      return GeoCoordinate(
        latitude: lat,
        longitude: lng,
        coordSystem: GeoCoordSystem.gcj02,
      );
    }
    final (dLat, dLng) = _gcj02Offset(lat, lng);
    return GeoCoordinate(
      latitude: lat + dLat,
      longitude: lng + dLng,
      coordSystem: GeoCoordSystem.gcj02,
    );
  }

  /// Converts GCJ-02 to WGS-84 using fixed-point iterative refinement for
  /// sub-millimeter round-trip accuracy. Coordinates outside mainland China
  /// pass through unchanged.
  static GeoCoordinate gcj02ToWgs84(double lat, double lng) {
    validateLatLng(lat, lng);
    if (!isInMainlandChina(lat, lng)) {
      return GeoCoordinate(
        latitude: lat,
        longitude: lng,
        coordSystem: GeoCoordSystem.wgs84,
      );
    }
    var wgsLat = lat;
    var wgsLng = lng;
    for (var i = 0; i < 12; i++) {
      final (dLat, dLng) = _gcj02Offset(wgsLat, wgsLng);
      final nextLat = lat - dLat;
      final nextLng = lng - dLng;
      if ((nextLat - wgsLat).abs() < 1e-10 &&
          (nextLng - wgsLng).abs() < 1e-10) {
        wgsLat = nextLat;
        wgsLng = nextLng;
        break;
      }
      wgsLat = nextLat;
      wgsLng = nextLng;
    }
    return GeoCoordinate(
      latitude: wgsLat,
      longitude: wgsLng,
      coordSystem: GeoCoordSystem.wgs84,
    );
  }

  /// Converts GCJ-02 to Baidu BD-09.
  static GeoCoordinate gcj02ToBd09(double lat, double lng) {
    validateLatLng(lat, lng);
    final z =
        math.sqrt(lng * lng + lat * lat) + 0.00002 * math.sin(lat * _xPi);
    final theta = math.atan2(lat, lng) + 0.000003 * math.cos(lng * _xPi);
    final bdLng = z * math.cos(theta) + 0.0065;
    final bdLat = z * math.sin(theta) + 0.006;
    return GeoCoordinate(
      latitude: bdLat,
      longitude: bdLng,
      coordSystem: GeoCoordSystem.bd09,
    );
  }

  /// Converts Baidu BD-09 to GCJ-02.
  static GeoCoordinate bd09ToGcj02(double lat, double lng) {
    validateLatLng(lat, lng);
    final x = lng - 0.0065;
    final y = lat - 0.006;
    final z = math.sqrt(x * x + y * y) - 0.00002 * math.sin(y * _xPi);
    final theta = math.atan2(y, x) - 0.000003 * math.cos(x * _xPi);
    final gcjLng = z * math.cos(theta);
    final gcjLat = z * math.sin(theta);
    return GeoCoordinate(
      latitude: gcjLat,
      longitude: gcjLng,
      coordSystem: GeoCoordSystem.gcj02,
    );
  }

  /// Converts WGS-84 to Baidu BD-09 (via GCJ-02).
  static GeoCoordinate wgs84ToBd09(double lat, double lng) {
    final gcj = wgs84ToGcj02(lat, lng);
    return gcj02ToBd09(gcj.latitude, gcj.longitude);
  }

  /// Converts Baidu BD-09 to WGS-84 (via GCJ-02).
  static GeoCoordinate bd09ToWgs84(double lat, double lng) {
    final gcj = bd09ToGcj02(lat, lng);
    return gcj02ToWgs84(gcj.latitude, gcj.longitude);
  }

  /// Computes great-circle distance in meters between [a] and [b] using the
  /// Haversine formula. When [a] and [b] use different coordinate systems,
  /// both are normalized to WGS-84 first.
  static double haversineDistanceMeters(GeoCoordinate a, GeoCoordinate b) {
    validateLatLng(a.latitude, a.longitude);
    validateLatLng(b.latitude, b.longitude);
    final normA =
        a.coordSystem == b.coordSystem ? a : a.convertTo(GeoCoordSystem.wgs84);
    final normB =
        a.coordSystem == b.coordSystem ? b : b.convertTo(GeoCoordSystem.wgs84);
    return distanceMeters(
      normA.latitude,
      normA.longitude,
      normB.latitude,
      normB.longitude,
    );
  }

  /// Computes great-circle Haversine distance in meters between two raw
  /// latitude/longitude pairs in the same datum.
  static double distanceMeters(
    double lat1,
    double lng1,
    double lat2,
    double lng2,
  ) {
    validateLatLng(lat1, lng1);
    validateLatLng(lat2, lng2);
    final dLat = _degToRad(lat2 - lat1);
    final dLng = _degToRad(lng2 - lng1);
    final radLat1 = _degToRad(lat1);
    final radLat2 = _degToRad(lat2);
    final sinHalfLat = math.sin(dLat / 2.0);
    final sinHalfLng = math.sin(dLng / 2.0);
    final h = sinHalfLat * sinHalfLat +
        math.cos(radLat1) * math.cos(radLat2) * sinHalfLng * sinHalfLng;
    final clamped = h.clamp(0.0, 1.0);
    return 2.0 * earthRadiusMeters * math.asin(math.sqrt(clamped));
  }

  /// Simplifies a geographic polyline using the Douglas-Peucker algorithm with
  /// perpendicular distance threshold [toleranceMeters].
  ///
  /// Endpoints are always preserved. When [maxPoints] is supplied (`>= 2`) and
  /// the simplified polyline still has more than [maxPoints] vertices, tolerance
  /// is increased iteratively until the vertex count fits within [maxPoints].
  static List<GeoCoordinate> simplifyPolyline(
    List<GeoCoordinate> points, {
    double toleranceMeters = 15.0,
    int? maxPoints,
  }) {
    if (toleranceMeters < 0 || !toleranceMeters.isFinite) {
      throw ArgumentError.value(
        toleranceMeters,
        'toleranceMeters',
        'Must be finite and non-negative',
      );
    }
    if (maxPoints != null && maxPoints < 2) {
      throw ArgumentError.value(maxPoints, 'maxPoints', 'Must be at least 2');
    }
    for (final point in points) {
      validateLatLng(point.latitude, point.longitude);
    }
    if (points.length <= 2) {
      return List<GeoCoordinate>.of(points);
    }

    var currentTolerance = toleranceMeters;
    var simplified = _douglasPeucker(points, currentTolerance);
    if (maxPoints == null || simplified.length <= maxPoints) {
      return simplified;
    }

    // Adaptively increase tolerance to stay within maxPoints while preserving
    // salient geometric turns.
    var step = currentTolerance <= 0 ? 5.0 : currentTolerance * 1.6;
    for (var attempt = 0; attempt < 24 && simplified.length > maxPoints; attempt++) {
      simplified = _douglasPeucker(points, step);
      step *= 1.6;
    }

    if (simplified.length <= maxPoints) {
      return simplified;
    }

    // Deterministic stride fallback preserving first and last vertices.
    final reduced = <GeoCoordinate>[simplified.first];
    final interiorSlots = maxPoints - 2;
    if (interiorSlots > 0) {
      final stride = (simplified.length - 2) / (interiorSlots + 1);
      for (var i = 1; i <= interiorSlots; i++) {
        final index = (i * stride).round().clamp(1, simplified.length - 2);
        reduced.add(simplified[index]);
      }
    }
    reduced.add(simplified.last);
    return reduced;
  }

  static List<GeoCoordinate> _douglasPeucker(
    List<GeoCoordinate> points,
    double toleranceMeters,
  ) {
    final keep = List<bool>.filled(points.length, false);
    keep[0] = true;
    keep[points.length - 1] = true;

    // Iterative stack avoids recursion depth issues on dense tracks.
    final stack = <(int, int)>[(0, points.length - 1)];
    while (stack.isNotEmpty) {
      final (start, end) = stack.removeLast();
      if (end <= start + 1) {
        continue;
      }
      var maxDistance = -1.0;
      var maxIndex = -1;
      final a = points[start];
      final b = points[end];
      for (var i = start + 1; i < end; i++) {
        final distance = _perpendicularDistanceMeters(points[i], a, b);
        if (distance > maxDistance) {
          maxDistance = distance;
          maxIndex = i;
        }
      }
      if (maxDistance > toleranceMeters && maxIndex != -1) {
        keep[maxIndex] = true;
        stack.add((start, maxIndex));
        stack.add((maxIndex, end));
      }
    }

    return <GeoCoordinate>[
      for (var i = 0; i < points.length; i++)
        if (keep[i]) points[i],
    ];
  }

  static double _perpendicularDistanceMeters(
    GeoCoordinate point,
    GeoCoordinate lineStart,
    GeoCoordinate lineEnd,
  ) {
    // Equirectangular local meter projection anchored at the segment midpoint.
    final refLatRad = _degToRad((lineStart.latitude + lineEnd.latitude) / 2.0);
    final cosLat = math.cos(refLatRad);
    const metersPerDegLat = earthRadiusMeters * math.pi / 180.0;
    final metersPerDegLng = metersPerDegLat * cosLat;

    final px = (point.longitude - lineStart.longitude) * metersPerDegLng;
    final py = (point.latitude - lineStart.latitude) * metersPerDegLat;
    final dx = (lineEnd.longitude - lineStart.longitude) * metersPerDegLng;
    final dy = (lineEnd.latitude - lineStart.latitude) * metersPerDegLat;

    final lenSq = dx * dx + dy * dy;
    if (lenSq <= 1e-12) {
      return math.sqrt(px * px + py * py);
    }
    final t = ((px * dx + py * dy) / lenSq).clamp(0.0, 1.0);
    final projX = t * dx;
    final projY = t * dy;
    final ex = px - projX;
    final ey = py - projY;
    return math.sqrt(ex * ex + ey * ey);
  }

  static (double, double) _gcj02Offset(double lat, double lng) {
    final x = lng - 105.0;
    final y = lat - 35.0;
    var dLat = _transformLat(x, y);
    var dLng = _transformLng(x, y);
    final radLat = _degToRad(lat);
    var magic = math.sin(radLat);
    magic = 1.0 - _krasovskyEe * magic * magic;
    final sqrtMagic = math.sqrt(magic);
    dLat = (dLat * 180.0) /
        ((_krasovskyA * (1.0 - _krasovskyEe)) / (magic * sqrtMagic) * math.pi);
    dLng = (dLng * 180.0) /
        (_krasovskyA / sqrtMagic * math.cos(radLat) * math.pi);
    return (dLat, dLng);
  }

  static double _transformLat(double x, double y) {
    var ret = -100.0 +
        2.0 * x +
        3.0 * y +
        0.2 * y * y +
        0.1 * x * y +
        0.2 * math.sqrt(x.abs());
    ret += (20.0 * math.sin(6.0 * x * math.pi) +
            20.0 * math.sin(2.0 * x * math.pi)) *
        2.0 /
        3.0;
    ret += (20.0 * math.sin(y * math.pi) +
            40.0 * math.sin(y / 3.0 * math.pi)) *
        2.0 /
        3.0;
    ret += (160.0 * math.sin(y / 12.0 * math.pi) +
            320.0 * math.sin(y * math.pi / 30.0)) *
        2.0 /
        3.0;
    return ret;
  }

  static double _transformLng(double x, double y) {
    var ret = 300.0 +
        x +
        2.0 * y +
        0.1 * x * x +
        0.1 * x * y +
        0.1 * math.sqrt(x.abs());
    ret += (20.0 * math.sin(6.0 * x * math.pi) +
            20.0 * math.sin(2.0 * x * math.pi)) *
        2.0 /
        3.0;
    ret += (20.0 * math.sin(x * math.pi) +
            40.0 * math.sin(x / 3.0 * math.pi)) *
        2.0 /
        3.0;
    ret += (150.0 * math.sin(x / 12.0 * math.pi) +
            300.0 * math.sin(x / 30.0 * math.pi)) *
        2.0 /
        3.0;
    return ret;
  }

  static double _degToRad(double degrees) => degrees * math.pi / 180.0;

  static bool _inRect(
    double lat,
    double lng,
    double minLat,
    double maxLat,
    double minLng,
    double maxLng,
  ) {
    return lat >= minLat && lat <= maxLat && lng >= minLng && lng <= maxLng;
  }

  static bool _pointInPolygon(
    double lat,
    double lng,
    List<(double, double)> polygon,
  ) {
    var inside = false;
    for (var i = 0, j = polygon.length - 1; i < polygon.length; j = i++) {
      final (yi, xi) = polygon[i];
      final (yj, xj) = polygon[j];
      final intersects = ((yi > lat) != (yj > lat)) &&
          (lng < (xj - xi) * (lat - yi) / (yj - yi) + xi);
      if (intersects) {
        inside = !inside;
      }
    }
    return inside;
  }

  /// Coarse polygon approximating mainland China borders (lat, lng pairs)
  /// to prevent applying GCJ-02 shift to neighboring countries (Korea, Japan,
  /// Vietnam, India, Singapore, Thailand) while covering all mainland provinces.
  static const List<(double, double)> _mainlandChinaPolygon = <(double, double)>[
    (53.55, 123.30), // Heilongjiang north (Mohe)
    (49.20, 130.00), // Heilongjiang northeast
    (48.40, 135.05), // Fuyuan east
    (42.50, 130.65), // Jilin / Yanbian
    (41.40, 128.10), // Changbai
    (39.80, 124.35), // Dandong
    (38.70, 121.15), // Dalian tip
    (39.95, 119.90), // Qinhuangdao
    (38.60, 117.75), // Tianjin coast
    (37.55, 122.75), // Weihai / Shandong tip
    (35.95, 120.45), // Qingdao
    (34.60, 119.55), // Lianyungang
    (31.40, 122.25), // Shanghai / Chongming
    (29.85, 122.45), // Zhoushan
    (27.10, 120.75), // Wenzhou coast
    (24.40, 118.25), // Xiamen coast
    (22.70, 115.60), // Shanwei
    (22.46, 114.55), // Dapeng / Shenzhen east
    (22.46, 113.80), // Shenzhen bay
    (22.22, 113.50), // Zhuhai north of Macau
    (21.40, 111.30), // Yangjiang
    (20.20, 110.50), // Leizhou Peninsula
    (21.50, 108.00), // Fangchenggang
    (22.80, 106.70), // Guangxi / Vietnam border
    (22.50, 103.90), // Yunnan south
    (21.10, 101.60), // Xishuangbanna
    (24.00, 97.60), // Dehong / Myanmar border
    (28.30, 97.30), // Tibet southeast
    (27.80, 91.80), // Tibet south
    (27.70, 86.00), // Everest / Nepal border
    (30.30, 81.10), // Ngari
    (34.40, 78.60), // Aksai Chin
    (37.00, 74.90), // Pamir / Taxkorgan
    (39.40, 73.50), // Xinjiang west
    (44.90, 80.20), // Ili
    (49.15, 87.30), // Altay
    (45.00, 91.00), // Hami north
    (42.50, 96.30), // Gansu / Mongolia border
    (41.90, 105.00), // Inner Mongolia west
    (44.80, 111.80), // Erenhot
    (46.70, 119.90), // Arxan
    (49.80, 116.70), // Hulunbuir
  ];

  /// Coarse polygon covering Hainan Island.
  static const List<(double, double)> _hainanPolygon = <(double, double)>[
    (20.15, 110.20),
    (19.95, 111.05),
    (18.70, 110.55),
    (18.12, 109.55),
    (18.45, 108.60),
    (19.35, 108.62),
    (20.00, 109.50),
  ];
}
