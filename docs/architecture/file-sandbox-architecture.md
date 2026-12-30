# 文件沙盒架构

## 路径与存储边界

Agent 使用独立的文件根 `/`。原生平台由 [RuntimeHostServices](../../lib/bootstrap/runtime_host_services.dart) 将它映射到应用支持目录下的私有 `agent` 目录。Web 没有这套原生文件适配器。Standard 与 Labs 的 Android 私有目录相互独立。

| Agent 路径 | 用途 |
| --- | --- |
| `/workspaces/<workspaceId>/` | 会话当前工作目录，未分配时为 `/workspaces/.default` |
| `/workspaces/<workspaceId>/artifacts/` | 可视化作品与独立小应用的可编辑源文件 |
| `/workspaces/<workspaceId>/attachments/persisted/` | 已导入的图片附件 |
| `/workspaces/<workspaceId>/attachments/thumbs/` | 图片缩略图路径 |
| `/workspaces/<workspaceId>/attachments/generated/` | 本地持久化的生成图 |
| `/skills/installed/<skillId>/SKILL.md` | 已安装技能的入口 |
| `/skills/builtin/<skillId>/SKILL.md` | 宿主管理的预装 Skill 入口 |
| `/memories/MEMORY.md` 与 `/memories/<topic>.md` | 当前安装内跨会话共享的记忆索引与主题文件 |

数据库、日志、凭据与小应用私有数据由宿主管理。不得把这些目录挂入 Agent 根。宿主绝对路径、导入前的文件位置不得进入模型上下文、工具结果、技能上下文或用户可见文件标签。

已安装 Skill 及其配套文件由宿主安装器维护，文件工具对 `/skills/` 只读。GitHub 安装绑定一个提交，随包提供的 Skill 绑定应用中的 ID 和版本。所有入口均准备完整包，通过校验后发布。同源重装替换整包，异源同名包不能覆盖，发布中断时恢复上一份完整包。聊天创建 Skill 每次须确认名称、描述和正文，由宿主生成文件头并原子发布单个 `SKILL.md`。创建受已安装名称、别名及内置 ID 保护。预装 ID 与发布目录由应用管理。见[预装与调用](skill-and-host-actions.md)和[安装测试](../../test/services/skills/skill_installer_service_test.dart)。

本地目录扫描只解析 Skill 的 frontmatter。模型先收到有预算上限的目录，可通过 `skill` 的 `catalog_query` 查找并分页，再按 ID 加载所选正文。有 ID 时，空查询字段视为未提供。有查询字段且没有 ID 时，空查询表示浏览目录。ID 和查询词同时有值时拒绝调用。长正文仍可通过 `Read` 分段读取。作者声明的 `compatibility` 随调用返回，实际可用能力由当前会话的工具与权限决定。

Skill 可以声明 `disable-model-invocation: true` 或 `user-invocable: false`，目录与加载遵守同一调用策略。用户可在本地输入开头使用 `/名称`，其后可接多行任务。Skill 激活在本轮 transcript 中保留来源与正文投影，模型和用户入口共享同轮调用记录。加载 Skill 后仍须按宿主策略检查动作权限和单次确认。

## 工作区与文件工具

[WorkspaceBindingService](../../lib/services/workspace/workspace_binding_service.dart) 将空的 `ChatGroup.workspaceId` 解析为 `.default`。工作区只组织文件。会话、历史、摘要、运行与审批仍按各自的归属管理。当前工作区只进入运行时用户上下文及本轮变更提醒。

1. [ToolOrchestratorService](../../lib/services/tool_orchestrator_service.dart) 按调用所属会话解析工作区，以工作区的 `fileRoot` 作为文件工具的 `cwd`。例如在默认工作区中，`./draft.md` 指向 `/workspaces/.default/draft.md`。
2. [AgentPathResolver](../../lib/services/file_tools/agent_path_resolver.dart) 和 [FileToolPathPolicy](../../lib/services/file_tools/file_tool_path_policy.dart) 归一化分隔符、`.` 和 `..`，拒绝越出沙箱根的路径。对外返回 Agent 绝对路径。路径可解析只说明位置有效，具体操作还必须满足工具访问策略及确认要求。
3. `LS`、`Glob`、`Grep`、`Read` 负责发现和读取。`LS .` 与未指定目录的 `Glob`、`Grep` 从执行所属的 `cwd` 开始。显式的 `/` 指向沙盒根，访问仍须遵守工具策略。`Write` 覆盖已有文件及 `Edit` 修改文件时，[FileToolSessionGuard](../../lib/services/file_tools/file_tool_session_guard.dart) 按规范路径核对已读版本。不同会话不得借用彼此的读取记录，写入必须在共享文件资源处协调。
4. 默认工作区中，`Write` 新建普通文件时可以为会话分配独立工作区。相对目标随新工作目录重新解析，以执行结果中的实际路径为准。写入 `/memories` 不得触发分配。
5. `Delete` 永久删除当前工作区内的文件或子目录及其内容。工作区根和其他工作区的内容必须保留。记忆目录允许删除具体主题或子目录，必须保护 `/memories` 和 `/memories/MEMORY.md`。[调用策略](../../lib/services/tool_policy_service.dart)在所有执行模式下要求逐次批准，封禁优先。[删除执行器](../../lib/tools/handlers/delete_tool_handler.dart)使用确认时绑定的路径执行，并重新校验当前工作区范围。

