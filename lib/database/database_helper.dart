import 'dart:convert';

import 'package:sqflite/sqflite.dart';
import 'package:path/path.dart';
import '../models/agent/chat_turn_step.dart';
import '../models/artifact/artifact_record.dart';
import '../models/chat/chat_attachment.dart';
import '../models/chat_event.dart';
import '../models/chat_message.dart';
import '../models/response/message_content_type.dart';
import '../models/chat_group.dart';
import '../models/chat_turn.dart';
import '../storage/question_answer_deletion.dart';
import '../models/session/session_context_snapshot.dart';
import '../models/session/session_runtime_config.dart';
import '../models/session/session_runtime_marker.dart';
import '../models/tool/tool_result.dart';
import '../storage/local_chat_history.dart';
import '../storage/turn_event_reader.dart';
import '../utils/logger.dart';

class DatabaseHelper with LocalChatHistory implements TurnEventReader {
  static const String _tag = 'DatabaseHelper';
  static const int schemaVersion = 27;
  static final DatabaseHelper _instance = DatabaseHelper._internal();
  final String _databaseName;
  Database? _database;
  Future<Database>? _openingDatabase;
  bool _ftsTrigramAvailable = false;

  factory DatabaseHelper({String databaseName = 'chat_history.db'}) {
    if (databaseName == 'chat_history.db') {
      return _instance;
    }
    return DatabaseHelper._named(databaseName);
  }

  DatabaseHelper._internal() : _databaseName = 'chat_history.db';

  DatabaseHelper._named(this._databaseName);

  Future<Database> get database {
    final existing = _database;
    if (existing != null && existing.isOpen) {
      return Future<Database>.value(existing);
    }
    _database = null;
    final pending = _openingDatabase;
    if (pending != null) return pending;
    Logger.i(_tag, '初始化数据库...');
    late final Future<Database> opening;
    opening = _initDatabase().then((db) {
      if (identical(_openingDatabase, opening)) {
        _database = db;
        _openingDatabase = null;
      }
      return db;
    }, onError: (Object error, StackTrace stackTrace) {
      if (identical(_openingDatabase, opening)) {
        _openingDatabase = null;
      }
      Error.throwWithStackTrace(error, stackTrace);
    });
    _openingDatabase = opening;
    return opening;
  }

  Future<void> close() async {
    final pending = _openingDatabase;
    _openingDatabase = null;
    Database? db = _database;
    _database = null;
    if (db == null && pending != null) {
      try {
        db = await pending;
      } catch (_) {
        return;
      }
    }
    if (db != null && db.isOpen) {
      await db.close();
    }
  }

  Future<Database> _initDatabase() async {
    try {
      String path = join(await getDatabasesPath(), _databaseName);
      Logger.d(_tag, '数据库路径: $path');

      return await openDatabase(
        path,
        version: schemaVersion,
        onConfigure: (db) => db.execute('PRAGMA foreign_keys = ON'),
        // Install the seek index for existing as well as newly created stores.
        onOpen: (db) async {
          await db.execute(
            'CREATE INDEX IF NOT EXISTS idx_messages_group_time '
            'ON messages(group_id, timestamp, id)',
          );
          await db.execute(
            'CREATE INDEX IF NOT EXISTS idx_message_attachments_message_id '
            'ON message_attachments(message_id)',
          );
          final indexedTables = (await db.rawQuery(
            "SELECT name FROM sqlite_master WHERE type = 'table' "
            "AND name IN ('chat_turns', 'personal_tasks')",
          ))
              .map((row) => row['name'])
              .toSet();
          if (indexedTables.contains('chat_turns')) {
            await db.execute(
              'CREATE INDEX IF NOT EXISTS idx_chat_turns_group_status '
              'ON chat_turns(group_id, status)',
            );
          }
          if (indexedTables.contains('personal_tasks')) {
            await db.execute(
              'CREATE INDEX IF NOT EXISTS idx_personal_tasks_status_window '
              'ON personal_tasks(status, expires_at, run_at)',
            );
          }
          await _ensureMessageSearchFts(db);
        },
        onCreate: (Database db, int version) async {
          Logger.i(_tag, '创建数据库表...');
          // 创建分组表
          await db.execute('''
            CREATE TABLE chat_groups (
              id INTEGER PRIMARY KEY AUTOINCREMENT,
              title TEXT NOT NULL,
              created_at INTEGER NOT NULL,
              last_message_at INTEGER NOT NULL,
              system_prompt TEXT,
              is_summarized INTEGER NOT NULL DEFAULT 0,
              workspace_id TEXT,
              backend_id TEXT NOT NULL DEFAULT 'local_agent',
              backend_session_id TEXT
            )
          ''');

          // 创建消息表，添加group_id字段
          await db.execute('''
            CREATE TABLE messages (
              id INTEGER PRIMARY KEY AUTOINCREMENT,
              group_id INTEGER NOT NULL,
              text TEXT NOT NULL,
              role TEXT NOT NULL,
              timestamp INTEGER NOT NULL,
              status TEXT NOT NULL DEFAULT 'initial',
              reasoning_content TEXT,
              content_type TEXT NOT NULL DEFAULT 'plainText',
              payload_json TEXT,
              reference_json TEXT,
              FOREIGN KEY (group_id) REFERENCES chat_groups (id) ON DELETE CASCADE
            )
          ''');
          await _createAgentLoopTables(db);
          await _createArtifactRegistryTable(db);
          await _createSessionContextSnapshotTable(db);
          await _createSessionRuntimeConfigTable(db);
          await _createSessionRuntimeMarkerTable(db);
          await _createMessageAttachmentsTable(db);
          await _createPersonalTasksTable(db);
          await _createAssistantTaskTables(db);
          await _createMessageIndexTables(db);
          Logger.i(_tag, '数据库表创建成功');
        },
        onUpgrade: (Database db, int oldVersion, int newVersion) async {
          if (oldVersion < 18) {
            await db.execute('DROP TABLE IF EXISTS message_attachments');
            await db.execute('DROP TABLE IF EXISTS session_runtime_markers');
            await db.execute('DROP TABLE IF EXISTS session_runtime_configs');
            await db.execute('DROP TABLE IF EXISTS session_context_snapshots');
            await db.execute('DROP TABLE IF EXISTS artifact_registry');
            await db.execute('DROP TABLE IF EXISTS chat_events');
            await db.execute('DROP TABLE IF EXISTS chat_turn_steps');
            await db.execute('DROP TABLE IF EXISTS chat_turns');
            await db.execute('DROP TABLE IF EXISTS messages');
            await db.execute('DROP TABLE IF EXISTS chat_groups');

            await db.execute('''
              CREATE TABLE chat_groups (
                id INTEGER PRIMARY KEY AUTOINCREMENT,
                title TEXT NOT NULL,
                created_at INTEGER NOT NULL,
                last_message_at INTEGER NOT NULL,
                system_prompt TEXT,
                is_summarized INTEGER NOT NULL DEFAULT 0,
                workspace_id TEXT,
                backend_id TEXT NOT NULL DEFAULT 'local_agent',
                backend_session_id TEXT
              )
            ''');
            await db.execute('''
              CREATE TABLE messages (
                id INTEGER PRIMARY KEY AUTOINCREMENT,
                group_id INTEGER NOT NULL,
                text TEXT NOT NULL,
                role TEXT NOT NULL,
                timestamp INTEGER NOT NULL,
                status TEXT NOT NULL DEFAULT 'initial',
                reasoning_content TEXT,
                content_type TEXT NOT NULL DEFAULT 'plainText',
                payload_json TEXT,
                reference_json TEXT,
                FOREIGN KEY (group_id) REFERENCES chat_groups (id) ON DELETE CASCADE
              )
            ''');
            await _createAgentLoopTables(db);
            await _createArtifactRegistryTable(db);
            await _createSessionContextSnapshotTable(db);
            await _createSessionRuntimeConfigTable(db);
            await _createSessionRuntimeMarkerTable(db);
            await _createMessageAttachmentsTable(db);
            await _createPersonalTasksTable(db);
            await _createAssistantTaskTables(db);
            await _createMessageIndexTables(db);
            return;
          }
          if (oldVersion < 19) {
            await db.execute(
              "ALTER TABLE chat_groups ADD COLUMN backend_id TEXT NOT NULL DEFAULT 'local_agent'",
            );
            await db.execute(
              'ALTER TABLE chat_groups ADD COLUMN backend_session_id TEXT',
            );
          }
          if (oldVersion < 20) {
            await _createMessageAttachmentsTable(db);
            await _createSessionRuntimeConfigTable(db);
            final columns =
                await db.rawQuery('PRAGMA table_info(session_runtime_configs)');
            if (!columns
                .any((column) => column['name'] == 'reasoning_effort')) {
              await db.execute(
                'ALTER TABLE session_runtime_configs ADD COLUMN reasoning_effort TEXT',
              );
            }
          }
          if (oldVersion < 21) {
            await _createPersonalTasksTable(db);
          } else if (oldVersion < 22) {
            await db.execute(
                'ALTER TABLE personal_tasks ADD COLUMN request_key TEXT');
            await _createPersonalTaskRequestIndex(db);
          }
          if (oldVersion >= 21 && oldVersion < 23) {
            await db.execute('ALTER TABLE personal_tasks ADD COLUMN '
                'result_turn_id INTEGER REFERENCES chat_turns(id) ON DELETE SET NULL');
          }
          if (oldVersion < 24) {
            await _createAssistantTaskTables(db);
          }
          if (oldVersion < 25) {
            await _createMessageIndexTables(db);
            await _backfillMessageIndexes(db);
          }
          if (oldVersion >= 21 && oldVersion < 26) {
            final columns =
                await db.rawQuery('PRAGMA table_info(personal_tasks)');
            if (!columns.any((column) => column['name'] == 'recurrence')) {
              await db.execute(
                "ALTER TABLE personal_tasks ADD COLUMN recurrence TEXT NOT NULL DEFAULT 'once'",
              );
            }
          }
          if (oldVersion >= 24 && oldVersion < 27) {
            final columns =
                await db.rawQuery('PRAGMA table_info(assistant_task_requests)');
            if (!columns.any((column) => column['name'] == 'attachments_json')) {
              await db.execute(
                'ALTER TABLE assistant_task_requests ADD COLUMN attachments_json TEXT',
              );
            }
          }
        },
      );
    } catch (e, stackTrace) {
      Logger.e(_tag, '初始化数据库失败', e);
      Logger.e(_tag, '堆栈跟踪', stackTrace);
      rethrow;
    }
  }

