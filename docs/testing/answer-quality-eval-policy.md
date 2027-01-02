# 回答丰富度与体验 Eval 治理规范

本文档定义 Flutter AI Chat 在单主力模型下开展「回答呈现丰富度与体验」评估（Answer Quality & Richness Eval）的执行载体、评分体系、人类校准机制以及变更边界。相关工程测试标准见[测试架构与工程规范](README.md)，原生组件边界见[Answer UI 渲染框架边界](../architecture/answer-ui-framework.md)，聊天行为改进原则见[通用聊天能力改进指南](../../.agents/skills/improve-ai-chat/SKILL.md)。

## 1. 执行载体：路线 A 主力闭环 + 路线 B 里程碑抽检

- **主力日常闭环（路线 A，Headless 全链路 + 真截图）**：
  1. 通过无头 `TurnHarness`（[answer_quality_eval_collector_test.dart](../../test/integration/chat_send_live/answer_quality_eval_collector_test.dart)）以 Android 手机形态上下文运行真实模型与真实工具链，落盘完整轨迹、系统提示词字节数、Token 与耗时；
  2. 通过离屏 Flutter 渲染器加载内置字体在 `390px` 手机视口把 `FinalResponseBlock`（Markdown + 原生 `ui` 组件）渲染为真实 PNG，并对交互控件执行点击/拖动采集**交互前后两帧**；
  3. 对 `create_visualization` 产物，通过 Playwright + Headless Chromium 在 `390×844 @3x` 视口加载同一套 `--app-artifact-*` 宿主样式拍取**初始 + 交互后**真截图，同时校验 0 JS/Console 报错、非白屏、0 横向溢出；
  4. 由 [answer_quality_eval.py](../../scripts/answer_quality_eval.py) 执行 L1 确定性门禁、L2/L3 多模态 Rubric 打分、根因聚类、Baseline vs Candidate 对比与本地交互审阅页生成。
- **里程碑抽检（路线 B，Android 模拟器）**：仅在改动 WebView 容器、流式预览接管、手势滚动或重大版本合入前，抽检 2～3 个代表题核实端上流式体验与系统原生桥接。

## 2. 题库与双集隔离

题库定义在 [cases.json](../../test/testing/answer_quality_eval/cases.json)，按 7 类用户意图原型组织，拆分为两个物理隔离的子集：

- **Dev 观察集（12 题）**：日常定位扣分根因、人工校准 Judge 标尺与小步验证的主集，含 2 道克制反例。
- **Holdout 隐藏回归集（6 题）**：覆盖各核心原型的新领域泛化题与显式纯文反例。日常不得针对 Holdout 调优；候选改动合入前必须跑一次 Holdout，**若 Dev 提分但 Holdout 退化则直接判为过拟合并撤回**。

每道题只声明必须达成的结果与允许自由发挥的空间，不强制指定单一组件名。

## 3. 白盒评分体系与人工偏好校准

评分规则单一事实源为 [rubric.json](../../test/testing/answer_quality_eval/rubric.json)：

1. **L1 确定性硬门禁（0 模型裁判成本）**：校验 `ui` 块零解析/运行告警、零降级节点、交互控件驱动 `$state` 真实变化、引用媒体/地理 ID 均来自本轮回执、无未恢复 `toolError` 噪点、Artifact 零 JS 报错且 390px 零横向溢出、克制反例零 `ui` 块且零多余工具调用。
2. **L2/L3 多模态 Rubric 打分**：裁判同时审阅题面、工具轨迹、完整回答正文及真实渲染截图（初始 + 交互后），对 5 个正交维度各打 `0 / 1 / 2` 分（满分折算 100 分），每项必须附一句话证据并标注单一负责层（`prompt` / `tool_contract` / `ui_catalog` / `renderer` / `visualization_guideline` / `model_limit` / `none`）：
   - `C1` 内容解决度与事实准确（30%）
   - `C2` 呈现形式适配与克制（20%）
   - `C3` 视觉排版与图解语义正确（20%）
   - `C4` 交互实用闭环（15%）
   - `C5` 表达精炼与无噪点（15%）
