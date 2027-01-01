# 功能待办与验收

删除一致性、任务恢复、模型切换、诊断、长会话以及后续产品方向统一跟进[架构与体验评审清单](superpowers/plans/2026-12-29-architecture-and-diagnostics.md)。

## 待验证

| 范围 | 验收重点 |
| --- | --- |
| Android 双产品 | 按[第一阶段验收记录](superpowers/plans/2026-12-27-standard-labs-verification.md)在真机复核同包名同签名升级、系统分享与通知路由、相册授权变更和 Labs 端内会话恢复。送审前核实照片读取是否满足目标商店的用途要求。 |
| 移动端接续 | [第三轮验收](superpowers/plans/2026-12-29-architecture-and-diagnostics.md#第三轮实施与验收)已覆盖首发中断、卡片校验和个人任务补调度。真机仍需复核进程回收时的图文草稿、排队时键盘、锁屏和通知跳转后的阅读位置。 |
| 语音 | 在[同机合成语音对照和模拟断线交接](investigations/2026-12-27-offline-speech.md)基础上，补测 iOS 飞行模式冷启动、真人口音、中英混读、长停顿和多轮听写。用真机复核耳机和蓝牙切换、来电中断、弱网重连后的末句、草稿选区与朗读。 |
| 长期记忆 | 已支持手动管理和可选的自动整理。用真实辅助模型继续验证跨主题召回、偏好纠正和忽略记忆。 |
| 模型协议 | 主规划、辅助文本和探测共用显式 `apiStyle` 的本机契约已验证。按[协议选择规则](architecture/provider-adapter-runtime-and-live-matrix.md)补齐 Anthropic 真实验证，保留 Chat Completions 默认推理强度与函数工具组合的反例。见[第二轮验收](superpowers/plans/2026-12-29-architecture-and-diagnostics.md#第二轮实施与验收)。 |
| 长对话 | 已为 SQLite 新增可重建的正文检索索引（含可用的 FTS5 trigram 加速）与工具结果索引，作品目录跳过无作品会话，Web 按原始存储快照缓存已解码消息并按会话分桶。已在小米 14（Android 16）实机验证现有库平滑升级至 v25、冷启 0 报错及 `EXPLAIN QUERY PLAN` 命中索引。对照[历史定位与滚动回放](investigations/2026-12-27-mobile-history.md)和[长回答流式回放](investigations/2026-12-27-mobile-streaming.md)，继续评估单轮超长内容及真机分页慢帧。 |
| 可视化与小应用 | Android Standard 真机通过 5 项作品流式展示和 1 项小应用运行时用例。仍需复查加载闪烁、WebView 底部留白和 iOS 表现。见[真机验收入口](ci/README.md#手机小应用与交互图解验收)。 |
| 界面 | 按[界面评审清单](../.agents/skills/flutter-ui-design/references/review.md)持续回归，重点在真机检查键盘、手势、原生玻璃、读屏和高对比设置。 |
| 聊天工具与待办展示 | 在真机复核写入和编辑结果默认收起，以及当前会话待办自动打开、编辑与收音时延后、手动收起和跨会话恢复。见[聊天交互规范](../.agents/skills/flutter-ui-design/references/chat-interaction-standard.md)。 |
| 性能基建 | P0（构建维度采集、查询过滤与[离线性能摘要](../scripts/summarize_performance.py)）、P1 离线与真机五场景基建（已在干净 worktree `30d15c6` 沉淀 [iPhone 15 Pro Max Release 正式 `clean` 基线](investigations/2026-12-31-iphone15pm-p1-benchmark.md)及 `Runner.app` 包体分类）、P2 [环境可比性比较器](../scripts/compare_performance.py)与首版 `v1` 阈值、以及 P3 离线项（`NativeLogFileSink` 突发合并写优化与[包体趋势工具](../scripts/perf_bundle_size.py)）已完成。后续按需补物理 Android Profile 基线、持续观察阈值稳定性及 P3 真机内存/耗电对照，见[分阶段计划](superpowers/plans/2026-12-31-performance-infrastructure.md)。 |
| 宿主能力与地图闭环 | 已完成架构与设计规范（[宿主能力复用边界](architecture/host-capabilities-and-ai-native-reuse.md)、[存量能力通用化](superpowers/specs/2027-01-01-host-capability-unification.md)、[地图与定位闭环](superpowers/specs/2027-01-01-map-and-location-closed-loop.md)），并落地共享视觉（[HostVisionService](../lib/services/vision/host_vision_service.dart) 与 `extract_image_text`/`scan_image_code`）、按需定位（[HostLocationService](../lib/services/location/host_location_service.dart) 与 `get_current_location`）、现实行动启动器（[HostActionLauncher](../lib/services/host/host_action_launcher.dart)）、iOS `EKReminder`/相册保存对等、Answer UI [MapView / PlaceCard](../packages/answer_ui/lib/src/widgets/geo_renderers.dart)、[精选地图 MCP](../lib/widgets/settings/mcp_catalog_panel.dart) 接入与[出行与探店攻略 Skill](../lib/models/skill/bundled_skill.dart)。待真机验收：Android/iOS 粗/精两档定位授权与拒权降级、多地图 App 唤起与坐标落点、iOS `EKReminder` 写入与相册保存、iOS 扫描 PDF OCR，以及独立 iOS Share Extension。 |

## 后续设计与评估

React、Three.js、DSH Android OS Agent、Subagent、Personal Agent、Skill 和 MCP 的候选范围与验证入口见[后续开发提案](superpowers/specs/2026-12-28-development-proposals.md)。

| 方向 | 待评估项 |
| --- | --- |
| 按压反馈 | 共享 [AppPressFeedback](../lib/widgets/shared/app_press_feedback.dart) 在指针按下时于控件之上叠加前景色 12%，独立按钮另行缩放，减动保留着色。共享控件、时间线、输入区、面板、抽屉和设置已迁移，[像素测试助手](../test/support/press_feedback.dart)覆盖快速点按、取消、减动、禁用和叠层。真机仍需逐页复核手感和原生 iOS 玻璃按钮。 |
| React 小应用 | [首轮实施](superpowers/plans/2026-12-29-react-application-pilot.md)已在 Android 真机通过本地编译、源码编辑和重开。真实模型与 HTML 的交付成本对照仍待完成。 |
| Three.js 小应用 | [首轮实施](superpowers/plans/2026-12-29-three-application-pilot.md)已在 Android 真机通过首帧、相机操作、停帧、重开和静态兜底。真实模型首轮交付与静态图的用户任务对照仍待完成。 |
| Subagent | [首轮实施](superpowers/plans/2026-12-29-read-only-subagents-pilot.md)已在 Android 真机通过并行设置、单槽父子执行、越界拒绝和原轮回执；后续已扩展支持 `workspace_files`、`workspace_explore`（`LS`/`Glob`/`Grep`/`Read`）与 `web_research`（`web_search`/`fetch_webpage` 并行调研）三种只读档位、每轮最多 2 批共 4 个子任务、优先辅助模型路由、子任务网页来源接入 `TurnSources`，以及配套本地 Eval 基准（[离线基准](../test/services/agent_eval_suite_test.dart)、[真实模型无界面基准](../test/integration/chat_send_live/chat_send_live_subagent_eval_test.dart)与[基线对比脚本](../scripts/compare_agent_eval.py)）。真实模型的自然首轮选用与计费对照可按需运行该 Eval 套件生成报告。 |
| 周期个人任务 | 评估重复规则、时区变更和漏跑策略。当前每个计划触发一次，可在多个会话分别安排多条。 |
| 精选 Skill | [首轮实施](superpowers/plans/2026-12-29-skill-catalog-pilot.md)已在 Android 真机通过独立目录与详情、搜索、安装、调用和停用。聊天可确认创建本地 Skill。真实模型的自然选用对照仍待完成。 |
| 精选 MCP | [DeepWiki 首轮](superpowers/plans/2026-12-29-deep-wiki-mcp-pilot.md)已在 Android 真机通过正式入口、连接与断开、公开仓库查询和旧请求撤销。已扩展为通用 Streamable HTTP 远程 MCP（支持动态 `tools/list` 发现、Bearer/自定义头认证、按工具开关与注释驱动审批，见[远程 MCP 边界](architecture/remote-mcp-boundary.md)）。真实模型的自然选用与远端 OAuth 连接器待继续验证。 |
| 小伴 | [统一交办](superpowers/specs/2026-12-30-personal-assistant-delegation.md)已在 Android、iOS、macOS 和 Web 的 Standard 助手会话支持交办、接续、文本/公开网页调研与性格管理。Web Release 已在真实浏览器通过小伴入口创建主页、性格编辑保存及冷重载恢复验收。后续评估跨设备交付、日历等授权数据源和任务恢复后的操作体验。 |
| 一次性个人任务 | [一次性任务复验](investigations/2026-12-30-new-feature-verification.md#个人任务直接排程和原对话执行)覆盖多会话、多项任务、直接排程、改期和原会话真实模型写回。小米 14 自然后台唤起、重启后执行窗口与通知点击仍待真机复核。 |
| 模型能力探测与推荐 | [设置与无界面入口](superpowers/plans/2026-12-29-model-discovery-recommendation.md)共用 `TurnHarness`，已通过 OpenAI 和 Tavily 两档实测。待复测预算与费用，真机核对锁屏和终止进程后恢复草稿。 |
| Labs Android OS Agent | 暂缓。验证范围保留在 [DSH 提案](superpowers/specs/2026-12-28-development-proposals.md#dsh-android-os-agent)与 [Labs 分阶段计划](superpowers/plans/2026-12-27-standard-labs-implementation-plan.md)。 |
| 附件 | Android 纯扫描 PDF 已通过[真机 OCR 验收](investigations/2026-12-29-android-scanned-pdf.md)，覆盖中英识别、页数截断与受保护文件。iOS 已支持系统文件打开，独立分享扩展仍待评估。 |
| 跨任务证据复用 | 同一会话默认复用已完成任务最近 30 天的网页节选（`scope: current`），显式指定 `scope: all_local` 可跨本地已完成会话复用并附来源会话与原读取时间，排除外部会话、未交付和已删除记录。小米 14 真机 [三轮验收](../integration_test/history_source_reuse_test.dart)已确认同会话复用与跨会话 `scope: all_local` 复用均只读历史、底层 HTTP 总次数保持为 1；真实模型跨会话自发复用对照仍待补测。 |
| 小应用控件（低优先级） | 已评估现有共享 HTML 样式，当前控件继续使用宿主样式。Android [WebView 真机回归](../integration_test/artifact_controls_test.dart)覆盖按钮、互斥选项、数字框、下拉框、文本域及滑条，检查触区、边缘留白和窄屏换行。 |
| 字体资产与按需加载 | 已移除 4 套未使用的调试字体（`HarmonyOSSansSC`、`OPPOSans`、`MiSans`、`AlibabaPuHuiTi`，约 116 MB）。已在设置页「外观与兼容 -> 字体」内置 3 套 SIL OFL 1.1 定制西文字体（混编高定 `AIChatSansHybrid`、温润雕塑 `AIChatSansManrope`、书卷人文 `AIChatSansBricolage`，共约 640 KB）供长期实机试用；后续按实机反馈定型后替换默认的 `AnthropicSans` 并刷新 [视觉基线](../test/golden/goldens/)。`NotoSansCJKSC`（32 MB，SIL OFL）后续评估改为默认回退系统原生中文字体，并支持按需下载与动态加载，同时补齐 `test/golden/` 的测试字形加载策略。 |

## 已实现的能力

| 能力 | 当前行为与实现入口 |
| --- | --- |
| 作品与小应用 | [跨对话目录](superpowers/plans/2026-12-29-artifact-library.md)支持最近、搜索、收藏、返回原消息和单个小应用的数据清理。真机已核对 Android 空目录和返回，待补有内容时的打开及长历史耗时。 |
| 对话分支 | [新建分支草稿](superpowers/plans/2026-12-29-chat-branch-draft.md)支持引用本地已完成普通问答中的提问或回答。真机键盘、读屏和发送后上下文仍待核对。 |
| 多会话并行 | [AgentRunManager](../lib/services/agent_run_manager.dart) 按会话保留主任务。切换会话时执行继续，同一会话的补充可排队或引导当前任务。 |
| 按会话选择模型 | [会话运行时配置](../lib/services/session_runtime_config_service.dart) 按会话保存提供方和模型选择。新会话可使用全局默认值。 |
| 生图 | [生图模型入口](../lib/pages/image_model_management_page.dart)可浏览、添加、编辑和选择生图模型。[generate_image](../lib/tools/handlers/generate_image_tool_handler.dart)使用[独立生图配置](../lib/services/image_generation_config_resolver.dart)。 |
