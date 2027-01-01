import 'package:ai_chat/models/mcp/remote_mcp_server.dart';
import 'package:ai_chat/services/mcp/curated_mcp_presets.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('CuratedMcpPresets', () {
    test('provides valid Amap and Baidu Map presets without hardcoded secrets',
        () {
      expect(CuratedMcpPresets.all, hasLength(2));
      expect(CuratedMcpPresets.findById('amap_mcp'), CuratedMcpPresets.amap);
      expect(
        CuratedMcpPresets.findById('baidu_map_mcp'),
        CuratedMcpPresets.baiduMap,
      );
      expect(CuratedMcpPresets.findById('missing_preset'), isNull);

      expect(CuratedMcpPresets.amap.endpointUrl, 'https://mcp.amap.com/mcp');
      expect(CuratedMcpPresets.amap.authMode, RemoteMcpAuthMode.queryParam);
      expect(CuratedMcpPresets.amap.authQueryParamName, 'key');
      expect(CuratedMcpPresets.amap.defaultCoordSystem, 'gcj02');

      expect(
        CuratedMcpPresets.baiduMap.endpointUrl,
        'https://mcp.map.baidu.com/mcp',
      );
      expect(CuratedMcpPresets.baiduMap.authMode, RemoteMcpAuthMode.queryParam);
      expect(CuratedMcpPresets.baiduMap.authQueryParamName, 'ak');
      expect(CuratedMcpPresets.baiduMap.defaultCoordSystem, 'bd09');

      for (final preset in CuratedMcpPresets.all) {
        final uri = Uri.parse(preset.endpointUrl);
        expect(uri.scheme, 'https');
        expect(uri.hasQuery, isFalse);
        expect(uri.userInfo, isEmpty);
        expect(
          RemoteMcpServerConfig.validateEndpointUrl(
            preset.endpointUrl,
            authMode: preset.authMode,
            authQueryParamName: preset.authQueryParamName,
          ),
          isNull,
        );
        if (preset.authMode == RemoteMcpAuthMode.queryParam) {
          expect(
            RemoteMcpServerConfig.validateAuthQueryParamName(
              preset.authQueryParamName ?? '',
            ),
            isNull,
          );
        }
        expect(preset.name.trim(), isNotEmpty);
        expect(preset.subtitle.trim(), isNotEmpty);
        expect(preset.providerLabel.trim(), isNotEmpty);
        expect(preset.secretLabel.trim(), isNotEmpty);
        expect(preset.setupHint.trim(), isNotEmpty);
        expect(preset.freeTierNote.trim(), isNotEmpty);
        expect(preset.iconName.trim(), isNotEmpty);
      }
    });

    test('matches configured servers by normalized origin and path', () {
      const configuredAmap = RemoteMcpServerConfig(
        id: 'mcp_1',
        name: '我的高德地图',
        endpointUrl: 'https://mcp.amap.com/mcp/',
        authMode: RemoteMcpAuthMode.queryParam,
        authQueryParamName: 'key',
        authSecret: 'user-secret',
        connected: true,
        connectionRevision: 'rev1',
      );
      const unrelated = RemoteMcpServerConfig(
        id: 'mcp_2',
        name: 'Other Server',
        endpointUrl: 'https://mcp.example.com/mcp',
      );

      expect(CuratedMcpPresets.amap.matchesServer(configuredAmap), isTrue);
      expect(CuratedMcpPresets.baiduMap.matchesServer(configuredAmap), isFalse);
      expect(CuratedMcpPresets.matchServer(configuredAmap),
          CuratedMcpPresets.amap);
      expect(CuratedMcpPresets.matchServer(unrelated), isNull);
      expect(
        CuratedMcpPresets.findConfiguredServer(
          CuratedMcpPresets.amap,
          const [unrelated, configuredAmap],
        ),
        configuredAmap,
      );
      expect(
        CuratedMcpPresets.findConfiguredServer(
          CuratedMcpPresets.baiduMap,
          const [unrelated, configuredAmap],
        ),
        isNull,
      );
    });
  });
}
