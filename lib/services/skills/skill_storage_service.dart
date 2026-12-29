import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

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

  Future<Directory> installedSkillsDirectory() async {
    final root = await skillsRootDirectory();
    final directory = Directory(p.join(root.path, 'installed'));
    directory.createSync(recursive: true);
    _recoverReplacements(root, directory);
    return directory;
  }

  Future<Directory> skillDirectory(String skillId) async {
    final installedRoot = await installedSkillsDirectory();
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
  }) async {
    final installed = await skillDirectory(skillId);
    if (allowPublish?.call(installed.parent) == false) return null;
    if (!installed.existsSync()) {
      return staging.renameSync(installed.path);
    }
    if (!canReplace(installed)) {
      return null;
    }
    final backups =
        Directory(p.join(p.dirname(p.dirname(installed.path)), '.backup'));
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

  void _recoverReplacements(Directory root, Directory installed) {
    final backups = Directory(p.join(root.path, '.backup'));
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
