# 日志与 Trace 架构

## 证据边界

本地 App Agent 的执行记录、界面历史与诊断信息各自回答不同问题。

| 问题 | 核对位置 |
| --- | --- |
| 模型收到过哪些消息、调用和结果 | `chat_events` 中按轮次和序号追加的事件及[上下文投影](append-only-transcript.md) |
| 这轮是否结束、哪一步已执行或等待恢复 | `chat_turns`、`chat_turn_steps` 中的状态、结构化结果与恢复信息 |
| 用户能看到什么 | 持久化的 `messages`、当前会话的运行时状态和[时间线投影](streaming-message-preview-and-projection-pipeline.md) |
| 启动、模型请求、工具调用和展示耗时在哪里产生 | 原生安装私有的 `logs/app.log` 与运行时 Trace |

诊断日志不能决定恢复、执行或授权。并发会话的记录会交错，不能凭相邻行、最后一次 `tool.start` 或一条完成日志推断操作已经提交。外部会话的执行归属见[会话后端边界](chat-session-backend-boundary.md)。

## 统一入口与格式

[Logger](../../lib/utils/logger.dart) 统一输出控制台日志，原生平台初始化后由 [NativeLogFileSink](../../lib/utils/log_file_sink_native.dart) 按队列追加到应用支持目录中的 `logs/app.log`。Web 仅输出控制台。文件写入异步进行，不得把最后一行当作事务边界。

| API | 用途 |
| --- | --- |
| `Logger.runtime` | 启动、配置、存储与运行状态。`d/i/w/e` 是同类日志的快捷入口 |
| `Logger.trace` | 跨模块时序、请求与执行阶段。[ChatTraceRecorder](../../lib/services/chat_trace_recorder.dart) 默认也通过此入口输出 |
| `Logger.temp` | 临时插桩，附上 `reason`，用固定字符串 `[temp]` 检索。问题定位后删除或整理为正式事件 |

新增业务日志必须走统一入口，禁止散落的 `print`、`debugPrint` 和独立调试日志文件。时间戳采用本地时间和显式时区偏移。每行依次包含时间、级别、分类、模块、事件或消息以及可选的键值字段。

```text
2026-04-18T14:03:10.120+08:00 INFO [trace] [TurnHarness] turn.start sessionId=run_123 groupId=5 turnId=12 iteration=0 toolCalls=0
2026-04-18T14:03:10.500+08:00 INFO [trace] [DecisionToolCallExecutor] tool.start sessionId=run_123 turnId=12 stepId=3 toolName=Read
```

`sessionId` 区分应用启动周期。排查具体执行时结合 `groupId`、`turnId`、`stepId` 和可用的调用标识。日志字段可能截断或省略。不得记录密钥、令牌或完整授权头。日志可能含请求片段、用户文本和设备路径，分享前必须脱敏。字段截断和局部过滤不能替代脱敏。

## 移动端个人诊断

[日志投影](../../lib/utils/diagnostics/diagnostic_event.dart)在本地格式化之前处理每次 Logger 调用。Android 与 iOS 仅在私有配置存在且用户明确开启后收集新事件。保留所有级别、分类，不回传历史文件。Web 仅输出控制台。原生本地文件单份上限 8 MiB，另留一份 `app.log.1`。Android 清理脚本同时清除两份，查看和导出默认只读当前文件。

- 远端只允许固定模块、事件、枚举、数字 ID、数值指标和有限错误类型。自由文本统一归为 `unstructured`。禁止上传用户输入、回复、模型或工具原始载荷、文件、路径、URL、凭据、设备标识及原始异常。自定义工具名称和模型名称也不透传。
- `_time` 使用 UTC，`sessionId` 表示启动周期，`conversationId` 对应本地 `groupId`。并行执行从异步作用域读取所属会话和轮次。子任务沿用父会话与轮次，以自己的 `runId` 区分。模型请求用 `requestId` 关联。无会话的记录不猜测当前页面。按 `run.queued`、`run.started` 和执行终态排查调度，任务结束不等于业务成功。
- [发送队列](../../lib/utils/diagnostics/diagnostic_upload.dart)与聊天存储独立。每 30 秒、积满 50 条、收到错误或进入后台时尝试发送。传输使用固定 HTTPS 数据集端点，拒绝重定向。请求异常保留并退避，自动重试间隔从 5 秒增加至最多 15 分钟。逐条拒收或超大请求拆分定位。仅确认整批接收后删除，无法接收的孤立事件单独计入丢弃。
- 队列最多 10000 条，瞬时内存缓冲最多 1000 条，超限丢弃最旧项。设置显示待传数量和本次运行的丢弃数。传输可能重复，按 `eventId` 去重。仅已提交到队列的事件可在重启后补传，进程退出期间不会唤醒发送。清除系统缓存也可能移除 iOS 凭据和待传记录。
- 关闭立即停止新记录、取消在途请求并使迟到回调失效。先持久化撤销再清空待传记录。存储错误必须向用户提示重试。关闭无法撤回服务端已接收的事件。

