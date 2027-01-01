import 'package:ai_chat/services/location/geo_coord_transform.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('GeoCoordSystem & GeoCoordinate', () {
    test('parses common coordinate system wire strings', () {
      expect(GeoCoordSystem.tryParse('wgs84'), GeoCoordSystem.wgs84);
      expect(GeoCoordSystem.tryParse('WGS-84'), GeoCoordSystem.wgs84);
      expect(GeoCoordSystem.tryParse('gcj02'), GeoCoordSystem.gcj02);
      expect(GeoCoordSystem.tryParse('GCJ-02'), GeoCoordSystem.gcj02);
      expect(GeoCoordSystem.tryParse('bd09'), GeoCoordSystem.bd09);
      expect(GeoCoordSystem.tryParse('bd09ll'), GeoCoordSystem.bd09);
      expect(GeoCoordSystem.tryParse('unknown'), isNull);
      expect(GeoCoordSystem.tryParse(null), isNull);
    });

    test('truncates coarse coordinates safely without IEEE-754 drift', () {
      expect(GeoCoordTransform.truncateCoordinate(39.91), 39.91);
      expect(GeoCoordTransform.truncateCoordinate(39.9199), 39.91);
      expect(GeoCoordTransform.truncateCoordinate(-39.91), -39.91);
      expect(GeoCoordTransform.truncateCoordinate(-39.9199), -39.91);
      expect(GeoCoordTransform.truncateCoordinate(-0.001), 0.0);

      const precise = GeoCoordinate(
        latitude: 31.239876,
        longitude: 121.479123,
        coordSystem: GeoCoordSystem.wgs84,
      );
      final coarse = precise.toCoarse();
      expect(coarse.latitude, 31.23);
      expect(coarse.longitude, 121.47);
      expect(coarse.coordSystem, GeoCoordSystem.wgs84);
    });
  });

  group('GeoCoordTransform geofence and datum conversions', () {
    const mainlandSamples = <String, (double, double)>{
      'Beijing Tiananmen': (39.908722, 116.397499),
      'Shanghai People Square': (31.230416, 121.473701),
      'Guangzhou Canton Tower': (23.10647, 113.32446),
      'Shenzhen Futian': (22.543099, 114.057868),
      'Hangzhou West Lake': (30.259244, 120.148972),
      'Chengdu Chunxi Road': (30.657349, 104.081534),
      'Haikou Hainan': (20.044002, 110.19989),
      'Harbin': (45.803775, 126.534967),
      'Urumqi': (43.825592, 87.616848),
    };

    const nonMainlandSamples = <String, (double, double)>{
      'Hong Kong Central': (22.2819, 114.1585),
      'Macau Ruins of St Paul': (22.1974, 113.5409),
      'Taipei 101': (25.033964, 121.564468),
      'San Francisco': (37.774929, -122.419416),
      'Tokyo Station': (35.681236, 139.767125),
      'Seoul': (37.566535, 126.977969),
      'Singapore': (1.352083, 103.819836),
      'London': (51.507351, -0.127758),
      'Sydney': (-33.86882, 151.209296),
    };

    test('identifies mainland China vs non-mainland coordinates accurately', () {
      for (final entry in mainlandSamples.entries) {
        final (lat, lng) = entry.value;
        expect(
          GeoCoordTransform.isInMainlandChina(lat, lng),
          isTrue,
          reason: '${entry.key} should be inside mainland China geofence',
        );
      }
      for (final entry in nonMainlandSamples.entries) {
        final (lat, lng) = entry.value;
        expect(
          GeoCoordTransform.isInMainlandChina(lat, lng),
          isFalse,
          reason: '${entry.key} should be outside mainland China geofence',
        );
      }
    });

    test('applies realistic GCJ-02 shift in mainland China with < 1m round-trip error',
        () {
      for (final entry in mainlandSamples.entries) {
        final (lat, lng) = entry.value;
        final wgs = GeoCoordinate(
          latitude: lat,
          longitude: lng,
          coordSystem: GeoCoordSystem.wgs84,
        );
        final gcj = GeoCoordTransform.convert(wgs, GeoCoordSystem.gcj02);
        final shiftMeters = GeoCoordTransform.distanceMeters(
          wgs.latitude,
          wgs.longitude,
          gcj.latitude,
          gcj.longitude,
        );
        // Real GCJ-02 offset in mainland China is ~100m - 800m.
        expect(
          shiftMeters,
          inInclusiveRange(50.0, 900.0),
          reason: '${entry.key} GCJ-02 offset should be realistic ($shiftMeters m)',
        );

        final roundTrip = GeoCoordTransform.convert(gcj, GeoCoordSystem.wgs84);
        final errorMeters = GeoCoordTransform.distanceMeters(
          wgs.latitude,
          wgs.longitude,
          roundTrip.latitude,
          roundTrip.longitude,
        );
        expect(
          errorMeters,
          lessThan(1.0),
          reason: '${entry.key} WGS84<->GCJ02 round-trip error ($errorMeters m)',
        );
      }
    });

    test('preserves WGS-84 <-> BD-09 and GCJ-02 <-> BD-09 round-trip error < 10m',
        () {
      final allSamples = <String, (double, double)>{
        ...mainlandSamples,
        ...nonMainlandSamples,
      };
      for (final entry in allSamples.entries) {
        final (lat, lng) = entry.value;
        final wgs = GeoCoordinate(
          latitude: lat,
          longitude: lng,
          coordSystem: GeoCoordSystem.wgs84,
        );
        final bd = wgs.convertTo(GeoCoordSystem.bd09);
        final backWgs = bd.convertTo(GeoCoordSystem.wgs84);
        final errorMeters = GeoCoordTransform.distanceMeters(
          wgs.latitude,
          wgs.longitude,
          backWgs.latitude,
          backWgs.longitude,
        );
        expect(
          errorMeters,
          lessThan(10.0),
          reason: '${entry.key} WGS84<->BD09 round-trip error ($errorMeters m)',
        );

        final gcj = GeoCoordinate(
          latitude: lat,
          longitude: lng,
          coordSystem: GeoCoordSystem.gcj02,
        );
        final gcjToBd = gcj.convertTo(GeoCoordSystem.bd09);
        final backGcj = gcjToBd.convertTo(GeoCoordSystem.gcj02);
        final bdError = GeoCoordTransform.distanceMeters(
          gcj.latitude,
          gcj.longitude,
          backGcj.latitude,
          backGcj.longitude,
        );
        expect(
          bdError,
          lessThan(1.0),
          reason: '${entry.key} GCJ02<->BD09 round-trip error ($bdError m)',
        );
      }
    });

    test('does not apply GCJ-02 offset outside mainland China (HK, Taipei, SF, Tokyo)',
        () {
      for (final entry in nonMainlandSamples.entries) {
        final (lat, lng) = entry.value;
        final gcj = GeoCoordTransform.wgs84ToGcj02(lat, lng);
        expect(gcj.latitude, lat, reason: '${entry.key} lat must not shift');
        expect(gcj.longitude, lng, reason: '${entry.key} lng must not shift');
        final wgs = GeoCoordTransform.gcj02ToWgs84(lat, lng);
        expect(wgs.latitude, lat);
        expect(wgs.longitude, lng);
      }
    });

    test('rejects invalid latitude and longitude inputs', () {
      expect(GeoCoordTransform.isValidLatLng(91, 0), isFalse);
      expect(GeoCoordTransform.isValidLatLng(-91, 0), isFalse);
      expect(GeoCoordTransform.isValidLatLng(0, 181), isFalse);
      expect(GeoCoordTransform.isValidLatLng(0, -181), isFalse);
      expect(GeoCoordTransform.isValidLatLng(double.nan, 120), isFalse);
      expect(GeoCoordTransform.isValidLatLng(30, double.infinity), isFalse);

      expect(
        () => GeoCoordTransform.wgs84ToGcj02(95, 116),
        throwsArgumentError,
      );
      expect(
        () => GeoCoordTransform.gcj02ToBd09(31, -200),
        throwsArgumentError,
      );
    });
  });

  group('GeoCoordTransform distance and polyline simplification', () {
    test('computes Haversine distance accurately and normalizes mixed CRS', () {
      const beijing = GeoCoordinate(
        latitude: 39.9042,
        longitude: 116.4074,
        coordSystem: GeoCoordSystem.wgs84,
      );
      const shanghai = GeoCoordinate(
        latitude: 31.2304,
        longitude: 121.4737,
        coordSystem: GeoCoordSystem.wgs84,
      );

      final distanceKm =
          GeoCoordTransform.haversineDistanceMeters(beijing, shanghai) / 1000.0;
      expect(distanceKm, inInclusiveRange(1055.0, 1080.0));

      // Same physical point in WGS-84 and GCJ-02 should measure ~0 meters apart.
      final shanghaiGcj = shanghai.convertTo(GeoCoordSystem.gcj02);
      final mixedDist =
          GeoCoordTransform.haversineDistanceMeters(shanghai, shanghaiGcj);
      expect(mixedDist, lessThan(1.0));
    });

    test('Douglas-Peucker preserves corners, removes collinear points, and enforces maxPoints',
        () {
      // Straight segment with redundant intermediate points + one sharp turn.
      final points = <GeoCoordinate>[
        const GeoCoordinate(latitude: 31.2300, longitude: 121.4700),
        const GeoCoordinate(latitude: 31.2300, longitude: 121.4720),
        const GeoCoordinate(latitude: 31.2300, longitude: 121.4740),
        const GeoCoordinate(latitude: 31.2350, longitude: 121.4740), // sharp turn (~556m)
        const GeoCoordinate(latitude: 31.2350, longitude: 121.4760),
        const GeoCoordinate(latitude: 31.2350, longitude: 121.4780),
      ];

      final simplified = GeoCoordTransform.simplifyPolyline(
        points,
        toleranceMeters: 20.0,
      );
      expect(simplified.first, points.first);
      expect(simplified.last, points.last);
      expect(simplified.length, 4);
      expect(simplified, contains(points[2]));
      expect(simplified, contains(points[3]));

      // Dense zigzag capped by maxPoints.
      final dense = <GeoCoordinate>[
        for (var i = 0; i < 200; i++)
          GeoCoordinate(
            latitude: 30.25 + i * 0.0005 + (i.isEven ? 0.0002 : -0.0002),
            longitude: 120.15 + i * 0.0005,
          ),
      ];
      final capped = GeoCoordTransform.simplifyPolyline(
        dense,
        toleranceMeters: 5.0,
        maxPoints: 30,
      );
      expect(capped.length, lessThanOrEqualTo(30));
      expect(capped.first, dense.first);
      expect(capped.last, dense.last);
    });
  });
}
