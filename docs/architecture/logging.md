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

## 检索入口

- **启动**　从 `app_run.start` 区分启动周期。[BootstrapStartupProbe](../../lib/bootstrap/bootstrap_startup_probe.dart) 会缓存早期事件。核对 `bootstrap.start`、`bootstrap.first_frame`、`bootstrap.composer_editable`、`bootstrap.ready` 或 `bootstrap.failed` 时使用 `elapsedMsSinceStart`，避免将落盘时间误作发生时间。
- **主循环**　沿 `turn.start`、`planner.start`、`planner.done` 核对决策。单次决策中的重复或不支持调用可见于 `planner.sanitized`，该事件不代表跨轮去重。`turn.terminal_response_ready` 之后仍需经过结束校验，结合 `turn.done`、`turn.failed` 和执行状态确认结果。
- **模型请求**　核对 `llm.request.start`、`llm.first_chunk`、`llm.request.done` 或 `llm.request.failed`。收到首个数据块与正文首次可见是不同计时点。
- **工具与交互**　`tool.start` 可能仅表示提出调用。结合 `tool.awaiting_confirmation`、`tool.done`、`tool.failed` 和步骤结果判断。提问和恢复可检索 `interaction.awaiting_user`、`interaction.resume_confirmation`、`interaction.resumed`。等待时没有终态日志不等于失败。
- **流式时间线**　[StreamingTraceRecorder](../../lib/services/debug/streaming_trace_recorder.dart) 只将部分阶段写入 `streaming.trace.stage` 和 `streaming.trace.lifecycle`。按 `traceId` 关联请求、等待、首次可见和正式内容接管，不能依靠日志重放每个增量。[时间线分析器](../../lib/services/debug/streaming_trace_log_analyzer.dart)缺少 `uiFirstVisible` 时可用 `finalTakeover` 计算时间窗口。此时首次可见时间未知，不能据此认定画面在最后一秒才出现。
- **HTML 交付**　`create_visualization` 与 `create_application` 都可沿工具调用排查。前者的内联渲染按 `flowId` 查 `artifact.preview.anomaly` 和 `artifact.preview.session_done`。小应用在用户打开前只有创建状态或入口卡片，没有内联代码渲染过程。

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
