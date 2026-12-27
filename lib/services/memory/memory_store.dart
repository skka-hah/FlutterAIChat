import 'dart:io';

import '../../utils/serial_operations.dart';
import '../file_tools/file_tool_host_adapters.dart';

/// An indexed, editable Markdown topic. Paths are relative to /memories.
class MemoryTopic {
  const MemoryTopic._(this.path, this.name, this.description, this.type,
      this.text, this._source);

  /// Locally validated topic path, never supplied by the extractor.
  final String path;

  /// Short name shown in the management sheet.
  final String name;

  /// One-line relevance hint from the topic metadata.
  final String description;

  /// Category in the shared memory format.
  final String type;

  /// Body without frontmatter.
  final String text;
  final String _source;
}

/// File-backed topics shared by explicit tool use and local settings.
class MemoryStore {
  MemoryStore(FileToolHostAdapters files) : _files = files.forSession();

  final FileToolHostAdapters _files;
  final _mutations = SerialOperations();
  static const _index = 'MEMORY.md';
  static const _types = {'user', 'feedback', 'project', 'reference'};
  static final _pointer = RegExp(r'^\s*[-*]\s+\[[^\]]+\]\(([^)]+)\)');
  static final _frontmatter = RegExp(r'^---\r?\n([\s\S]*?)\r?\n---\r?\n');

  Future<String?> _read(String path) async {
    final root = _files.rootService;
    final parts = ['memories', ...path.split('/')];
    for (var i = 0; i < parts.length; i++) {
      final part = parts[i];
      if (part.isEmpty ||
          part.startsWith('.') ||
          part.contains(RegExp(r'[\\:\x00]'))) {
        throw const FormatException('Invalid topic path');
      }
      final host = root.resolveHostPath(parts.take(i + 1).join('/'));
      final kind = await FileSystemEntity.type(host, followLinks: false);
      if (kind == FileSystemEntityType.notFound) return null;
      if (kind !=
          (i == parts.length - 1
              ? FileSystemEntityType.file
              : FileSystemEntityType.directory)) {
        throw const FormatException('Invalid topic type');
      }
    }
    final file = root.resolveFile('memories/$path');
    final stat = await file.stat();
    if (stat.size > 65536) throw const FormatException('Oversized topic');
    final content = await file.readAsString();
    _files.sessionGuard.markRead(
      filePath: '/memories/$path',
      version: _files.sessionGuard.snapshotForStat(stat),
    );
    return content;
  }

  /// Read only indexed Markdown, leaving unrelated files and invalid links alone.
  Future<List<MemoryTopic>> list() async {
    final index = await _read(_index);
    if (index == null) return const [];
    final entries = <MemoryTopic>[];
    final seen = <String>{};
    for (final line in index.split('\n').take(200)) {
      final path = _pointer.firstMatch(line)?.group(1);
      if (path == null ||
          path.toUpperCase() == 'MEMORY.MD' ||
          !path.endsWith('.md') ||
          !seen.add(path)) {
        continue;
      }
      try {
        final source = await _read(path);
        if (source == null) continue;
        final header = _frontmatter.firstMatch(source);
        if (header == null) continue;
        final fields = <String, String>{};
        for (final row in header.group(1)!.split('\n')) {
          final colon = row.indexOf(':');
          if (colon < 1) continue;
          fields[row.substring(0, colon).trim()] =
              row.substring(colon + 1).trim();
        }
        final name = fields['name'];
        final description = fields['description'];
        final type = fields['type'];
        final text = source.substring(header.end).trim();
        if (name == null ||
            description == null ||
            type == null ||
            !_types.contains(type) ||
            text.isEmpty) {
          continue;
        }
        entries.add(MemoryTopic._(path, name, description, type, text, source));
      } on FormatException {
        continue;
      } on FileSystemException {
        continue;
      }
    }
    return entries;
  }

  Set<String> _indexedPaths(String index) => index
      .split('\n')
      .take(200)
      .map((line) => _pointer.firstMatch(line)?.group(1))
      .whereType<String>()
      .toSet();

  /// A side-model selection refers to a snapshot, not a position in the
  /// latest index. Re-read only the selected topics, never a replacement.
  Future<List<MemoryTopic>> stillCurrent(List<MemoryTopic> selected) =>
      _mutations.run(() async {
        final index = await _read(_index);
        if (index == null) return <MemoryTopic>[];
        final paths = _indexedPaths(index);
        return [
          for (final topic in selected)
            if (paths.contains(topic.path) &&
                await _read(topic.path) == topic._source)
              topic,
        ];
      });

  /// Creates a bounded topic or revises one selected from a previous snapshot.
  /// A late background result cannot overwrite a changed or deleted topic.
  Future<void> save({
    MemoryTopic? original,
    // Automatic writes can lose permission while waiting for other mutations.
    Future<bool> Function()? canSave,
    required String name,
    required String description,
    required String type,
    required String text,
  }) =>
      _mutations.run(() async {
        if (!_types.contains(type) ||
            name.trim().isEmpty ||
            name.length > 64 ||
            description.trim().isEmpty ||
            description.length > 96 ||
            text.trim().isEmpty ||
            text.length > 2000 ||
            name.contains(RegExp(r'[\[\]\r\n]')) ||
            description.contains(RegExp(r'[\r\n]'))) {
          throw const FormatException('Invalid topic');
        }
        final path = original?.path ??
            'note_${DateTime.now().microsecondsSinceEpoch}.md';
        final content =
            '---\nname: $name\ndescription: $description\ntype: $type\n---\n\n${text.trim()}\n';
        final index = await _read(_index) ?? '';
        // An explicit edit can remove just the index entry. Background
        // formation must not put the old topic back, even if the file exists.
        if (canSave != null &&
            original != null &&
            !_indexedPaths(index).contains(path)) {
          return;
        }
        if (original == null && index.split('\n').length >= 200) {
          throw StateError('Memory index full');
        }
        final updated =
            _withPointer(index, path, '- [$name]($path) — $description');
        if (await _read(path) != original?._source) {
          throw StateError('Topic changed');
        }
        if (canSave != null && !await canSave()) return;
        final writer = _files.writeService!;
        await writer.writeFile(
            relativePath: 'memories/$path', content: content);
        if (updated == index) return;
        try {
          await writer.writeFile(
              relativePath: 'memories/$_index', content: updated);
        } catch (_) {
          if (original == null) {
            await writer.deletePath(relativePath: 'memories/$path');
          } else {
            await writer.writeFile(
                relativePath: 'memories/$path', content: original._source);
          }
          rethrow;
        }
      });

  /// Delete one known topic and remove its index pointer, keeping MEMORY.md.
  Future<void> delete(MemoryTopic topic) => _mutations.run(() async {
        final index = await _read(_index) ?? '';
        if (await _read(topic.path) != topic._source) {
          throw StateError('Topic changed');
        }
        final writer = _files.writeService!;
        await writer.writeFile(
            relativePath: 'memories/$_index',
            content: _withPointer(index, topic.path, null));
        try {
          await writer.deletePath(relativePath: 'memories/${topic.path}');
        } catch (_) {
          await writer.writeFile(
              relativePath: 'memories/$_index', content: index);
          rethrow;
        }
      });

  String _withPointer(String index, String path, String? pointer) {
    final lines = index.trimRight().split('\n');
    final position =
        lines.indexWhere((l) => _pointer.firstMatch(l)?.group(1) == path);
    lines.removeWhere((l) => _pointer.firstMatch(l)?.group(1) == path);
    if (pointer != null) lines.insert(position < 0 ? 0 : position, pointer);
    return lines.join('\n').trimRight();
  }
}
