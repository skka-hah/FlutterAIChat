import 'package:ai_chat/bootstrap/runtime_host_services.dart';
import 'package:ai_chat/database/database_helper.dart';
import 'package:ai_chat/repositories/chat_turn_repository.dart';
import 'package:ai_chat/services/agent_run_manager.dart';
import 'package:ai_chat/services/assistant_task_service.dart';
import 'package:ai_chat/storage/chat_storage.dart';
import 'package:ai_chat/storage/web_chat_storage.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as path;
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import '../testing/testing.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(() {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
  });

  Future<DatabaseHelper> createStorage() async {
    final filename =
        'assistant-bootstrap-${DateTime.now().microsecondsSinceEpoch}.db';
    final storage = DatabaseHelper(databaseName: filename);
    final db = await storage.database;
    addTearDown(() async {
      if (db.isOpen) await db.close();
      await databaseFactory.deleteDatabase(
        path.join(await getDatabasesPath(), filename),
      );
    });
    return storage;
  }

  Future<AssistantTaskService?> compose(
    ChatStorage storage, {
    bool enabled = true,
  }) =>
      buildRuntimeAssistantTaskService(
        enabled: enabled,
        storage: storage,
        turns: ChatTurnRepository(storage),
        runs: AgentRunManager(),
        dispatch: ({
          required groupId,
          required requestId,
          required prompt,
          attachments = const [],
        }) async {
          fail('Opening or restoring the assistant must not dispatch work.');
        },
      );

  for (final platform in [
    TargetPlatform.iOS,
    TargetPlatform.android,
    TargetPlatform.macOS,
  ]) {
    test('Standard composes and restores the assistant on ${platform.name}',
        () async {
      debugDefaultTargetPlatformOverride = platform;
      addTearDown(() => debugDefaultTargetPlatformOverride = null);
      final storage = await createStorage();
      final assistant = (await compose(storage))!;
      addTearDown(assistant.dispose);
      expect(assistant.homeGroupId, isNull);
      final home = await assistant.openHome();
      expect(home.id, isNotNull);

      final restored = (await compose(storage))!;
      addTearDown(restored.dispose);
      expect(restored.homeGroupId, home.id);
      expect(await storage.getAllGroups(), hasLength(1));
    });
  }

  test('a product that leaves the assistant disabled does not create its home',
      () async {
    final storage = await createStorage();
    expect(await compose(storage, enabled: false), isNull);
    expect(await storage.getAllGroups(), isEmpty);
  });

  test('Standard composes and restores the assistant and profile on Web',
      () async {
    SharedPreferences.setMockInitialValues({});
    final preferences = await SharedPreferences.getInstance();
    final storage = WebChatStorage(preferences);
    final assistant = (await compose(storage))!;
    addTearDown(assistant.dispose);
    expect(assistant.homeGroupId, isNull);
    final home = await assistant.openHome();
    expect(home.id, isNotNull);

    final restored = (await compose(storage))!;
    addTearDown(restored.dispose);
    expect(restored.homeGroupId, home.id);
    expect(await storage.getAllGroups(), hasLength(1));

    final profileStore = buildRuntimeAssistantProfileStore(
      isWeb: true,
      assistant: restored,
      preferences: preferences,
    )!;
    final initial = await profileStore.read();
    final updated = await profileStore.save(
      '简洁回复，突出结论。',
      expectedRevision: initial.revision,
    );
    expect((await profileStore.read()).text, updated.text);
  });

  test('an unsupported storage implementation leaves the assistant unavailable',
      () async {
    final storage = FakeChatStorage();
    expect(await compose(storage), isNull);
    SharedPreferences.setMockInitialValues({});
    expect(
      buildRuntimeAssistantProfileStore(
        isWeb: true,
        assistant: null,
        preferences: await SharedPreferences.getInstance(),
      ),
      isNull,
    );
  });
}
