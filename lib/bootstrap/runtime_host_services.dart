import 'dart:io';

import 'package:path/path.dart' as path;
import 'package:path_provider/path_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../database/database_helper.dart';
import '../models/skill/github_skill_source.dart';
import '../models/skill/skill_catalog_entry.dart';
import '../repositories/app_settings_repository.dart';
import '../repositories/assistant_task_repository.dart';
import '../repositories/chat_event_repository.dart';
import '../repositories/chat_turn_repository.dart';
import '../services/agent_run_manager.dart';
import '../services/attachments/chat_attachment_storage_service.dart';
import '../services/attachments/managed_attachment_copies.dart';
import '../services/artifact/artifact_file_storage_service.dart';
import '../services/assistant_profile_store.dart';
import '../services/assistant_task_service.dart';
import '../services/default_file_tool_adapters.dart';
import '../services/file_tools/file_tool_host_adapters.dart';
import '../services/skills/github_skill_fetcher.dart';
import '../services/skills/github_skill_source_resolver.dart';
import '../services/skills/skill_index_service.dart';
import '../services/skills/skill_installer_service.dart';
import '../services/skills/skill_runtime_service.dart';
import '../services/skills/skill_storage_service.dart';
import '../storage/chat_storage.dart';
import '../storage/web_chat_storage.dart';

typedef AppSupportDirectoryProvider = Future<Directory> Function();

/// Composes the opt-in assistant on hosts with transactional chat storage.
Future<AssistantTaskService?> buildRuntimeAssistantTaskService({
  required bool enabled,
  required ChatStorage storage,
  required ChatTurnRepository turns,
  ChatEventRepository? events,
  required AgentRunManager runs,
  required AssistantTaskDispatch dispatch,
}) async {
  if (!enabled) return null;
  final AssistantTaskRepository? repository = switch (storage) {
    final DatabaseHelper db => AssistantTaskRepository(db),
    final WebChatStorage web => AssistantTaskRepository.web(web),
    _ => null,
  };
  if (repository == null) return null;
  final service = AssistantTaskService(
    repository: repository,
    turns: turns,
    events: events ?? ChatEventRepository(storage),
    runs: runs,
    dispatch: dispatch,
  );
  await service.restore();
  return service;
}

/// Composes the assistant personality store matching the host's storage layer.
AssistantProfileStore? buildRuntimeAssistantProfileStore({
  required bool isWeb,
  required AssistantTaskService? assistant,
  required SharedPreferences preferences,
}) {
  if (assistant == null) return null;
  return isWeb
      ? AssistantProfileStore.preferences(preferences)
      : AssistantProfileStore();
}

/// Host-backed runtime services that depend on filesystem availability.
class RuntimeHostServices {
  const RuntimeHostServices({
    required this.artifactFileStorageService,
    required this.chatAttachmentStorageService,
    required this.fileToolAdapters,
    required this.skillStorageService,
    required this.skillIndexService,
    required this.skillRuntimeService,
    required this.skillInstallerService,
  });

  final ArtifactFileStorageService? artifactFileStorageService;
  final ChatAttachmentStorageService? chatAttachmentStorageService;
  final FileToolHostAdapters? fileToolAdapters;
  final SkillStorageService skillStorageService;
  final SkillIndexService skillIndexService;
  final SkillRuntimeService skillRuntimeService;
  final SkillInstallerService skillInstallerService;
}

