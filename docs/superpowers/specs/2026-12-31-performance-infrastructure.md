# 性能基建方案

## 目标与取舍

让每次性能优化都有固定输入、可比较的构建和可复核的证据，让新增功能的性能成本可见。先复用 Logger、结构化诊断、Axiom 和现有模拟回放，不引入新的监控 SDK。

三种路线中，采用“现有诊断 + 离线摘要 + 固定真机基准”。只做临时 profiling 无法持续发现退化；直接接入完整 APM 增加依赖和隐私治理成本，也不能自动度量 Flutter 页面、Agent 等待与 WebView 内容可用性。

本方案分阶段交付，不把单次专项报告称为持续性能基线，不把自动化通过称为真机体验通过。实施状态见[执行计划](../plans/2026-12-31-performance-infrastructure.md)。

## 现有基础

- [日志与 Trace](../../architecture/logging.md)已有启动、请求、工具、流式首次可见及作品渲染事件；云端使用封闭字段白名单和明确同意。
- [长回答](../../investigations/2026-12-27-mobile-streaming.md)与[长历史](../../investigations/2026-12-27-mobile-history.md)已有固定样本和历史设备报告，不能代表当前版本。
- `test/providers/streaming_timeline_projection_test.dart`、`test/services/artifact/artifact_timeline_read_test.dart`限制投影与文件读取次数。普通 CI 保留这些确定性断言，不用共享 runner 的毫秒波动替代它们。

## 指标口径

| 指标 | 起止与统计单位 | 禁止推断 |
| --- | --- | --- |
| Dart 启动 | `bootstrap.start` 到 `first_frame`、`composer_editable`、`ready`，每次启动各一个样本 | 不等于点击图标到可用；首帧可能是启动壳 |
| 完整冷启动 | 系统启动入口到输入可用，固定安装、进程及缓存条件 | 热启动和冷启动不得混算 |
| 模型请求 | 单次请求的首块和总耗时，按协议、用途、成功/失败分组 | 首块不等于正文；失败不能从样本中静默消失 |
| 正文可见 | 本轮开始到 `uiFirstVisible`；终稿接管单列 | 铺垫文字不等于任务完成；缺首显事件不能用终稿冒充 |
| Agent | 排队、主动执行、等待用户、模型、工具分别计时；同时记录请求数和用量 | 等待授权不得计为处理慢；并发阶段不可简单相加 |
| 帧表现 | 固定场景的 build/raster 时长与超预算计数，记录刷新率 | 分阶段超时帧数不直接等于系统丢帧率 |
| 历史与作品 | 定位/分页耗时、读取量；打开到可读或可交互 | HTML bridge 就绪不等于可读；应用未打开不得测首显 |
| 资源 | 进程内存、Dart heap、WebView 子进程、挂载数量、CPU、存储和包体 | 单次 RSS 不证明无泄漏；主进程 RSS 不包含所有 WebView 进程 |

持续时间使用单调时钟，UTC 时间仅用于事件关联。现有墙钟计时分批迁移，未迁移前保留限制说明，不改协议或业务超时语义。

## P0：可信的离线诊断摘要

1. 在远端结构化事件中附加宿主构建模式；只接受构建时注入的 40 位小写 Git SHA 与 `clean/dirty/unknown` 源码状态。缺失不猜测，不读取分支名、机器路径或设备 ID，不允许业务日志 data 覆盖构建维度。
2. 查询白名单与采集一起更新。离线摘要只读取查询导出的 JSONL，再次执行白名单过滤，不访问网络、凭据或原始 app.log。
3. 按平台、产品、构建模式、revision、源码状态、协议、用途和终态分组。只有事件自身的明确数值进入统计，不从日志邻接关系猜测跨请求阶段，不将多个不同阶段合为一个耗时。
4. 按 eventId 去重并排除合成数据；缺 eventId、非法类型、负值、缺字段均显式计数或省略，不补零。输出事件样本数、最小值、最大值、P50；至少 20 个样本才输出最近秩 P95，无 P99。
5. 报告明确是“导出窗口内观察值”，不是全量用户分布、成功率或性能通过结论。查询 take 截断、日志丢弃和未同意上传都会影响代表性；未知版本、dirty 或 debug 样本不能作为发布基准。
6. 第一批只提供描述性报告，不自动判定回归。普通构建未注入 revision 时保持缺失；固定设备构建流程在 P1 接入，不能宣称所有安装已具备版本识别。

