import 'dart:io';
import 'dart:isolate';

import 'package:crypto/crypto.dart';
import 'package:path/path.dart' as p;
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite/sqflite.dart';

import '../../repositories/chat_recovery_repository.dart';
import '../../utils/logger.dart';
import '../file_tools/file_tool_write_service.dart';

/// Private ownership records for new native image copies. Losing this index
/// may leak space but must never turn a workspace directory into a delete list.
class ManagedAttachmentCopies {
  ManagedAttachmentCopies._(this._db);
  final Database _db;
  static const _tag = 'ManagedAttachmentCopies';
  static const _table = 'managed_attachment_copies';
  static const _batchSize = 8;

  /// Called once before the runtime accepts drafts or starts any execution.
  /// No other lifecycle event (including foreground resume) may collect files.
  static Future<ManagedAttachmentCopies?> open(
      Database db, SharedPreferences preferences, Directory root) async {
    final copies = ManagedAttachmentCopies._(db);
    try {
      await db.execute('''
        CREATE TABLE IF NOT EXISTS $_table (
          path TEXT PRIMARY KEY NOT NULL,
          bytes INTEGER NOT NULL,
          modified INTEGER NOT NULL,
          digest TEXT NOT NULL,
          checked_at INTEGER NOT NULL DEFAULT 0
        )
      ''');
      for (final column in ['local_path', 'thumbnail_path']) {
        await db.execute('CREATE INDEX IF NOT EXISTS idx_attachment_$column '
            'ON message_attachments($column)');
      }
      await db.execute('CREATE INDEX IF NOT EXISTS idx_artifact_source_path '
          'ON artifact_registry(source_path)');
    } catch (_) {
      Logger.w(_tag, 'attachments.index_unavailable');
      return null;
    }
    try {
      await copies._collect(root, ChatRecoveryRepository(preferences));
    } catch (_) {
      Logger.w(_tag, 'attachments.cleanup_skipped');
    }
    return copies;
  }

  /// Validate the fixed layout before any creation or deletion. Follow no
  /// links beneath the trusted support directory, including in parent paths.
  static Future<T> withFile<T>(Directory root, String path,
      {required bool create, required Future<T> Function(File) action}) {
    final parts = path.split('/');
    if (parts.length != 6 ||
        parts.first.isNotEmpty ||
        parts[1] != 'workspaces' ||
        parts[3] != 'attachments' ||
        !const {'persisted', 'generated'}.contains(parts[4]) ||
        parts.skip(1).any((s) => !validSegment(s))) {
      throw const FormatException('Invalid attachment path');
    }
    final file = File(p.joinAll([root.path, ...parts.skip(1)]));
    return FileToolWriteService.withHostFileLock(file.path, () async {
      var parent = root;
      if (create) await parent.create(recursive: true);
      for (final segment in [null, ...parts.sublist(1, 5)]) {
        if (segment != null) parent = Directory(p.join(parent.path, segment));
        final type =
            await FileSystemEntity.type(parent.path, followLinks: false);
        if (type == FileSystemEntityType.notFound && create) {
          await parent.create();
        } else if (type != FileSystemEntityType.directory) {
          if (!create && type == FileSystemEntityType.notFound) break;
          throw const FileSystemException('Invalid attachment directory');
        }
      }
      return action(file);
    });
  }

  /// Each component must be a single filename on the native host.
  static bool validSegment(String value) =>
      value.trim().isNotEmpty &&
      value != '.' &&
      value != '..' &&
      !value.contains(RegExp(r'[/\\\x00-\x1f]')) &&
      !p.isAbsolute(value);

  /// Called only under the file lock after an exclusive create and close.
  /// Registration failure must not prevent use of a successfully saved image.
  Future<void> record(String path, File file) async {
    try {
      final stat = await file.stat();
      final digest = await _digest(file.path);
      await _db.insert(
          _table,
          {
            'path': path,
            'bytes': stat.size,
            'modified': stat.modified.microsecondsSinceEpoch,
            'digest': digest,
          },
          conflictAlgorithm: ConflictAlgorithm.replace);
    } catch (_) {
      Logger.w(_tag, 'attachments.registration_failed');
    }
  }

  static Future<String> _digest(String hostPath) => Isolate.run(() async =>
      (await sha256.bind(File(hostPath).openRead()).first).toString());

