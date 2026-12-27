import '../../models/skill/skill_catalog_entry.dart';
import '../../models/skill/skill_descriptor.dart';
import '../../repositories/app_settings_repository.dart';
import 'skill_index_service.dart';
import 'skill_storage_service.dart';

/// Exposes the local skill catalog and loads a selected skill on demand.
class SkillRuntimeService {
  SkillRuntimeService({
    required SkillStorageService storageService,
    AppSettingsRepository? settingsRepository,
    SkillIndexService? indexService,
  })  : _indexService =
            indexService ?? SkillIndexService(storageService: storageService),
        _settingsRepository = settingsRepository;

  final SkillIndexService _indexService;
  final AppSettingsRepository? _settingsRepository;

  /// Lists metadata for every installed skill on the management surface.
  Future<List<SkillCatalogEntry>> listInstalledSkills() async {
    final disabled =
        await _settingsRepository?.getDisabledSkillIds() ?? const <String>{};
    return (await _indexService.loadIndex(disabledSkillIds: disabled)).entries;
  }

  /// Lists enabled metadata, which the composer can display without opening bodies.
  Future<List<SkillCatalogEntry>> listAvailableSkills() async {
    final installed = await listInstalledSkills();
    return installed.where((skill) => skill.isEnabled).toList(growable: false);
  }

  Future<List<SkillCatalogEntry>> listSkillCatalogEntries() =>
      listAvailableSkills();

  /// Resolves a stable ID first, then accepts an unambiguous display name.
  Future<SkillDescriptor?> loadSkillById(String lookup) async {
    final key = normalizeSkillId(lookup);
    if (key.isEmpty) return null;

    final skills = await listInstalledSkills();
    final exact = skills.where((skill) => skill.id == key).firstOrNull;
    if (exact != null) {
      return exact.isEnabled ? _indexService.loadSkill(exact) : null;
    }
    final aliases =
        skills.where((skill) => normalizeSkillId(skill.name) == key);
    final match = aliases.firstOrNull;
    if (match == null || !match.isEnabled || aliases.skip(1).isNotEmpty) {
      return null;
    }
    return _indexService.loadSkill(match);
  }
}
