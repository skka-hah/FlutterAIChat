# 宿主能力通用复用与 AI-Native 边界

## 目标

定义手机硬件、操作系统接口与外部现实服务能力在应用内的抽象、复用与准入规范，避免把通用能力绑定在单一功能入口，使同一宿主能力在满足安全边界的前提下尽可能覆盖 Agent、富回答组件、小应用与用户交互入口，保持应用整体的 AI-Native 一致性。

## 核心定义

- **共享宿主能力（Host Capability）**：与具体业务页面或单一入口解耦的原生或系统服务能力单元（例如端侧 OCR、条码扫描、地理定位、日历读写、提醒事项、系统相册保存、文档扫描、导航与通信深链、系统分享接收、后台调度等），提供统一的 Dart 契约、结构化结果与错误码。
- **能力消费面（Capability Surface）**：应用内调用宿主能力的四类标准上层界面与执行面：
  1. **Agent 工具面**：经由 [ToolRuntimeRegistry](../../lib/tools/default_tool_runtime_registry.dart) 与 `TurnHarness` 暴露给本地 Agent 自主规划调用。
  2. **Answer UI 行动面**：经由 [AnswerUiHostAction](../../packages/answer_ui/lib/src/contract/answer_ui_core_types.dart) 与宿主桥接层挂载到最终回答的结构化卡片，由用户显式点击触发现实动作。
  3. **小应用沙箱面**：经由 [ApplicationCapabilities](../../lib/services/application/capabilities.dart) 的声明式 `uses` 列表与前台实例确认向已打开的小应用暴露。
  4. **用户与系统入口面**：输入框附件、相册/相机交互、系统分享接收、快捷指令、桌面组件、通知路由与个人助手入口。
- **显式收窄依据（Explicit Narrowing Rationale）**：某项宿主能力不向特定消费面暴露时必须给出的明确安全、隐私、沙箱或平台约束说明（例如禁止不可信小应用脚本直接读取日历、通讯录或发起网络/DSH 调用）。

## 总体架构

```mermaid
flowchart TD
    OS["原生硬件 / OS 框架 / 外部 MCP 服务"] --> Core["共享宿主能力层 (统一 Dart 契约、权限与错误码)"]
    Core --> Policy["统一策略、授权、归属校验与上下文过滤"]
    Policy --> S1["Agent 工具面 (TurnHarness / ToolRuntimeRegistry)"]
    Policy --> S2["Answer UI 行动面 (AnswerUiHostAction 显式点击)"]
    Policy --> S3["小应用沙箱面 (ApplicationCapabilities 白名单)"]
    Policy --> S4["用户与系统入口面 (输入 / 分享接收 / 通知 / 快捷入口)"]
```

## 模块边界

| 层级 | 路径参考 | 职责与限制 |
| --- | --- | --- |
| 原生桥接层 | `android/app/src/main/kotlin/`、`ios/Runner/` | 封装平台 API、系统 Intent/EventKit/Vision/定位等实现，返回统一状态与错误码；不得承载单一页面的业务逻辑或聊天编排 |
| 共享宿主服务层 | `lib/services/`（如 [calendar_reader_service.dart](../../lib/services/calendar/calendar_reader_service.dart)、[remote_mcp_manager.dart](../../lib/services/mcp/remote_mcp_manager.dart)） | 统一管理能力探测、参数校验、权限时机、取消与错误归一化，作为所有消费面的唯一底层实现 |
| Agent 工具投影 | [default_tool_runtime_registry.dart](../../lib/tools/default_tool_runtime_registry.dart) · [tool_policy_service.dart](../../lib/services/tool_policy_service.dart) | 按宿主实际支持情况注册工具、定义模型可读 Schema、执行确认策略并将结果投影到受控上下文 |
| Answer UI 行动投影 | [answer_ui_core_types.dart](../../packages/answer_ui/lib/src/contract/answer_ui_core_types.dart) · [answer_ui_markdown_bridge.dart](../../lib/widgets/answer_ui/answer_ui_markdown_bridge.dart) | 将回答中的地点、行程、草稿、提醒等结构化对象连接到用户显式触发的宿主动作，不得自动执行或静默发送 |
| 小应用能力投影 | [capabilities.dart](../../lib/services/application/capabilities.dart) · [device_actions.dart](../../lib/services/application/device_actions.dart) | 仅向声明 `uses` 且前台活跃的小应用实例暴露低风险、可取消、无越权副作用的受控子集 |
| Labs 专属宿主 | `lib/labs/`、`android/app/src/labs/` | 严格隔离跨 App 设备自动化与 DSH 宿主能力，不得混入 Standard 共享宿主能力层 |

## 能力复用与分层准入模型

新增或扩展任一宿主能力时，必须按以下顺序完成设计与适用范围核查：

1. **先抽象原子能力，再讨论业务场景**
   - 把系统/硬件/现实服务能力抽象为领域无关的原子操作（如「识别图片文字」「读取/创建日程」「获取当前位置」「拉起外部导航」），把面向垂直场景的组合流程（如「旅行攻略规划」「票据整理」）写成 [Skill](skill-and-host-actions.md)，不得为单一场景造专用系统工具。
