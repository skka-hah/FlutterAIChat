import 'package:ai_chat/models/chat_message.dart';
import 'package:ai_chat/models/tool/tool_definition.dart';
import 'package:ai_chat/models/tool/tool_result.dart';
import 'package:ai_chat/services/location/geo_coord_transform.dart';
import 'package:ai_chat/services/location/host_location_service.dart';
import 'package:ai_chat/services/prompt/prompt_locale.dart';
import 'package:ai_chat/tools/core/tool_execution_context.dart';
import 'package:ai_chat/tools/handlers/get_current_location_tool_handler.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  final fixedNow = DateTime.utc(2027, 1, 1, 2, 45);

  group('GetCurrentLocationToolHandler definition & normalization', () {
    test('declares android/ios platform gate, confirmation, and structured schema',
        () {
      final handler = GetCurrentLocationToolHandler(
        locationReader: ({
          precision = LocationPrecision.coarse,
          allowPermissionPrompt = true,
          includeAdminArea = true,
          timeout = HostLocationService.defaultTimeout,
          cancelTrigger,
          isOwnerActive,
        }) async =>
            const LocationReadOutcome(status: LocationReadStatus.unavailable),
      );

      final def = handler.definition;
      expect(def.name, 'get_current_location');
      expect(def.supportedPlatforms, ['android', 'ios']);
      expect(def.requiresConfirmation, isTrue);
      expect(def.requiresBoundApproval, isTrue);
      expect(def.resolvedRuntimeKind, ToolRuntimeKind.requiresConfirmation);
      expect(def.isConcurrencySafe, isFalse);
      expect(def.resolveDescriptionForModel(PromptLocale.english), isNotEmpty);
      expect(def.resolveDescriptionForModel(PromptLocale.chinese), isNotEmpty);

      final schema = def.toPlannerJsonSchema();
      final props = schema['properties'] as Map<String, dynamic>;
      expect((props['precision'] as Map)['enum'], ['coarse', 'precise']);
      expect(props.containsKey('reason'), isTrue);
      expect(props.containsKey('includeAdminArea'), isTrue);
    });

    test('normalizes defaults, trims reason, and rejects invalid arguments',
        () async {
      final handler = GetCurrentLocationToolHandler(
        locationReader: ({
          precision = LocationPrecision.coarse,
          allowPermissionPrompt = true,
          includeAdminArea = true,
          timeout = HostLocationService.defaultTimeout,
          cancelTrigger,
          isOwnerActive,
        }) async =>
            const LocationReadOutcome(status: LocationReadStatus.unavailable),
      );

      final defaults = await handler.normalizeArguments(
        rawArguments: const {},
        userMessage: '附近有什么咖啡馆',
        history: const <ChatMessage>[],
        now: fixedNow,
      );
      expect(defaults.isValid, isTrue);
      expect(defaults.normalizedArguments, {
        'precision': 'coarse',
        'includeAdminArea': true,
      });

      final withReason = await handler.normalizeArguments(
        rawArguments: {
          'precision': 'precise',
          'reason': '  规划从当前位置出发的\n步行路线  ',
          'includeAdminArea': false,
        },
        userMessage: '导航到虹桥站',
        history: const <ChatMessage>[],
        now: fixedNow,
      );
      expect(withReason.isValid, isTrue);
      expect(withReason.normalizedArguments, {
        'precision': 'precise',
        'reason': '规划从当前位置出发的 步行路线',
        'includeAdminArea': false,
      });

      final invalidPrecision = await handler.normalizeArguments(
        rawArguments: {'precision': 'exact'},
        userMessage: '我在哪',
        history: const <ChatMessage>[],
        now: fixedNow,
      );
      expect(invalidPrecision.isValid, isFalse);
      expect(invalidPrecision.errorCode, 'invalid_precision');

      final invalidAdminFlag = await handler.normalizeArguments(
        rawArguments: {'includeAdminArea': 'yes'},
        userMessage: '我在哪',
        history: const <ChatMessage>[],
        now: fixedNow,
      );
      expect(invalidAdminFlag.isValid, isFalse);
      expect(invalidAdminFlag.errorCode, 'invalid_include_admin_area');
    });
  });

  group('GetCurrentLocationToolHandler execution', () {
    test('returns ephemeral structured location payload and flags coarse downgrade',
        () async {
      LocationPrecision? receivedPrecision;
      final handler = GetCurrentLocationToolHandler(
        locationReader: ({
          precision = LocationPrecision.coarse,
          allowPermissionPrompt = true,
          includeAdminArea = true,
          timeout = HostLocationService.defaultTimeout,
          cancelTrigger,
          isOwnerActive,
        }) async {
          receivedPrecision = precision;
          return LocationReadOutcome(
            status: LocationReadStatus.ok,
            snapshot: LocationSnapshot(
              coordinate: const GeoCoordinate(
                latitude: 31.23,
                longitude: 121.47,
                coordSystem: GeoCoordSystem.wgs84,
              ),
              effectivePrecision: LocationPrecision.coarse,
              accuracyMeters: 1200.0,
              capturedAt: fixedNow,
              adminArea: const LocationAdminArea(
                countryCode: 'CN',
                country: '中国',
                province: '上海市',
                city: '上海市',
                district: '黄浦区',
              ),
            ),
          );
        },
      );

      final result = await handler.execute(
        ToolExecutionContext(
          groupId: 1,
          toolName: GetCurrentLocationToolHandler.toolName,
          arguments: const {
            'precision': 'precise',
            'reason': '查找附近步行可达的咖啡馆',
            'includeAdminArea': true,
          },
          history: const <ChatMessage>[],
          now: fixedNow,
        ),
      );

      expect(receivedPrecision, LocationPrecision.precise);
      expect(result.status, ToolExecutionStatus.success);
      expect(result.data['ephemeral'], isTrue);
      expect(result.data['status'], 'ok');
      expect(result.data['requestedPrecision'], 'precise');
      expect(result.data['effectivePrecision'], 'coarse');
      expect(result.data['downgradedToCoarse'], isTrue);
      expect(result.data['latitude'], 31.23);
      expect(result.data['longitude'], 121.47);
      expect(result.data['coordSystem'], 'wgs84');
      expect(result.data['adminArea'], {
        'countryCode': 'CN',
        'country': '中国',
        'province': '上海市',
        'city': '上海市',
        'district': '黄浦区',
      });
      expect(result.summary, contains('上海市 黄浦区'));
    });

    test('returns failure with normalized wire code and ephemeral flag on errors',
        () async {
      final statuses = <LocationReadStatus>[
        LocationReadStatus.permissionDenied,
        LocationReadStatus.permissionPermanentlyDenied,
        LocationReadStatus.locationServicesDisabled,
        LocationReadStatus.timeout,
        LocationReadStatus.unavailable,
        LocationReadStatus.failed,
      ];

      for (final status in statuses) {
        final handler = GetCurrentLocationToolHandler(
          locationReader: ({
            precision = LocationPrecision.coarse,
            allowPermissionPrompt = true,
            includeAdminArea = true,
            timeout = HostLocationService.defaultTimeout,
            cancelTrigger,
            isOwnerActive,
          }) async =>
              LocationReadOutcome(status: status),
        );

        final result = await handler.execute(
          ToolExecutionContext(
            groupId: 1,
            toolName: GetCurrentLocationToolHandler.toolName,
            arguments: const {'precision': 'coarse'},
            history: const <ChatMessage>[],
            now: fixedNow,
          ),
        );

        expect(result.status, ToolExecutionStatus.failure);
        expect(result.errorMessage, status.wireValue);
        expect(result.data['ephemeral'], isTrue);
        expect(result.data['status'], status.wireValue);
      }
    });

    test('stops before invoking reader when turn cancellation is already requested',
        () async {
      var invoked = false;
      final handler = GetCurrentLocationToolHandler(
        locationReader: ({
          precision = LocationPrecision.coarse,
          allowPermissionPrompt = true,
          includeAdminArea = true,
          timeout = HostLocationService.defaultTimeout,
          cancelTrigger,
          isOwnerActive,
        }) async {
          invoked = true;
          return const LocationReadOutcome(status: LocationReadStatus.failed);
        },
      );

      final result = await handler.execute(
        ToolExecutionContext(
          groupId: 1,
          toolName: GetCurrentLocationToolHandler.toolName,
          arguments: const {'precision': 'coarse'},
          history: const <ChatMessage>[],
          now: fixedNow,
          isCancellationRequested: () => true,
        ),
      );

      expect(invoked, isFalse);
      expect(result.status, ToolExecutionStatus.failure);
      expect(result.errorMessage, 'cancelled');
      expect(result.data['ephemeral'], isTrue);
    });
  });
}
