# Skill 与宿主动作边界

## 能力选型

- 需要复用且可由模型使用现有能力完成的流程、领域方法、输出格式和检查要求必须写成 Skill。文本生成、整理和校对流程应复用已有模型与文件能力。
- 只有缺少可复用的执行能力时，才新增工具。工具的职责限定为实际操作，例如将任务写入系统调度器、发布 Skill 包或访问经授权的服务。参数、对象所有权、平台支持、确认和结果由宿主验证。
- 如果操作服务于某个预装 Skill，工具定义应声明所需 Skill。规划器和执行器按[工具策略](../../lib/services/tool_policy_service.dart)从同一轮事件里验证第一方激活。用户显式调用与模型成功加载等价。目录查询、同名第三方包、历史轮次和正文里的工具名均不能激活宿主动作。停用 Skill 后，未执行的动作仍须重新验证可用性。

## 预装与发现

- 原生宿主启动时发布适用的预装包到 `/skills/builtin/`，使用同一安装器的校验、暂存和原子发布。活动包版本由应用维护。用户可以启用或停用，设置与文件工具均须保护预装包免遭删除或修改。GitHub 与本地创建均不得占用预装 ID。
- 选择性安装的精选包和用户安装包位于 `/skills/installed/`。同名旧目录保留原文件，预装身份从受管目录解析。
- 本地聊天的运行时上下文含已启用且允许模型调用的 Skill 目录。需要时由模型查找并加载，用户也可以用 `/名称` 显式加载。目录和加载遵守停用状态、调用策略与实际宿主支持。

## 预装流程

| Skill | 适用宿主 | 宿主动作 |
| --- | --- | --- |
| `/skill-creator` | 支持本地 Skill 存储的客户端 | `create_skill` 校验并发布用户确认的指令包 |
| `/create-personal-task` | 提供原生个人任务调度的 Android Standard | `create_personal_task` 提交确认的独立文本、执行时间与模型绑定。每条任务一次，可分别安排多条 |

两项宿主动作必须绑定所有者轮次并逐次确认。任务结果以系统调度回执为准。Skill 的激活、读取和浏览不等于确认。

## 验证

- [启动测试](../../test/bootstrap/runtime_host_services_test.dart)覆盖预装、停用后的重启、旧同名包与宿主能力差异。[安装测试](../../test/services/skills/skill_installer_service_test.dart)验证来源和 ID 保护。
- [工具策略测试](../../test/services/tool_policy_service_test.dart)与[聊天创建验收](../../integration_test/chat_creation_approval_test.dart)核对按轮暴露、显式调用、拒绝与确认后的回执。自然请求和不需要后台任务的对照放在[调试用例库](../../assets/debug/test_cases.json)。
