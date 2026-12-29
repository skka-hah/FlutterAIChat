import 'dart:async';
import 'dart:collection';
import 'dart:convert';
import 'dart:math';

import 'package:flutter/foundation.dart';
import 'package:sqflite/sqflite.dart';

import '../serial_operations.dart';
import 'axiom_ingest.dart';
import 'diagnostic_event.dart';

/// Safe status for the settings surface. Never expose transport exceptions.
enum UploadIssue {
  localStorage,
  optOutFailed,
  cleanupFailed,
  credentials,
  temporarilyUnavailable
}

/// Single writer and single sender. Network waits never hold a database lock.
class DiagnosticUpload extends ChangeNotifier {
  DiagnosticUpload._(this._db, this._ingest, this._capacity);

  final Database _db;
  final AxiomIngest _ingest;
  final int _capacity;
  final _writes = SerialOperations();
  final _buffer = Queue<String>();
  static const _batchSize = 50;
  int _generation = 0;
  int _queued = 0;
  int _discarded = 0;
  bool _enabled = false;
  bool _persisting = false;
  bool _urgent = false;
  int _retries = 0;
  int _limit = _batchSize;
  Timer? _timer;
  Future<void>? _sending;
  DateTime? _success;
  UploadIssue? _issue;

  /// Uploading requires explicit consent on this installation.
  bool get enabled => _enabled;

  /// Events still waiting for an acknowledgement, including in-flight rows.
  int get pending => _queued + _buffer.length;

  /// Capacity losses and individually rejected events during this process.
  int get discarded => _discarded;

  /// Most recent full acknowledgement in this process.
  DateTime? get lastSuccess => _success;

  /// Current failure category for user feedback.
  UploadIssue? get issue => _issue;

  /// Open the private outbox after a write-only credential has been provisioned.
  static Future<DiagnosticUpload> open(
    String path,
    AxiomIngest ingest, {
    DatabaseFactory? factory,
    int capacity = 10000,
  }) async {
    final db = await (factory ?? databaseFactory).openDatabase(path,
        options: OpenDatabaseOptions(
            version: 1,
            onCreate: (db, _) async {
              await db.execute(
                  'CREATE TABLE events (id INTEGER PRIMARY KEY AUTOINCREMENT, body TEXT NOT NULL)');
              await db.execute('CREATE TABLE consent (id INTEGER PRIMARY KEY)');
            }));
    final upload = DiagnosticUpload._(db, ingest, capacity);
    upload._enabled = (await db.query('consent')).isNotEmpty;
    if (upload.enabled) {
      upload._queued = Sqflite.firstIntValue(
          await db.rawQuery('SELECT count(*) FROM events'))!;
      upload._schedule();
    }
    return upload;
  }

  /// Off immediately invalidates callbacks and discards this installation's backlog.
  Future<void> setEnabled(bool value) async {
    if (value && _enabled) return;
    final current = ++_generation;
    _enabled = false;
    _timer?.cancel();
    _timer = null;
    _ingest.cancel();
    _buffer.clear();
    _urgent = false;
    _retries = 0;
    _limit = _batchSize;
    var revoked = false;
    try {
      await _writes.run(() async {
        // Commit revocation independently. A failed cleanup may never restore
        // consent, including after a restart or a subsequent opt-in.
        await _db.delete('consent');
        revoked = true;
        await _db.delete('events');
        _queued = 0;
        if (value && current == _generation) {
          await _db.insert('consent', {'id': 1});
        }
      });
      if (current == _generation) {
        _enabled = value;
        _issue = null;
        _discarded = 0;
        _success = null;
        _schedule();
      }
    } catch (_) {
      if (current != _generation) return;
      _issue = value
          ? UploadIssue.localStorage
          : revoked
              ? UploadIssue.cleanupFailed
              : UploadIssue.optOutFailed;
    }
    notifyListeners();
  }