Future<RuntimeHostServices> buildRuntimeHostServices({
  required bool isWeb,
  required ChatStorage storage,
  required AppSettingsRepository settingsRepository,
  bool supportsPersonalTaskScheduling = false,
  AppSupportDirectoryProvider appSupportDirectoryProvider =
      getApplicationSupportDirectory,
}) async {
  if (isWeb) {
    final skillStorageService = _UnsupportedSkillStorageService();
    final skillIndexService = SkillIndexService(
      storageService: skillStorageService,
    );
    final skillRuntimeService = _WebSkillRuntimeService(
      storageService: skillStorageService,
      settingsRepository: settingsRepository,
      indexService: skillIndexService,
    );
    final skillInstallerService = _WebSkillInstallerService(
      storageService: skillStorageService,
      sourceResolver: const GitHubSkillSourceResolver(),
      fetcher: const _UnsupportedSkillSourceFetcher(),
    );
    return RuntimeHostServices(
      artifactFileStorageService: null,
      chatAttachmentStorageService: null,
      fileToolAdapters: null,
      skillStorageService: skillStorageService,
      skillIndexService: skillIndexService,
      skillRuntimeService: skillRuntimeService,
      skillInstallerService: skillInstallerService,
    );
  }

  final appSupportDirectory = await appSupportDirectoryProvider();
  final agentRootDirectory = Directory(
    path.join(appSupportDirectory.path, 'agent'),
  );
  final fileToolAdapters =
      await buildDefaultFileToolHostAdapters(agentRootDirectory.path);
  final artifactFileStorageService = ArtifactFileStorageService(
    rootDirectory: agentRootDirectory,
    workspaceIdResolver: (groupId) async {
      return (await storage.getGroupById(groupId))?.workspaceId;
    },
  );
  final skillStorageService = SkillStorageService(
    rootDirectoryProvider: () async => agentRootDirectory,
  );
  final skillInstallerService = SkillInstallerService(
    storageService: skillStorageService,
    sourceResolver: const GitHubSkillSourceResolver(),
    fetcher: GitHubSkillFetcher(),
    supportsPersonalTaskScheduling: supportsPersonalTaskScheduling,
  );
  await skillInstallerService.ensurePreinstalledSkills();
  final skillIndexService = SkillIndexService(
    storageService: skillStorageService,
    preinstalledSkillIds: {
      for (final skill in skillInstallerService.bundledCatalog)
        if (skill.preinstalled) skill.id,
    },
  );
  final skillRuntimeService = SkillRuntimeService(
    storageService: skillStorageService,
    settingsRepository: settingsRepository,
    indexService: skillIndexService,
  );
  await artifactFileStorageService.ensureReady();
  // Only this cold-start boundary has no in-memory drafts or running turns.
  final copies = storage is DatabaseHelper
      ? await ManagedAttachmentCopies.open(
          await storage.database,
          await SharedPreferences.getInstance(),
          agentRootDirectory,
        )
      : null;
  final chatAttachmentStorageService = ChatAttachmentStorageService(
    resolveRootDirectory: () async => agentRootDirectory,
    copies: copies,
  );
  return RuntimeHostServices(
    artifactFileStorageService: artifactFileStorageService,
    chatAttachmentStorageService: chatAttachmentStorageService,
    fileToolAdapters: fileToolAdapters
        ?.withSkillReadPolicy(skillRuntimeService.modelReadableDirectories),
    skillStorageService: skillStorageService,
    skillIndexService: skillIndexService,
    skillRuntimeService: skillRuntimeService,
    skillInstallerService: skillInstallerService,
  );
}

class _WebSkillRuntimeService extends SkillRuntimeService {
  _WebSkillRuntimeService({
    required super.storageService,
    super.settingsRepository,
    super.indexService,
  });

  @override
  Future<List<SkillCatalogEntry>> listInstalledSkills() async => const [];
}

class _WebSkillInstallerService extends SkillInstallerService {
  _WebSkillInstallerService({
    required super.storageService,
    required super.sourceResolver,
    required super.fetcher,
  }) : super(supportsBundledInstallation: false);

  static const String _unsupportedMessage = 'Web 平台暂不支持本地 Skill 安装。';

  @override
  Future<SkillInstallPreview> previewFromGitHubUrl(String input) {
    throw const SkillInstallerException(_unsupportedMessage);
  }

  @override
  Future<SkillInstallResult> installFromGitHubUrl(String input) {
    throw const SkillInstallerException(_unsupportedMessage);
  }
}

class _UnsupportedSkillStorageService extends SkillStorageService {
  _UnsupportedSkillStorageService()
      : super(
          rootDirectoryProvider: _unsupportedRootDirectoryProvider,
        );

  static Future<Directory> _unsupportedRootDirectoryProvider() async {
    throw UnsupportedError('Web 平台不提供本地 skills 目录。');
  }
}

class _UnsupportedSkillSourceFetcher implements SkillSourceFetcher {
  const _UnsupportedSkillSourceFetcher();

  @override
  Future<SkillSourceSnapshot> fetchSkillFiles(GitHubSkillSource source) async {
    throw const SkillInstallerException('Web 平台暂不支持本地 Skill 安装。');
  }
}