2. **默认全消费面评估，仅按安全边界收窄**
   - 每一项共享宿主能力必须逐项核对四个消费面的适用性：

| 消费面 | 默认准入原则 | 允许收窄的典型依据 |
| --- | --- | --- |
| Agent 工具面 | 凡有助于模型感知现实或完成用户任务的能力，**必须**评估并优先暴露为受控工具 | 仅属于纯视觉渲染交互、或无明确模型决策价值的操作 |
| Answer UI 行动面 | 凡用户在阅读回答后天然需要立即执行的现实动作（导航、入历、提醒、拨号、复制、分享），**只应**提供显式按钮直达 | 需要多步交互确认且无法由单次点击表达清楚的复杂写操作 |
| 小应用沙箱面 | 凡满足前台用户触发、单次可取消、不泄露个人隐私库且不破坏离线/网络隔离的能力，**应**复用共享宿主层纳入 `ApplicationCapabilities` | 涉及系统隐私数据读取（日历/通讯录/健康）、持久后台任务、外部网络或跨 App 自动化 |
| 用户与系统入口面 | 凡能提升任务输入或交付效率的系统入口（分享接收、文档打开、语音、扫码、通知回跳），**必须**直接汇入标准草稿、附件或会话归属链路 | 目标平台本身缺乏对应系统扩展机制 |

3. **双向 AI-Native 对齐**
   - **人能用的，Agent 原则上也能用**：端侧面向用户界面已实现的识别、提取或只读查询能力（如 OCR、条码扫描、文档文本提取、日程读取），除非存在明确安全限制，**必须**能被 Agent 工具复用同一底层实现，不得仅限 UI 按钮或单一沙箱使用。
   - **Agent 产出的，用户原则上能一键落到现实**：Agent 产出的地点、路线、日程、提醒、草稿与联系信息，**只应**通过标准宿主动作或系统深链直接衔接现实操作，减少手动复制搬运。
4. **跨平台能力对等与能力驱动门控**
   - 能力是否暴露**必须**由宿主实际能力声明驱动，不得散落平台硬编码分支。
   - Android 与 iOS 均提供对应系统框架的能力，**必须**定义一致的 Dart 契约、状态与错误码；一端暂未落地时**必须**在工具注册表与能力声明层主动收敛该能力，不得向模型暴露必然返回 `unsupported` 的工具，并同步在待办或平台文档中标注宿主限制。

## 约束与禁止事项

- **不得**把可复用的原生硬件、系统框架或现实服务能力写死在单个页面、单个小应用沙箱或单一工具处理器内部；底层执行与权限逻辑**必须**收敛到共享宿主服务层。
- **不得**因「首发需求只用到某一处」而无依据地封锁其他消费面；凡拒绝向某个消费面开放某项宿主能力，**必须**给出具体的安全、隐私、沙箱或平台依据。
- 扩大能力复用范围**不得**放宽既有安全与隐私边界：
  - 系统权限**必须**在用户显式触发或对应工具确认时按需申请，**不得**在冷启动、浏览列表或打开设置页时静默索权。
  - 所有变更系统状态或触发外部副作用的操作**必须**遵守统一的确认策略、显式用户点击与会话/轮次归属校验；连接变更、会话切换、后台切换或取消时**必须**立即失效旧回调。
  - 实时现实信号（当前位置、瞬时剪贴板、传感器读数等）**仅允许**作为当轮受控工具结果或运行时上下文使用，**不得**未经用户明确要求写入长期记忆、持久化摘要或无关会话。
  - 外部服务（如远程 MCP、地图/天气接口）返回的数据**必须**按非信任外部数据处理，遵守 [远程 MCP 边界](remote-mcp-boundary.md) 与上下文长度上限。
- **不得**为复用能力而在 Standard 中引入 Labs 专属设备自动化权限、无障碍服务或 DSH 依赖。
- **不得**绕过 [TurnHarness](agent-loop-boundaries-and-decoupling.md) 在 UI 或宿主服务中私自拼接模型调用链路。

## 验证要求

新增或扩展共享宿主能力时，必须按实际暴露的消费面补齐对应验证：

- **共享能力层**：覆盖参数校验、权限拒绝、宿主不可用、并发互斥、取消与迟到回调丢弃。
- **Agent 工具面**：验证宿主不支持时自动不注册、支持时策略与确认链路生效、上下文投影不含凭据或私有宿主机路径。
- **Answer UI / 小应用面**：验证仅在显式用户触发且前台归属有效时执行，取消不伪造成功态，未声明能力不可调用。
- **边界与文档检查**：运行 `dart run tool/check_product_imports.dart` 与 `flutter test test/scripts/documentation_test.dart`，确认 Standard/Labs 隔离与文档索引完整。

## 相关文档

- [项目架构总览](project-architecture-overview.md)
- [Skill 与宿主动作边界](skill-and-host-actions.md)
- [Answer UI 渲染框架边界](answer-ui-framework.md)
- [通用远程 MCP 接入与授权边界](remote-mcp-boundary.md)
- [工具批量调用与并发边界](tool-batching.md)
- [会话后端边界](chat-session-backend-boundary.md)