  Future<void> _createAgentLoopTables(Database db) async {
    await db.execute('''
      CREATE TABLE chat_turns (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        group_id INTEGER NOT NULL,
        status TEXT NOT NULL,
        user_input TEXT NOT NULL,
        goal_summary TEXT,
        iteration_count INTEGER NOT NULL DEFAULT 0,
        tool_call_count INTEGER NOT NULL DEFAULT 0,
        provider_style TEXT,
        model_name TEXT,
        provider_state_json TEXT,
        final_response_text TEXT,
        stop_reason TEXT,
        error_message TEXT,
        created_at INTEGER NOT NULL,
        updated_at INTEGER NOT NULL,
        completed_at INTEGER,
        FOREIGN KEY (group_id) REFERENCES chat_groups (id) ON DELETE CASCADE
      )
    ''');
    await db.execute('''
      CREATE TABLE chat_turn_steps (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        turn_id INTEGER NOT NULL,
        step_index INTEGER NOT NULL,
        provider_response_id TEXT,
        provider_call_id TEXT,
        tool_name TEXT NOT NULL,
        tool_args_json TEXT NOT NULL,
        status TEXT NOT NULL,
        result_summary TEXT,
        result_json TEXT,
        error_code TEXT,
        created_at INTEGER NOT NULL,
        updated_at INTEGER NOT NULL,
        completed_at INTEGER,
        FOREIGN KEY (turn_id) REFERENCES chat_turns (id) ON DELETE CASCADE
      )
    ''');
    await db.execute('''
      CREATE TABLE chat_events (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        turn_id INTEGER NOT NULL,
        group_id INTEGER NOT NULL,
        sequence INTEGER NOT NULL,
        event_type TEXT NOT NULL,
        role TEXT,
        status TEXT,
        content TEXT,
        payload_json TEXT,
        created_at INTEGER NOT NULL,
        FOREIGN KEY (turn_id) REFERENCES chat_turns (id) ON DELETE CASCADE,
        FOREIGN KEY (group_id) REFERENCES chat_groups (id) ON DELETE CASCADE
      )
    ''');
    await db.execute('''
      CREATE UNIQUE INDEX idx_chat_turn_steps_turn_id_step_index
      ON chat_turn_steps(turn_id, step_index)
    ''');
    await db.execute('''
      CREATE UNIQUE INDEX idx_chat_events_turn_id_sequence
      ON chat_events(turn_id, sequence)
    ''');
    await db.execute('''
      CREATE INDEX idx_chat_turns_group_id_created_at
      ON chat_turns(group_id, created_at DESC)
    ''');
    await db.execute('''
      CREATE INDEX idx_chat_events_group_id_created_at
      ON chat_events(group_id, created_at DESC)
    ''');
    await db.execute('''
      CREATE INDEX IF NOT EXISTS idx_chat_turns_group_status
      ON chat_turns(group_id, status)
    ''');
  }

  Future<void> _createPersonalTasksTable(Database db) async {
    await db.execute('''
      CREATE TABLE personal_tasks (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        revision INTEGER NOT NULL DEFAULT 1,
        title TEXT NOT NULL,
        prompt TEXT NOT NULL,
        model_json TEXT NOT NULL,
        run_at INTEGER NOT NULL,
        expires_at INTEGER NOT NULL CHECK (expires_at > run_at),
        status TEXT NOT NULL,
        recurrence TEXT NOT NULL DEFAULT 'once',
        enqueued_at INTEGER,
        result_group_id INTEGER UNIQUE,
        failure_code TEXT,
        request_key TEXT,
        result_turn_id INTEGER REFERENCES chat_turns(id) ON DELETE SET NULL,
        FOREIGN KEY (result_group_id) REFERENCES chat_groups (id) ON DELETE SET NULL
      )
    ''');
    await _createPersonalTaskRequestIndex(db);
    await db.execute(
      'CREATE INDEX IF NOT EXISTS idx_personal_tasks_status_window '
      'ON personal_tasks(status, expires_at, run_at)',
    );
  }

  Future<void> _createPersonalTaskRequestIndex(Database db) => db.execute(
      'CREATE UNIQUE INDEX idx_personal_tasks_request ON personal_tasks(request_key)');

  Future<void> _createAssistantTaskTables(Database db) async {
    // A prior install can leave these tables present while the reported
    // schema version is still below 24. Keep the saved homes and requests.
    await db.execute('''
      CREATE TABLE IF NOT EXISTS assistant_home (
        id INTEGER PRIMARY KEY CHECK (id = 1),
        group_id INTEGER NOT NULL UNIQUE
          REFERENCES chat_groups(id) ON DELETE CASCADE
      )
    ''');
    await db.execute('''
      CREATE TABLE IF NOT EXISTS assistant_tasks (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        assistant_group_id INTEGER NOT NULL
          REFERENCES assistant_home(group_id) ON DELETE CASCADE,
        group_id INTEGER UNIQUE REFERENCES chat_groups(id) ON DELETE SET NULL,
        title TEXT NOT NULL
      )
    ''');
    await db.execute('''
      CREATE TABLE IF NOT EXISTS assistant_task_requests (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        task_id INTEGER NOT NULL REFERENCES assistant_tasks(id) ON DELETE CASCADE,
        source_turn_id INTEGER REFERENCES chat_turns(id) ON DELETE SET NULL,
        source_step_id INTEGER UNIQUE
          REFERENCES chat_turn_steps(id) ON DELETE SET NULL,
        turn_id INTEGER REFERENCES chat_turns(id) ON DELETE SET NULL,
        prompt TEXT NOT NULL,
        attachments_json TEXT,
        state TEXT NOT NULL CHECK (state IN ('queued', 'dispatched', 'interrupted'))
      )
    ''');
    await db.execute('''
      CREATE INDEX IF NOT EXISTS idx_assistant_tasks_home
      ON assistant_tasks(assistant_group_id)
    ''');
    await db.execute('''
      CREATE INDEX IF NOT EXISTS idx_assistant_requests_task
      ON assistant_task_requests(task_id, id)
    ''');
  }

  Future<void> _createMessageIndexTables(DatabaseExecutor db) async {
    await db.execute('''
      CREATE TABLE IF NOT EXISTS message_search_index (
        message_id INTEGER PRIMARY KEY
          REFERENCES messages(id) ON DELETE CASCADE,
        group_id INTEGER NOT NULL
          REFERENCES chat_groups(id) ON DELETE CASCADE,
        role TEXT NOT NULL,
        timestamp INTEGER NOT NULL,
        search_text TEXT NOT NULL
      )
    ''');
    await db.execute('''
      CREATE INDEX IF NOT EXISTS idx_message_search_time
      ON message_search_index(timestamp DESC, message_id DESC)
    ''');
    await db.execute('''
      CREATE INDEX IF NOT EXISTS idx_message_search_group_time
      ON message_search_index(group_id, timestamp DESC, message_id DESC)
    ''');
    await db.execute('''
      CREATE TABLE IF NOT EXISTS message_tool_result_index (
        message_id INTEGER PRIMARY KEY
          REFERENCES messages(id) ON DELETE CASCADE,
        group_id INTEGER NOT NULL
          REFERENCES chat_groups(id) ON DELETE CASCADE,
        tool_name TEXT NOT NULL,
        status TEXT NOT NULL,
        timestamp INTEGER NOT NULL
      )
    ''');
    await db.execute('''
      CREATE INDEX IF NOT EXISTS idx_tool_result_group_tool_time
      ON message_tool_result_index(group_id, tool_name, timestamp, message_id)
    ''');
    await db.execute('''
      CREATE INDEX IF NOT EXISTS idx_tool_result_tool_status_group
      ON message_tool_result_index(tool_name, status, group_id)
    ''');
  }

  Future<void> _ensureMessageSearchFts(Database db) async {
    try {
      final hasIndex = (await db.rawQuery(
        "SELECT 1 FROM sqlite_master WHERE type = 'table' AND name = 'message_search_index'",
      ))
          .isNotEmpty;
      if (!hasIndex) {
        _ftsTrigramAvailable = false;
        return;
      }
      await db.execute(
        "CREATE VIRTUAL TABLE IF NOT EXISTS message_search_fts "
        "USING fts5(search_text, tokenize='trigram')",
      );
      _ftsTrigramAvailable = true;
      final indexCount = Sqflite.firstIntValue(
            await db.rawQuery('SELECT COUNT(*) FROM message_search_index'),
          ) ??
          0;
      final ftsCount = Sqflite.firstIntValue(
            await db.rawQuery('SELECT COUNT(*) FROM message_search_fts'),
          ) ??
          0;
      if (indexCount != ftsCount) {
        await db.transaction((tx) async {
          await tx.execute('DELETE FROM message_search_fts');
          await tx.execute(
            'INSERT INTO message_search_fts(rowid, search_text) '
            'SELECT message_id, search_text FROM message_search_index',
          );
        });
      }
    } catch (_) {
      _ftsTrigramAvailable = false;
    }
  }

  /// Rebuilds the derived search and tool-result index tables from `messages`.
  Future<void> rebuildMessageIndexes() async {
    final db = await database;
    await db.transaction((tx) async {
      await _backfillMessageIndexes(tx);
    });
  }

  Future<void> _backfillMessageIndexes(DatabaseExecutor db) async {
    final existingTables = (await db.rawQuery(
      "SELECT name FROM sqlite_master WHERE type = 'table' "
      "AND name IN ('messages', 'chat_groups')",
    ))
        .map((row) => row['name'])
        .toSet();
    if (!existingTables.contains('messages') ||
        !existingTables.contains('chat_groups')) {
      return;
    }
    await db.delete('message_search_index');
    await db.delete('message_tool_result_index');
    if (_ftsTrigramAvailable) {
      await db.execute('DELETE FROM message_search_fts');
    }
    final cursor = await db.queryCursor(
      'messages',
      columns: LocalChatHistory.searchColumns,
      bufferSize: 128,
    );
    try {
      while (await cursor.moveNext()) {
        await _syncMessageRowIndexes(db, cursor.current);
      }
    } finally {
      await cursor.close();
    }
  }

