# 性能基建分阶段实施计划

> 执行方式：按 superpowers:executing-plans 在当前工作区逐项实现、验证和本地提交。用户已授权逐步落地，不另建分支或工作树，不推送。执行时先核对共享工作区其他任务的修改。

**目标：** 将已有诊断与专项性能实验逐步变成可比较、可回归的性能基建。

**架构：** 复用结构化诊断和查询白名单；先生成离线摘要，再接入真机场景与比较门禁。设计口径见[方案](../specs/2026-12-31-performance-infrastructure.md)。

**技术栈：** Flutter 3.35.7、Dart、Python 标准库、现有 Axiom 查询工具；不增加生产依赖。

## 全局约束

- 不发送聊天、不读取私人诊断、不启用云上传；合成输入验证默认离线运行。
- 按任务归属暂存，保留其他未提交内容；不触碰正在修改的模型 runtime。
- P0 的描述性统计不能称为真机基准或退化门禁；缺值不补零。
- 每个独立单元通过相关测试、`git diff --cached --check` 和私有路径检查后本地提交。

## P0-A：构建维度与采集白名单

文件：`lib/utils/diagnostics/diagnostic_event.dart`、`test/utils/diagnostic_upload_test.dart`、`scripts/query_diagnostics.py`、`scripts/ci/test_query_diagnostics.py`、`docs/architecture/logging.md`。

输入：Flutter 的 debug/profile/release 常量；可选构建参数 `APP_BUILD_REVISION`（40 位小写 SHA）、`APP_BUILD_SOURCE`（clean/dirty/unknown）。输出：`buildMode`、可选 `buildRevision`、`buildSource`。

- [x] 先增加反例：业务 data 中伪造构建信息不能覆盖宿主；非法 revision/源码状态不能透传；查询保留合法值并拒绝自由文本。
- [x] 跑诊断 Flutter 测试与 Python 查询测试，确认新增断言失败。
- [x] 实现封闭构建维度及查询过滤，保留既有 consent 和缓存行为。
- [x] 重跑测试，更新当前架构，按单元提交。

## P0-B：离线性能摘要

文件：新增 `scripts/summarize_performance.py`、`scripts/ci/test_summarize_performance.py`；更新 `docs/ci/README.md`、`docs/README.md`、`docs/feature_todo.md`。

接口：`summarize(rows)` 消费查询导出的结构化事件字典序列，返回 JSON 可序列化摘要；CLI 接收一个 JSONL 文件，向 stdout 输出 JSON。不传凭据、不联网，输出不保留事件或会话 ID、原始文本和路径。

- [x] 先测试：混合平台/构建/协议分组，重复与合成事件，P50/P95 最近秩，缺失/负值/布尔值，首显缺失不以终稿补齐，失败请求独立分组。
- [x] 测试 CLI 对坏 JSON、非对象、超限输入输出固定错误，stderr 不打印输入内容或路径。
- [x] 实现有界 JSONL 读取、白名单投影、固定指标表、去重与摘要。
- [x] 用合成 JSONL 实际运行 CLI，检查样本数量与不含自由文本；运行 Python CI 套件和 Flutter 文档测试。
- [x] 更新命令、范围限制与阶段状态，本地提交。

## P1：真机基准（依赖 P0）

- [x] 固化回放 fixture 与 manifest（`test/support/perf_benchmark_fixture.dart`、`scripts/perf_scenarios.json`），将构建 revision/dirty 标记接入专用构建入口（`scripts/perf_benchmark.py`）。
- [x] 逐个增加启动、流式、历史、WebView 开关、并发切换场景（`test/perf/perf_benchmark_scenarios_test.dart`、`integration_test/perf_benchmark_test.dart`，并在 `scripts/android_targets.json` 登记）；已通过本地功能与工作量断言。
- [ ] 选择符合安装规则的设备与构建模式；Android Profile/Release 运行前取得明确授权（当前主机未连接物理 Android/iPhone 设备）。
- [x] 已将启动探针（`BootstrapStartupProbe`）与流式追踪（`StreamingTraceRecorder`）阶段计时迁移到单调时钟，不改变业务超时；真机每场景分轮报告与原始轨迹采集待连接目标真机后执行（`ConfigurableHttpLLM` 正在由其他任务修改，本轮未触碰）。
- [x] 已完成物理 iPhone 15 Pro Max（iOS 27.4，120 Hz，签名 Release）五场景真机实跑与 `Runner.app` 包体分类采集，见 [iPhone 15 Pro Max P1 实测记录](../../investigations/2026-12-31-iphone15pm-p1-benchmark.md)（本次因共享工作区含并行未提交改动，标记为 `dirty` 真机参考而非正式 `clean` 门禁基线）；物理 Android 真机（Profile 需明确授权）待接入后补齐。

