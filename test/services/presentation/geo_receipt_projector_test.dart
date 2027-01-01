import 'dart:convert';
import 'dart:math' as math;

import 'package:ai_chat/models/chat/assistant_turn_block.dart';
import 'package:ai_chat/models/chat_message.dart';
import 'package:ai_chat/models/response/message_content_type.dart';
import 'package:ai_chat/models/tool/tool_result.dart';
import 'package:ai_chat/services/presentation/answer_media_projector.dart';
import 'package:ai_chat/services/presentation/geo_receipt_projector.dart';
import 'package:answer_ui/answer_ui_core.dart';
import 'package:flutter_test/flutter_test.dart';

ChatMessage _toolReceipt({
  required int id,
  required int turnId,
  required String toolName,
  required Map<String, dynamic> data,
  ToolExecutionStatus status = ToolExecutionStatus.success,
  MessageStatus messageStatus = MessageStatus.completed,
  DateTime? timestamp,
}) {
  return ChatMessage(
    id: id,
    text: 'tool receipt $toolName',
    role: MessageRole.assistant,
    timestamp: timestamp ?? DateTime(2027, 1, 1, 10, 0, id),
    status: messageStatus,
    contentType: MessageContentType.toolResult,
    payloadJson: {
      'agentTurnId': turnId,
      'toolName': toolName,
      'status': status.name,
      'data': data,
    },
  );
}

