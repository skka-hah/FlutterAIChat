# iPhone 15 Pro Max P1 五场景真机 Release 回放记录

本记录为 [性能基建方案](../superpowers/specs/2026-12-31-performance-infrastructure.md) P1 五场景在物理 iPhone 15 Pro Max 上的首次 Release 实跑结果，用于建立真机首轮观察与波动参考。

> **正式 `clean` 基线（2026-12-31 更新）**：已在基于 `HEAD`（`30d15c6dff85864c4d9624e59dca5ea45bf0191e`）的干净临时 worktree（构建前后 `git status --porcelain` 均为空）上完成 iPhone 15 Pro Max Release 复跑，全部 5 个场景均通过 `perf_benchmark.py validate` 且 `baselineEligibility.eligible == true`（`reasons: []`）。正式基线 JSON 已归档至 [docs/perf/baselines/iphone15pm-ios27-release/](../perf/baselines/iphone15pm-ios27-release/)，首版标定阈值见 [scripts/perf_thresholds/iphone15pm-ios27-release-v1/](../../scripts/perf_thresholds/iphone15pm-ios27-release-v1/)。

## 正式 `clean` 基线摘要（`30d15c6`，`buildSource = clean`）

| 场景 | Run 1 | Run 2 | Run 3 | 中位数 | `v1` 阈值（绝对 / 相对） |
| --- | ---: | ---: | ---: | ---: | --- |
| `cold_start` `bootstrapReadyMs` | 17 ms | 16 ms | 16 ms | **16 ms** | +10 ms 且 +25% |
| `long_streaming` `projectionP95Ms` | 0.184 ms | 0.178 ms | 0.203 ms | **0.184 ms** | +0.15 ms 且 +25% |
| `long_streaming` 超 8.33 ms 构建帧 | 28 / 124 | 28 / 124 | 36 / 122 | **28** | +12 帧 且 +25% |
| `long_history_scroll` `scrollDurationMs` | 1083 ms | 1066 ms | 1083 ms | **1083 ms** | +120 ms 且 +10% |
| `long_history_scroll` 超 8.33 ms 构建帧 | 0 / 29 | 0 / 7 | 0 / 29 | **0** | +3 帧 且 +25% |
| `webview_toggle` `cycleMedianMs` | 266.603 ms | 266.744 ms | 266.683 ms | **266.683 ms** | +40 ms 且 +15% |
| `webview_toggle` 关闭后残留 | 0 | 0 | 0 | **0** | 严格 0 |
| `concurrent_switch` `switchMedianMs` | 0.002 ms | 0.004 ms | 0.002 ms | **0.002 ms** | +0.5 ms 且 +50% |
| `concurrent_switch` 跨会话串话 | 0 | 0 | 0 | **0** | 严格 0 |

说明：`long_streaming` 3 轮 UI 构建中位数分别为 `7.142 / 7.112 / 7.558 ms`、UI 构建 P95 为 `11.169 / 11.322 / 11.747 ms`、栅格化 P95 为 `0.949 / 1.000 / 0.972 ms`；`webview_toggle` 主进程 RSS 增量为 `0 / 4288 / 4432 KiB`。下文保留首次 `dirty` 参照记录以便对照跨启动一致性。

> **首次参照记录说明（`ae421a8`，`dirty`）**：首次构建源自共享工作区的 `dirty` 状态，`perf_benchmark.py validate` 已按规则标记为 `eligible: false`（`reasons: ["dirty_build_source"]`），仅作对照参考。

## 采集环境与条件

| 字段 | 值 |
| --- | --- |
| 设备型号 | iPhone 15 Pro Max (`iPhone16,2`)，物理真机 |
| 系统版本 | iOS 27.4 |
| 显示刷新率 | 120 Hz（ProMotion，帧预算 `8.33 ms`） |
| 产品 / 构建模式 | Standard / 签名 Release（临时 `XCODE_XCCONFIG_FILE` 覆盖 `IPHONEOS_DEPLOYMENT_TARGET=15.0`） |
| Flutter / Fixture | Flutter 3.35.7 / `perf-fixture-v1` |
| Git Revision / Source | `ae421a898c69c1a0471dbd1f402e6e6c13b362b7` / `dirty` |
| 采集时间（UTC） | `2026-12-31T15:10:05Z` – `2026-12-31T15:10:36Z` |
| 运行结构 | 每场景预热 1 轮 + 正式独立运行 3 轮（失败 0 轮） |
| 入口与回收 | [perf_benchmark_test.dart](../../integration_test/perf_benchmark_test.dart) 写入应用私有 `perf_benchmark.log`，通过 `perf_benchmark.py extract/validate` 提取校验；测试后已用 `ios_install_release.sh` 恢复 `lib/main.dart` |

## 五场景分轮实测结果

三次独立运行只报告逐次值与中位数，不构造跨轮 P95/P99；帧分布按单轮分别列出。

### 1. `cold_start`（Dart 启动里程碑，单位 ms）