  static ({String toolName, String status})? _toolResultIndexEntry(
      Map<String, dynamic> row) {
    if (row['role'] != MessageRole.assistant.name ||
        row['content_type'] != MessageContentType.toolResult.wireName) {
      return null;
    }
    final rawPayload = row['payload_json'];
    Map<String, dynamic>? payload;
    if (rawPayload is Map<String, dynamic>) {
      payload = rawPayload;
    } else if (rawPayload is String && rawPayload.isNotEmpty) {
      try {
        final decoded = jsonDecode(rawPayload);
        if (decoded is Map<String, dynamic>) payload = decoded;
      } catch (_) {
        return null;
      }
    }
    if (payload == null) return null;
    final toolName = payload['toolName'];
    if (toolName is! String || toolName.isEmpty) return null;
    final status = payload['status']?.toString() ?? '';
    return (toolName: toolName, status: status);
  }

  Future<void> _syncMessageRowIndexes(
    DatabaseExecutor db,
    Map<String, dynamic> row,
  ) async {
    final messageId = row['id'] as int;
    final groupId = row['group_id'] as int;
    final timestamp = row['timestamp'] as int;
    final searchable = LocalChatHistory.searchBody(row);
    if (searchable != null) {
      final searchText = LocalChatHistory.normalizeSearchText(searchable.text);
      await db.insert(
        'message_search_index',
        {
          'message_id': messageId,
          'group_id': groupId,
          'role': searchable.role.name,
          'timestamp': timestamp,
          'search_text': searchText,
        },
        conflictAlgorithm: ConflictAlgorithm.replace,
      );
      if (_ftsTrigramAvailable) {
        await db.execute(
          'DELETE FROM message_search_fts WHERE rowid = ?',
          [messageId],
        );
        await db.execute(
          'INSERT INTO message_search_fts(rowid, search_text) VALUES (?, ?)',
          [messageId, searchText],
        );
      }
    } else {
      await db.delete(
        'message_search_index',
        where: 'message_id = ?',
        whereArgs: [messageId],
      );
      if (_ftsTrigramAvailable) {
        await db.execute(
          'DELETE FROM message_search_fts WHERE rowid = ?',
          [messageId],
        );
      }
    }
    final toolEntry = _toolResultIndexEntry(row);
    if (toolEntry != null) {
      await db.insert(
        'message_tool_result_index',
        {
          'message_id': messageId,
          'group_id': groupId,
          'tool_name': toolEntry.toolName,
          'status': toolEntry.status,
          'timestamp': timestamp,
        },
        conflictAlgorithm: ConflictAlgorithm.replace,
      );
    } else {
      await db.delete(
        'message_tool_result_index',
        where: 'message_id = ?',
        whereArgs: [messageId],
      );
    }
  }

  Future<void> _reindexMessageById(DatabaseExecutor db, int id) async {
    final rows = await db.query(
      'messages',
      columns: LocalChatHistory.searchColumns,
      where: 'id = ?',
      whereArgs: [id],
      limit: 1,
    );
    if (rows.isEmpty) {
      await _deleteFtsRows(db, [id]);
      return;
    }
    await _syncMessageRowIndexes(db, rows.single);
  }

  Future<void> _deleteFtsRows(DatabaseExecutor db, List<int> messageIds) async {
    if (!_ftsTrigramAvailable || messageIds.isEmpty) return;
    for (var i = 0; i < messageIds.length; i += 400) {
      final chunk = messageIds.skip(i).take(400).toList();
      final placeholders = List.filled(chunk.length, '?').join(',');
      await db.execute(
        'DELETE FROM message_search_fts WHERE rowid IN ($placeholders)',
        chunk,
      );
    }
  }

  Future<void> _deleteFtsRowsForGroup(DatabaseExecutor db, int groupId) async {
    if (!_ftsTrigramAvailable) return;
    await db.execute(
      'DELETE FROM message_search_fts '
      'WHERE rowid IN (SELECT message_id FROM message_search_index WHERE group_id = ?)',
      [groupId],
    );
  }

  static String _ftsTrigramLiteral(String normalizedTerm) =>
      '"${normalizedTerm.replaceAll('"', '""')}"';

  bool _canUseFtsTrigram(String normalizedTerm) =>
      _ftsTrigramAvailable &&
      normalizedTerm.runes.length >= 3 &&
      !normalizedTerm.contains('\x00');

  Future<void> _createSessionContextSnapshotTable(Database db) async {
    await db.execute('''
      CREATE TABLE IF NOT EXISTS session_context_snapshots (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        group_id INTEGER NOT NULL,
        summary_text TEXT NOT NULL,
        covered_until_turn_id INTEGER NOT NULL,
        covered_until_event_id INTEGER,
        estimated_tokens INTEGER NOT NULL DEFAULT 0,
        created_at INTEGER NOT NULL,
        updated_at INTEGER NOT NULL,
        FOREIGN KEY (group_id) REFERENCES chat_groups (id) ON DELETE CASCADE
      )
    ''');
    await db.execute('''
      CREATE INDEX IF NOT EXISTS idx_session_context_snapshots_group_id_updated_at
      ON session_context_snapshots(group_id, updated_at DESC)
    ''');
  }

  Future<void> _createSessionRuntimeConfigTable(Database db) async {
    await db.execute('''
      CREATE TABLE IF NOT EXISTS session_runtime_configs (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        group_id INTEGER NOT NULL UNIQUE,
        provider_id TEXT NOT NULL,
        model_id TEXT NOT NULL,
        provider_style TEXT NOT NULL,
        side_provider_id TEXT,
        side_model_id TEXT,
        side_provider_style TEXT,
        reasoning_effort TEXT,
        updated_at INTEGER NOT NULL,
        FOREIGN KEY (group_id) REFERENCES chat_groups (id) ON DELETE CASCADE
      )
    ''');
    await db.execute('''
      CREATE INDEX IF NOT EXISTS idx_session_runtime_configs_group_id_updated_at
      ON session_runtime_configs(group_id, updated_at DESC)
    ''');
  }

  Future<void> _createArtifactRegistryTable(Database db) async {
    await db.execute('''
      CREATE TABLE IF NOT EXISTS artifact_registry (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        group_id INTEGER NOT NULL,
        artifact_id TEXT NOT NULL,
        title TEXT NOT NULL,
        type TEXT NOT NULL,
        source_path TEXT NOT NULL,
        origin_turn_id INTEGER NOT NULL,
        created_at INTEGER NOT NULL,
        last_updated_at INTEGER NOT NULL,
        FOREIGN KEY (group_id) REFERENCES chat_groups (id) ON DELETE CASCADE
      )
    ''');
    await db.execute('''
      CREATE UNIQUE INDEX IF NOT EXISTS idx_artifact_registry_group_id_artifact_id
      ON artifact_registry(group_id, artifact_id)
    ''');
    await db.execute('''
      CREATE UNIQUE INDEX IF NOT EXISTS idx_artifact_registry_group_id_source_path
      ON artifact_registry(group_id, source_path)
    ''');
  }

  Future<void> _createSessionRuntimeMarkerTable(Database db) async {
    await db.execute('''
      CREATE TABLE IF NOT EXISTS session_runtime_markers (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        group_id INTEGER NOT NULL,
        last_injected_date TEXT NOT NULL,
        updated_at INTEGER NOT NULL,
        FOREIGN KEY (group_id) REFERENCES chat_groups (id) ON DELETE CASCADE
      )
    ''');
    await db.execute('''
      CREATE INDEX IF NOT EXISTS idx_session_runtime_markers_group_id_updated_at
      ON session_runtime_markers(group_id, updated_at DESC)
    ''');
  }

  Future<void> _createMessageAttachmentsTable(Database db) async {
    await db.execute('''
      CREATE TABLE IF NOT EXISTS message_attachments (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        message_id INTEGER,
        local_attachment_id TEXT NOT NULL,
        kind TEXT NOT NULL,
        source TEXT NOT NULL,
        file_name TEXT NOT NULL,
        mime_type TEXT NOT NULL,
        byte_size INTEGER,
        local_path TEXT,
        thumbnail_path TEXT,
        sha256 TEXT,
        status TEXT NOT NULL,
        error_code TEXT,
        error_message TEXT,
        provider_file_ref_json TEXT,
        created_at INTEGER NOT NULL,
        updated_at INTEGER NOT NULL,
        FOREIGN KEY (message_id) REFERENCES messages (id) ON DELETE CASCADE
      )
    ''');
  }

  // 分组相关操作
  @override
  Future<int> insertGroup(ChatGroup group) async {
    try {
      final db = await database;
      return await db.insert('chat_groups', group.toMap());
    } catch (e) {
      Logger.e(_tag, '插入分组失败', e);
      rethrow;
    }
  }

  @override
  Future<List<ChatGroup>> getAllGroups() async {
    try {
      final db = await database;
      final List<Map<String, dynamic>> maps = await db.query(
        'chat_groups',
        orderBy: 'last_message_at DESC, id DESC',
      );
      return List.generate(maps.length, (i) => ChatGroup.fromMap(maps[i]));
    } catch (e) {
      Logger.e(_tag, '获取所有分组失败', e);
      rethrow;
    }
  }

  @override
  Future<ChatGroup?> getGroupById(int id) async {
    try {
      final db = await database;
      final maps = await db.query(
        'chat_groups',
        where: 'id = ?',
        whereArgs: [id],
        limit: 1,
      );
      if (maps.isEmpty) return null;
      return ChatGroup.fromMap(maps.first);
    } catch (e) {
      Logger.e(_tag, '获取分组失败 id=$id', e);
      rethrow;
    }
  }

  @override
  Future<ChatGroup?> getLatestGroup() async {
    try {
      final db = await database;
      final List<Map<String, dynamic>> maps = await db.query(
        'chat_groups',
        orderBy: 'last_message_at DESC, id DESC',
        limit: 1,
      );
      if (maps.isEmpty) return null;
      return ChatGroup.fromMap(maps.first);
    } catch (e) {
      Logger.e(_tag, '获取最新分组失败', e);
      rethrow;
    }
  }

  @override
  Future<void> updateGroupLastMessageTime(int groupId) async {
    try {
      final db = await database;
      await db.update(
        'chat_groups',
        {'last_message_at': DateTime.now().millisecondsSinceEpoch},
        where: 'id = ?',
        whereArgs: [groupId],
      );
    } catch (e) {
      Logger.e(_tag, '更新分组最后消息时间失败', e);
      rethrow;
    }
  }

  @override
  Future<void> updateGroupWorkspaceId(int groupId, String? workspaceId) async {
    try {
      final db = await database;
      await db.update(
        'chat_groups',
        {'workspace_id': workspaceId},
        where: 'id = ?',
        whereArgs: [groupId],
      );
    } catch (e) {
      Logger.e(_tag, '更新分组 workspace_id 失败', e);
      rethrow;
    }
  }

