/// Preinstalled workflow for authoring and saving a local Skill.
const skillCreatorId = 'skill-creator';

/// Preinstalled workflow for preparing a background task.
const personalTaskSkillId = 'create-personal-task';

/// Host-managed directory name within the agent's `/skills` root.
const preinstalledSkillDirectoryName = 'builtin';

/// Canonical path used to verify an activation of a preinstalled Skill.
String preinstalledSkillPath(String id) =>
    '/skills/$preinstalledSkillDirectoryName/$id';

/// One first-party, versioned instruction package in the local catalog.
class BundledSkill {
  const BundledSkill({
    required this.id,
    required this.title,
    required this.description,
    required this.category,
    required this.version,
    required this.contents,
    this.preinstalled = false,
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

  /// The app installs and maintains this package as an always-enabled Skill.
  final bool preinstalled;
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
    id: 'travel-local-guide',
    title: '出行与探店攻略',
    description: '规划城市旅行、探店路线与一键导航衔接',
    category: '出行规划',
    version: '1.0.0',
    contents: '''
---
name: travel-local-guide
description: Plan city trips, neighborhood food or coffee crawls, and local routes with on-demand location, verified places, Answer UI maps, and explicit navigation or calendar handoff.
---
# 出行与探店攻略

按用户目标规划顺路、可落地的旅行或探店行程。

## 1. 偏好澄清

- 若缺少天数、预算、出发点、交通方式或必去偏好且会显著改变路线，先用 `AskUserQuestion` 简短澄清；已有清晰意图或单日轻量探店时直接执行，不做多余追问。

## 2. 按需定位与隐私边界

- 仅在需要基于用户当前位置推荐周边或规划从此处出发的通勤时，按需调用 `get_current_location`。
- 默认优先使用 `coarse`（粗略城市/区域级）；仅在周边步行找店或精确出发导航场景才升级 `precise`。
- 实时位置仅限本轮规划使用，严禁写入长期记忆或持久化摘要；若权限被拒或定位不可用，改请用户说明所在城市或出发点，严禁编造位置或坐标。

## 3. 真实地理数据与降级呈现

- 已连接地图 MCP 时，优先查询真实 POI、距离与路线，按地理片区聚类分日避免跨城折返；在 Answer UI 的 `MapView` 与 `PlaceCard` 中引用当轮真实回执（`placeId` / `routeId`），搭配 `Timeline` 与 `@Navigate` / `@OpenPlace` 提供一键导航衔接。
- 未连接地图 MCP 时，结合联网搜索核对营业状态与口碑，并明确说明未核验实时坐标与精确路程，严禁自行编造经纬度或精确步行分钟数；仍可按顺路顺序输出仅含地名与地址的 `MapView` / `PlaceCard`、`Timeline` 与 `@Navigate`（降级为外部地图按地名搜索）。

## 4. 日程与提醒边界

- 仅在用户明确要求写入日程或提醒时调用 `create_calendar_event` 或 `create_reminder`，绝不静默写入日程。结尾可轻量提示用户按需导入日历或调整节奏。
''',
  ),
  BundledSkill(
    id: skillCreatorId,
    title: '技能制作',
    description: '把已验证的流程整理成 Skill',
    category: '流程沉淀',
    version: '1.0.0',
    preinstalled: true,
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
  BundledSkill(
    id: personalTaskSkillId,
    title: '个人任务',
    description: '安排 AI 在指定时间后台执行单次或重复任务',
    category: '任务安排',
    version: '1.3.0',
    preinstalled: true,
    contents: '''
---
name: create-personal-task
description: Arrange one-time or recurring background AI work for a specified time. Use when the user wants the app to do the work later or on a schedule.
---
# 个人任务

用户明确要求应用在后台定时完成一项工作（如早报、定期资讯整理或稍后处理文本）时，安排个人任务。只需要届时提醒用户时用提醒能力，要在当前对话马上拿到答案时直接作答。

支持通过 `recurrence` 设置重复频率：`once`（默认单次）、`daily`（每天）、`weekdays`（工作日，周一至周五）或 `weekly`（每周同一天）。一次请求包含多项独立工作时，为每项分别调用。用户要求暂不支持的复杂规则（如每月或自定义间隔）时，先说明当前支持的频率并确认。

将目标、交付格式和用户提供的必要背景写成独立指令。后台任务执行时无法读取原对话历史、附件或本地文件，也不能向用户追问或执行写操作，但可按需调用受限的只读工具（联网搜索、网页读取、查看系统日历）。执行时间或必要材料未明确时，只追问缺失的信息。

用 `create_personal_task` 提交名称、独立指令、带时区的最早执行时间和可选的 `recurrence`。相对时间依据运行时提供的本机日期、时间和时区偏移换算。用户明确要求立即交由后台执行时，时间传 `now`。系统可在最早时间起 30 分钟内启动任务，重复任务会在每次完成、失败或错过窗口后自动安排下一次未来时间，不会集中补跑。直接按每条实际回执说明已安排、已保存待系统排程或未能安排。任务沿用原对话执行时选用的模型，执行结果会追加在原对话。用户可点开任务卡查看、修改或取消计划。
''',
  ),
];

/// Preinstalled identities are reserved across all installation sources.
bool isPreinstalledSkillId(String id) =>
    bundledSkills.any((skill) => skill.preinstalled && skill.id == id);
