# 项目文档导航

从[产品使用与快速开始](../README.md)了解应用。修改代码先看[仓库协作规则](../AGENTS.md)和[架构总览](architecture/project-architecture-overview.md)。[功能待办](feature_todo.md)区分已交付能力、待验证项与后续设计。

## 按任务查入口

| 想解决的问题 | 当前约束和实现 | 怎么验证 |
| --- | --- | --- |
| 本地 Agent 为何继续、挂起或结束 | [本地执行边界](architecture/agent-loop-boundaries-and-decoupling.md) · [TurnHarness](../lib/services/turn_harness.dart) · [调度](../lib/services/agent_run_manager.dart) | [循环单测](../test/services/turn_harness/) · [模拟执行与展示](../test/services/simulated_turn_projection_integration_test.dart) |
| 哪些工具能在同一轮执行、是否需要授权 | [工具批量调用与并发边界](architecture/tool-batching.md) · [批次执行器](../lib/services/decision_tool_call_executor.dart) | [执行器测试](../test/services/decision_tool_call_executor/) · [工具策略测试](../test/services/tool_policy_service_test.dart) |
| 如何选择 Skill 或工具，预装 Skill 如何调用宿主 | [Skill 和宿主动作边界](architecture/skill-and-host-actions.md) · [宿主能力复用规范](architecture/host-capabilities-and-ai-native-reuse.md) · [远程 MCP 边界](architecture/remote-mcp-boundary.md) | [启动与可用性](../test/bootstrap/runtime_host_services_test.dart) · [聊天创建 Skill 与安排个人任务](../integration_test/chat_creation_approval_test.dart) · [远程 MCP 管理](../test/services/mcp/remote_mcp_manager_test.dart) |
| 个人助手如何交办、接续和收取结果 | [个人助手设计](superpowers/specs/2026-12-30-personal-assistant-delegation.md) · [本地执行边界](architecture/agent-loop-boundaries-and-decoupling.md) | [交办与接续集成](../test/services/assistant_task_projection_integration_test.dart) · [任务导航](../test/widgets/assistant_task_navigation_test.dart) |
| 为什么恢复错会话、DSH 没有连接或看不到设置 | [会话后端](architecture/chat-session-backend-boundary.md) · [产品装配](../lib/bootstrap/start_app.dart) · [Labs](../lib/labs/labs_product.dart) | [两个入口](../test/bootstrap/product_composition_test.dart) · [Standard 导入检查](../tool/check_product_imports.dart) |
| 模型实际看到了哪些历史、授权和工具结果 | [会话上下文](architecture/session-context-management.md) · [追加式记录](architecture/append-only-transcript.md) | [上下文服务测试](../test/services/session_context/) · [终止检查](../test/services/turn_verifier_test.dart) |
| 更换模型、协议或服务商 | [协议适配与验证范围](architecture/provider-adapter-runtime-and-live-matrix.md) · [模型入口](../lib/models/llm/configurable_http_llm.dart) | [本地契约](../test/models/llm/configurable_http_llm_test.dart) · [显式启用真实请求](ci/README.md#真实请求的测试入口) |
| 消息显示、工具卡片、预览与日志 | [流式投影](architecture/streaming-message-preview-and-projection-pipeline.md) · [Answer UI 框架](architecture/answer-ui-framework.md) · [工具展示](architecture/tool-presentation-event-boundary.md) · [日志](architecture/logging.md) | [界面检查](../.agents/skills/flutter-ui-design/references/review.md) · [Answer UI 测试](../test/widgets/inline_components_test.dart) · [可视化排查](../.agents/skills/create-artifact-render-analysis/SKILL.md) |
| 附件、作品、记忆和小应用数据 | [文件边界](architecture/file-sandbox-architecture.md) · [小应用设计](superpowers/specs/2026-12-27-html-applications.md) | [小应用 WebView](../integration_test/application_runtime_test.dart) · [删除策略](../test/tools/handlers/delete_tool_handler_test.dart) |
| 构建、安装、签名或 CI 失败 | [本地复核与交付](ci/README.md) · [测试架构与工程规范](testing/README.md) · [产品入口清单](../scripts/android_targets.json) · [Android 成品检查](../scripts/ci/android_policy.json) | [回归工作流](../.github/workflows/regression.yml) · [历史故障断言](ci/history/) |
| 在仓库内使用编码助手 | [开发规则](../AGENTS.md) · [界面设计](../.agents/skills/flutter-ui-design/SKILL.md) · [聊天行为改进](../.agents/skills/improve-ai-chat/SKILL.md) | 根据改动范围选择模拟回归、真实服务或设备验证 |

## 双产品与实验

- [性能基建方案](superpowers/specs/2026-12-31-performance-infrastructure.md)定义指标口径、真机基准与比较边界；按[分阶段计划](superpowers/plans/2026-12-31-performance-infrastructure.md)推进，已提供[离线性能摘要](../scripts/summarize_performance.py)，区分离线摘要、设备实测和退化门禁。
- [架构与体验评审清单](superpowers/plans/2026-12-29-architecture-and-diagnostics.md)汇总复现依据、优化顺序、诊断方案与未验收项。
- Android 的 Standard 与 Labs 入口、专属能力与授权规则见[双产品设计](superpowers/specs/2026-12-27-standard-labs-architecture.md)。[分阶段计划](superpowers/plans/2026-12-27-standard-labs-implementation-plan.md)记录尚未完成的 OS Agent 工作。[验收记录](superpowers/plans/2026-12-27-standard-labs-verification.md)区分包名切换前后的结果。
- Labs 的 [DSH 端内宿主](superpowers/plans/2026-11-28-dsh-android-host-plan.md)有单独的准备和验证步骤。远端 DSH、端内运行时和普通 DeepSeek 模型配置是不同入口。
- 远端连接先看[会话后端测试](../test/services/dsh_session_backend_test.dart)和[投影测试](../test/services/dsh_projection_test.dart)。[Gateway 探针](../scripts/probe_dsh_gateway.dart)会在目标宿主创建真实会话。仅对受控宿主使用，`reply` 和 `stop` 模式还会发送真实请求。
- [长对话历史](investigations/2026-12-27-mobile-history.md)、[流式回放](investigations/2026-12-27-mobile-streaming.md)与[离线语音](investigations/2026-12-27-offline-speech.md)记录具体设备和样本。语音重测使用[当前实验工具](../tool/ios_asr_lab/README.md)。

## 如何维护

架构变动时同步更新对应专题和[总览](architecture/project-architecture-overview.md)。运行 `flutter test test/scripts/documentation_test.dart test/scripts/harness_health_test.dart` 可检查文档、仓库协作规则和技能内的相对链接、章节引用、总览入口，以及 `AGENTS.md` 体积预算、技能契约与路径有效性。这些检查已包含在离线回归中。修改历史断言还需遵循[回归清单的维护规则](ci/README.md#更新清单)。

## 历史资料怎么读

[架构目录](architecture/)维护当前约束，按[编写规范](architecture/AGENTS.md)随实现更新。[设计提案](superpowers/specs/)和[实施计划](superpowers/plans/)按日期与主题保留当时的取舍、实验和验收依据。追溯原因时可用 `git log -- 路径` 核对对应版本。旧计划中的待办框、SDK 版本、设备命令和文件位置可能已变化。安装、运行和发布以当前仓库规则与 CI 为准。

- [早期 Agent Loop 基线](archive/agent-loop/2026-04-13-agent-loop-architecture-baseline.md)、[差异分析](archive/agent-loop/2026-04-13-agent-loop-gap-analysis.md)和[改造路线](archive/agent-loop/2026-04-13-agent-loop-remediation-roadmap.md)用于理解设计背景。
- [学习计划](AI_LEARNING_PLAN.md)和[早期界面路线](design/ui-ux-improvement-roadmap.md)保留探索脉络。安排新工作时先查[待办](feature_todo.md)与相应实现。