  @override
  Future<void> updateGroupSystemPrompt(
      int groupId, String? systemPrompt) async {
    try {
      final db = await database;
      await db.update(
        'chat_groups',
        {'system_prompt': systemPrompt},
        where: 'id = ?',
        whereArgs: [groupId],
      );
    } catch (e) {
      Logger.e(_tag, '更新分组系统提示词失败', e);
      rethrow;
    }
  }

  @override
  Future<void> updateGroupTitle(int groupId, String title,
      {bool isSummarized = true}) async {
    try {
      final db = await database;
      await db.update(
        'chat_groups',
        {
          'title': title,
          'is_summarized': isSummarized ? 1 : 0,
        },
        where: 'id = ?',
        whereArgs: [groupId],
      );
      Logger.i(_tag, '更新分组标题成功 id=$groupId');
    } catch (e) {
      Logger.e(_tag, '更新分组标题失败', e);
      rethrow;
    }
  }

  @override
  Future<void> deleteGroup(int groupId) async {
    try {
      final db = await database;
      await db.transaction((tx) async {
        await _deleteFtsRowsForGroup(tx, groupId);
        await tx.delete(
          'chat_groups',
          where: 'id = ?',
          whereArgs: [groupId],
        );
      });
    } catch (e) {
      Logger.e(_tag, '删除分组失败', e);
      rethrow;
    }
  }

  @override
  Future<List<ChatTurn>> unfinishedLocalTurns() async {
    final db = await database;
    final rows = await db.rawQuery('''
      SELECT t.* FROM chat_turns t
      JOIN chat_groups g ON g.id = t.group_id
      WHERE g.backend_id = ? AND g.backend_session_id IS NULL
        AND t.status IN (?, ?, ?)
      ORDER BY t.group_id, t.created_at, t.id
    ''', [localAgentBackendId, ...unfinishedTurnStatuses]);
    return rows.map(ChatTurn.fromMap).toList();
  }

  @override
  Future<int> commitCompactionContinuation(
      int parentTurnId, ChatTurn continuation) async {
    final db = await database;
    return db.transaction((tx) async {
      final rows = await tx.rawQuery('''
        SELECT t.* FROM chat_turns t
        JOIN chat_groups g ON g.id = t.group_id
        WHERE t.id = ? AND t.group_id = ? AND t.status = ?
          AND g.backend_id = ? AND g.backend_session_id IS NULL
      ''', [
        parentTurnId,
        continuation.groupId,
        ChatTurnStatus.running.name,
        localAgentBackendId,
      ]);
      if (rows.isEmpty) {
        throw StateError('Compaction parent is no longer running');
      }
      final parent = ChatTurn.fromMap(_decodeTurnMap(rows.single));
      final completed = parent.completeForCompaction(DateTime.now());
      await tx.update(
        'chat_turns',
        _encodeTurnMap(completed.toMap()),
        where: 'id = ?',
        whereArgs: [parentTurnId],
      );
      return insertTurn(continuation, transaction: tx);
    });
  }

  @override
  Future<bool> deletePlainQuestionAndAnswer({
    required int groupId,
    required int questionId,
    required int answerId,
    required bool Function() canDelete,
  }) async {
    final db = await database;
    return db.transaction((tx) async {
      if (!canDelete()) return false;
      final groups = await tx.query(
        'chat_groups',
        where: 'id = ? AND backend_id = ? AND backend_session_id IS NULL',
        whereArgs: [groupId, localAgentBackendId],
      );
      if (groups.isEmpty) return false;
      final questions = await tx.query('messages',
          where: 'group_id = ? AND id = ?', whereArgs: [groupId, questionId]);
      if (questions.isEmpty) return false;
      final first = questions.single;
      final next = await tx.query(
        'messages',
        where: 'group_id = ? AND timestamp >= ? '
            'AND (timestamp != ? OR id > ?)',
        whereArgs: [
          groupId,
          first['timestamp'],
          first['timestamp'],
          questionId
        ],
        orderBy: 'timestamp ASC, id ASC',
        limit: 1,
      );
      if (next.singleOrNull?['id'] != answerId) return false;
      final answer = ChatMessage.fromMap(next.single);
      if (!isPlainQuestionAndAnswer(ChatMessage.fromMap(first), answer)) {
        return false;
      }
      final turnId = answer.payloadJson?['agentTurnId'] as int?;
      final activeOrUnlinked = await tx.query(
        'chat_turns',
        columns: ['id'],
        where: turnId == null
            ? 'group_id = ?'
            : 'group_id = ? AND status IN (?, ?, ?)',
        whereArgs: [groupId, if (turnId != null) ...unfinishedTurnStatuses],
        limit: 1,
      );
      if (activeOrUnlinked.isNotEmpty) return false;
      if (turnId != null) {
        final turns = await tx.query('chat_turns',
            where: 'id = ? AND group_id = ?', whereArgs: [turnId, groupId]);
        if (turns.isEmpty) return false;
        final steps = await tx.query('chat_turn_steps',
            columns: ['id'],
            where: 'turn_id = ?',
            whereArgs: [turnId],
            limit: 1);
        if (steps.isNotEmpty) return false;
        final events = await tx.query('chat_events',
            where: 'turn_id = ?', whereArgs: [turnId], orderBy: 'sequence ASC');
        if (!ownsPlainQuestionAndAnswer(
          turn: ChatTurn.fromMap(turns.single),
          events: events.map(ChatEvent.fromMap).toList(),
          groupId: groupId,
          questionId: questionId,
          answer: answer,
        )) {
          return false;
        }
      }
      if (!canDelete()) return false;
      await _deleteFtsRows(tx, [questionId, answerId]);
      await tx.delete('messages',
          where: 'group_id = ? AND id IN (?, ?)',
          whereArgs: [groupId, questionId, answerId]);
      if (turnId != null) {
        await tx.delete('chat_turns',
            where: 'id = ? AND group_id = ?', whereArgs: [turnId, groupId]);
      }
      await tx.delete(
        'session_context_snapshots',
        where: turnId == null
            ? 'group_id = ?'
            : 'group_id = ? AND covered_until_turn_id >= ?',
        whereArgs: [groupId, if (turnId != null) turnId],
      );
      return true;
    });
  }

  /// Inserts a turn using the caller's transaction when it owns the write.
  @override
  Future<int> insertTurn(ChatTurn turn, {Transaction? transaction}) async {
    try {
      final db = transaction ?? await database;
      return await db.insert(
        'chat_turns',
        _encodeTurnMap(turn.toMap()),
        conflictAlgorithm: ConflictAlgorithm.replace,
      );
    } catch (e) {
      Logger.e(_tag, '插入 turn 失败', e);
      rethrow;
    }
  }

  @override
  Future<ChatTurn?> getTurn(int id) async {
    try {
      final db = await database;
      final maps = await db.query(
        'chat_turns',
        where: 'id = ?',
        whereArgs: [id],
        limit: 1,
      );
      if (maps.isEmpty) {
        return null;
      }
      return ChatTurn.fromMap(_decodeTurnMap(maps.first));
    } catch (e) {
      Logger.e(_tag, '获取 turn 失败', e);
      rethrow;
    }
  }

  @override
  Future<List<ChatTurn>> getTurnsByGroup(int groupId) async {
    try {
      final db = await database;
      final maps = await db.query(
        'chat_turns',
        where: 'group_id = ?',
        whereArgs: [groupId],
        orderBy: 'created_at ASC, id ASC',
      );
      return maps.map(ChatTurn.fromMap).toList(growable: false);
    } catch (e) {
      Logger.e(_tag, '按分组获取 turns 失败', e);
      rethrow;
    }
  }

  @override
  Future<void> updateTurn(ChatTurn turn) async {
    try {
      final db = await database;
      await db.update(
        'chat_turns',
        _encodeTurnMap(turn.toMap()),
        where: 'id = ?',
        whereArgs: [turn.id],
      );
    } catch (e) {
      Logger.e(_tag, '更新 turn 失败', e);
      rethrow;
    }
  }

  /// Atomically increments turn iteration and/or tool call counters in SQL
  /// without touching status or other columns.
  Future<void> incrementTurnCounters(
    int turnId, {
    int iterationDelta = 0,
    int toolCallDelta = 0,
    DateTime? updatedAt,
  }) async {
    try {
      final db = await database;
      final count = await db.rawUpdate(
        'UPDATE chat_turns '
        'SET iteration_count = iteration_count + ?, '
        'tool_call_count = tool_call_count + ?, '
        'updated_at = ? '
        'WHERE id = ?',
        [
          iterationDelta,
          toolCallDelta,
          (updatedAt ?? DateTime.now()).millisecondsSinceEpoch,
          turnId,
        ],
      );
      if (count == 0) {
        throw StateError('Turn $turnId not found');
      }
    } catch (e) {
      Logger.e(_tag, '原子递增 turn 计数失败', e);
      rethrow;
    }
  }

  /// Updates only the specified columns on a turn row so concurrent updates
  /// to disjoint fields (such as counters vs status) cannot clobber each other.
  Future<void> updateTurnColumns(
    int turnId,
    Map<String, Object?> columns,
  ) async {
    if (columns.isEmpty) return;
    try {
      final db = await database;
      final encoded = _encodeTurnMap(Map<String, dynamic>.from(columns));
      final count = await db.update(
        'chat_turns',
        encoded,
        where: 'id = ?',
        whereArgs: [turnId],
      );
      if (count == 0) {
        throw StateError('Turn $turnId not found');
      }
    } catch (e) {
      Logger.e(_tag, '按列更新 turn 失败', e);
      rethrow;
    }
  }

  @override
  Future<int> insertTurnStep(ChatTurnStep step) async {
    try {
      final db = await database;
      return await db.insert(
        'chat_turn_steps',
        step.toMap(),
        conflictAlgorithm: ConflictAlgorithm.replace,
      );
    } catch (e) {
      Logger.e(_tag, '插入 turn step 失败', e);
      rethrow;
    }
  }

  @override
  Future<ChatTurnStep?> getTurnStep(int id) async {
    try {
      final db = await database;
      final maps = await db.query(
        'chat_turn_steps',
        where: 'id = ?',
        whereArgs: [id],
        limit: 1,
      );
      if (maps.isEmpty) {
        return null;
      }
      return ChatTurnStep.fromMap(maps.first);
    } catch (e) {
      Logger.e(_tag, '获取 turn step 失败', e);
      rethrow;
    }
  }