### 配置与查询

使用 [Axiom](https://axiom.co/docs/reference/tokens) 的 `flutter-ai-chat` 数据集，区域为美国东部，保留 30 天。免费额度以[官方限制](https://axiom.co/docs/reference/limits)为准。移动端只使用该数据集的 `ingest.create` 凭据，Mac 查询使用独立的 `query.read` 凭据。两者均不得配置组织权限。Mac 的 `$HOME/.config/flutteraichat/axiom/` 目录权限为 700，分别将令牌创建响应保存到权限 600 的 `ingest.json`、`query.json`。管理凭据不得进入应用、源码、构建资源或共享日志。

在已安装的个人版本上使用[私有配置脚本](../../scripts/provision_diagnostics.py)。Android 通过 `run-as` 的标准输入写入应用私有 `no_backup`，iOS 写入不随备份迁移的 `Library/Caches`。重启后在「设置 → 对话 → 诊断日志」明确启用。客户端自动补传，设置只呈现选择、用途和需要操作的隐私设置保存失败提示。替换凭据前先在旧配置上关闭上传。

```bash
python3 scripts/provision_diagnostics.py android
python3 scripts/provision_diagnostics.py ios --serial "$IOS_DEVICE_ID"
```

[查询脚本](../../scripts/query_diagnostics.py)默认读最近一小时，按时间升序取最多 100 条，排除合成数据并去重。先找错误的启动与会话，再收窄到轮次或请求。时间必须带时区。高频时缩小时间范围或使用 `--limit`，单次最多取 10000 条，去重在本地进行。

```bash
python3 scripts/query_diagnostics.py --level error
python3 scripts/query_diagnostics.py --start 2026-12-29T15:40:00+08:00 --end 2026-12-29T16:00:00+08:00 --conversation 4003 --include-synthetic
python3 scripts/query_diagnostics.py --session "$SESSION_ID" --conversation "$GROUP_ID" --turn "$TURN_ID"
```

验证覆盖[投影与断网重试](../../test/utils/diagnostic_upload_test.dart)、[查询权限与过滤](../../scripts/ci/test_query_diagnostics.py)。调整远端字段时必须同步核对 Dart 投影与 Python 查询白名单，使用合成数据核验真实服务的接收数、重复记录和查询范围。

## 检索入口

- **启动**　从 `app_run.start` 区分启动周期。[BootstrapStartupProbe](../../lib/bootstrap/bootstrap_startup_probe.dart) 会缓存早期事件。核对 `bootstrap.start`、`bootstrap.first_frame`、`bootstrap.composer_editable`、`bootstrap.ready` 或 `bootstrap.failed` 时使用 `elapsedMsSinceStart`，避免将落盘时间误作发生时间。
- **主循环**　沿 `turn.start`、`planner.start`、`planner.done` 核对决策。单次决策中的重复或不支持调用可见于 `planner.sanitized`，该事件不代表跨轮去重。`turn.terminal_response_ready` 之后仍需经过结束校验，结合 `turn.done`、`turn.failed` 和执行状态确认结果。
- **模型请求**　核对 `llm.request.start`、`llm.first_chunk`、`llm.request.done` 或 `llm.request.failed`。收到首个数据块与正文首次可见是不同计时点。
- **执行限制与重试**　`turn.failed` 和 `tool.paused` 使用封闭的 `failureReason` 区分预算耗尽与重复失败拦截。`planner.retry_scheduled` 记录尝试次数和退避时间。查询可按 `--failure-reason` 收窄，工具参数和供应商错误原文不进入远端诊断。
- **工具与交互**　`tool.start` 可能仅表示提出调用。结合 `tool.awaiting_confirmation`、`tool.done`、`tool.failed` 和步骤结果判断。提问和恢复可检索 `interaction.awaiting_user`、`interaction.resume_confirmation`、`interaction.resumed`。等待时没有终态日志不等于失败。
- **流式时间线**　[StreamingTraceRecorder](../../lib/services/debug/streaming_trace_recorder.dart) 只将部分阶段写入 `streaming.trace.stage` 和 `streaming.trace.lifecycle`。按 `traceId` 关联请求、等待、首次可见和正式内容接管，不能依靠日志重放每个增量。[时间线分析器](../../lib/services/debug/streaming_trace_log_analyzer.dart)缺少 `uiFirstVisible` 时可用 `finalTakeover` 计算时间窗口。此时首次可见时间未知，不能据此认定画面在最后一秒才出现。
- **交付时点**　调试时间线分别显示文字首次可见、工具成果就绪、已保存图解首次可见和终稿送达。首次出现的文字可能只包含铺垫，是否已能满足阅读任务由回放验收判断。有后续确认或提问时，早先显示的正文不能覆盖最新等待状态。
- **HTML 交付**　`create_visualization` 与 `create_application` 都可沿工具调用排查。前者的内联渲染按 `flowId` 查 `artifact.preview.anomaly` 和 `artifact.preview.session_done`。小应用在用户打开前只有创建状态或入口卡片，没有内联代码渲染过程。

### 缓存用量与前缀

以 `llm.request.done` 的 `purpose` 区分主规划和辅助请求。`totalInputTokens`、`cacheHitInputTokens`、`cacheWriteInputTokens` 与 `cacheUncachedInputTokens` 分别记录总输入、读取、写入和未读取量。未读取量包含该次写入。显式的零可作为零命中证据，缺少读取字段表示供应商未报告缓存用量。原生客户端从本机日志读取近期样本，Web 可在控制台按事件名检索。

打开保存的本地对话的「上下文用量」时，读取本机当前日志中该会话最近最多 100 次完成的规划请求。缓存命中率是其中已报告的缓存读取量之和占对应输入量之和的比例。会话归属缺失的请求不计入该面板。无本地日志时显示数据不可用。

[前缀比较](../../lib/models/llm/planner_cache_prefix_tracker.dart)在同会话、同协议和同模型路由中关联前一次完成的规划。`prefixChange` 比较工具及其调用设置、指令和上下文，可标记变化、首次样本、所比较的内容相同、上下文纯追加或超出比较范围。推理配置和缓存断点不在比较范围内，服务商仍可能按这些配置调整缓存复用。`sharedContextItems` 统计相同的前导协议消息或输入项，与 `previousContextItems` 一起展示。整项匹配计数不包含项内共同文本，不对应供应商分词。内存比较只留限量摘要，不写入日志。

判断反常的零命中时，核对同轮工具回合的共享前缀、供应商缓存条件和真实计数。每次请求末尾的新时间提醒可使整份请求发生变化，同时仍复用此前的历史。短请求、旧缓存过期和更换模型后的首个请求可以没有读量。若需在已开启的个人诊断中定位，按会话和轮次查询 `llm.request.done` 的已允许用量与归属字段。

```bash
python3 scripts/query_diagnostics.py --event llm.request.done --conversation "$GROUP_ID" --turn "$TURN_ID"
```

## Android 复现

只在目标 Debug 安装上执行。脚本通过[产品登记表](../../scripts/android_targets.json) 选择包，使用 `run-as` 读取应用私有日志。每次复现前先清日志，复现后查看或导出。原生日志不足时再补查 `logcat`。

```bash
export ANDROID_PRODUCT=standard  # Labs 使用 labs
bash scripts/android_capture_app_log.sh clear "$ANDROID_SERIAL"
# 在所选产品上复现问题
bash scripts/android_capture_app_log.sh show "$ANDROID_SERIAL"
bash scripts/android_capture_app_log.sh export repro "$ANDROID_SERIAL"
```

分析同一份导出文件可避免多次采集混入其他运行。以下命令分别检查时间线、内联可视化渲染或两者。根据脚本的 `--help` 可指定 `--trace-id` 或 `--flow-id`。

```bash
bash scripts/analyze_streaming_trace.sh file build/artifact-debug/repro.log
bash scripts/analyze_create_artifact_render.sh file build/artifact-debug/repro.log
bash scripts/analyze_create_artifact_incident.sh file build/artifact-debug/repro.log
```

## 验证要求

调整日志格式或阶段名称时同步验证[时间戳](../../test/utils/logger_test.dart)、[聊天 Trace](../../test/services/chat_trace_recorder_test.dart)、[持久化阶段](../../test/services/debug/streaming_trace_recorder_test.dart)与[日志解析](../../test/services/debug/streaming_trace_log_analyzer_test.dart)。新增诊断字段时必须检查敏感信息、日志大小和并发会话归属。
