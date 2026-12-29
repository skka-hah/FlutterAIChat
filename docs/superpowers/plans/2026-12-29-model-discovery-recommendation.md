# 模型能力探测与推荐实施计划

> 按任务执行并逐项验证。可使用 `superpowers:subagent-driven-development` 或 `superpowers:executing-plans`。

**目标**　先用无界面入口验证目录读取、按用途推荐、限时补查和显式应用草稿，再接入设置页。 [能力探测提案](../specs/2026-12-28-development-proposals.md#模型能力探测与推荐)

**架构**　供应商目录、探测报告和配置草稿分别持有各自的数据。探测报告保留已知能力与证据，推荐引用本次目录的模型 ID。模型推断只进入报告，显式应用阶段按当前配置核对选中项。

**技术栈**　Flutter 3.35.7、Dart、既有 HTTP 模型目录、能力解析器与协议运行时，首轮使用固定 HTTP 和模型应答验证。

## 全局约束

- 保留现有设置页模型探测行为和运行时模型选择。新增目录接口由无界面流程显式调用。
- 目录按精确 ID 去重。对有分页协议的服务保留页序，失败时可交付已获取条目与原因。临时错误、能力未知和明确不支持分别记录。
- 目录归属至少包括提供方、服务地址、API 协议与可见目录版本。凭据只进入其对应网络请求及必要的本地配置核对。
- 重点取决于目标用途，次要事实允许未知。时限、搜索和读取次数、实测次数及费用由宿主控制。按预算停止时保留已取得的资料。
- 用户显式应用前，探测与推荐只写自身结果。只将已选的目录项合入配置草稿。配置已改变时拒绝旧结果，保留已有模型和全局选择。

## 任务一　有界目录读取

**文件**　修改 `lib/services/llm_model_discovery_service.dart` 与 `test/services/llm_model_discovery_service_test.dart`。

接口为 `LlmModelDiscoveryService.discoverCatalog(provider, timeLimit, maxPages, requestTimeout)`。返回 `LlmModelCatalogSnapshot`，包含有序模型列表、页数与停止原因。首轮只实现 Anthropic 公布的 `has_more`、`last_id`、`after_id` 游标，OpenAI 兼容接口继续使用当前的单页约定。单页超时、总超时或重复游标后保留先前结果。原 `discoverModels` 保留原来的返回类型及错误行为。

- [x] 用真实服务类和模拟 HTTP 写双页、跨页重复 ID、后续页失败、预算用尽和重复游标断言。双页结果的模型序列必须与首次见到的顺序一致。
- [x] 实作新增接口，复用请求地址、认证和模型资料转换。时限覆盖响应体读取，后续页由本地构造，跳转停止。
- [x] 跑 `flutter test --no-pub test/services/llm_model_discovery_service_test.dart test/pages/provider_form_page_test.dart` 并提交通过的单元。

## 任务二　受控无界面推荐

**文件**　[发现与推荐](../../../lib/services/model_recommendation_service.dart)、[原生工具参数](../../../lib/services/llm_model_recommendation_planner.dart)、[只读联网](../../../lib/services/model_recommendation_web.dart)、[无界面装配](../../../lib/services/model_recommendation_runner.dart)与[整链回归](../../../test/integration/model_recommendation_headless_test.dart)。

输入为冻结目录和用途。宿主先用 [能力解析器](../../../lib/services/model_profile_resolver.dart) 合并已有资料。用 [协议规划入口](../../../lib/models/llm/base_llm.dart) 的原生结构化工具参数承载搜证计划和推荐结果。宿主先校验原生工具调用，再执行获准的只读搜索和正文读取。搜证与提交结果分别走受限阶段。每阶段只暴露对应结构化接口。报告按字段关联已实际读取的证据，推荐只能引用目录 ID 或留空。上游能力与 App 适配状态分别展示。

- [x] 用 90 条固定模型 ID 验证重点能力冲突、长尾缺失、伪造的 ID 或来源和预算用尽。结果记录本次耗时与请求次数。
- [x] 实作报告和有界搜证，复用当前工具访问策略。预算到达后保留已取得的结果，迟到的应答不改变报告。未被推荐的模型仍保留在目录里。
- [x] 用模拟 HTTP 运行原生工具参数、联网授权和无界面整链回归。
- [ ] 用显式选定的分析模型和搜索配置记录真实首轮请求。固定输入，对照两档预算的耗时、请求次数、关键覆盖与实际费用。两阶段原型固定最多发出两次分析模型请求，可用作接入 Agent 循环的对照。当前连接是否支持候选模型仍需另行实测。

## 任务三　应用配置草稿

**文件**　新增 `lib/services/model_recommendation_draft.dart` 与 `test/services/model_recommendation_draft_test.dart`。后续设置入口复用 [探测面板](../../../lib/widgets/settings/model_catalog.dart) 和 [供应商表单](../../../lib/pages/provider_form_page.dart)。

接口为 `ModelRecommendationDraft.fromCatalog(provider, catalogRevision, models)` 与 `draft.merge(current, catalogRevision, selectedModelIds)`。草稿持有初始配置的本地比较基线。合并拒绝旧版本和目录外 ID，按目录顺序追加显式选中的新模型。保持已有别名、能力覆盖、生图参数和辅助模型设置。目录能力声明可保存在发现资料中，生图运行开关和默认角色继续由显式的设置动作管理。

- [x] 模拟覆盖空选、重复导入、未知项、服务地址或凭据更换、目录版本更换。用测试设置库保存草稿，检查用户已有记录和选中模型保持一致。
- [x] 实作纯合并与校验。保持草稿预览与持久化各自独立，已有的配置写入口只在用户保存时使用。
- [x] 跑 `flutter test --no-pub test/services/model_recommendation_draft_test.dart test/repositories/app_settings_repository_test.dart`，通过后提交该单元。

## 任务四　接入现有 Agent 循环

两阶段原型直接调用原生协议入口，由推荐服务安排搜证、读页和结果提交。设置页接入前，用现有 [TurnHarness](../../../lib/services/turn_harness.dart) 驱动搜证和推荐。目录抓取、证据与模型 ID 校验、配置草稿合并仍由宿主处理。

- [ ] 在任务私有存储中用现有轮次、步骤及事件仓库装配真实 Harness。提供方和目录版本绑定任务，任务记录与普通聊天记录隔离。首轮在独立运行域验证，共享应用执行槽位前先明确任务归属，避免内部 ID 与聊天 ID 冲突。复用 [AgentPlannerService](../../../lib/services/agent_planner_service.dart) 和 [工具批次执行器](../../../lib/services/decision_tool_call_executor.dart)，给任务注册搜索、读取和提交推荐三项工具。工具注册表同时约束模型可见范围与执行。联网继续核对原有策略和请求级超时，遇到需要确认的请求保留待核实状态。
- [ ] 通过已经验证的结构化工具结果交付报告。第一轮沿用 Harness 的常规文字结束规则。任务结束核对归属和报告，未完成时保留已核实的目录和证据。保留任务硬截止与搜索、读取次数上限。网页批次预算和每次网络请求预算分别核算。
- [ ] 用同一份 90 项目录对比两阶段原型与真实 Harness，覆盖一次联网后完成、证据不足时继续检索、预算耗尽、过期回调和权限变更。测量耗时与额外规划次数，核对无普通聊天消息、无配置自动写入。验证通过后，设置页使用复用 Harness 的入口。

## 后续接入与验证

设置页只在已保存的供应商配置上启动任务，首屏展示推荐和待核实能力，完整目录可搜索。复用现有勾选与保存交互。实际保存前重新读取当前配置与当前活动目录版本，由宿主校验后提交。关闭设置页继续执行属于应用级任务的后续装配。设为默认需核实当前连接及本 App 对应功能可用。系统后台、锁屏、回收与恢复分别在 Android 和 iOS 验证。根据两档预算的实测对照确定默认值。