  @override
  Future<List<ChatTurnStep>> getTurnSteps(int turnId) async {
    try {
      final db = await database;
      final maps = await db.query(
        'chat_turn_steps',
        where: 'turn_id = ?',
        whereArgs: [turnId],
        orderBy: 'step_index ASC',
      );
      return maps.map(ChatTurnStep.fromMap).toList();
    } catch (e) {
      Logger.e(_tag, '获取 turn steps 失败', e);
      rethrow;
    }
  }

  @override
  Future<void> updateTurnStep(ChatTurnStep step) async {
    try {
      final db = await database;
      await db.update(
        'chat_turn_steps',
        step.toMap(),
        where: 'id = ?',
        whereArgs: [step.id],
      );
    } catch (e) {
      Logger.e(_tag, '更新 turn step 失败', e);
      rethrow;
    }
  }

  @override
  Future<int> insertOrReplaceArtifactRecord(ArtifactRecord record) async {
    try {
      final db = await database;
      return await db.insert(
        'artifact_registry',
        record.toMap(),
        conflictAlgorithm: ConflictAlgorithm.replace,
      );
    } catch (e) {
      Logger.e(_tag, '插入 artifact registry 失败', e);
      rethrow;
    }
  }

  @override
  Future<ArtifactRecord?> getArtifactRecord({
    required int groupId,
    required String artifactId,
  }) async {
    try {
      final db = await database;
      final maps = await db.query(
        'artifact_registry',
        where: 'group_id = ? AND artifact_id = ?',
        whereArgs: [groupId, artifactId],
        limit: 1,
      );
      if (maps.isEmpty) {
        return null;
      }
      return ArtifactRecord.fromMap(maps.first);
    } catch (e) {
      Logger.e(_tag, '获取 artifact registry 失败', e);
      rethrow;
    }
  }

  @override
  Future<ArtifactRecord?> getArtifactRecordByPath({
    required int groupId,
    required String sourcePath,
  }) async {
    try {
      final db = await database;
      final maps = await db.query(
        'artifact_registry',
        where: 'group_id = ? AND source_path = ?',
        whereArgs: [groupId, sourcePath],
        limit: 1,
      );
      if (maps.isEmpty) {
        return null;
      }
      return ArtifactRecord.fromMap(maps.first);
    } catch (e) {
      Logger.e(_tag, '按路径获取 artifact registry 失败', e);
      rethrow;
    }
  }

  @override
  Future<List<ArtifactRecord>> listArtifactRecordsForGroup(int groupId) async {
    try {
      final db = await database;
      final maps = await db.query(
        'artifact_registry',
        where: 'group_id = ?',
        whereArgs: [groupId],
        orderBy: 'created_at ASC, id ASC',
      );
      return maps.map(ArtifactRecord.fromMap).toList(growable: false);
    } catch (e) {
      Logger.e(_tag, '列出 artifact registry 失败', e);
      rethrow;
    }
  }

  @override
  Future<void> updateArtifactRecord(ArtifactRecord record) async {
    try {
      final db = await database;
      await db.update(
        'artifact_registry',
        record.toMap(),
        where: 'id = ?',
        whereArgs: [record.id],
      );
    } catch (e) {
      Logger.e(_tag, '更新 artifact registry 失败', e);
      rethrow;
    }
  }

  @override
  Future<int> insertEvent(ChatEvent event) async {
    try {
      final db = await database;
      return await db.insert(
        'chat_events',
        event.toMap(),
        conflictAlgorithm: ConflictAlgorithm.abort,
      );
    } catch (e) {
      Logger.e(_tag, '插入 event 失败', e);
      rethrow;
    }
  }

  /// Allocates the next per-turn sequence and inserts the event in one SQLite
  /// transaction so concurrent writers cannot collide on `(turn_id, sequence)`.
  Future<ChatEvent> appendEventAtomically({
    required int turnId,
    required int groupId,
    required ChatEventType eventType,
    MessageRole? role,
    String? status,
    String? content,
    Map<String, dynamic>? payloadJson,
    DateTime? createdAt,
  }) async {
    try {
      final db = await database;
      return await db.transaction((tx) async {
        final rows = await tx.rawQuery(
          'SELECT COALESCE(MAX(sequence), 0) + 1 AS next FROM chat_events WHERE turn_id = ?',
          [turnId],
        );
        final rawNext = rows.isEmpty ? null : rows.first['next'];
        final sequence = rawNext is int
            ? rawNext
            : int.tryParse(rawNext?.toString() ?? '') ?? 1;
        final event = ChatEvent(
          turnId: turnId,
          groupId: groupId,
          sequence: sequence,
          eventType: eventType,
          role: role,
          status: status,
          content: content,
          payloadJson: payloadJson,
          createdAt: createdAt,
        );
        final id = await tx.insert(
          'chat_events',
          event.toMap(),
          conflictAlgorithm: ConflictAlgorithm.abort,
        );
        return event.copyWith(id: id);
      });
    } catch (e) {
      Logger.e(_tag, '原子追加 event 失败', e);
      rethrow;
    }
  }

  @override
  Future<int> getNextEventSequence(int turnId) async {
    try {
      final db = await database;
      final rows = await db.rawQuery(
        'SELECT COALESCE(MAX(sequence), 0) + 1 AS next FROM chat_events WHERE turn_id = ?',
        [turnId],
      );
      if (rows.isEmpty) {
        return 1;
      }
      final value = rows.first['next'];
      if (value is int) {
        return value;
      }
      return int.tryParse(value?.toString() ?? '') ?? 1;
    } catch (e) {
      Logger.e(_tag, '读取 event sequence 失败', e);
      rethrow;
    }
  }

  @override
  Future<ChatEvent?> latestFinalAnswer(int groupId, int turnId) async {
    final db = await database;
    final rows = await db.query(
      'chat_events',
      where: 'group_id = ? AND turn_id = ? AND event_type = ? AND role = ?',
      whereArgs: [
        groupId,
        turnId,
        ChatEventType.finalAnswer.name,
        MessageRole.assistant.name,
      ],
      orderBy: 'sequence DESC, id DESC',
      limit: 1,
    );
    return rows.isEmpty ? null : ChatEvent.fromMap(rows.single);
  }

  @override
  Future<List<ChatEvent>> latestInteractionEvents(
      int groupId, int turnId) async {
    final db = await database;
    final rows = await db.rawQuery('''
      SELECT * FROM chat_events
      WHERE group_id = ? AND turn_id = ?
        AND sequence >= (
          SELECT MAX(sequence) FROM chat_events
          WHERE group_id = ? AND turn_id = ?
            AND event_type IN ('assistantToolConfirmation', 'assistantQuestionPrompt')
        )
        AND event_type IN ('assistantToolConfirmation', 'assistantQuestionPrompt',
          'toolExecutionStarted', 'toolResult', 'toolError', 'userInteractionResult',
          'finalAnswer')
      ORDER BY sequence
    ''', [groupId, turnId, groupId, turnId]);
    return rows.map(ChatEvent.fromMap).toList(growable: false);
  }

  @override
  Future<List<ChatMessage>> interactionMessagesSince(
      int groupId, DateTime requestedAt) async {
    final db = await database;
    const types = LocalChatHistory.interactionCardTypes;
    final rows = await db.query(
      'messages',
      columns: LocalChatHistory.searchColumns,
      where: '''group_id = ? AND timestamp >= ? AND (
        role = 'user' OR status IN ('failed', 'interrupted')
        OR content_type IN (${types.map((_) => '?').join(',')})
        OR instr(payload_json, '"isFinalAnswer"') > 0)''',
      whereArgs: [groupId, requestedAt.millisecondsSinceEpoch, ...types],
      orderBy: 'timestamp, id',
    );
    return rows.map(ChatMessage.fromMap).toList(growable: false);
  }

  @override
  Future<List<ChatEvent>> getEventsByTurn(int turnId) async {
    try {
      final db = await database;
      final maps = await db.query(
        'chat_events',
        where: 'turn_id = ?',
        whereArgs: [turnId],
        orderBy: 'sequence ASC',
      );
      return maps.map(ChatEvent.fromMap).toList();
    } catch (e) {
      Logger.e(_tag, '获取 turn events 失败', e);
      rethrow;
    }
  }

  @override
  Future<List<ChatEvent>> getEventsByGroup(int groupId) =>
      _queryGroupEvents(groupId);

  @override
  Future<List<ChatEvent>> getEventsForTurns(
      int groupId, Set<int> turnIds) async {
    if (turnIds.isEmpty) return const [];
    // Leave room for group_id on devices with a small SQLite bind limit.
    const chunkSize = 400;
    final ids = turnIds.toList(growable: false);
    if (ids.length <= chunkSize) return _queryGroupEvents(groupId, ids);
    final events = <ChatEvent>[];
    for (var i = 0; i < ids.length; i += chunkSize) {
      final chunk = ids.skip(i).take(chunkSize).toList(growable: false);
      events.addAll(await _queryGroupEvents(groupId, chunk));
    }
    return events..sort(TurnEventReader.compare);
  }

  Future<List<ChatEvent>> _queryGroupEvents(int groupId,
      [List<int>? ids]) async {
    try {
      final db = await database;
      final maps = await db.query(
        'chat_events',
        where: ids == null
            ? 'group_id = ?'
            : "group_id = ? AND turn_id IN (${List.filled(ids.length, '?').join(',')})",
        whereArgs: [groupId, ...?ids],
        orderBy: 'created_at ASC, sequence ASC, id ASC',
      );
      return maps.map(ChatEvent.fromMap).toList(growable: false);
    } catch (e) {
      Logger.e(_tag, '按分组获取 events 失败', e);
      rethrow;
    }
  }

  // 消息相关操作（更新为支持分组）
  @override
  Future<int> insertMessage(
    ChatMessage message,
    int groupId, {
    Transaction? transaction,
    bool updateGroupTimestamp = true,
  }) async {
    try {
      Future<int> write(DatabaseExecutor executor) async {
        final map = message.toMap();
        map['group_id'] = groupId;
        final id = await executor.insert(
          'messages',
          map,
          conflictAlgorithm: ConflictAlgorithm.replace,
        );
        map['id'] = id;
        await _syncMessageRowIndexes(executor, map);
        if (updateGroupTimestamp) {
          await executor.update(
            'chat_groups',
            {'last_message_at': DateTime.now().millisecondsSinceEpoch},
            where: 'id = ?',
            whereArgs: [groupId],
          );
        }
        return id;
      }

      if (transaction != null) {
        return await write(transaction);
      }
      final db = await database;
      return await db.transaction((tx) => write(tx));
    } catch (e) {
      Logger.e(_tag, '插入消息失败', e);
      rethrow;
    }
  }