3. **硬封顶规则**：出现事实硬伤（`C1 == 0`）、视觉/物理语义错误（`C3 == 0`）或反例滥用 UI/工具时，整题直接判 `FAIL` 且总分封顶 ≤ 50，防止“排版精致掩盖答错”。
4. **人工偏好校准**：每次运行生成单文件本地审阅页 `review.html`，支持人工逐题标注 `agree` / `too_high` / `too_low` 与一句话批注并导出 `calibration.json`。通过 `answer_quality_eval.py calibrate` 汇总一致率与分歧样本，先校准 Rubric 再驱动产品优化。

## 4. 优化边界与变更规范（Zone A / B / C）

任何 Eval 驱动的优化都必须严格遵守以下分层边界，不得以“提升分数”为由随意突破项目结构与约束：

| 分区 | 允许范围 | 审批与护栏 |
| --- | --- | --- |
| **Zone A：常规优化区** | 提示词与创作协议（中英文同步）、工具 `descriptionForModel`/`argumentSchema` 与无损参数规范化、`packages/answer_ui/` 内部排版与解析容错、Markdown 样式与无障碍标签 | 单轮只改一个负责层；Prompt 字节增幅 ≤ +5%（优先精简与消冲突）；必须通过全部仓库离线门禁与 Eval 对比门禁 |
| **Zone B：结构变更区** | 新增/删改 Answer UI 组件或 DSL 语法、新增工具或改权限/确认策略、修改 `TurnHarness` / `AgentRunManager` / `SessionContext`、修改 6 个 Host Port 或持久化 Schema | Eval 仅允许提单归因，严禁在常规提分轮次顺手修改；须独立提案并经人工明确批准后排期 |
| **Zone C：架构与安全红线** | 禁止写题材/关键词/控件数/特定 DOM ID 特例；禁止破坏 `packages/answer_ui` 零 `ai_chat` 依赖或绕过 `TurnHarness`；禁止放宽媒体/地理回执校验或显式动作确认；禁止按文本相似度/长度机械删改正文；禁止在产品对比轮次顺手修改 Rubric 或删难测题 | 自动化护栏与代码评审一票否决 |

### 自动化护栏与人审边界

- **版本冻结**：报告自动记录 `datasetHash` 与 `rubricHash`。对比 Baseline vs Candidate 时，若任一哈希不一致或 `promptCharsDeltaPct` 超过预算上限，对比命令直接判 `FAIL`。
- **自动评测、人审改码**：采集、渲染、打分、聚类根因与出对比报告全自动运行；每次代码修改前须输出《候选优化单》（通用问题、分区与负责层、最小改动、风险反例、回退条件），经人确认后再改码并过全套离线门禁（`dart analyze`、`tool/check_product_imports.dart`、`flutter test --exclude-tags live-headless-agent`、`scripts/ci/test_health_report.py`、`scripts/lint_private_paths.py`）。

## 5. 常用运行命令

```bash
# 1) 采集 Dev 观察集（使用 Responses 协议主力模型）
HEADLESS_LIVE_PROVIDER_RESPONSES="$RESPONSES_PROVIDER_ID" \
ANSWER_QUALITY_EVAL_SPLIT=dev \
ANSWER_QUALITY_EVAL_OUT=build/answer_quality_eval/v0_dev \
fvm flutter test --no-pub --tags live-headless-agent \
  test/integration/chat_send_live/answer_quality_eval_collector_test.dart

# 2) 离屏 390px 渲染全部 Flutter 原生截图（初始 + 交互后）
ANSWER_QUALITY_EVAL_RENDER_DIR=build/answer_quality_eval/v0_dev \
fvm flutter test --no-pub test/widgets/answer_quality_eval_renderer_test.dart

# 3) 渲染 Artifact 截图 + L1 硬检查 + 多模态 Rubric 打分 + 生成本地审阅页
/Applications/Xcode.app/Contents/Developer/usr/bin/python3 \
  scripts/answer_quality_eval.py score \
  --run-dir build/answer_quality_eval/v0_dev \
  --defaults "$LIVE_LLM_LOCAL_DEFAULTS_PATH"

# 3) Baseline vs Candidate 回归对比（含 datasetHash / rubricHash / Prompt 预算校验）
python3 scripts/answer_quality_eval.py compare \
  build/answer_quality_eval/v0_dev/report.json \
  build/answer_quality_eval/v1_dev/report.json

# 4) 汇总人工校准结果（计算 Judge 与人工一致率及分歧点）
python3 scripts/answer_quality_eval.py calibrate \
  --report build/answer_quality_eval/v0_dev/report.json \
  --calibration build/answer_quality_eval/v0_dev/calibration.json
```
