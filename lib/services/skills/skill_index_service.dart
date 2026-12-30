import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;

import '../../models/skill/bundled_skill.dart';
import '../../models/skill/installed_skill_record.dart';
import '../../models/skill/skill_catalog_entry.dart';
import '../../models/skill/skill_descriptor.dart';
import '../../models/skill/skill_read_cursor.dart';
import 'skill_frontmatter_parser.dart';
import 'skill_storage_service.dart';

/// Metadata and invalid packages found during one scan of the installed root.
class SkillIndexResult {
  final List<SkillCatalogEntry> entries;
  final List<InstalledSkillRecord> invalidRecords;

  const SkillIndexResult({required this.entries, required this.invalidRecords});
}

/// Discovers skill frontmatter without loading the Markdown instructions.
class SkillIndexService {
  SkillIndexService({
    required SkillStorageService storageService,
    SkillFrontmatterParser frontmatterParser = const SkillFrontmatterParser(),
    Set<String> preinstalledSkillIds = const {},
  })  : _storageService = storageService,
        _frontmatterParser = frontmatterParser,
        _preinstalledSkillIds = preinstalledSkillIds;

  final SkillStorageService _storageService;
  final SkillFrontmatterParser _frontmatterParser;
  final Set<String> _preinstalledSkillIds;

  Future<SkillIndexResult> loadIndex({
    Set<String> disabledSkillIds = const {},
  }) async {
    final directory = await _storageService.installedSkillsDirectory();
    final builtin = _preinstalledSkillIds.isEmpty
        ? null
        : await _storageService.installedSkillsDirectory(preinstalled: true);
    final entries = <SkillCatalogEntry>[];
    final invalid = <InstalledSkillRecord>[];
    final ids = <String>{};
    final children = [
      if (builtin != null)
        ...builtin.listSync(followLinks: false).whereType<Directory>(),
      ...directory.listSync(followLinks: false).whereType<Directory>(),
    ]..sort((a, b) => a.path.compareTo(b.path));
    for (final child in children) {
      final folder = p.basename(child.path);
      final id = normalizeSkillId(folder);
      final preinstalled = child.parent.path == builtin?.path;
      if (preinstalled
          ? !_preinstalledSkillIds.contains(folder)
          : isPreinstalledSkillId(id)) {
        continue;
      }
      try {
        if (id.isEmpty || ids.contains(id)) {
          throw const SkillFrontmatterFormatException(
              'Missing or duplicate skill ID.');
        }
        final file = File(p.join(child.path, 'SKILL.md'));
        final metadata = _frontmatterParser.parse(await _readFrontmatter(file));
        ids.add(id);
        entries.add(SkillCatalogEntry(
          id: id,
          name: metadata.name,
          description: metadata.description,
          compatibility: metadata.compatibility,
          modelInvocable: metadata.modelInvocable,
          userInvocable: metadata.userInvocable,
          qualifiedPath: preinstalled
              ? preinstalledSkillPath(id)
              : '/skills/installed/$folder',
          isEnabled: preinstalled || !disabledSkillIds.contains(id),
          isPreinstalled: preinstalled,
        ));
      } on SkillFrontmatterFormatException catch (error) {
        invalid.add(_invalid(id, error.message));
      } on FileSystemException {
        invalid.add(_invalid(id, 'Cannot read SKILL.md.'));
      } on FormatException {
        invalid.add(_invalid(id, 'SKILL.md frontmatter must be UTF-8.'));
      }
    }
    return SkillIndexResult(entries: entries, invalidRecords: invalid);
  }

  /// Reads the selected entry file and revalidates it before loading.
  Future<SkillDescriptor?> loadSkill(SkillCatalogEntry entry) async {
    final installed = await _storageService.skillDirectory(
      p.posix.basename(entry.qualifiedPath),
      preinstalled: entry.isPreinstalled,
    );
    try {
      final file = File(p.join(installed.path, 'SKILL.md'));
      final content = await file.readAsString();
      final parsed = _frontmatterParser.parse(content);
      if (parsed.name != entry.name) {
        return null;
      }
      return SkillDescriptor(
        id: entry.id,
        name: parsed.name,
        description: parsed.description,
        compatibility: parsed.compatibility,
        modelInvocable: parsed.modelInvocable,
        userInvocable: parsed.userInvocable,
        bodyText: parsed.body,
        bodyOffset: parsed.bodyOffset,
        contentHash: SkillReadCursor.hash(content),
        skillRootPath: entry.qualifiedPath,
        entryFilePath: '${entry.qualifiedPath}/SKILL.md',
        sourceType: await _sourceType(installed, entry.id),
        isEnabled: entry.isEnabled,
        isPreinstalled: entry.isPreinstalled,
      );
    } on SkillFrontmatterFormatException {
      return null;
    } on FileSystemException {
      return null;
    } on FormatException {
      return null;
    }
  }

  Future<SkillSourceType> _sourceType(Directory installed, String id) async {
    final record = File(p.join(installed.path, '.skill-source.json'));
    if (!await record.exists()) return SkillSourceType.localInstalled;
    try {
      final data = jsonDecode(await record.readAsString());
      if (data is Map && data['kind'] == 'bundled' && data['id'] == id) {
        return SkillSourceType.bundledInstalled;
      }
    } on FormatException {
      // Keep the original source classification for older records.
    } on FileSystemException {
      // The entry was already validated independently from its provenance.
    }
    return SkillSourceType.githubInstalled;
  }

  Future<String> _readFrontmatter(File file) async {
    final source = StringBuffer();
    var foundOpening = false;
    // Keep discovery independent of the body encoding and stop at the
    // closing marker. Latin-1 preserves the bytes until the header is isolated.
    final lines = file
        .openRead(0, SkillFrontmatterParser.maxFrontmatterBytes)
        .transform(latin1.decoder)
        .transform(const LineSplitter());
    await for (final line in lines) {
      source.writeln(line);
      if (line.trimRight() != '---' &&
          (foundOpening || line.trim() != '\xEF\xBB\xBF---')) {
        continue;
      }
      if (foundOpening) return utf8.decode(latin1.encode(source.toString()));
      foundOpening = true;
    }
    throw const SkillFrontmatterFormatException(
        'Missing or oversized frontmatter.');
  }

  InstalledSkillRecord _invalid(String id, String message) =>
      InstalledSkillRecord(
        skillId: id,
        status: InstalledSkillStatus.invalid,
        installNotes: message,
      );
}