void main() {
  group('GeoReceiptProjector', () {
    test('extracts get_current_location receipt as verified pl_current', () {
      final receipt = _toolReceipt(
        id: 1,
        turnId: 7,
        toolName: 'get_current_location',
        data: {
          'status': 'ok',
          'latitude': 31.2304,
          'longitude': 121.4737,
          'coordSystem': 'wgs84',
          'effectivePrecision': 'coarse',
          'adminArea': {
            'country': '中国',
            'province': '上海市',
            'city': '上海市',
            'district': '黄浦区',
          },
        },
      );

      final geo = GeoReceiptProjector.projectFromReceipts([receipt]);
      expect(geo.isEmpty, isFalse);

      final current = geo.resolvePlace('pl_current');
      expect(current, isNotNull);
      expect(current!.id, 'pl_current');
      expect(current.name, '当前位置');
      expect(current.verified, isTrue);
      expect(current.lat, closeTo(31.2304, 1e-6));
      expect(current.lng, closeTo(121.4737, 1e-6));
      expect(current.coordSystem, AnswerUiCoordSystem.wgs84);
      expect(current.address, '上海市黄浦区');
      expect(current.sourceLabel, '本机定位');
    });

    test('parses Amap MCP POIs with lng,lat string, aliases, and route polyline',
        () {
      final poiReceipt = _toolReceipt(
        id: 2,
        turnId: 7,
        toolName: 'mcp__amap__maps_text_search',
        data: {
          'mcpServerId': 'amap',
          'mcpServerName': '高德地图 MCP',
          'remoteToolName': 'maps_text_search',
          'content': jsonEncode({
            'status': '1',
            'pois': [
              {
                'id': 'B023B08W8A',
                'name': '断桥残雪',
                'address': '杭州市西湖区北山街84号',
                'location': '120.151455,30.259610',
                'type': '风景名胜;风景名胜;国家级景点',
                'tel': '0571-87969691',
                'business': {
                  'rating': '4.8',
                  'opentime_today': '00:00-24:00',
                },
              },
              {
                'id': 'B023B09XYZ',
                'name': '孤山公园',
                'address': '杭州市西湖区孤山路1号',
                'location': '120.140812,30.254201',
                'type': '公园广场;公园',
              },
            ],
          }),
        },
      );

      final routeReceipt = _toolReceipt(
        id: 3,
        turnId: 7,
        toolName: 'mcp__amap__maps_direction_walking',
        data: {
          'mcpServerId': 'amap',
          'mcpServerName': '高德地图 MCP',
          'remoteToolName': 'maps_direction_walking',
          'content': jsonEncode({
            'route': {
              'origin': '120.151455,30.259610',
              'destination': '120.140812,30.254201',
              'paths': [
                {
                  'distance': '1850',
                  'duration': '1440',
                  'steps': [
                    {
                      'instruction': '沿白堤向西步行',
                      'polyline':
                          '120.151455,30.259610;120.148000,30.258000;120.145000,30.256200',
                    },
                    {
                      'instruction': '左转进入孤山路',
                      'polyline': '120.145000,30.256200;120.140812,30.254201',
                    },
                  ],
                },
              ],
            },
          }),
        },
      );

      final geo =
          GeoReceiptProjector.projectFromReceipts([poiReceipt, routeReceipt]);

      final p1 = geo.resolvePlace('pl_1');
      final p1Alias = geo.resolvePlace('B023B08W8A');
      expect(p1, isNotNull);
      expect(identical(p1, p1Alias), isTrue);
      expect(p1!.name, '断桥残雪');
      expect(p1.lat, closeTo(30.259610, 1e-6));
      expect(p1.lng, closeTo(120.151455, 1e-6));
      expect(p1.coordSystem, AnswerUiCoordSystem.gcj02);
      expect(p1.category, '风景名胜');
      expect(p1.rating, '4.8');
      expect(p1.openHours, '00:00-24:00');
      expect(p1.phone, '0571-87969691');
      expect(p1.sourceLabel, '高德地图 MCP');
      expect(p1.verified, isTrue);

      final p2 = geo.resolvePlace('pl_2');
      expect(p2, isNotNull);
      expect(p2!.name, '孤山公园');
      expect(geo.resolvePlace('B023B09XYZ')?.id, 'pl_2');

      final route = geo.resolveRoute('rt_1');
      expect(route, isNotNull);
      expect(route!.mode, AnswerUiNavigationMode.walking);
      expect(route.distanceMeters, 1850);
      expect(route.durationSeconds, 1440);
      expect(route.points.length, greaterThanOrEqualTo(2));
      expect(route.points.first.coordSystem, AnswerUiCoordSystem.gcj02);
      expect(route.points.first.lat, closeTo(30.259610, 1e-6));
      expect(route.points.last.lat, closeTo(30.254201, 1e-6));
    });

    test('parses Baidu MCP results with {lat, lng} and explicit CRS override',
        () {
      final baiduReceipt = _toolReceipt(
        id: 4,
        turnId: 8,
        toolName: 'mcp__baidu__map_search_places',
        data: {
          'mcpServerId': 'baidu-map',
          'mcpServerName': '百度地图 MCP',
          'remoteToolName': 'map_search_places',
          'content': jsonEncode({
            'status': 0,
            'results': [
              {
                'uid': 'bd_uid_001',
                'name': '灵隐寺',
                'location': {'lat': 30.24085, 'lng': 120.10145},
                'address': '浙江省杭州市西湖区法云弄1号',
                'telephone': '0571-87968665',
                'detail_info': {
                  'tag': '旅游景点;寺庙',
                  'overall_rating': '4.9',
                  'shop_hours': '07:00-18:00',
                },
              },
              {
                'uid': 'bd_uid_002',
                'name': '飞来峰',
                'coordSystem': 'wgs84',
                'location': {'lat': 30.23910, 'lng': 120.10020},
                'address': '浙江省杭州市西湖区灵隐路',
              },
            ],
          }),
        },
      );

      final geo = GeoReceiptProjector.projectFromReceipts([baiduReceipt]);
      final temple = geo.resolvePlace('pl_1');
      expect(temple, isNotNull);
      expect(temple!.coordSystem, AnswerUiCoordSystem.bd09);
      expect(temple.rating, '4.9');
      expect(temple.openHours, '07:00-18:00');
      expect(geo.resolvePlace('bd_uid_001')?.name, '灵隐寺');

      final peak = geo.resolvePlace('pl_2');
      expect(peak, isNotNull);
      // Explicit item coordSystem overrides provider default bd09.
      expect(peak!.coordSystem, AnswerUiCoordSystem.wgs84);
    });

    test('parses GeoJSON FeatureCollection and generic places/routes in wgs84',
        () {
      final geoJsonReceipt = _toolReceipt(
        id: 5,
        turnId: 9,
        toolName: 'mcp__osm__query',
        data: {
          'mcpServerName': 'OSM MCP',
          'content': '''Here is the GeoJSON result:
```json
{
  "type": "FeatureCollection",
  "features": [
    {
      "type": "Feature",
      "id": "osm_node_42",
      "geometry": { "type": "Point", "coordinates": [139.7671, 35.6812] },
      "properties": {
        "name": "Tokyo Station",
        "address": "1 Chome Marunouchi, Chiyoda City",
        "category": "Station"
      }
    },
    {
      "type": "Feature",
      "id": "osm_route_1",
      "geometry": {
        "type": "LineString",
        "coordinates": [
          [139.7671, 35.6812],
          [139.7700, 35.6830],
          [139.7745, 35.6850]
        ]
      },
      "properties": {
        "name": "Marunouchi Walk",
        "mode": "walking",
        "distance": 950,
        "duration": 720
      }
    }
  ]
}
```''',
        },
      );

      final geo = GeoReceiptProjector.projectFromReceipts([geoJsonReceipt]);
      final station = geo.resolvePlace('pl_1');
      expect(station, isNotNull);
      expect(station!.name, 'Tokyo Station');
      expect(station.lat, closeTo(35.6812, 1e-6));
      expect(station.lng, closeTo(139.7671, 1e-6));
      expect(station.coordSystem, AnswerUiCoordSystem.wgs84);
      expect(geo.resolvePlace('osm_node_42')?.id, 'pl_1');

      final route = geo.resolveRoute('rt_1');
      expect(route, isNotNull);
      expect(route!.label, 'Marunouchi Walk');
      expect(route.mode, AnswerUiNavigationMode.walking);
      expect(route.distanceMeters, 950);
      expect(route.durationSeconds, 720);
      expect(geo.resolveRoute('osm_route_1')?.id, 'rt_1');
    });

    test('rejects invalid coordinates including (0, 0) and out-of-range values',
        () {
      final receipt = _toolReceipt(
        id: 6,
        turnId: 10,
        toolName: 'mcp__amap__maps_text_search',
        data: {
          'content': jsonEncode({
            'pois': [
              {'id': 'zero', 'name': '占位点', 'location': '0,0'},
              {'id': 'oob_lat', 'name': '越界纬度', 'location': '120.1,95.5'},
              {'id': 'oob_lng', 'name': '越界经度', 'location': '181.2,30.2'},
              {'id': 'nan_str', 'name': '非法字符', 'location': 'NaN,Infinity'},
              {
                'id': 'valid',
                'name': '有效地点',
                'location': '121.4737,31.2304',
              },
            ],
          }),
        },
      );

      final geo = GeoReceiptProjector.projectFromReceipts([receipt]);
      expect(geo.resolvePlace('zero'), isNull);
      expect(geo.resolvePlace('oob_lat'), isNull);
      expect(geo.resolvePlace('oob_lng'), isNull);
      expect(geo.resolvePlace('nan_str'), isNull);

      final valid = geo.resolvePlace('pl_1');
      expect(valid, isNotNull);
      expect(valid!.name, '有效地点');
      expect(geo.resolvePlace('pl_2'), isNull);
    });

    test('safely ignores malformed JSON and plain text without throwing', () {
      final receipts = [
        _toolReceipt(
          id: 7,
          turnId: 11,
          toolName: 'mcp__deepwiki__ask',
          data: {'content': 'Plain documentation text with { broken json: ['},
        ),
        _toolReceipt(
          id: 8,
          turnId: 11,
          toolName: 'mcp__amap__maps_text_search',
          data: {'content': '{"pois": [{"name": "truncated", "location": '},
        ),
        _toolReceipt(
          id: 9,
          turnId: 11,
          toolName: 'get_current_location',
          data: {'latitude': 0, 'longitude': 0},
        ),
      ];

      final geo = GeoReceiptProjector.projectFromReceipts(receipts);
      expect(geo.isEmpty, isTrue);
    });

    test('enforces bounded caps (<=50 places, <=10 routes, <=200 route points)',
        () {
      final manyPlaces = [
        for (var i = 0; i < 65; i++)
          {
            'id': 'poi_$i',
            'name': 'Place $i',
            'lat': 30.20 + i * 0.001,
            'lng': 120.10 + i * 0.001,
          },
      ];

      // Build 12 routes, each with 450 zigzag points to exercise Douglas-Peucker simplification.
      final densePoints = [
        for (var j = 0; j < 450; j++)
          {
            'lat': 30.20 + j * 0.0005 + (j.isEven ? 0.0015 : -0.0015) * math.sin(j * 0.3),
            'lng': 120.10 + j * 0.0006,
          },
      ];
      final manyRoutes = [
        for (var r = 0; r < 12; r++)
          {
            'id': 'route_$r',
            'label': 'Route $r',
            'mode': 'driving',
            'points': densePoints,
          },
      ];

      final receipt = _toolReceipt(
        id: 10,
        turnId: 12,
        toolName: 'mcp__custom__maps',
        data: {
          'content': jsonEncode({
            'places': manyPlaces,
            'routes': manyRoutes,
          }),
        },
      );

      final geo = GeoReceiptProjector.projectFromReceipts([receipt]);

      final canonicalPlaces = geo.placesById.values.toSet();
      expect(canonicalPlaces.length, GeoReceiptProjector.maxPlacesPerTurn);
      expect(geo.resolvePlace('pl_50'), isNotNull);
      expect(geo.resolvePlace('pl_51'), isNull);

      final canonicalRoutes = geo.routesById.values.toSet();
      expect(canonicalRoutes.length, GeoReceiptProjector.maxRoutesPerTurn);
      expect(geo.resolveRoute('rt_10'), isNotNull);
      expect(geo.resolveRoute('rt_11'), isNull);

      final firstRoute = geo.resolveRoute('rt_1')!;
      expect(firstRoute.points.length, lessThanOrEqualTo(200));
      expect(firstRoute.points.length, greaterThanOrEqualTo(2));
      expect(
        firstRoute.points.first.lat,
        closeTo((densePoints.first['lat'] as num).toDouble(), 1e-6),
      );
      expect(
        firstRoute.points.last.lat,
        closeTo((densePoints.last['lat'] as num).toDouble(), 1e-6),
      );
    });

    test('AnswerMediaProjector attaches same-turn ResolvedAnswerGeo to block',
        () {
      final locationMsg = _toolReceipt(
        id: 101,
        turnId: 5,
        toolName: 'get_current_location',
        data: {
          'latitude': 30.25,
          'longitude': 120.15,
          'coordSystem': 'wgs84',
          'adminArea': {'city': '杭州市', 'district': '西湖区'},
        },
        timestamp: DateTime(2027, 1, 1, 10, 0, 1),
      );
      final otherTurnMsg = _toolReceipt(
        id: 102,
        turnId: 4,
        toolName: 'mcp__amap__maps_text_search',
        data: {
          'content': jsonEncode({
            'pois': [
              {'id': 'old', 'name': '旧回合地点', 'location': '120.1,30.2'},
            ],
          }),
        },
        timestamp: DateTime(2027, 1, 1, 9, 59, 0),
      );
      final answerMsg = ChatMessage(
        id: 103,
        text: '''行程地图：
```ui
root = MapView(["pl_current"])
```''',
        role: MessageRole.assistant,
        timestamp: DateTime(2027, 1, 1, 10, 0, 5),
        status: MessageStatus.completed,
        contentType: MessageContentType.plainText,
        payloadJson: {'agentTurnId': 5, 'isFinalAnswer': true},
      );

      final block = AssistantTurnBlock(
        id: 'final:5',
        turnId: '5',
        type: AssistantTurnBlockType.finalResponse,
        sequence: 1,
        createdAt: answerMsg.timestamp,
        updatedAt: answerMsg.timestamp,
        text: answerMsg.text,
        payload: {'sourceMessageId': 103, 'isFinalAnswer': true},
      );

      final projector = AnswerMediaProjector(
        messages: [otherTurnMsg, locationMsg, answerMsg],
        artifactBlocks: const [],
      );
      final projected = projector.projectSaved([block]);
      expect(projected, hasLength(1));
      expect(projected.single.answerGeo.resolvePlace('pl_current'), isNotNull);
      expect(projected.single.answerGeo.resolvePlace('old'), isNull);
    });
  });
}
