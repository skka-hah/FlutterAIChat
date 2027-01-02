# 测试架构与工程规范

本文档定义 Flutter AI Chat 的测试分层、准入标准、共享测试替身、标签体系、CI 分层门禁与测试健康度治理规则。配套执行入口与交付细节见[历史故障与回归检查](../ci/README.md)与[仓库协作规则](../../AGENTS.md)，全仓文档入口见[项目文档导航](../README.md)。

默认离线测试必须完全独立于真实服务商密钥与外网访问。运行 Flutter / Dart 命令时使用 `.fvmrc` 指定的 SDK（本机默认版本不同时统一使用 `fvm flutter` / `fvm dart`）。

## 六层测试模型

Flutter AI Chat 同时承载本地 Agent 循环、多协议 LLM 运行时、双产品隔离（Standard / Labs）、复杂流式与交互视图以及三端宿主能力。测试按反馈速度与真实度划分为六层：

| 层级 | 名称 | 核心验证目标 | 典型位置与入口 | 默认运行频率 |
| --- | --- | --- | --- | --- |
| L0 | 静态与架构门禁 | 私有路径、锁文件、类型与 lint、Standard/Labs 导入边界、模型执行入口边界、文档链接、Harness 健康预算与 CI 脚本单测 | [lint_private_paths.py](../../scripts/lint_private_paths.py) · [check_product_imports.dart](../../tool/check_product_imports.dart) · [model_execution_boundary_test.dart](../../test/scripts/model_execution_boundary_test.dart) · [documentation_test.dart](../../test/scripts/documentation_test.dart) · [harness_health_test.dart](../../test/scripts/harness_health_test.dart) | 每次提交 / PR 必跑 |
| L1 | 领域单测与协议契约 | Agent 循环、上下文窗口、工具策略、存储/仓库不变量，以及三种 API style（`chat-completions` / `anthropic` / `responses`）的离线请求与流式解析契约 | `test/services/` · `test/models/` · `test/repositories/` · [configurable_http_llm_test.dart](../../test/models/llm/configurable_http_llm_test.dart) | 每次提交 / PR 必跑 |
| L2 | 功能级 Widget 与模拟集成 | Riverpod 装配、流式投影到 UI 时间线、工具确认/追问交互、会话切换与页面关键路径 | `test/widgets/` · `test/pages/` · `test/controllers/` · `test/providers/` | 每次提交 / PR 必跑 |
| L3 | 视觉回归（Golden） | 高复用 UI 组件的亮/暗主题、关键状态与排版像素基线 | `test/golden/` · [golden_test_harness.dart](../../test/golden/golden_test_harness.dart) | PR 按需 / Nightly macOS 必跑 |
| L4 | 真实宿主集成与 E2E 冒烟 | Android / iOS 模拟器原生通道、WebView、小应用运行与视觉能力、产品隔离构建与原生单测（Gradle / `RunnerTests`） | `integration_test/` · `android/` · `ios/` | PR 跑构建与原生单测 / Main 与 Nightly 跑模拟器 E2E |
| L5 | 真实模型契约、AI 评估与性能基线 | 真实上游首轮规划与工具往返、自然请求与反例质量评估、固定五场景离线工作量与真机性能基准 | [run_live_llm_contract_tests.sh](../../scripts/run_live_llm_contract_tests.sh) · [perf_benchmark_scenarios_test.dart](../../test/perf/perf_benchmark_scenarios_test.dart) · [perf_benchmark_test.dart](../../integration_test/perf_benchmark_test.dart) | 协议变更前本地手跑 / 受控 Nightly 或专项验收 |

> 离线 L1/L2 测试只能证明“应用如何组装请求并处理模型决策”，不能替代真实模型质量评估。涉及提示词、工具选择倾向与回答质量时，按[聊天行为改进](../../.agents/skills/improve-ai-chat/SKILL.md)与[回答丰富度与体验 Eval 治理规范](answer-quality-eval-policy.md)进行自然请求与反例评估；涉及界面设计或视觉改动时，结合[界面设计规范](../../.agents/skills/flutter-ui-design/SKILL.md)核查。

## 测试准入与反模式

核心原则：**测试可观察行为，而不是实现细节（test observable behavior, not implementation details）**。重命名私有辅助函数、调整内部数据结构或重组布局容器时，只要对外契约不变，测试应当继续通过；一旦用户可见结果、协议载荷、状态不变量或权限边界退化，测试必须立刻失败。

### 必须测试的内容