  /// Enqueue without waiting for disk or network on the Logger call path.
  void record(DiagnosticEvent event) {
    if (!_enabled) return;
    if (_buffer.length >= 1000) {
      _buffer.removeFirst();
      _discarded++;
    }
    _buffer.add(jsonEncode(event.fields));
    _urgent |= event.fields['level'] == 'error';
    _persist();
  }

  void _persist() {
    if (_persisting || _buffer.isEmpty || !_enabled) return;
    _persisting = true;
    final current = _generation;
    unawaited(_writes.run(() async {
      if (current != _generation) return;
      final count = min(_buffer.length, 100);
      final rows = List.generate(count, (_) => _buffer.removeFirst());
      final overflow = max(0, _queued + count - _capacity);
      try {
        final batch = _db.batch();
        for (final body in rows) {
          batch.insert('events', {'body': body});
        }
        if (overflow > 0) {
          batch.rawDelete(
              'DELETE FROM events WHERE id IN (SELECT id FROM events ORDER BY id LIMIT ?)',
              [overflow]);
        }
        await batch.commit(noResult: true);
        _queued += count - overflow;
        _discarded += overflow;
      } catch (_) {
        _issue = UploadIssue.localStorage;
        _discarded += count;
      }
    }).whenComplete(() {
      _persisting = false;
      if (!_enabled) return;
      notifyListeners();
      _schedule();
      _persist();
    }));
  }

  void _schedule() {
    if (!_enabled || _queued == 0 || _sending != null) return;
    final urgent = _retries == 0 && (_urgent || _queued >= _batchSize);
    if (_timer != null && !urgent) return;
    _timer?.cancel();
    final seconds = _retries > 0 ? min(900, 5 << min(8, _retries - 1)) : 30;
    _timer = Timer(urgent ? Duration.zero : Duration(seconds: seconds), () {
      _timer = null;
      unawaited(flush());
    });
  }

  /// Flush persisted rows on request or backgrounding. Calls share a single send.
  Future<void> flush() async {
    if (!_enabled) return;
    final current = _generation;
    while (_persisting && current == _generation) {
      await _writes.run(() async {});
    }
    if (!_enabled || current != _generation) return;
    _timer?.cancel();
    _timer = null;
    _urgent = false;
    await (_sending ??= _drain(current).whenComplete(() {
      _sending = null;
      _schedule();
    }));
  }

  Future<void> _drain(int current) async {
    try {
      while (_enabled && current == _generation && _queued > 0) {
        final rows = await _db.query('events', orderBy: 'id', limit: _limit);
        if (rows.isEmpty || current != _generation) return;
        final result =
            await _ingest.send([for (final row in rows) row['body'] as String]);
        if (current != _generation) return;
        if (result == IngestResult.rejected && rows.length > 1) {
          // Some rows may already be accepted. Keep eventId stable across retries.
          _limit = max(1, rows.length ~/ 2);
          continue;
        }
        if (result == IngestResult.retry ||
            result == IngestResult.unauthorized) {
          _issue = result == IngestResult.unauthorized
              ? UploadIssue.credentials
              : UploadIssue.temporarilyUnavailable;
          _retries++;
          return;
        }
        await _writes.run(() async {
          if (current != _generation) return;
          final removed = await _db
              .delete('events', where: 'id <= ?', whereArgs: [rows.last['id']]);
          _queued -= removed;
          if (result == IngestResult.rejected) {
            _discarded += removed;
          } else {
            _success = DateTime.now();
          }
        });
        if (current != _generation) return;
        _issue = null;
        _retries = 0;
        _limit = _batchSize;
        notifyListeners();
      }
    } catch (_) {
      _issue = UploadIssue.localStorage;
      _retries++;
    } finally {
      if (current == _generation) notifyListeners();
    }
  }

  /// Preserve consent and committed rows for the next startup.
  Future<void> close() async {
    _enabled = false;
    _generation++;
    _timer?.cancel();
    _ingest.cancel();
    await _writes.run(() => _db.close());
    dispose();
  }
}
