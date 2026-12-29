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
- [x] 推荐结果是一份有序的扁平清单。以最新主流大代为核心，覆盖各档位并保留仍作为独立选项提供的稳定小版本。每个精确模型 ID 只有一行，可附同系列标签和多个角色。主流模型的应用角色缺乏依据时保留模型，角色留空。设置与实测共用 12 个不同模型的上限。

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
- [x] [实测入口](../../ci/README.md#模型推荐预算对照)对同一份冻结目录运行两档预算，记录耗时、分析请求、搜索和读页次数、字段覆盖与上游提供的 token 用量。
- [x] 用 OpenAI Responses 的 `gpt-6-luna` 和 Tavily 完成首轮对照。冻结目录 95 项，两档均提交 2 条按角色计数的推荐记录。快速档耗时 28.3 秒，执行 6 次模型请求、1 次搜索和 1 次读页，未提交能力观察。深入档耗时 16.4 秒，执行 5 次模型请求、3 次搜索和 2 次读页，提交 9 条能力观察。两档的报告状态均为 `budgetReached`。
- [x] 改为扁平清单后重跑实际目录。深入档 37.5 秒，推荐 10 个不同模型，覆盖 Astra、Sol、Terra 和 Luna。Astra 保留 6.3、6.2，Sol 保留 6.2、6.1。Terra 的应用角色留空。深入档补齐 10 条带来源的能力观察。快速档 16.6 秒，提前结束时没有提交推荐清单。
- [ ] 设置页暂用此次能交付清单的深入档预算。后续用更多固定目录复测字段覆盖和时延，并核对账单费用。

### 跨供应商盲测

匿名读取 [OpenRouter 公开目录](https://openrouter.ai/api/v1/models)，把其中四个供应商的 162 条原始记录分组冻结后交给 `TurnHarness`。分析模型使用真实的 OpenAI Responses `gpt-6-luna`。两次都关闭联网工具，分析模型未收到预先标注的 12 个代表选项。目录回放不验证原生供应商账号权限。

| 目录 | 候选数 | 读取能力字段前的代表项命中 | 读取能力字段后的代表项命中 | 第二次推荐数 | 第二次耗时 |
| --- | ---: | ---: | ---: | ---: | ---: |
| Claude | 37 | 3/3 | 3/3 | 11 | 14.6 秒 |
| Gemini | 52 | 4/4 | 4/4 | 7 | 15.8 秒 |
| DeepSeek | 22 | 2/2 | 2/2 | 4 | 10.5 秒 |
| Qwen | 51 | 3/3 | 1/3 | 3 | 10.6 秒 |

两次的推荐 ID 均无重复或目录外条目。目录上下文与输入、输出模态的读取覆盖从 0/162 补齐至 162/162。第二次只在 Gemini 填写了应用角色，并将 Nano Banana 3 标为生图候选。Qwen 漏掉 Plus 与 Flash，Gemini 仍漏掉较低成本的 Nano Banana 2.1 与 Flash Lite Image。该样本各跑一轮，耗时与覆盖需继续复测。

匿名请求 OpenRouter 目录返回 HTTP 200。Anthropic、DeepSeek 与 DashScope 原生目录均返回 401，Gemini 返回 403。公开目录可以用于免目标供应商密钥的选型测试，原生调用验证需要相应服务的凭据。

## 任务五　设置页与进程内任务

- [x] 已保存供应商的菜单可以启动「AI 推荐模型」。同一弹窗呈现用途、分析模型、联网选项、任务进度、可搜索的推荐名单和更新预览。用户进入预览后才可以确认更新，返回选择保留勾选，直接关闭不会保存。
- [x] 更新预览列出将追加的模型及目录声明的参数。AI 网页观察单独标注待核实，写入只发生在用户点「确认更新」之后。
- [x] 任务按供应商隔离，经应用级 `AgentRunManager` 与聊天共用执行槽位。在同一进程中关闭设置页后仍可重开查看结果。显式保存前重新核对当前供应商与活动目录版本。
- [x] 390 × 844 的设置页模拟测试通过真实 Harness 和模拟网络验证离开、重开、查看推荐及确认保存。控制器回归覆盖共享执行槽位、活跃版本、并发追加和配置删除。
- [x] 在首个网络请求之前持久化用途、分析模型标识和尝试版本。进程中断后可从推荐面板恢复或丢弃草稿，再次点击开始才发起请求。联网授权每次重新确认。独立控制器与设置页测试核对冷启动恢复、零自动请求、配置删除和旧版本隔离。
- [ ] Android 与 iOS 分别验证锁屏、操作系统回收和恢复。
- [ ] 核实所选模型与 App 对应功能能够通过当前连接调用后，再提供设为默认的入口。

## 系列覆盖与连接复核

- 设置页将对话推荐和生图推荐分组。分析模型可以跨供应商选择，目录仍使用目标供应商的授权。缺少 API Key 或目录拒绝访问时，可以直接编辑目标连接。
- OpenAI 的真实目录有 95 项。加入覆盖示例后的首轮覆盖四个系列，每个系列只返回一款。补充逐系列的提交前检查后，复测为 Astra、Sol、Terra、Luna 各两款，另列 GPT Image 2.6 Sunburst 和 Flare。
- DeepSeek 无密钥时目录接口返回 401。补齐密钥后返回 Flash 和 V4 Pro，用 OpenAI GPT-6 Luna 分析时两款均进入清单。此轮核对目录与推荐结果，模型生图能力仍需通过各自连接验证。