  @override
  Future<void> insertMessageAttachments(
    int messageId,
    List<ChatAttachment> attachments,
  ) async {
    try {
      final db = await database;
      await db.delete(
        'message_attachments',
        where: 'message_id = ?',
        whereArgs: [messageId],
      );
      for (final attachment in attachments) {
        await db.insert(
          'message_attachments',
          attachment.toDatabaseMap(messageId: messageId),
          conflictAlgorithm: ConflictAlgorithm.replace,
        );
      }
    } catch (e) {
      Logger.e(_tag, '插入消息附件失败', e);
      rethrow;
    }
  }

  @override
  Future<List<ChatAttachment>> getMessageAttachments(int messageId) async {
    try {
      final db = await database;
      final maps = await db.query(
        'message_attachments',
        where: 'message_id = ?',
        whereArgs: [messageId],
        orderBy: 'created_at ASC, id ASC',
      );
      return maps
          .map((map) => ChatAttachment.fromDatabaseMap(map))
          .toList(growable: false);
    } catch (e) {
      Logger.e(_tag, '获取消息附件失败', e);
      rethrow;
    }
  }

  @override
  Future<int> insertSessionContextSnapshot(
      SessionContextSnapshot snapshot) async {
    try {
      final db = await database;
      return await db.insert(
        'session_context_snapshots',
        snapshot.toMap(),
      );
    } catch (e) {
      Logger.e(_tag, '插入 Session 上下文快照失败', e);
      rethrow;
    }
  }

  @override
  Future<SessionContextSnapshot?> getLatestSessionContextSnapshotByGroup(
    int groupId,
  ) async {
    try {
      final db = await database;
      final maps = await db.query(
        'session_context_snapshots',
        where: 'group_id = ?',
        whereArgs: [groupId],
        orderBy: 'updated_at DESC, id DESC',
        limit: 1,
      );
      if (maps.isEmpty) {
        return null;
      }
      return SessionContextSnapshot.fromMap(maps.first);
    } catch (e) {
      Logger.e(_tag, '获取最新 Session 上下文快照失败', e);
      rethrow;
    }
  }

  @override
  Future<void> updateSessionContextSnapshot(
    SessionContextSnapshot snapshot,
  ) async {
    try {
      if (snapshot.id == null) {
        throw ArgumentError('SessionContextSnapshot.id is required for update');
      }
      final db = await database;
      await db.update(
        'session_context_snapshots',
        snapshot.toMap(),
        where: 'id = ?',
        whereArgs: [snapshot.id],
      );
    } catch (e) {
      Logger.e(_tag, '更新 Session 上下文快照失败', e);
      rethrow;
    }
  }

  @override
  Future<int> insertSessionRuntimeConfig(SessionRuntimeConfig config) async {
    try {
      final db = await database;
      return await db.insert(
        'session_runtime_configs',
        config.toMap(),
        conflictAlgorithm: ConflictAlgorithm.replace,
      );
    } catch (e) {
      Logger.e(_tag, '插入 Session Runtime Config 失败', e);
      rethrow;
    }
  }

  @override
  Future<SessionRuntimeConfig?> getSessionRuntimeConfigByGroup(
    int groupId,
  ) async {
    try {
      final db = await database;
      final maps = await db.query(
        'session_runtime_configs',
        where: 'group_id = ?',
        whereArgs: [groupId],
        orderBy: 'updated_at DESC, id DESC',
        limit: 1,
      );
      if (maps.isEmpty) {
        return null;
      }
      return SessionRuntimeConfig.fromMap(maps.first);
    } catch (e) {
      Logger.e(_tag, '获取 Session Runtime Config 失败', e);
      rethrow;
    }
  }

  @override
  Future<void> updateSessionRuntimeConfig(SessionRuntimeConfig config) async {
    try {
      if (config.id == null) {
        throw ArgumentError('SessionRuntimeConfig.id is required for update');
      }
      final db = await database;
      await db.update(
        'session_runtime_configs',
        config.toMap(),
        where: 'id = ?',
        whereArgs: [config.id],
      );
    } catch (e) {
      Logger.e(_tag, '更新 Session Runtime Config 失败', e);
      rethrow;
    }
  }

  @override
  Future<int> insertSessionRuntimeMarker(SessionRuntimeMarker marker) async {
    try {
      final db = await database;
      return await db.insert(
        'session_runtime_markers',
        marker.toMap(),
      );
    } catch (e) {
      Logger.e(_tag, '插入 Session 运行时标记失败', e);
      rethrow;
    }
  }

  @override
  Future<SessionRuntimeMarker?> getLatestSessionRuntimeMarkerByGroup(
    int groupId,
  ) async {
    try {
      final db = await database;
      final maps = await db.query(
        'session_runtime_markers',
        where: 'group_id = ?',
        whereArgs: [groupId],
        orderBy: 'updated_at DESC, id DESC',
        limit: 1,
      );
      if (maps.isEmpty) {
        return null;
      }
      return SessionRuntimeMarker.fromMap(maps.first);
    } catch (e) {
      Logger.e(_tag, '获取最新 Session 运行时标记失败', e);
      rethrow;
    }
  }

  @override
  Future<void> updateSessionRuntimeMarker(
    SessionRuntimeMarker marker,
  ) async {
    try {
      if (marker.id == null) {
        throw ArgumentError('SessionRuntimeMarker.id is required for update');
      }
      final db = await database;
      await db.update(
        'session_runtime_markers',
        marker.toMap(),
        where: 'id = ?',
        whereArgs: [marker.id],
      );
    } catch (e) {
      Logger.e(_tag, '更新 Session 运行时标记失败', e);
      rethrow;
    }
  }

  @override
  Future<List<Map<String, dynamic>>> historyAttachmentRows(Set<int> ids) async {
    final db = await database;
    final rows = <Map<String, dynamic>>[];
    // Deep links can span more rows than SQLite's bound variable limit.
    final ordered = ids.toList();
    for (var i = 0; i < ordered.length; i += 400) {
      final chunk = ordered.skip(i).take(400).toList();
      rows.addAll(await db.query(
        'message_attachments',
        where: 'message_id IN (${List.filled(chunk.length, '?').join(',')})',
        whereArgs: chunk,
        orderBy: 'created_at ASC, id ASC',
      ));
    }
    return rows;
  }

  @override
  Future<List<Map<String, dynamic>>> conversationAttachmentRows(
      int groupId) async {
    final db = await database;
    return db.rawQuery('''
      SELECT a.*, m.role AS owner_role, m.timestamp AS owner_timestamp
      FROM messages m
      JOIN message_attachments a ON a.message_id = m.id
      WHERE m.group_id = ? AND a.status = ?
        AND (m.role = 'user' OR (m.role = 'assistant' AND m.content_type = ?))
      ORDER BY a.created_at, a.id
    ''', [
      groupId,
      ChatAttachmentStatus.ready.name,
      MessageContentType.toolResult.wireName,
    ]);
  }

  @override
  Future<Set<int>> groupsWithToolResults({
    required Set<String> toolNames,
    bool successOnly = true,
  }) async {
    if (toolNames.isEmpty) return const {};
    final db = await database;
    final names = toolNames.toList(growable: false);
    final placeholders = List.filled(names.length, '?').join(',');
    final rows = await db.rawQuery('''
      SELECT DISTINCT i.group_id
      FROM message_tool_result_index i
      JOIN chat_groups g ON g.id = i.group_id
      WHERE g.backend_id = ? AND g.backend_session_id IS NULL
        AND i.tool_name IN ($placeholders)
        ${successOnly ? 'AND i.status = ?' : ''}
    ''', [
      localAgentBackendId,
      ...names,
      if (successOnly) ToolExecutionStatus.success.name,
    ]);
    return {for (final row in rows) row['group_id'] as int};
  }

  @override
  Stream<Map<String, dynamic>> historyToolResults(
    int groupId, {
    required Set<String> toolNames,
    Set<String> payloadValues = const {},
    bool includeOpeningMessage = false,
  }) async* {
    if (toolNames.isEmpty) return;
    final db = await database;
    final names = toolNames.toList(growable: false);
    final values = LocalChatHistory.historyPayloadTokens(payloadValues);
    final namePlaceholders = List.filled(names.length, '?').join(',');
    final valueFilter =
        values.map((_) => 'instr(m.payload_json, ?) > 0').join(' OR ');
    final opening = includeOpeningMessage
        ? '''
      , (SELECT u.id FROM messages u
         WHERE u.group_id = m.group_id AND u.role = 'user'
           AND u.timestamp <= m.timestamp
           AND (u.timestamp != m.timestamp OR u.id < m.id)
         ORDER BY u.timestamp DESC, u.id DESC LIMIT 1) AS opening_message_id
      '''
        : '';
    final cursor = await db.rawQueryCursor('''
      SELECT m.id, m.role, m.status, m.content_type, m.timestamp,
        '' AS text, m.payload_json $opening
      FROM message_tool_result_index i
      JOIN messages m ON m.id = i.message_id
      WHERE i.group_id = ?
        AND i.tool_name IN ($namePlaceholders)
        ${values.isEmpty ? '' : 'AND ($valueFilter)'}
      ORDER BY i.timestamp, i.message_id
    ''', [groupId, ...names, ...values], bufferSize: 32);
    try {
      while (await cursor.moveNext()) {
        yield cursor.current;
      }
    } finally {
      await cursor.close();
    }
  }

  @override
  Future<HistoryWindow?> historyWindow(
    int groupId, {
    required int aroundMessageId,
    int limit = 20,
  }) async {
    final db = await database;
    final rows = await db.query(
      'messages',
      where: 'group_id = ? AND id = ?',
      whereArgs: [groupId, aroundMessageId],
      limit: 1,
    );
    if (rows.isEmpty) return null;
    final anchor = ChatMessage.fromMap(rows.single);
    return assembleHistoryWindow(
      anchor: anchor,
      limit: limit,
      older: (before) => historyRows(groupId: groupId, before: before),
      newer: newerHistoryRows(groupId, anchor),
    );
  }

  @override
  Stream<Map<String, dynamic>> historyRows({
    int? groupId,
    ChatMessage? before,
  }) =>
      _orderedHistoryRows(groupId, before, forward: false);

  @override
  Stream<Map<String, dynamic>> newerHistoryRows(
          int groupId, ChatMessage after) =>
      _orderedHistoryRows(groupId, after, forward: true);

