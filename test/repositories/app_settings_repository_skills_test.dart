import 'package:ai_chat/repositories/app_settings_repository.dart';
import 'package:ai_chat/models/skill/bundled_skill.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  group('AppSettingsRepository skills', () {
    late SharedPreferences preferences;
    late AppSettingsRepository repository;

    setUp(() async {
      SharedPreferences.setMockInitialValues({});
      preferences = await SharedPreferences.getInstance();
      repository = AppSettingsRepository(
        preferences,
        localDefaultsLoader: () async => null,
      );
    });

    test('returns empty disabled skills by default', () async {
      expect(await repository.getDisabledSkillIds(), isEmpty);
    });

    test('disables and re-enables a skill id', () async {
      await repository.disableSkillId('edge-to-edge');
      expect(await repository.getDisabledSkillIds(), {'edge-to-edge'});

      await repository.enableSkillId('edge-to-edge');
      expect(await repository.getDisabledSkillIds(), isEmpty);
    });

    test('ignores saved preinstalled opt-outs and refuses to add one',
        () async {
      await preferences.setStringList('skills.disabled_ids', [
        ' $skillCreatorId ',
        'CREATE_PERSONAL_TASK',
        'edge-to-edge',
      ]);
      expect(await repository.getDisabledSkillIds(), {'edge-to-edge'});
      await preferences.remove('skills.disabled_ids');

      await repository.disableSkillId(skillCreatorId);
      await repository.disableSkillId(' CREATE_PERSONAL_TASK ');
      expect(preferences.getStringList('skills.disabled_ids'), isNull);

      await repository.disableSkillId('edge-to-edge');
      expect(preferences.getStringList('skills.disabled_ids'), ['edge-to-edge']);
    });

    test('stores the latest skill install url', () async {
      await repository.saveLatestSkillInstallUrl(
        'https://github.com/android/skills/tree/main/edge-to-edge',
      );

      expect(
        await repository.getLatestSkillInstallUrl(),
        'https://github.com/android/skills/tree/main/edge-to-edge',
      );
    });

  });
}
