/// One first-party, versioned instruction package in the local catalog.
class BundledSkill {
  const BundledSkill({
    required this.id,
    required this.title,
    required this.description,
    required this.category,
    required this.version,
    required this.contents,
  });

  /// Identifies the package and its slash command.
  final String id;

  /// Display name used when browsing and installing the package.
  final String title;

  /// Short user-facing explanation of the skill's purpose.
  final String description;

  /// Descriptive category and searchable label.
  final String category;

  /// Version of the packaged instructions.
  final String version;

  /// Complete SKILL.md text published into the installed catalog.
  final String contents;
}

/// Free packages shipped with the app. None require scripts or extra accounts.
const bundledSkills = [
  BundledSkill(
    id: 'document-outline',
    title: '资料提纲',
    description: '梳理主题、证据和待补事项',
    category: '资料整理',
    version: '1.0.0',
    contents: '''
---
name: document-outline
description: Turn supplied material into an outline with traceable evidence and remaining gaps.
---
# 资料提纲

先确定用户要做什么，用相同的术语整理已有资料。按主题合并重复内容，分开记录已知事实、已有决定和待补事项。保留会改变理解的数字、单位、时间、限制和例外。每个重要点用短句注明来源文件、章节或用户给出的段落。

如果资料冲突，写出各自说法和出处，保留未解决的问题。根据用户要求交付提纲、表格或小结。只有已提供的资料或实际读取结果可以作为证据。调用文件工具时遵循当前会话已给出的范围。
''',
  ),
  BundledSkill(
    id: 'source-checklist',
    title: '来源核对',
    description: '核对出处，标明证据缺口',
    category: '查证',
    version: '1.0.0',
    contents: '''
---
name: source-checklist
description: Match material claims against the supplied or retrieved sources and identify unresolved gaps.
---
# 来源核对

先把需要核实的陈述拆成可以逐项判断的主张。将每项与实际提供或读取的来源比对，依据不同分别标记已支持、证据不足或存在冲突。保留来源能支持的范围、时间和数据口径。

最终先给用户最关心的核对结果，再列影响结论的证据和缺口。链接名称和摘录必须对应实际访问内容。网络资料只能通过当前会话已可用的工具获取，用户限定只看已有资料时遵守该范围。
''',
  ),
  BundledSkill(
    id: 'writing-review',
    title: '短文校对',
    description: '校对文字与标点，保留原意',
    category: '写作',
    version: '1.0.0',
    contents: '''
---
name: writing-review
description: Proofread short text while preserving its facts, voice, audience, and requested format.
---
# 短文校对

按用户指定的范围检查错字、标点、成分残缺和前后不一致。保留专名、数字、事实、术语和作者语气。将明确错误与可选的表达调整分开，只有用户要求润色时才主动改写。

如果用户需要可直接使用的文字，先给校对后的全文，再简短说明影响理解的改动。如果用户只要求找问题，逐项给位置和建议。无法核实的事实保留原意，将疑点交回用户确认。
''',
  ),
  BundledSkill(
    id: 'skill-creator',
    title: '技能制作',
    description: '把已验证的流程整理成 Skill',
    category: '流程沉淀',
    version: '1.0.0',
    contents: '''
---
name: skill-creator
description: Turn a demonstrated reusable workflow into a focused local Skill when the user asks to save it.
---
# 技能制作

从用户确认过的做法、有效步骤和验收结果中提炼一项可复用的能力。保留能影响后续执行的判断、必要输入和检查。把样例中的人名、临时文件、账号和数值改成通用条件。描述写清什么时候适用，指令正文保持短小完整。

检查流程能否在另一项同类任务中使用，指出缺失的材料或能力。只写步骤与条件，文件内容和工具权限仍由实际执行时决定。用户要求保存时，用 `create_skill` 提交一个可读的名字、描述和完整正文供确认。确认成功后给出调用命令。
''',
  ),
];