  Stream<Map<String, dynamic>> _orderedHistoryRows(
    int? groupId,
    ChatMessage? boundary, {
    required bool forward,
  }) async* {
    final db = await database;
    // Keep timestamp as an index range even on SQLite versions without
    // row-value comparisons. IDs break ties inside the boundary millisecond.
    final comparison = forward ? '>' : '<';
    final cursor = await db.queryCursor(
      'messages',
      columns: groupId == null ? LocalChatHistory.searchColumns : null,
      where: groupId == null
          ? "content_type = 'plainText' AND role IN ('user', 'assistant')"
          : boundary == null
              ? 'group_id = ?'
              : 'group_id = ? AND timestamp $comparison= ? '
                  'AND (timestamp != ? OR id $comparison ?)',
      whereArgs: [
        if (groupId != null) groupId,
        if (groupId != null && boundary != null) ...[
          boundary.timestamp.millisecondsSinceEpoch,
          boundary.timestamp.millisecondsSinceEpoch,
          boundary.id,
        ],
      ],
      orderBy: forward ? 'timestamp ASC, id ASC' : 'timestamp DESC, id DESC',
      bufferSize: 32,
    );
    try {
      while (await cursor.moveNext()) {
        yield cursor.current;
      }
    } finally {
      await cursor.close();
    }
  }

  @override
  Future<List<HistoryTurn>> completedTextTurns(
    int groupId, {
    required int currentTurnId,
    required int beforeMessageId,
    required int limit,
    int? beforeTurnId,
  }) async {
    final db = await database;
    // Never select provider state, raw replies, references or reasoning.
    final rows = await db.rawQuery('''
      SELECT id, group_id, created_at,
             substr(user_input, 1, 241) AS user_input,
             substr(final_response_text, 1, 241) AS final_response_text
      FROM chat_turns
      WHERE group_id = ? AND status = 'completed' AND id < ?
        AND trim(user_input, char(9, 10, 11, 12, 13, 32)) <> ''
        AND trim(final_response_text, char(9, 10, 11, 12, 13, 32)) <> ''
        AND id < (SELECT id FROM chat_turns WHERE group_id = ? AND id = ?)
      ORDER BY id ${beforeTurnId == null ? 'ASC' : 'DESC'}
      LIMIT ?
    ''', [
      groupId,
      currentTurnId,
      groupId,
      beforeTurnId ?? currentTurnId,
      limit
    ]);
    if (rows.isEmpty) return const [];
    final batch = db.batch();
    for (final row in rows) {
      batch.query(
        'chat_events',
        columns: [
          'turn_id',
          'group_id',
          'sequence',
          'event_type',
          'created_at',
          'payload_json'
        ],
        where: "group_id = ? AND turn_id = ? AND payload_json IS NOT NULL "
            "AND event_type IN ('userMessage', 'turnStatus')",
        whereArgs: [groupId, row['id']],
        orderBy: 'sequence ASC',
        limit: 3,
      );
    }
    final markers = await batch.commit();
    return [
      for (var i = 0; i < rows.length; i++)
        if (LocalChatHistory.readHistoryTurn(
          rows[i],
          (markers[i] as List).cast<Map<String, dynamic>>(),
          beforeMessageId,
        )
            case final turn?)
          turn,
    ];
  }

  @override
  Future<List<ChatEvent>> recentWebFetchEvents(
    int groupId, {
    required Set<int> turnIds,
    required DateTime from,
    required DateTime through,
    required int limit,
  }) async {
    if (turnIds.isEmpty) return const [];
    final db = await database;
    final ids = List.filled(turnIds.length, '?').join(',');
    final rows = await db.rawQuery('''
      SELECT e.id, e.turn_id, e.group_id, e.sequence, e.event_type,
             e.created_at, e.payload_json
      FROM chat_events e
      JOIN chat_turns t ON t.id = e.turn_id AND t.group_id = e.group_id
      WHERE e.group_id = ? AND t.id IN ($ids) AND t.status = 'completed'
        AND e.created_at BETWEEN ? AND ? AND e.event_type = 'toolResult'
        AND length(e.payload_json) <= ?
        AND instr(e.payload_json, ?) > 0 AND instr(e.payload_json, ?) > 0
      ORDER BY e.created_at DESC, e.id DESC LIMIT ?
    ''', [
      groupId,
      ...turnIds,
      from.millisecondsSinceEpoch,
      through.millisecondsSinceEpoch,
      LocalChatHistory.webFetchPayloadLimit,
      LocalChatHistory.webFetchNameToken,
      LocalChatHistory.webFetchSuccessToken,
      limit,
    ]);
    return rows.map(ChatEvent.fromMap).toList(growable: false);
  }

  @override
  Future<List<ChatEvent>> recentCrossGroupWebFetchEvents({
    required int excludeGroupId,
    required DateTime from,
    required DateTime through,
    required int limit,
  }) async {
    if (limit <= 0) return const [];
    final db = await database;
    final rows = await db.rawQuery('''
      SELECT e.id, e.turn_id, e.group_id, e.sequence, e.event_type,
             e.created_at, e.payload_json
      FROM chat_events e
      JOIN chat_turns t ON t.id = e.turn_id AND t.group_id = e.group_id
      JOIN chat_groups g ON g.id = e.group_id
      WHERE e.group_id <> ?
        AND g.backend_id = ? AND g.backend_session_id IS NULL
        AND t.status = 'completed'
        AND e.created_at BETWEEN ? AND ? AND e.event_type = 'toolResult'
        AND length(e.payload_json) <= ?
        AND instr(e.payload_json, ?) > 0 AND instr(e.payload_json, ?) > 0
      ORDER BY e.created_at DESC, e.id DESC LIMIT ?
    ''', [
      excludeGroupId,
      localAgentBackendId,
      from.millisecondsSinceEpoch,
      through.millisecondsSinceEpoch,
      LocalChatHistory.webFetchPayloadLimit,
      LocalChatHistory.webFetchNameToken,
      LocalChatHistory.webFetchSuccessToken,
      limit,
    ]);
    return rows.map(ChatEvent.fromMap).toList(growable: false);
  }

  @override
  Stream<Map<String, dynamic>> searchBodyCandidates(
    Set<int> groupIds,
    String query,
  ) async* {
    if (groupIds.isEmpty) return;
    final db = await database;
    final specialFold = LocalChatHistory.hasSpecialUnicodeFold(query);
    final normalized = LocalChatHistory.normalizeSearchText(query);
    final useFts = !specialFold && _canUseFtsTrigram(normalized);
    final inlineGroups = groupIds.length <= 400;
    final orderedGroups = inlineGroups ? groupIds.toList(growable: false) : [];
    final groupPlaceholders = List.filled(orderedGroups.length, '?').join(',');

    final joins = StringBuffer(
      'FROM message_search_index s '
      'JOIN messages m ON m.id = s.message_id ',
    );
    if (useFts) {
      joins.write(
        'JOIN message_search_fts f ON f.rowid = s.message_id ',
      );
    }
    if (!inlineGroups) {
      joins.write('JOIN chat_groups g ON g.id = s.group_id ');
    }

    final where = <String>[];
    final args = <Object?>[];
    if (inlineGroups) {
      where.add('s.group_id IN ($groupPlaceholders)');
      args.addAll(orderedGroups);
    } else {
      where.add('g.backend_id = ? AND g.backend_session_id IS NULL');
      args.add(localAgentBackendId);
    }
    if (useFts) {
      where.add('f.search_text MATCH ?');
      args.add(_ftsTrigramLiteral(normalized));
    }
    if (!specialFold) {
      where.add('instr(s.search_text, ?) > 0');
      args.add(normalized);
    }

    final cursor = await db.rawQueryCursor('''
      SELECT s.message_id AS id, s.group_id, s.role,
             'completed' AS status, 'plainText' AS content_type,
             m.text, s.timestamp,
             CASE WHEN s.role = 'assistant' THEN '{"isFinalAnswer":true}' ELSE NULL END AS payload_json
      $joins
      WHERE ${where.join(' AND ')}
      ORDER BY s.timestamp DESC, s.message_id DESC
    ''', args, bufferSize: 32);
    try {
      while (await cursor.moveNext()) {
        yield cursor.current;
      }
    } finally {
      await cursor.close();
    }
  }

  @override
  Stream<ChatMessage> messagesMatchingTerms(
    int groupId, {
    required List<String> queries,
    int? beforeMessageId,
  }) async* {
    if (queries.isEmpty) return;
    final db = await database;
    final specialFold = queries.any(LocalChatHistory.hasSpecialUnicodeFold);
    final normalized = [
      for (final term in queries) LocalChatHistory.normalizeSearchText(term),
    ];
    final useFts = !specialFold && normalized.every(_canUseFtsTrigram);

    final joins = StringBuffer(
      'FROM message_search_index s '
      'JOIN messages m ON m.id = s.message_id ',
    );
    if (useFts) {
      joins.write(
        'JOIN message_search_fts f ON f.rowid = s.message_id ',
      );
    }
    final where = <String>['s.group_id = ?'];
    final args = <Object?>[groupId];
    if (beforeMessageId != null) {
      where.add('s.message_id < ?');
      args.add(beforeMessageId);
    }
    if (useFts) {
      where.add('f.search_text MATCH ?');
      args.add(normalized.map(_ftsTrigramLiteral).join(' OR '));
    }
    if (!specialFold) {
      final termFilters =
          normalized.map((_) => 'instr(s.search_text, ?) > 0').join(' OR ');
      where.add('($termFilters)');
      args.addAll(normalized);
    }

    final cursor = await db.rawQueryCursor('''
      SELECT s.message_id AS id, s.group_id, s.role,
             'completed' AS status, 'plainText' AS content_type,
             m.text, s.timestamp,
             CASE WHEN s.role = 'assistant' THEN '{"isFinalAnswer":true}' ELSE NULL END AS payload_json
      $joins
      WHERE ${where.join(' AND ')}
      ORDER BY s.timestamp DESC, s.message_id DESC
    ''', args, bufferSize: 32);
    try {
      while (await cursor.moveNext()) {
        final message = LocalChatHistory.searchBody(cursor.current);
        if (message != null) yield message;
      }
    } finally {
      await cursor.close();
    }
  }