- **协议与持久化契约**：请求载荷字段、流式增量合并、工具调用 ID 配对、数据库读写与跨版本状态恢复。
- **权限、审批与产品边界**：Standard 与 Labs 隔离、文件删除与写入审批、外部会话归属校验、连接切换后旧回调失效。
- **异步生命周期与并发边界**：取消（cancel）、并发切换会话、挂起交互恢复、重启恢复草稿且不重放外部动作。
- **用户可观察的交互结果**：提交消息、展示工具状态、复制/展开结果、错误提示与降级路径。
- **历史故障回归**：凡修复可独立复现的缺陷，补充能稳定复现原缺陷的断言，并按[更新清单](../ci/README.md#更新清单)维护映射。

### 明确不鼓励与禁止的反模式

| 反模式 | 问题所在 | 正确替代方式 |
| --- | --- | --- |
| 字面颜色 / Hex 镜像测试 | 把主题常量再抄写一遍做 `expect(color, const Color(0xFF...))`，既不测视觉效果又拖慢样式微调 | 用 L3 Golden 保护视觉呈现，或只断言高语义约束（如亮/暗主题区分、禁用态不可点击） |
| 纯静态类型 / 字段存在性测试 | 在运行时重复验证 Dart 编译器和 `dart analyze` 已静态保证的类型与必填参数 | 交给 L0 `dart analyze`；单测聚焦运行时分支、校验规则与边界值 |
| 一次性下线文档的关键词字面检查 | 断言文档或提示语包含某段固定措辞，文档整理即误报且无法保证行为正确 | 路径与章节完整性交给 [documentation_test.dart](../../test/scripts/documentation_test.dart)；行为约束写成可执行契约测试 |
| 深层私有 Widget 树耦合 | 依赖私有子树类型、脆弱嵌套层级、固定索引（`.at(3)`）或内部 State 私有字段 | 通过文本、语义标签（`Semantics`）、稳定 `Key` 与用户可触发动作断言 |
| 滥用 `Future.delayed` 等待异步 | 在高负载 CI 上引入随机超时与脆弱时序，且拉长套件总耗时 | 使用 `Completer`、`StreamController`、显式同步信号、`tester.pump()` / `pumpAndSettle()` 或 `fake_async` |

## 共享测试替身规范

[test/testing/testing.dart](../../test/testing/testing.dart) 是全仓核心测试替身的单一事实来源（Single Source of Truth），统一提供以下基础依赖的可配置替身：

- `BaseLLM`（规划、流式输出、工具调用与错误注入）
- `ChatStorage` / `WebChatStorage`（内存态会话与消息持久化）
- `http.BaseClient`（请求录制、响应桩与流式分片）
- 核心 Repository 与 Coordinator（如 `ChatEventRepository`、`ChatTurnRepository`、`ChatSendCoordinator`、`ChatSessionCoordinator`、`ChatSummaryController`）

**强制规则**：

1. **禁止复制粘贴新的私有替身类**：不得在各个 `*_test.dart` 内继续复制 `_FakeBaseLlm`、`_FakeChatStorage`、`_FakeHttpClient` 等重复子类。
2. **优先复用与扩展共享替身**：现有替身缺少所需钩子（如自定义流式分片或异常注入）时，优先以向后兼容的方式增强 `test/testing/` 中的共享实现。
3. **局部薄封装的例外边界**：仅当某测试需要高度特化的断言桩且不具跨文件复用价值时，允许基于 `test/testing/` 中的共享基类做最小子类化，并在类注释中写明原因。
4. 共享替身数量与遗留重复子类的收敛趋势由 [test_health_report.py](../../scripts/ci/test_health_report.py) 持续跟踪。

## 文件体量与结构规范

- **体量目标**：单个 `*_test.dart` 文件目标保持在 **600 行以内**；超过 **800 行** 即被健康报告标记为超长测试文件。
- **拆分策略**：新增用例不得继续向已超 800 行的巨型测试文件堆砌；超长文件按**领域能力（domain capability）**拆分为同主题子目录下的多个独立文件（每个文件只聚焦一类契约或状态机，共享辅助代码放回 `test/testing/` 或同目录轻量 fixture）。
- **命名规范（Given-When-Then）**：测试描述应清晰表达「前置条件 + 触发行为 + 可观察结果」，例如：
  - 推荐：`test('cancelling an active turn preserves completed tool results and marks undispatched calls settled', ...)`
  - 避免：`test('test cancel 2', ...)` 或直接镜像私有方法名。
- **结构清晰**：每个文件用顶层 `group` 对应被测能力边界，避免超过 3 层嵌套；`setUp` 只准备共用的最小依赖，特殊场景状态写在各自用例内，保证单条用例独立可读、可单独重跑。

## 测试标签体系

全部标准测试标签统一在 [dart_test.yaml](../../dart_test.yaml) 中注册，避免临时散落未登记标签：

| 标签 | 含义与适用范围 | 备注 |
| --- | --- | --- |
| `unit` | L1 纯领域逻辑、状态机、模型与仓库单测，无真实 I/O 与 Widget 树 | 毫秒级反馈 |
| `contract` | L1 协议适配、序列化、API style 离线契约与跨模块边界契约测试 | 修改协议或适配器时必跑 |
| `widget` | L2 Flutter Widget 与模拟功能集成测试 | 依赖 `testWidgets` 与 Riverpod override |
| `golden` | L3 像素级视觉回归测试，使用固定字体与视口 | 统一在 macOS 基线下生成与比对 |
| `perf` | L5 离线性能工作量与回归预算断言（如五场景离线测试） | 验证关键路径分配/步骤数边界 |
| `live-headless-agent` | L5 真实上游服务商请求与无头 Agent 实测 | 配置 `timeout: 5x`，默认离线套件显式排除 |

常用本地执行命令：

```bash
# 运行全部离线回归（与 CI 口径一致，排除真实上游请求）
unset RUN_LIVE_SKILL_TEST
fvm flutter test --no-pub --exclude-tags live-headless-agent

# 按标签运行单测、契约、Widget、Golden 或离线性能断言
fvm flutter test --no-pub --tags unit
fvm flutter test --no-pub --tags contract
fvm flutter test --no-pub --tags widget
fvm flutter test --no-pub --tags golden
fvm flutter test --no-pub --tags perf

# 仅在 macOS 上更新 Golden 基线（附变更截图/说明后再提交）
fvm flutter test --no-pub --tags golden --update-goldens

# 显式运行真实上游协议契约（需先配置服务商 ID，可能产生费用）
bash scripts/run_live_llm_contract_tests.sh minimax-openai minimax-anthropic
```

真实上游环境变量与单场景入口详见[真实请求的测试入口](../ci/README.md#真实请求的测试入口)与[协议适配与验证范围](../architecture/provider-adapter-runtime-and-live-matrix.md)。

## CI 分层执行策略

CI 按变更风险与反馈延迟分为三层，避免把慢速模拟器与重型验收塞进每次 PR，同时确保主线与发布不留盲区：

### 1. Fast PR Gate（快速拉取请求门禁）

由 [regression.yml](../../.github/workflows/regression.yml) 在 `pull_request`、`push` 与 `merge_group` 触发，并行执行：

- **L0 + L1/L2 (`verify-dart`)**：私有路径检查、CI 脚本单测、锁文件校验、`dart analyze`、Standard 导入边界检查、完整离线 `flutter test --exclude-tags live-headless-agent`（产出 `build/ci/tests.json`）及测试健康摘要。
- **Android 构建、审计与原生单测 (`verify-android`)**：Standard / Labs Debug 与 Release 构建、产物策略审计、错误入口与损坏载荷拒绝校验、`testStandardDebugUnitTest` / `testLabsDebugUnitTest`。
- **Web 隔离发布检查 (`verify-web`)**：`scripts/build_web_release.sh` 校验公开资产与纯净产物。
- **历史回归覆盖审计 (`verify-history`)**：[check_history.py](../../scripts/ci/check_history.py) 校验全部已登记历史故障断言实际运行通过。

本地完整复核命令见[本地复核](../ci/README.md#本地复核)。

### 2. Main / Merge-Queue / Nightly Deep Checks（深度定时与按需检查）

由 [nightly-deep-checks.yml](../../.github/workflows/nightly-deep-checks.yml) 定时或在主线深度验证 / 手动 `workflow_dispatch` 时运行，覆盖 PR 门禁之外的重型真实环境检查：

- **Android 模拟器 E2E 冒烟**：在 Android Emulator 上运行核心 `integration_test/` 套件。
- **iOS 构建、`RunnerTests` 与模拟器集成**：在 macOS 运行器上验证未签名 iOS Standard Release 隔离构建、Xcode `RunnerTests` 与模拟器核心集成用例。
- **macOS Golden 视觉回归**：在固定 Flutter 版本与打包字体环境下运行 `--tags golden`，拦截无意识的像素级退化。
- **可选真实 LLM 协议契约**：仅在显式配置受控密钥与输入参数时触发，避免无人值守定时任务产生不可控费用或把上游抖动误判为代码回归。

### 3. Release Gate（版本发布门禁）

推送与 `pubspec.yaml` 版本一致的 `vX.Y.Z` 标签后，[regression.yml](../../.github/workflows/regression.yml) 在全部验证通过的基础上执行未签名候选包构建、受保护 `android-release` 环境正式签名、Web 产物摘要核验、`SHA256SUMS.txt` 与 `build-manifest.json` 打包并创建 Draft Release，供人工最终复核。详见[Android 交付](../ci/README.md#android-交付)。

## Golden 视觉回归规范

Golden 测试用于守护高价值视觉呈现，必须遵守以下纪律以消除跨机误报：

1. **统一使用测试脚手架**：所有 Golden 用例统一通过 [golden_test_harness.dart](../../test/golden/golden_test_harness.dart) 启动，确保加载仓库随包字体、固定 `devicePixelRatio`、固定逻辑视口尺寸与明确亮/暗主题，禁止依赖宿主机系统字体或默认环境语言。
2. **macOS 基线纪律**：仓库内的 Golden PNG 基线统一在 **macOS + `.fvmrc` 指定 Flutter 版本** 下生成与审查，并在 CI 的 macOS 任务中比对。不要在 Linux / Windows 上直接提交 `--update-goldens` 产物，以免字体光栅化差异污染基线。
3. **打上 `golden` 标签**：每个 Golden 文件或用例组必须标记 `@Tags(['golden'])`（或 `tags: ['golden']`），便于分层运行与单独更新。
4. **何时新增 Golden**：
   - 适合：高复用核心消息卡片、Markdown/代码/公式稳定排版、工具调用与审批卡片、输入栏关键状态、亮/暗主题对比、窄屏/宽屏关键断点布局。
   - 跳过：纯业务状态逻辑（归 L1/L2）、持续补间动画中间帧、依赖真实网络图片或原生 WebView 渲染的页面（原生渲染交由 L4 模拟器/真机测试，性能关注见[离线性能诊断摘要](../ci/README.md#离线性能诊断摘要)）。

## PR 测试评审清单与健康度治理

### 轻量 4 问 PR 评审清单

人工 Reviewer 与 AI 编码助手在提交或评审 PR 时，只需快速核对以下四问：

1. **行为导向**：新增/修改的测试是否断言用户或调用方可观察的行为与边界条件，而非颜色字面量、私有 Widget 结构或纯静态类型？
2. **替身与稳定性**：是否复用了 [testing.dart](../../test/testing/testing.dart) 中的共享替身，没有新增私有 `_Fake*` 复制品，也没有用 `Future.delayed` 凑异步时序？
3. **体量与标签**：测试文件是否保持在目标体量内（`<= 600` 行，不向 `> 800` 行巨型文件继续追加），且按需标记了 [dart_test.yaml](../../dart_test.yaml) 中的标准标签？
4. **关联验证完整**：若改动触及历史故障、协议适配器、产品导入边界或跨端宿主能力，是否已同步更新[历史回归清单](../ci/README.md#更新清单)并跑过对应层级的验收？

### 测试健康度治理与棘轮门禁（Ratchet Guardrail）

[test_health_report.py](../../scripts/ci/test_health_report.py) 是零第三方依赖的 Python 3 工具，兼具**可观测报表**与**自动阻断新债的棘轮门禁**：

- **静态指标**：测试文件数与总行数、超长文件排行（默认阈值 `> 800` 行，Top 15）、`test/testing/` 之外的关键基类（`BaseLLM`、`ChatStorage`、`WebChatStorage`、`http.BaseClient` 及核心 Coordinator / Repository）重复替身子类计数、未豁免 `Future.delayed` 热点、以及 `test/golden/` 标签完整性。
- **棘轮基线门禁（L0 硬阻断）**：受版本控制的 [test_health_baseline.json](../../scripts/ci/test_health_baseline.json) 锁定当前存量债上限，并在 [regression.yml](../../.github/workflows/regression.yml) 的 `verify-dart` 首个检查步骤中自动拦截 4 类退化：
  1. 新增 `> 800` 行的测试文件，或既有超长文件继续超出基线行数；
  2. 在 `test/testing/` 之外新增手写的核心测试替身子类；
  3. 新增未带理由豁免的 `Future.delayed` / `Future<T>.delayed`（若确需测真实计时器，可在同行或前一行添加 `// allow-real-delay: <具体原因>` 显式豁免）；
  4. `test/golden/` 下的 `*_test.dart` 漏加 `@Tags(['golden'])`。
- **运行时指标**（传入 `--file-reporter json:...` 产物时）：总耗时、通过/跳过/失败统计、最慢套件 Top N 与最慢单测 Top N。
- **路径安全**：所有输出路径均自动规范化为仓库相对 POSIX 路径，不泄露宿主机绝对路径。

```bash
# 本地与 CI 必跑的棘轮门禁检查（< 1 秒）
python3 -B scripts/ci/test_health_report.py \
  --check-baseline scripts/ci/test_health_baseline.json

# 清理存量债后，收紧棘轮基线（只允许往下压，禁止随手放宽）
python3 -B scripts/ci/test_health_report.py \
  --update-baseline scripts/ci/test_health_baseline.json

# 结合完整离线测试 JSON 报告生成终端摘要、GitHub Step Summary 与 JSON 数据
python3 -B scripts/ci/test_health_report.py build/ci/tests.json \
  --test-dir test \
  --max-lines 800 \
  --top-slow 10 \
  --markdown-out "$GITHUB_STEP_SUMMARY" \
  --json-out build/ci/test-health.json
```
