import 'package:ai_chat/models/chat/tool_workflow_step.dart';
import 'package:ai_chat/models/tool/tool_result.dart';
import 'package:ai_chat/providers/chat_dependency_providers.dart';
import 'package:ai_chat/services/workspace/workspace_display_path.dart';
import 'package:ai_chat/theme/app_theme.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('only the container of an absolute workspace path is removed', () {
    expect(workspaceDisplayPath('/workspaces/team/'), '对话文件');
    expect(workspaceDisplayPath('/workspaces/.default'), '对话文件');
    expect(workspaceDisplayPath('/workspaces/team/a b/论文.txt'), 'a b/论文.txt');
    expect(workspaceDisplayPath('/workspaces/a/docs/../b.txt'), 'b.txt');
    for (final path in [
      '/skills/how-to/SKILL.md',
      '/memories/topic.md',
      'workspaces/a/local.md',
      'notes/workspaces/b.md',
      'https://example.com/workspaces/abc/c',
    ]) {
      expect(workspaceDisplayPath(path), path);
    }
    const query = '/workspaces/example/a.txt';
    expect(displayToolPathReferences(query, {'query': query}), query);
  });

  for (final tool in ['Read', 'LS', 'Glob', 'Grep']) {
    testWidgets('$tool uses the same visible target before and after execution',
        (tester) async {
      final container = ProviderContainer();
      addTearDown(container.dispose);
      final registry = container.read(toolUiRendererRegistryProvider);
      final path = switch (tool) {
        'Read' => '/workspaces/team/a/notes.md',
        'LS' => '/workspaces/.default',
        _ => '/workspaces/team/a/b/c/d',
      };
      final expected = switch (tool) {
        'Read' => 'a/notes.md',
        'LS' => '对话文件',
        'Glob' => '*.md · a/b/.../d',
        _ => '"needle" · a/b/.../d',
      };
      final args = {
        if (tool == 'Read') 'file_path': path else 'path': path,
        if (tool == 'Glob') 'pattern': '*.md',
        if (tool == 'Grep') 'pattern': 'needle',
      };
      final step = ToolWorkflowStep(
        stepId: 'step',
        turnId: 'turn',
        toolName: tool,
        title: tool,
        summary: '',
        status: ToolWorkflowStepStatus.running,
        requiresConfirmation: false,
        details: args,
      );
      final result = ToolResult(
        toolName: tool,
        status: ToolExecutionStatus.success,
        data: tool == 'Read' ? {'filePath': path} : args,
      );
      await tester.pumpWidget(MaterialApp(
        theme: AppTheme.light(),
        home: Scaffold(
          body: Builder(
            builder: (context) => Column(children: [
              registry.findWorkflowRenderer(tool)!.buildWorkflowStep(context,
                  steps: [step],
                  sourceMessage: null,
                  isExpanded: true,
                  onTap: null)!,
              registry
                  .findResultRenderer(tool)!
                  .buildResult(context, result: result, sourceMessage: null)!,
            ]),
          ),
        ),
      ));
      expect(find.text(expected), findsNWidgets(2));
      expect(find.textContaining('workspaces/'), findsNothing);
      expect(find.byTooltip(path), findsNothing);
      if (tool == 'Read') expect(find.byTooltip(expected), findsNWidgets(2));
      expect(step.details.values, contains(path));
      expect(result.data.values, contains(path));
    });
  }
}