## P2：比较与门禁（依赖 P1 重复采样）

- [x] 先实现环境/样本有效性校验与比较器（`scripts/compare_performance.py`、`scripts/ci/test_compare_performance.py`），反例覆盖缺维度、dirty、debug、失败轮和不同 fixture/设备/OS/SDK/刷新率。
- [x] 已基于干净临时 worktree（`30d15c6`，`buildSource=clean`）在 iPhone 15 Pro Max（iOS 27.4，120 Hz，Release）沉淀首版正式 `clean` 五场景基线（`docs/perf/baselines/iphone15pm-ios27-release/`），并结合两批 6 轮实测波动制定首版阈值 `scripts/perf_thresholds/iphone15pm-ios27-release-v1/`；现处于“只报退化、人工确认更新基线”阶段，待持续运行稳定后评估接入固定设备门禁。
- [x] 基线/候选 revision 与阈值版本已随报告与阈值文件留存，CI 单测强制校验已提交基线与阈值一致性，禁止自动覆写基线。
- [ ] 待持续多版本稳定后同步 `AGENTS.md` 的正式门禁约束。

## P3：资源治理（在 P1 稳定后逐项执行）

- [x] 已实现包体趋势采集与对比工具（`scripts/perf_bundle_size.py`、`scripts/ci/test_perf_bundle_size.py`），支持 Android APK/AAB、Web 与 iOS `.app` 分类统计；长时内存、WebView 子进程、CPU、耗电与存储增长待物理真机实测。
- [x] 已在同机固定 500 行高频流式日志样本下实测 `NativeLogFileSink` 与 `DiagnosticEvent.capture` 成本（`test/perf/logging_overhead_benchmark_test.dart`）：改造前 500 次逐行 `flush` 的 3 轮中位 drain 耗时 123.14ms，改为无延迟突发合并写批（保留 `flush: true` 与轮转语义）后降至 7.57ms（约 16x 提速、写批降至 ≤5 次）；真机云诊断上传对照待物理机补测。

## 验证命令与当前状态

```bash
fvm flutter test --no-pub test/utils/diagnostic_upload_test.dart test/bootstrap/bootstrap_startup_probe_test.dart test/services/debug/streaming_trace_recorder_test.dart test/perf/perf_benchmark_scenarios_test.dart test/scripts/documentation_test.dart
python3 -B -m unittest discover -s scripts/ci -p 'test_*.py'
fvm dart analyze lib/utils/diagnostics/diagnostic_event.dart lib/bootstrap/bootstrap_startup_probe.dart lib/services/debug/streaming_trace_recorder.dart test/support/perf_benchmark_fixture.dart test/perf/perf_benchmark_scenarios_test.dart integration_test/perf_benchmark_test.dart
fvm dart run tool/check_product_imports.dart
git diff --cached --check
python3 scripts/lint_private_paths.py
```

P0（P0-A、P0-B）、P1 离线基础设施（单调时钟迁移、五场景固定 fixture/manifest/构建参数注入/分段提取/集成测试入口与离线断言）及 P2-A（环境可比性校验与比较器）均已实现并完成本地提交。已在 Android 16 模拟器（`sdk_gphone64_arm64`、Debug 模式）完成五场景端到端链路演练：5 项场景全部通过（WebView 开关关闭后残留为 0、并发切换零串话），`perf_benchmark.py extract/validate` 成功重组全部报告，`compare_performance.py` 按规则对 `debug`/`dirty` 模拟器报告返回 `incomparable`（退出码 2）。该演练仅验证采集/校验/比较链路与释放不变量，不计作真机性能基线。P1 物理真机多轮实测、P2 阈值标定与门禁、P3 资源与日志成本对照待接入固定物理设备并取得授权后推进。没有查询或上传真实诊断。
