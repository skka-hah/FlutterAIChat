import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import '../../models/skill/bundled_skill.dart';

typedef SkillsRootDirectoryProvider = Future<Directory> Function();

class SkillStorageService {
  SkillStorageService({
    SkillsRootDirectoryProvider? rootDirectoryProvider,
  }) : _rootDirectoryProvider =
            rootDirectoryProvider ?? getApplicationSupportDirectory;

  final SkillsRootDirectoryProvider _rootDirectoryProvider;

  Future<Directory> skillsRootDirectory() async {
    final root = await _rootDirectoryProvider();
    final directory = Directory(p.join(root.path, 'skills'));
    if (!await directory.exists()) {
      await directory.create(recursive: true);
    }
    return directory;
  }

  /// Returns the managed or user-installed catalog and repairs interrupted swaps.
  Future<Directory> installedSkillsDirectory(
      {bool preinstalled = false}) async {
    final root = await skillsRootDirectory();
    final directory = Directory(p.join(root.path,
        preinstalled ? preinstalledSkillDirectoryName : 'installed'));
    directory.createSync(recursive: true);
    _recoverReplacements(directory);
    return directory;
  }

  Future<Directory> skillDirectory(String skillId,
      {bool preinstalled = false}) async {
    final installedRoot =
        await installedSkillsDirectory(preinstalled: preinstalled);
    return Directory(p.join(installedRoot.path, skillId));
  }

  /// Builds a package beside the installed catalog, on the same filesystem.
  Future<Directory> createInstallStagingDirectory() async {
    final root = await skillsRootDirectory();
    final stagingRoot = Directory(p.join(root.path, '.staging'));
    await stagingRoot.create(recursive: true);
    return stagingRoot.createTemp('package-');
  }

  /// Publishes a complete package and keeps the old version recoverable until
  /// the replacement is in place. Returns null if publication or replacement
  /// is denied. A publication guard runs synchronously alongside the rename.
  Future<Directory?> publishInstall({
    required Directory staging,
    required String skillId,
    required bool Function(Directory installed) canReplace,
    bool Function(Directory installedRoot)? allowPublish,
    bool preinstalled = false,
  }) async {
    final installed = await skillDirectory(skillId, preinstalled: preinstalled);
    if (allowPublish?.call(installed.parent) == false) return null;
    if (!installed.existsSync()) {
      return staging.renameSync(installed.path);
    }
    if (!canReplace(installed)) {
      return null;
    }
    final backups = _backupDirectory(installed.parent);
    backups.createSync(recursive: true);
    // Keep both renames in one synchronous section so app readers see either
    // complete version. A later scan repairs an interruption between renames.
    final backup = installed.renameSync(p.join(backups.path, skillId));
    try {
      staging.renameSync(installed.path);
    } on FileSystemException {
      backup.renameSync(installed.path);
      rethrow;
    }
    _discardBackup(backup);
    return installed;
  }

  Directory _backupDirectory(Directory installed) => Directory(p.join(
      installed.parent.path,
      p.basename(installed.path) == preinstalledSkillDirectoryName
          ? '.builtin-backup'
          : '.backup'));

  void _recoverReplacements(Directory installed) {
    final backups = _backupDirectory(installed);
    if (!backups.existsSync()) {
      return;
    }
    for (final backup
        in backups.listSync(followLinks: false).whereType<Directory>()) {
      final target = Directory(p.join(installed.path, p.basename(backup.path)));
      if (target.existsSync()) {
        _discardBackup(backup);
      } else {
        backup.renameSync(target.path);
      }
    }
  }

  void _discardBackup(Directory backup) {
    try {
      backup.deleteSync(recursive: true);
    } on FileSystemException {
      // A complete published package is already usable. Retry on the next scan.
    }
  }
}