## P1：固定真机回放

优先固定一台 Android 与一台 iPhone；Android 优先补中低端设备。分别实现冷启动、长回答流式、长历史滚动、WebView 反复开关、并发切换五个场景。复用现有固定历史和 fake planner/tool，真实模型延迟另立实验，避免网络波动污染客户端基准。

每份报告记录 Git SHA、dirty 状态、Flutter 版本、产品、构建模式、设备型号、OS、刷新率、场景与 fixture 版本、采集时间、预热与重复次数、温度/供电条件及失败次数。设备信息仅留受控本地基准报告，不扩展云诊断设备标识。

每场景先预热一次，再至少三次独立运行；每轮分别保留结果和完整 trace，三次启动只能报告逐次值和中位数，不能拿三次运行声称稳定 P95。长运行分轮报告帧分布，不把相关帧当作独立实验。反复开关作品后检查内存回落与残留对象，并覆盖拒绝权限、后台与取消路径。

真实 profiling 遵循项目安装规则：Android 仍默认 Debug；性能专用 Profile/Release 需用户明确授权并登记入口。iOS 默认签名 Release，需 VM 分析时另选明确的调试工作流。不得卸载、清数据或为基准污染真实会话。

## P2：版本比较与退化门禁

只比较同场景/fixture、设备、OS、SDK、构建模式和产品的 clean 构建。客户端固定回放与真实服务商样本分开。缺维度、失败轮、样本不足和不同环境都输出“不可比较”，不作为通过。

先积累重复运行的波动范围，再为各指标分别确定绝对增量与相对增量阈值。普通 PR 跑工作量断言；固定设备定期运行场景，稳定后才将相关场景纳入合并门禁。报告保留原始证据、基线 revision、候选 revision 和阈值版本。禁止自动将退化候选更新为基线。

## P3：资源与诊断自身成本

补充长时间多会话、图片、语音和 WebView 场景，监测内存回落、CPU、耗电、存储、包体趋势。测量日志开关、云诊断开关、高频流式下的 I/O 与队列成本后，再决定采样或批量写入；不得仅凭源码中的 flush 推断卡顿。每项优化需要同机固定输入前后对照。

## 边界与文档

沿用现有同意、撤销、白名单和队列政策；不上传 prompt、响应、模型自定义名称、路径或原始异常。诊断失败不得改变任务状态、授权或恢复行为。Standard 不依赖 Labs；两产品共用安全的诊断格式。

本轮只改变内部诊断与开发工具，无新增产品操作，产品 README 无需改写。方案与进度挂入文档导航、CI 指南及待办；长期采集规则写入日志架构。新门禁成为项目约束时同步 AGENTS.md。

## 参考与适用范围

- [Flutter profiling](https://docs.flutter.dev/perf/ui-performance)：真机、Profile、低性能目标设备；不以 Debug 推断发布表现。
- [Flutter integration performance](https://docs.flutter.dev/cookbook/testing/integration/profiling)：`traceAction` 与 `TimelineSummary`；固定场景保存完整证据。
- [DevTools Memory](https://docs.flutter.dev/tools/devtools/memory)：快照、保留链、反复操作后的对象释放。
- [Android Macrobenchmark](https://developer.android.com/topic/performance/benchmarking/macrobenchmark-overview)：完整启动和系统 trace，补充 Flutter 内部埋点。
- [Firebase Performance Flutter](https://firebase.google.com/docs/perf-mon/flutter/get-started)：可借鉴自定义 trace；无法自动监测每个 Flutter 页面的渲染性能，因此本阶段不新增 SDK。
