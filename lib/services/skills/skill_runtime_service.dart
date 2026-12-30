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

  /// Lists the skills the planner is allowed to discover.
  Future<List<SkillCatalogEntry>> listSkillCatalogEntries() async =>
      (await listAvailableSkills())
          .where((skill) => skill.modelInvocable)
          .toList();

  /// Lists explicit slash commands for the local composer.
  Future<List<SkillCatalogEntry>> listUserInvocableSkills() async =>
      (await listAvailableSkills())
          .where((skill) => skill.userInvocable)
          .toList();

  /// Reads the installed package named on a receipt without activating it.
  Future<SkillDescriptor?> inspectInstalledSkill({
    required String id,
    required String qualifiedPath,
  }) async {
    final entries = await listInstalledSkills();
    final entry = entries
        .where((item) => item.id == id && item.qualifiedPath == qualifiedPath)
        .singleOrNull;
    return entry == null ? null : _indexService.loadSkill(entry);
  }

  /// Resolves a stable ID first, then accepts an unambiguous display name.
  Future<SkillDescriptor?> loadSkillById(
    String lookup, {
    SkillInvocationSource source = SkillInvocationSource.model,
  }) async {
    final key = normalizeSkillId(lookup);
    if (key.isEmpty) return null;

    final skills = await listInstalledSkills();
    final exact = skills.where((skill) => skill.id == key).firstOrNull;
    final aliases =
        skills.where((skill) => normalizeSkillId(skill.name) == key);
    final match = exact ?? (aliases.length == 1 ? aliases.single : null);
    if (match == null || !match.allowsInvocation(source)) {
      return null;
    }
    final descriptor = await _indexService.loadSkill(match);
    return descriptor?.allowsInvocation(source) == true ? descriptor : null;
  }
}