| 指标 | Run 1 | Run 2 | Run 3 | 中位数 |
| --- | ---: | ---: | ---: | ---: |
| `bootstrapFirstFrameMs` | 8 | 8 | 9 | **8** |
| `bootstrapComposerEditableMs` | 16 | 16 | 16 | **16** |
| `bootstrapReadyMs` | 16 | 16 | 16 | **16** |

注：该场景仅测 `AppBootstrapScope` + `BootstrapStartupProbe` Dart 阶段里程碑，不等同于桌面点图标到首帧的完整系统冷启动。

### 2. `long_streaming`（200 轮历史 + 120 步长 Markdown 累积更新，120 Hz / 8.33 ms 预算）

| 轮次 | 投影 P95 (ms) | 投影 Max (ms) | UI 构建中位数 (ms) | UI 构建 P95 (ms) | 栅格化 P95 (ms) | 超 8.33 ms 构建帧 |
| --- | ---: | ---: | ---: | ---: | ---: | ---: |
| Run 1 | 0.199 | 0.240 | 7.074 | 10.659 | 0.941 | 27 / 126 |
| Run 2 | 0.161 | 0.225 | 7.030 | 11.500 | 1.005 | 24 / 122 |
| Run 3 | 0.162 | 0.222 | 7.267 | 11.779 | 0.929 | 28 / 122 |
| **中位数** | **0.162** | **0.225** | **7.074** | **11.500** | **0.941** | **27** |

与历史专项[iPhone 长回答流式回放](2026-12-27-mobile-streaming.md)（构建中位数 7.061 ms、构建 P95 11.351 ms、栅格化 P95 0.968 ms）高度吻合，说明固定 fixture 具备良好可重复性；在 120 Hz（8.33 ms 预算）下，长文档末尾帧构建仍有约 22% 超预算，是后续流式排版优化的明确观察点。

### 3. `long_history_scroll`（120 轮 / 270 消息 / 30 张 HTML 作品卡片，双向滚动，120 Hz）

| 轮次 | 滚动总时长 (ms) | 采集帧数 | 超 8.33 ms 构建帧 | UI 构建中位数 (ms) | 栅格化中位数 (ms) |
| --- | ---: | ---: | ---: | ---: | ---: |
| Run 1 | 1083 | 7 | 0 | 0.750 | 0.769 |
| Run 2 | 1075 | 29 | 0 | 0.255 | 0.423 |
| Run 3 | 1091 | 9 | 0 | 0.858 | 0.709 |
| **中位数** | **1083** | **9** | **0** | **0.750** | **0.709** |

三轮超预算构建帧均为 **0**（Run 2 达到 29 帧，构建 P95 为 2.137 ms、栅格化 P95 为 1.121 ms）。

### 4. `webview_toggle`（每轮 4 次开关，含 2 次中途取消）

| 轮次 | 单次开关中位数 (ms) | 关闭后残留挂载数 | 取消轮次 | 主进程 RSS 增量 (KiB) |
| --- | ---: | ---: | ---: | ---: |
| Run 1 | 266.743 | 0 | 2 | 0 |
| Run 2 | 266.794 | 0 | 2 | 4384 |
| Run 3 | 266.814 | 0 | 2 | 4464 |
| **中位数** | **266.794** | **0** | **2** | **4384** |

三轮关闭后租赁残留均为 **0**；主进程 RSS 仍出现约 +4.3 MiB 增量（且不含独立 WebKit 子进程），留待 P3 内存快照与子进程专题跟进。

### 5. `concurrent_switch`（多会话并行 + 中途切换 + 取消释放）

| 轮次 | 切换中位数 (ms) | 跨会话串话数 | 取消完成数 |
| --- | ---: | ---: | ---: |
| Run 1 | 0.002 | 0 | 1 |
| Run 2 | 0.005 | 0 | 1 |
| Run 3 | 0.002 | 0 | 1 |
| **中位数** | **0.002** | **0** | **1** |

## 正式 `Runner.app` 包体分类快照（P3-B）

恢复正常 `lib/main.dart` 签名 Release 构建后，经 [perf_bundle_size.py](../../scripts/perf_bundle_size.py) 检查 `build/ios/iphoneos/Runner.app`（共 193,733,518 字节 / 约 184.8 MiB）：

| 分类 | 文件数 | 字节数 | 占比 |
| --- | ---: | ---: | ---: |
| `flutterAssets` | 71 | 161,077,808 | 83.1% |
| `frameworks` | 75 | 31,909,533 | 16.5% |
| `binary` | 1 | 599,040 | 0.3% |
| `other` | 16 | 147,137 | 0.1% |

## 限制与后续

- 本次样本为 `dirty` 构建，仅作为 iPhone 15 Pro Max 真机参考；待工作区干净后复跑一次并入库 `clean` 基线，再结合 3–5 组重复运行波动标定 P2 阈值。
- 物理 Android 真机（建议中低端，经明确授权后执行 Profile）仍待接入后补齐 Android 平台基线。