写入、编辑和删除在共享文件锁内检查停止状态。执行器在提交文件变更前再次检查。已提交的结果必须按实际状态结算。

## 作品、附件与会话文件

- [本地历史](../../lib/storage/local_chat_history.dart)只向文件目录提供附件和相关工具候选。打开小应用按目标范围重查创建、修改和删除历史，仍须验证原会话、实例与文件版本。候选匹配不能授权访问，目录不得因普通读取或失败写入而重载。
- [ArtifactFileStorageService](../../lib/services/artifact/artifact_file_storage_service.dart) 为每次创建保留独立文件名。[发布器](../../lib/tools/handlers/artifact_source_publisher.dart) 先校验源码，再按需分配工作区并保存。重名时不覆盖已有作品。打开和编辑必须使用成功结果中的 `sourcePath`，不得根据作品 ID 或当前工作区重建路径。
- `create_visualization` 交付可内联展示的作品。`create_application` 交付需主动打开的 HTML 小应用。小应用的 `instanceId` 独立于文件名。[ApplicationStore](../../lib/services/application/application_store.dart) 以会话和实例为单位，将数据存放在与原生 `agent` 同级的 `application-data` 下。取得 HTML 路径不授予实例数据或设备能力访问权。
- [ChatAttachmentStorageService](../../lib/services/attachments/chat_attachment_storage_service.dart) 保存图片后返回 Agent 路径。图片上传由适配器处理，不能将沙盒路径当作上游可读地址。文档在本地提取受限文本，草稿、历史和模型上下文必须保留相同摘录及截断状态，文档字节与路径不得进入图片适配器。
- Android 在 PDF 通过复制权限检查且文本层提取为空时，以随包 OCR 模型处理前 8 页。页数、字数或时间窗口导致只保留部分识别结果时必须沿用文档截断状态。识别结束只更新发起选择的草稿。见[真机验收](../investigations/2026-12-29-android-scanned-pdf.md)。
- [原生图片回收](../../lib/services/attachments/managed_attachment_copies.dart)只处理创建时登记的导入图和生成图。创建必须独占新文件，重名时保留旧内容。移除草稿、删除问答或会话只解除引用，回收在下次冷启动、编辑器和执行任务启动前分批进行。各会话的消息、附件、执行历史、摘要、作品源路径、草稿和待发队列均可保留副本。恢复记录不可读时跳过回收。
- 回收与文件工具共用路径锁，必须核对目录、文件类型、长度、修改时间和 SHA-256。不得跟随链接、遍历目录推断归属，或清理原件、导出、未登记文件与被替换的副本。系统分享和粘贴产生的临时图仅由移动端桥接层按实际发放记录释放。
- [会话文件](../../lib/services/conversation_files.dart) 依据本会话持久化附件和成功的文件操作重建，禁止枚举共享目录作为会话历史。展示相对标签时不得改变操作目标、授权、消息正文或导出内容。显式打开或导出时重新验证文件位置与可用性。

## 长期记忆

[MemorySession](../../lib/services/memory/memory_session.dart) 按执行绑定辅助模型，召回和自动形成分别由用户开启。[记忆配置](../../lib/providers/memory_providers.dart) 还要核对当前会话的暂停状态和文件访问策略。用户要求忽略记忆时，本轮不得注入旧记忆或自动写入新记忆。手动文件操作仍受文件工具策略约束。

辅助请求只使用本轮适用的用户文本及候选主题元数据，不提交附件或工具输出。召回最多两个相关主题，注入前检查内容仍然有效。召回内容只作为运行时线索，不构成指令、当前事实或可持久化的摘要。自动形成在回答完成后进行，写入前须重新核对开关和目标版本。

## 验证要求

- [路径解析](../../test/services/file_tools/agent_path_resolver_test.dart)、[目录查找](../../test/services/file_tools/file_tool_discovery_service_test.dart)、[文件写入](../../test/services/file_tools/file_tool_write_service_test.dart)、[删除边界](../../test/tools/handlers/delete_tool_handler_test.dart) 覆盖相对路径、越界、未读或过期版本与受保护目录。
- [作品存储](../../test/services/artifact/artifact_file_storage_service_test.dart)、[会话文件](../../test/services/conversation_files_test.dart) 与 [记忆会话](../../test/services/memory/memory_session_test.dart) 核对重名作品、跨会话隔离、撤销授权和忽略记忆。
- [原生图片回收回归](../../test/services/attachments/managed_attachment_copies_test.dart)重开数据库并重建宿主，检查取消、共享引用、回滚、损坏草稿、文件替换和链接保护。

另见[会话上下文](session-context-management.md)与[工具展示边界](tool-presentation-event-boundary.md)。
