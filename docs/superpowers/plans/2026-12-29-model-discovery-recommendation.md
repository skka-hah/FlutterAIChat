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

## 任务二　结构化报告与证据

输入为冻结目录和用途。任务用[能力解析器](../../../lib/services/model_profile_resolver.dart)合并已有资料，保留完整目录。分析模型按用途优先补查影响选型的事实，重点候选分别核对输入、输出、生图和图片编辑。缺乏证据的字段留空。

- [x] [报告校验器](../../../lib/services/model_recommendation_service.dart)核对模型 ID、已读网页引用和推荐数量。JSON 保留目录原有能力、网页摘录、冲突标记、耗时与检索次数。网页观察标记为模型解读，候选仍须核验当前连接与 App 的实际支持。
- [x] [提交工具](../../../lib/tools/handlers/submit_model_recommendation_tool_handler.dart)声明结构化参数。推荐可以为空，避免证据不足时强行选型。

## 任务三　应用配置草稿

**文件**　新增 `lib/services/model_recommendation_draft.dart` 与 `test/services/model_recommendation_draft_test.dart`。后续设置入口复用 [探测面板](../../../lib/widgets/settings/model_catalog.dart) 和 [供应商表单](../../../lib/pages/provider_form_page.dart)。

接口为 `ModelRecommendationDraft.fromCatalog(provider, catalogRevision, models)` 与 `draft.merge(current, catalogRevision, selectedModelIds)`。草稿持有初始配置的本地比较基线。合并拒绝旧版本和目录外 ID，按目录顺序追加显式选中的新模型。保持已有别名、能力覆盖、生图参数和辅助模型设置。目录能力声明可保存在发现资料中，生图运行开关和默认角色继续由显式的设置动作管理。

- [x] 模拟覆盖空选、重复导入、未知项、服务地址或凭据更换、目录版本更换。用测试设置库保存草稿，检查用户已有记录和选中模型保持一致。
- [x] 实作纯合并与校验。保持草稿预览与持久化各自独立，已有的配置写入口只在用户保存时使用。
- [x] 跑 `flutter test --no-pub test/services/model_recommendation_draft_test.dart test/repositories/app_settings_repository_test.dart`，通过后提交该单元。

## 任务四　接入现有 Agent 循环

[无界面入口](../../../lib/services/model_recommendation_runner.dart)先读取目录，再把目录和用途交给现有 [TurnHarness](../../../lib/services/turn_harness.dart) 执行一个轮次。目录抓取、证据与模型 ID 校验、配置草稿合并由宿主负责。

- [x] 复用 [AgentRunManager](../../../lib/services/agent_run_manager.dart)、[AgentPlannerService](../../../lib/services/agent_planner_service.dart)、[工具批次执行器](../../../lib/services/decision_tool_call_executor.dart)与轮次、步骤及事件仓库。任务使用私有内存存储和独立运行域。工具注册表提供[只读搜索和读页](../../../lib/services/model_recommendation_web.dart)及结构化提交。原有工具访问策略在发送网络请求前继续生效。
- [x] 从一轮中已经记录的成功提交生成报告，Harness 沿用常规文字结束规则。达到总时限时取消当前执行并保留已有目录、证据和已提交的报告。网页轮次和实际网络请求分别计数。
- [x] [整链模拟](../../../test/integration/model_recommendation_headless_test.dart)通过五项。90 条目录覆盖搜索与读页回放、能力冲突、跨任务证据拒绝、请求超时和设置读取超时，并核对配置保存需要显式触发。
- [x] Flutter 3.35.7 离线回归通过 2484 项，按配置跳过一项真实 Skill 安装测试。依赖锁检查、静态分析与 Standard 导入边界检查通过。
- [ ] 使用显式选定的分析模型和搜索配置跑真实请求。固定目录，对照两档预算的耗时、规划轮次、请求次数、关键字段覆盖和实际费用。

## 后续接入与验证

设置页只在已保存的供应商配置上启动任务，首屏展示推荐和待核实能力，完整目录可搜索。复用现有勾选与保存交互。实际保存前重新读取当前配置与当前活动目录版本，由宿主校验后提交。应用级任务需要独立归属，再接入共享执行槽位与关闭设置页后的状态查询。设为默认需核实当前连接及本 App 对应功能可用。系统后台、锁屏、回收与恢复分别在 Android 和 iOS 验证。根据两档预算的实测对照确定默认值。
