import 'package:ai_chat/models/chat_group.dart';
import 'package:ai_chat/models/chat_message.dart';
import 'package:ai_chat/models/response/message_content_type.dart';
import 'package:ai_chat/models/skill/skill_descriptor.dart';
import 'package:ai_chat/models/tool/tool_result.dart';
import 'package:ai_chat/providers/chat_providers.dart';
import 'package:ai_chat/services/skills/skill_runtime_service.dart';
import 'package:ai_chat/services/skills/skill_storage_service.dart';
import 'package:ai_chat/theme/app_theme.dart';
import 'package:ai_chat/widgets/chat_message_list.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  testWidgets('opens the named Skill from its read receipt and returns to chat',
      (tester) async {
    final service = _Skills();
    await _mount(tester, service);

    expect(find.text('已读取 Skill'), findsNWidgets(2));
    expect(find.text('复核清单'), findsOneWidget);
    expect(find.text('项目提纲'), findsOneWidget);
    expect(service.opened, isEmpty);
    expect(find.text('当前已停用'), findsNothing);

    final target = find.text('复核清单');
    await tester.ensureVisible(target);
    await tester.tap(target);
    await tester.pumpAndSettle();

    expect(service.opened, [('review-list', '/skills/installed/review-list')]);
    expect(find.text('复核会议纪要里的决定和依据。'), findsOneWidget);
    expect(find.text('核对会议纪要。', findRichText: true), findsOneWidget);
    expect(find.text('当前已停用'), findsOneWidget);

    await tester.tap(find.byTooltip('关闭'));
    await tester.pumpAndSettle();
    expect(find.text('复核会议纪要里的决定和依据。'), findsNothing);
    expect(find.text('复核清单'), findsOneWidget);

    await tester.tap(find.text('项目提纲'));
    await tester.pumpAndSettle();
    expect(service.opened.last,
        ('project-plan', '/skills/installed/project-plan'));
    expect(find.text('此 Skill 已不可用。'), findsOneWidget);
  });
}

Future<void> _mount(WidgetTester tester, _Skills service) async {
  tester.view.devicePixelRatio = 1;
  tester.view.physicalSize = const Size(390, 844);
  final container = ProviderContainer(overrides: [
    hasMoreMessagesProvider.overrideWith((ref) => false),
    skillRuntimeServiceProvider.overrideWithValue(service),
  ]);
  addTearDown(() async {
    await tester.pumpWidget(const SizedBox.shrink());
    tester.view.resetPhysicalSize();
    tester.view.resetDevicePixelRatio();
    container.dispose();
  });
  final timestamp = DateTime(2026, 1, 2);
  ChatMessage result(int id, Map<String, dynamic> data) => ChatMessage(
        id: id,
        text: 'Skill result',
        role: MessageRole.assistant,
        status: MessageStatus.completed,
        timestamp: timestamp.add(Duration(seconds: id)),
        contentType: MessageContentType.toolResult,
        payloadJson: {
          ...ToolResult(
            toolName: 'skill',
            status: ToolExecutionStatus.success,
            summary: 'Skill result',
            data: data,
          ).toJson(),
          'agentTurnId': 1,
          'stepId': id,
        },
      );
  Map<String, dynamic> read(String id, String name) => {
        'skillId': id,
        'name': name,
        'qualifiedPath': '/skills/installed/$id',
        'reloadPerformed': true,
      };
  container.read(currentGroupProvider.notifier).state =
      ChatGroup(id: 3, title: '复核');
  container.read(selectedMessagesNotifierProvider).setMessages([
    ChatMessage(
      id: 1,
      text: '请核对会议纪要和项目计划。',
      role: MessageRole.user,
      timestamp: timestamp,
      payloadJson: {'agentTurnId': 1},
    ),
    result(2, {
      'totalMatches': 2,
      'catalogEntries': ['review-list', 'project-plan']
    }),
    result(3, read('review-list', '复核清单')),
    result(4, read('project-plan', '项目提纲')),
    result(5, {
      ...read('review-list', '复核清单'),
      'duplicateInvocation': true,
      'reloadPerformed': false,
    }),
  ]);
  await tester.pumpWidget(UncontrolledProviderScope(
    container: container,
    child: MaterialApp(
        theme: AppTheme.light(),
        home: const Scaffold(
          body: ChatMessageList(),
        )),
  ));
  await tester.pumpAndSettle();
}

class _Skills extends SkillRuntimeService {
  _Skills() : super(storageService: SkillStorageService());

  final opened = <(String, String)>[];

  @override
  Future<SkillDescriptor?> inspectInstalledSkill({
    required String id,
    required String qualifiedPath,
  }) async {
    opened.add((id, qualifiedPath));
    if (id != 'review-list') return null;
    return SkillDescriptor(
      id: id,
      name: '复核清单',
      description: '复核会议纪要里的决定和依据。',
      bodyText: '核对会议纪要。',
      skillRootPath: qualifiedPath,
      entryFilePath: '$qualifiedPath/SKILL.md',
      sourceType: SkillSourceType.localInstalled,
      isEnabled: false,
    );
  }
}