  @override
  Stream<ChatMessage> messagesForSearch(int groupId,
      {int? beforeMessageId}) async* {
    final db = await database;
    final cursor = await db.rawQueryCursor('''
      SELECT s.message_id AS id, s.group_id, s.role,
             'completed' AS status, 'plainText' AS content_type,
             m.text, s.timestamp,
             CASE WHEN s.role = 'assistant' THEN '{"isFinalAnswer":true}' ELSE NULL END AS payload_json
      FROM message_search_index s
      JOIN messages m ON m.id = s.message_id
      WHERE s.group_id = ?
        ${beforeMessageId == null ? '' : 'AND s.message_id < ?'}
      ORDER BY s.timestamp DESC, s.message_id DESC
    ''', [groupId, if (beforeMessageId != null) beforeMessageId],
        bufferSize: 32);
    try {
      while (await cursor.moveNext()) {
        final message = LocalChatHistory.searchBody(cursor.current);
        if (message != null) yield message;
      }
    } finally {
      // The consumer stops as soon as it has enough hits.
      await cursor.close();
    }
  }

  Future<List<ChatMessage>> _hydrateMessageRows(
    List<Map<String, dynamic>> maps,
  ) async {
    if (maps.isEmpty) return const <ChatMessage>[];
    final baseMessages = maps.map(ChatMessage.fromMap).toList(growable: false);
    final ids = baseMessages.map((m) => m.id).whereType<int>().toSet();
    final attachmentsByMessageId = <int, List<ChatAttachment>>{};
    if (ids.isNotEmpty) {
      final attachmentRows = await historyAttachmentRows(ids);
      for (final row in attachmentRows) {
        final messageId = row['message_id'] as int;
        (attachmentsByMessageId[messageId] ??= <ChatAttachment>[])
            .add(ChatAttachment.fromDatabaseMap(row));
      }
    }
    final messages = <ChatMessage>[];
    for (final message in baseMessages) {
      final attachments =
          attachmentsByMessageId[message.id] ?? const <ChatAttachment>[];
      final nextReferenceJson = <String, dynamic>{
        ...?message.referenceJson,
        if (attachments.isNotEmpty)
          'attachments':
              attachments.map((attachment) => attachment.toJson()).toList(),
      };
      messages.add(
        message.copyWith(
          attachments: attachments,
          referenceJson: nextReferenceJson.isEmpty ? null : nextReferenceJson,
        ),
      );
    }
    return messages;
  }

  @override
  Future<List<ChatMessage>> getMessagesByGroup(int groupId) async {
    try {
      final db = await database;
      final List<Map<String, dynamic>> maps = await db.query(
        'messages',
        where: 'group_id = ?',
        whereArgs: [groupId],
        orderBy: 'timestamp DESC, id DESC',
        limit: 20,
      );
      return (await _hydrateMessageRows(maps)).reversed.toList();
    } catch (e) {
      Logger.e(_tag, '获取分组消息失败', e);
      rethrow;
    }
  }

  @override
  Future<List<ChatMessage>> getMessagesByGroupWithPagination({
    required int groupId,
    required int limit,
    required int offset,
  }) async {
    try {
      final db = await database;
      final List<Map<String, dynamic>> maps = await db.query(
        'messages',
        where: 'group_id = ?',
        whereArgs: [groupId],
        orderBy: 'timestamp DESC, id DESC',
        limit: limit,
        offset: offset,
      );
      return (await _hydrateMessageRows(maps)).reversed.toList();
    } catch (e) {
      Logger.e(_tag, '分页获取分组消息失败', e);
      rethrow;
    }
  }

  @override
  Future<int> getGroupMessageCount(int groupId) async {
    try {
      final db = await database;
      final result = await db.rawQuery(
        'SELECT COUNT(*) as count FROM messages WHERE group_id = ?',
        [groupId],
      );
      return Sqflite.firstIntValue(result) ?? 0;
    } catch (e) {
      Logger.e(_tag, '获取分组消息数量失败', e);
      rethrow;
    }
  }

  @override
  Future<void> deleteGroupMessages(int groupId) async {
    try {
      final db = await database;
      await db.transaction((tx) async {
        await _deleteFtsRowsForGroup(tx, groupId);
        await tx.delete(
          'messages',
          where: 'group_id = ?',
          whereArgs: [groupId],
        );
      });
    } catch (e) {
      Logger.e(_tag, '删除分组消息失败', e);
      rethrow;
    }
  }

  Future<List<ChatMessage>> getMessages() async {
    try {
      Logger.d(_tag, '开始加载历史消息...');
      final db = await database;
      final List<Map<String, dynamic>> maps = await db.query(
        'messages',
        orderBy: 'timestamp DESC, id DESC',
        limit: 20, // 默认加载最新的20条消息
      );

      Logger.i(_tag, '成功加载 ${maps.length} 条历史消息');
      return List.generate(maps.length, (i) {
        return ChatMessage.fromMap(maps[i]);
      });
    } catch (e, stackTrace) {
      Logger.e(_tag, '加载历史消息失败', e);
      Logger.e(_tag, '堆栈跟踪', stackTrace);
      rethrow;
    }
  }

  Future<List<ChatMessage>> getMessagesWithPagination({
    required int limit,
    required int offset,
  }) async {
    try {
      Logger.d(_tag, '开始分页加载历史消息...');
      final db = await database;
      final List<Map<String, dynamic>> maps = await db.query(
        'messages',
        orderBy: 'timestamp DESC, id DESC',
        limit: limit,
        offset: offset,
      );

      Logger.i(_tag, '成功加载 ${maps.length} 条历史消息');
      return List.generate(maps.length, (i) {
        return ChatMessage.fromMap(maps[i]);
      });
    } catch (e, stackTrace) {
      Logger.e(_tag, '分页加载历史消息失败', e);
      Logger.e(_tag, '堆栈跟踪', stackTrace);
      rethrow;
    }
  }

  Future<int> getTotalMessageCount() async {
    try {
      final db = await database;
      final result =
          await db.rawQuery('SELECT COUNT(*) as count FROM messages');
      return Sqflite.firstIntValue(result) ?? 0;
    } catch (e) {
      Logger.e(_tag, '获取消息总数失败', e);
      rethrow;
    }
  }

  Future<void> deleteAllMessages() async {
    try {
      Logger.w(_tag, '开始清除所有消息...');
      final db = await database;
      await db.transaction((tx) async {
        if (_ftsTrigramAvailable) {
          await tx.execute('DELETE FROM message_search_fts');
        }
        await tx.delete('messages');
      });
      Logger.i(_tag, '所有消息已清除');
    } catch (e, stackTrace) {
      Logger.e(_tag, '清除消息失败', e);
      Logger.e(_tag, '堆栈跟踪', stackTrace);
      rethrow;
    }
  }

  @override
  Future<void> updateMessage(int id, String newText) async {
    try {
      final db = await database;
      await db.transaction((tx) async {
        await tx.update(
          'messages',
          {'text': newText},
          where: 'id = ?',
          whereArgs: [id],
        );
        await _reindexMessageById(tx, id);
      });
    } catch (e, stackTrace) {
      Logger.e(_tag, '更新消息失败', e);
      Logger.e(_tag, '堆栈跟踪', stackTrace);
      rethrow;
    }
  }

  @override
  Future<void> updateMessageReasoning(int id, String? reasoningContent) async {
    try {
      Logger.d(_tag, '更新消息推理内容 ID: $id');
      Logger.d(_tag,
          '新推理内容: ${reasoningContent?.substring(0, reasoningContent.length.clamp(0, 50))}...');

      final db = await database;
      await db.update(
        'messages',
        {'reasoning_content': reasoningContent},
        where: 'id = ?',
        whereArgs: [id],
      );

      Logger.i(_tag, '消息推理内容更新成功');
    } catch (e, stackTrace) {
      Logger.e(_tag, '更新消息推理内容失败', e);
      Logger.e(_tag, '堆栈跟踪', stackTrace);
      rethrow;
    }
  }

  @override
  Future<bool> testDatabaseConnection() async {
    try {
      final db = await database;
      await db.rawQuery('SELECT 1');
      Logger.i(_tag, '数据库连接测试成功');
      return true;
    } catch (e) {
      Logger.e(_tag, '数据库连接测试失败', e);
      return false;
    }
  }

  Map<String, dynamic> _encodeTurnMap(Map<String, dynamic> map) {
    final encoded = Map<String, dynamic>.from(map);
    final providerState = encoded['provider_state_json'];
    if (providerState is Map) {
      encoded['provider_state_json'] = jsonEncode(providerState);
    }
    return encoded;
  }

  Map<String, dynamic> _decodeTurnMap(Map<String, dynamic> map) {
    final decoded = Map<String, dynamic>.from(map);
    final providerState = decoded['provider_state_json'];
    if (providerState is String && providerState.trim().isNotEmpty) {
      decoded['provider_state_json'] = jsonDecode(providerState);
    }
    return decoded;
  }

  @override
  Future<void> updateMessageStatus(int id, MessageStatus status) async {
    try {
      final db = await database;
      await db.transaction((tx) async {
        await tx.update(
          'messages',
          {'status': status.toString().split('.').last},
          where: 'id = ?',
          whereArgs: [id],
        );
        await _reindexMessageById(tx, id);
      });
    } catch (e, stackTrace) {
      Logger.e(_tag, '更新消息状态失败', e);
      Logger.e(_tag, '堆栈跟踪', stackTrace);
      rethrow;
    }
  }

  @override
  Future<void> updateStructuredMessage(
    int id, {
    required String text,
    required MessageStatus status,
    required MessageContentType contentType,
    String? payloadJson,
  }) async {
    try {
      final db = await database;
      await db.transaction((tx) async {
        await tx.update(
          'messages',
          {
            'text': text,
            'status': status.toString().split('.').last,
            'content_type': contentType.wireName,
            'payload_json': payloadJson,
          },
          where: 'id = ?',
          whereArgs: [id],
        );
        await _reindexMessageById(tx, id);
      });
    } catch (e, stackTrace) {
      Logger.e(_tag, '更新结构化消息失败', e);
      Logger.e(_tag, '堆栈跟踪', stackTrace);
      rethrow;
    }
  }

  @override
  Future<void> deleteMessage(int id) async {
    try {
      Logger.w(_tag, '删除消息 ID: $id');
      final db = await database;
      await db.transaction((tx) async {
        await _deleteFtsRows(tx, [id]);
        await tx.delete(
          'messages',
          where: 'id = ?',
          whereArgs: [id],
        );
      });
      Logger.i(_tag, '消息删除成功');
    } catch (e, stackTrace) {
      Logger.e(_tag, '删除消息失败', e);
      Logger.e(_tag, '堆栈跟踪', stackTrace);
      rethrow;
    }
  }
}