  Future<void> _collect(Directory root, ChatRecoveryRepository recovery) async {
    final watch = Stopwatch()..start();
    // Normal messages use indexed lookups. Only unlinked candidates require
    // looking for embedded references in ledgers or unsent checkpoints.
    final rows = await _db.rawQuery('''
      SELECT * FROM $_table c
      WHERE NOT EXISTS (SELECT 1 FROM message_attachments WHERE local_path = c.path)
        AND NOT EXISTS (SELECT 1 FROM message_attachments WHERE thumbnail_path = c.path)
        AND NOT EXISTS (SELECT 1 FROM artifact_registry WHERE source_path = c.path)
      ORDER BY checked_at, rowid LIMIT $_batchSize
    ''');
    if (rows.isEmpty) return;
    final paths = rows.map((row) => row['path'] as String).toList();
    final pending = recovery.attachmentReferences();
    final protected = pending.paths;
    // A text-only draft can link to a file without an attached photo.
    for (final path in paths) {
      if (_needles(path)
          .any((needle) => pending.text.any((text) => text.contains(needle)))) {
        protected.add(path);
      }
    }
    protected.addAll(await _embeddedReferences(
        paths.where((p) => !protected.contains(p)).toList()));

    var deleted = 0;
    var checked = 0;
    var bytesRead = 0;
    final batch = _db.batch();
    for (final row in rows) {
      // Always allow one large file to make progress. Defer the rest to
      // avoid hashing an entire photo selection on the startup path.
      if (bytesRead >= 8 * 1024 * 1024) break;
      checked++;
      final path = row['path'] as String;
      if (!protected.contains(path)) {
        try {
          final removed =
              await withFile(root, path, create: false, action: (file) async {
            if (await FileSystemEntity.type(file.path, followLinks: false) !=
                FileSystemEntityType.file) {
              return false;
            }
            final stat = await file.stat();
            if (stat.size != row['bytes'] ||
                stat.modified.microsecondsSinceEpoch != row['modified']) {
              return false;
            }
            bytesRead += stat.size;
            if (await _digest(file.path) != row['digest']) return false;
            final current = await file.stat();
            if (current.changed != stat.changed ||
                current.modified != stat.modified ||
                current.size != stat.size) {
              return false;
            }
            await file.delete();
            return true;
          });
          if (removed) deleted++;
          // A missing or replaced file is no longer ours.
          batch.delete(_table, where: 'path = ?', whereArgs: [path]);
          continue;
        } catch (_) {
          Logger.w(_tag, 'attachments.file_skipped');
        }
      }
      batch.update(
          _table, {'checked_at': DateTime.now().microsecondsSinceEpoch},
          where: 'path = ?', whereArgs: [path]);
    }
    await batch.commit(noResult: true);
    Logger.runtime(_tag, 'attachments.cleanup', data: {
      'attachmentCount': checked,
      'deletedCount': deleted,
      'elapsedMs': watch.elapsedMilliseconds,
    });
  }

  // A tool result or steered input can exist without a projected message.
  // Each table uses a partial index over rows mentioning the attachment
  // directory. Build it only once, on the first orphan check. SQLite keeps
  // membership current across inserts, edits, deletions and rollbacks.
  static const _references = {
    'messages': ['payload_json', 'reference_json', 'text'],
    'chat_events': ['payload_json', 'content'],
    'chat_turn_steps': ['tool_args_json', 'result_json'],
    'chat_turns': ['provider_state_json', 'user_input', 'final_response_text'],
    'message_attachments': ['provider_file_ref_json'],
    'session_context_snapshots': ['summary_text'],
    'assistant_task_requests': ['attachments_json', 'prompt'],
  };

  static Set<String> _needles(String path) {
    final parts = path.split('/').skip(3);
    return {parts.join('/'), parts.map(Uri.encodeComponent).join('/')};
  }

  Future<Set<String>> _embeddedReferences(List<String> paths) async {
    if (paths.isEmpty) return {};
    final queries = <String>[];
    for (final entry in _references.entries) {
      final table = entry.key;
      final index = 'idx_${table}_attachment_refs';
      final filter = entry.value
          .map((column) => "instr($column, 'attachments/') > 0 OR "
              "instr($column, 'attachments\\') > 0")
          .join(' OR ');
      await _db.execute(
          'CREATE INDEX IF NOT EXISTS $index ON $table(id) WHERE $filter');
      for (final column in entry.value) {
        queries
            .add('SELECT $column FROM $table INDEXED BY $index WHERE $filter');
      }
    }

    // A saved document can use ./attachments/... or an encoded image URL.
    // Match the full suffix across workspaces, preserving ambiguous copies.
    // Backslashes cannot occur in a managed path. Removing JSON escapes
    // handles quoted names even when tool output is serialized twice.
    final checks = <String>[];
    final arguments = <String>[];
    for (final path in paths) {
      final needles = _needles(path);
      final test =
          needles.map((_) => "instr(replace(value, char(92), ''), ?) > 0");
      checks.add('MAX(${test.join(" OR ")}) AS hit${checks.length}');
      arguments.addAll(needles);
    }
    final result = await _db.rawQuery('''
      WITH refs(value) AS (${queries.join(' UNION ALL ')})
      SELECT ${checks.join(', ')} FROM refs WHERE instr(value, 'attachments') > 0
    ''', arguments);
    return {
      for (var i = 0; i < paths.length; i++)
        if (result.single['hit$i'] == 1) paths[i],
    };
  }
}
