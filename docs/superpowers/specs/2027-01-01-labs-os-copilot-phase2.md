# FlutterAIChat Labs Android OS Co-Pilot Phase 2 架构与规范

## 1. 目标

在 [Labs Android OS Agent Phase 1](2027-01-01-labs-os-agent-phase1.md) 之上，将 Android Labs（`com.skka.ai_chat.labs`）演进为 **Unified OS Co-Pilot**：

1. 提供三种可切换的协作与安全模式：**全自动代办（`auto`）**、**蒙层领航指引（`guide`）** 与 **只读仅指引（`guide_readonly`）**；
2. 引入受 Skydive 启发的 **混合标注画布与零功耗端侧指引引擎**（语义元素预设 + 自由绘图标注数组 + 无碰撞 Callout 避让布局 + 动画描边展开 + 静默零帧休眠 + 离线 Android TTS + 事件驱动自动步进 + 零 Token 本地滚动猎手）；
3. 通过共享中立层落地 **L3 按需瞬态视觉回退**（单帧/双帧滑动窗口、落库剥离、纯文本模型安全省略），在不膨胀会话历史、不影响纯文本模型且不向 Standard 泄露任何 Labs 依赖的前提下补齐纯图标与复杂视觉界面的理解闭环；
4. 建立轻量、隐私脱敏的本地 **`GuideStepTrace` 环形缓冲区**，为后续 Playbook 步骤复用奠定数据结构基础。

所有本地 Agent 回合必须继续经由 [TurnHarness](../../architecture/agent-loop-boundaries-and-decoupling.md) 编排；**Standard** 产品线（`com.skka.ai_chat`）必须保持 100% 零 Labs 导入、零权限泄露与零运行时开关。

---

## 2. 核心定义

| 术语 | 定义 |
| --- | --- |
| **协作模式（`LabsPhoneMode`）** | 控制端侧执行器对屏幕写入与指引画布的默认行为边界：`auto`、`guide`、`guide_readonly`。 |
| **指引画布样式（`LabsGuideStyle`）** | 覆盖层视觉呈现模式：`highlight`（轻量高亮）或 `spotlight`（聚光灯聚焦）。 |
| **混合标注（Hybrid Annotation）** | `phone_guide` 接受的两种表达：基于当前 `screen` 票据/选择器的语义目标预设，以及基于屏幕几何与元素引用的自由绘图 `annotations` 数组。 |
| **本地滚动猎手（Local Scroll Hunter）** | 端侧根据 `scroll_hint` 与 `scroll_target_keywords` 监听用户手动滚动并在无障碍树命中目标控件时自动锁定重绘高亮的零 Token 机制。 |
| **瞬态视觉观测（Ephemeral Visual Observation）** | 工具结果携带的仅驻留于单次 `TurnHarness` 内存滑动窗口（最近 1–2 帧）的临时图像数据，严禁写入 SQLite 持久化事件表或文本上下文投影。 |
| **`GuideStepTrace`** | 端侧记录的隐私脱敏步骤轨迹环形条目（仅含包名、动作类别、语义目标摘要与结果状态，不含密码、验证码、原始自由文本与截图像素）。 |

---

## 3. 总体架构

### 3.1 三种协作模式边界

```mermaid
flowchart LR
    U["用户指令"] --> TH["TurnHarness 规划循环"]
    TH --> M{"当前协作模式"}
    M -->|auto 全自动代办| A["默认自动执行 L0-L3\n高敏页/受保护输入自动降级为确认或指引"]
    M -->|guide 蒙层领航指引| G["默认调用 phone_guide 画框领航\n悬浮卡提供一键「帮我点这步」按需代点"]
    M -->|guide_readonly 只读仅指引| R["端侧硬禁用全部点击/输入/滚动/按键注入\n仅允许读屏与 phone_guide 教学标注"]
```

| 模式值 | 界面名称 | 写操作权限 | 适用场景 |
| --- | --- | --- | --- |
| `auto` | 全自动代办 | 允许（受安全网关、敏感页确认与硬边界约束；高敏页自动切换确认或指引） | 常规跨应用查询、表单填报、多步自动化代办 |
| `guide` | 蒙层领航指引 | 默认不自动写入，优先以画布标注+口语指引引导用户操作；用户点击悬浮卡「帮我点这步」时仅对当前绑定步骤执行单次代点 | 用户希望主导操作、边学边做或在不信任自动点击的界面协作 |
| `guide_readonly` | 只读仅指引 | **端侧硬禁用** `phone_tap` / `phone_type` / `phone_scroll` / `phone_key` / 写入型 `phone_run`（返回明确只读拦截码）；仅允许读屏与 `phone_guide` / `phone_guide_clear` | 教学演示、长辈辅助、严禁任何自动化注入的高敏感环境 |

- 模式状态由 Android Labs 原生宿主持久化并通过 `getStatus()` / `setMode()` 与 Flutter 同步；`guide_readonly` 的写操作拦截必须在原生执行器强校验，不得仅依赖提示词约束。

### 3.2 四层漏斗演进（L0 → L3）

Phase 2 在 Phase 1 的 L0（系统语义）、L1（无障碍树 `[1..N]` + 增量帧 + `phone_run`/`phone_collect`）、L2（离线 ML Kit 中文 OCR `[N+1..]`）基础上，启用 **L3 按需瞬态视觉回退**：

- 模型**只应**在 L1 无障碍树与 L2 离线 OCR 均不足以判断界面语义（如纯图标按钮、视觉状态、色块/地图/图表布局）时显式调用 `phone_screen(image: true, som?: true)`。
- 禁止每步默认截图；默认 `image` 为 `false`，保持文本/结构化主路径的低延迟与低 Token 消耗。

---

## 4. 混合标注画布与零功耗端侧引擎

### 4.1 语义预设与自由绘图协议

`phone_guide` 同时支持轻量语义指引与 Skydive 风格的复杂自由绘图标注：

1. **语义元素预设**：
   - 目标定位：`screen` + `id`（优先复用最新 `phone_screen` 票据与元素编号）或 `on` 选择器。
   - 呈现与交互：`style`（`highlight` | `spotlight`）、`instruction`（屏显指引文案）、`speak`（离线 TTS 播报文案）、`step_label`（如 `第 2/4 步`）、`wait_for_user`（是否等待用户完成当前步骤后自动回传）、`timeout_ms`。
   - 滚动寻标：`scroll_hint`（`up` | `down` | `left` | `right`）与 `scroll_target_keywords`（目标关键词数组）。
2. **自由绘图 `annotations` 数组**：
   - 支持图元 `kind`：`rect`、`circle`、`arrow`、`polyline`、`label`、`swipe`。
   - 定位字段：支持按 `element_id` 锚定到当前屏幕元素，或提供归一化/像素几何坐标（`bounds`、`from`、`to`、`points`、`center`、`radius`）。
   - 视觉语义字段：
     - `brush`：`pen` | `highlighter` | `dashed` | `laser`
     - `color`：`primary` | `success` | `warning` | `danger` | `info`
     - `typography`：`default` | `title` | `mono` | `caption`
     - 辅助：`text`、`label`、`badge`、`spotlight`、`ttl_ms`。

### 4.2 端侧渲染、交互与功耗约束

1. **无碰撞 Callout 避让布局**：端侧布局引擎根据高亮区域、屏幕安全区（状态栏、导航栏、输入法高度）与已有标注框自动解算文字气泡位置，避免遮挡目标控件或超出可视边界。
2. **动画描边展开（Animated Stroke Reveal）**：新增标注采用有界时长的路径描边展开与轻微脉冲提示；系统开启减少动态效果时退化为静态高对比度高亮。
3. **静默零帧休眠（Zero-FPS Idle Sleep）**：入场与脉冲周期结束进入稳态后，覆盖层必须停止 `Choreographer` / 帧循环重绘（0 FPS），仅在窗口事件、标注更新或用户交互时唤醒重绘。
4. **事件驱动自动步进（Event-Driven Auto-Step）**：当 `wait_for_user: true` 时，覆盖层保持触摸透传（不拦截底层应用点击），由 `LabsPhoneA11yService` 监听目标控件点击、窗口内容变化或包名切换，自动确认用户完成该步并向 `TurnHarness` 返回最新屏幕帧，无需用户手动点“下一步”。
5. **零 Token 本地滚动猎手（Zero-Token Local Scroll Hunter）**：当目标位于折叠区或屏外时，模型可下发 `scroll_hint` 与 `scroll_target_keywords`；端侧在用户手动滑动期间实时扫描无障碍树，一旦关键词进入可视区域立即停止方向引导并在本地把标注切换到该控件，全过程零额外 LLM 请求。
6. **离线 Android TTS 播报**：仅当用户开启 `ttsEnabled`（默认关闭）时调用系统本地 `TextToSpeech` 朗读 `speak` 或 `instruction`；严禁将指引文本发送到任何外部语音合成接口。`phone_guide_clear`、急停或新步骤到来时必须立即打断并停止当前播报。

---

## 5. L3 按需瞬态视觉回退（中立层架构）

### 5.1 端侧采集与脱敏边界

- 触发方式：`phone_screen(image: true, som?: true)`，`som` 默认 `true`（在截屏副本上叠印 `[1..N]` / `[N+1..]` Set-of-Mark 编号标签）。
- 图像约束：长边缩放至 `<= 1080px`、JPEG 压缩为 `imageBase64`（`imageMime: "image/jpeg"`），附带 `imageWidth`、`imageHeight`、`somAnnotated`。
- 硬安全拦截：命中 `FLAG_SECURE` 受保护页面、系统安全页、黑名单包名、自身应用（未解锁）或息屏/锁屏状态时，**必须拒绝截屏**并返回结构化错误码，不得绕过。

### 5.2 共享中立层（零 Labs 依赖）

为避免在核心规划层、上下文存储层与 LLM 协议适配层引入任何 `lib/labs/` 依赖，瞬态视觉观测由共享中立组件实现：

```mermaid
sequenceDiagram
    participant Tool as ToolHandler (e.g. phone_screen)
    participant Exec as DecisionToolCallExecutor
    participant Buf as EphemeralToolVisualBuffer (RAM, max=2)
    participant DB as SQLite Transcript & Steps
    participant Harness as TurnHarness
    participant Adapter as LLM Protocol Adapter

    Tool-->>Exec: ToolResult(data: {output, imageBase64, imageMime, imageWidth, imageHeight})
    Exec->>Buf: record(EphemeralVisualObservation) [FIFO evict > 2]
    Exec->>DB: persist stripped ToolResult (NO imageBase64, keep hasVisualImage + WxH)
    Harness->>Harness: build carriers from DB transcript
    Harness->>Buf: attachToCarriers(carriers) [attach latest 1-2 frames by toolCallId]
    Harness->>Adapter: planTurnDecision(carriers, requestOptions.supportsImageInput)
    alt supportsImageInput == true
        Adapter-->>Adapter: serialize tool image parts (Anthropic tool_result / OpenAI user visual block)
    else supportsImageInput != true (e.g. pure-text DeepSeek)
        Adapter-->>Adapter: omit images cleanly, send text + OCR + [visual screenshot attached: WxH] only
    end
```

必须满足以下架构不变量：

1. **落库前强制剥离**：`DecisionToolCallExecutor` 与 `TurnHarness` 在将工具结果写入 `ChatEventRepository` 或 `ChatTurnStepRepository` 之前，必须调用 `EphemeralVisualObservation.stripFromToolResult(...)` 移除 `imageBase64` 与 `ephemeralImage`，仅保留轻量元数据（`hasVisualImage: true`、`imageMime`、`imageWidth`、`imageHeight`、`somAnnotated`）。SQLite 数据库严禁存储原始截图 base64。
2. **文本投影严禁泄露 Base64**：`ToolResultContextProjector` 严禁将任何原始 base64 字符串拼入提示词文本；当结果携带视觉元数据时，仅附加简洁可读标记（如 `[visual screenshot attached: 720x1080, SoM]`）。
3. **内存滑动窗口有界（1–2 帧）**：`EphemeralToolVisualBuffer` 绑定单次 `TurnHarness` 运行生命周期，默认 `maxFrames = 2`；超过上限时按 FIFO 淘汰最早帧，会话结束后自动释放，防止历史对话多模态上下文膨胀。
4. **纯文本模型安全降级**：`ConfigurableHttpLLM` 根据已解析模型能力的 `inputModalities` 与 `supportsImageInput` 写入 `LlmRequestOptions.supportsImageInput`。当 `supportsImageInput != true`（例如纯文本 DeepSeek 模型或未声明视觉输入能力的模型）时，各协议适配器必须静默省略瞬态工具图片附件，仅发送文本与 OCR 屏幕投影，保证零 API 400 错误。
5. **协议兼容序列化**：
   - **Anthropic Messages API**（`SdkAnthropicMessagesAdapter` / `AnthropicMessagesAdapter`）：将图片块直接附着在对应 `tool_result.content` 数组中。
   - **OpenAI Chat Completions API**（`SdkChatCompletionsAdapter`）：保持 `role: "tool"` 的 `content` 为纯字符串，在连续 `tool` 结果块结束后紧跟一条携带 `image_url` 的 `role: "user"` 视觉观测消息，保证 `tool_call_id` 严格相邻。
   - **OpenAI Responses API**（`SdkResponsesAdapter` / `ResponsesAdapter`）：保持 `function_call_output.output` 为纯字符串，在连续 `function_call_output` 块结束后紧跟一条携带 `input_image` 的 `user` 消息项。
6. **日志脱敏**：`ConfigurableHttpLLM._requestLog` 自动将 `data:image/...` 与 Anthropic `base64` 载荷替换为 `[image]`，严禁将截图像素写入 `app.log`。

---

## 6. 固定 13 工具目录与 KV-Cache 稳定性规范

Phase 2 将 Labs 手机控制固定目录由 Phase 1 的 11 工具扩展为 **13 工具**，并完整延续 Phase 1 的字节级 KV-Cache 稳定性规则（开启「手机操控」后整块注册，会话内声明与顺序冻结，不随权限、前景应用或模式切换动态裁剪）：

| # | 工具名 | 变更 | 核心职责 |
| --- | --- | --- | --- |
| 1–3 | `phone_apps`, `phone_open`, `phone_intent` | 不变 | L0 系统语义层：应用检索、启动与白名单 Intent |
| 4 | `phone_screen` | 扩展 | L1/L2/L3 读屏；新增可选 `image`（L3 按需截屏）与 `som`（Set-of-Mark 编号叠印，默认 `true`） |
| 5–10 | `phone_tap`, `phone_type`, `phone_scroll`, `phone_key`, `phone_collect`, `phone_run` | 不变 | L1/L2 交互、采集与本地微计划（`guide_readonly` 下写入动作由原生层拦截） |
| 11 | `phone_handoff` | 不变 | 人工接管挂起与恢复 |
| 12 | `phone_guide` | **新增** | 在屏幕上展示语义高亮/聚光灯指引或 Skydive 风格自由绘图标注，支持本地滚动猎手、离线 TTS 与事件驱动自动步进 |
| 13 | `phone_guide_clear` | **新增** | 立即清除屏幕上全部指引标注并停止正在播报的离线 TTS |

---

## 7. 隐私脱敏 `GuideStepTrace` 环形缓冲区

为后续 Playbook 录制与跨会话流程复用提供零敏感信息的基础轨迹，端侧维护定长内存/本地环形缓冲区（`GuideStepTrace`）：

- **允许记录的字段**：单调序号、时间戳、目标应用包名（已过滤黑名单与自身应用）、抽象步骤类型（`open` / `guide` / `tap` / `scroll` / `key` / `handoff`）、脱敏后的稳定控件语义锚点（角色、资源 ID 后缀或非敏感静态文案哈希/摘要）、执行模式（`auto`/`guide`/`guide_readonly`）与结果状态码。
- **严禁记录的字段**：密码/PIN/OTP/支付字段内容、用户输入自由文本（如搜索词、聊天消息、手机号、地址）、截图像素与 `imageBase64`、原始完整屏幕树、系统安全页详情。
- **容量与生命周期**：固定环形上限（如最近 64–128 步），超出自动覆盖最旧条目；用户清除记录或关闭手机操控时可一键清空，未经显式同意不得上传云端。

---

## 8. Wire 契约与产品边界

### 8.1 Android Labs MethodChannel / EventChannel 契约

通道名称保持 `ai_chat/labs_phone_control` 与 `ai_chat/labs_phone_events`：

- `getStatus()` 返回的 `Map` 在 Phase 1 字段基础上新增：
  - `mode`: `"auto"` | `"guide"` | `"guide_readonly"`（默认 `"auto"`）
  - `guideStyle`: `"highlight"` | `"spotlight"`（默认 `"highlight"`）
  - `ttsEnabled`: `bool`（默认 `false`）
- 新增方法：
  - `setMode({mode: "auto" | "guide" | "guide_readonly"})` → 最新状态 `Map`
  - `setGuidePreferences({guideStyle?: "highlight" | "spotlight", ttsEnabled?: bool})` → 最新状态 `Map`
  - `clearGuide({})` → `bool`
- `executeTool("phone_screen", {image: true, som?: true})` 返回的 `data` 可附加：
  - `imageBase64`: `String`（JPEG base64，长边 `<= 1080px`）
  - `imageMime`: `String`（`"image/jpeg"`）
  - `imageWidth`: `int`
  - `imageHeight`: `int`
  - `somAnnotated`: `bool`

### 8.2 产品隔离与约束

- `lib/labs/phone/` 仅允许由 `lib/main_labs.dart` 经 `lib/labs/labs_product.dart` 挂载。
- `lib/models/tool/ephemeral_visual_observation.dart`、`lib/services/`、`lib/models/llm/` 等共享层严禁出现任何 `lib/labs/` 导入。
- 设置界面必须遵守 [Flutter UI 设计规范](../../../.agents/skills/flutter-ui-design/SKILL.md)：一级设置页以紧凑徽章呈现当前模式与就绪态（如「全自动 · 已就绪」「领航指引 · 已就绪」「只读指引 · 已就绪」）；二级详情页采用标准 `AppSettingsRow` + 底部紧凑 `AppChoiceTile` 选择器配置「协作模式」与「指引画布样式」，禁止将简单枚举偏好铺成满宽分段条或等权大卡片。

---

## 9. 验证要求

1. **产品边界门禁**：`fvm dart run tool/check_product_imports.dart` 零违规（Standard 传递依赖图 100% 不含 `lib/labs/`）。
2. **静态分析与路径检查**：`fvm dart analyze` 零告警；`python3 scripts/lint_private_paths.py --all` 零告警。
3. **工具目录与归一化测试**：验证 13 个固定工具声明与 JSON Schema 稳定性、`phone_guide` 语义与自由绘图标注归一化、`phone_guide_clear`、以及 `phone_screen(image: true, som: true)` 不向 `ToolResultContextProjector` 或 `summary` 泄露 base64。
4. **L3 瞬态视觉观测测试**：
   - 验证 SQLite 持久化前剥离 `imageBase64` / `ephemeralImage` 并保留尺寸标记；
   - 验证滑动窗口严格保留最近 1–2 帧并淘汰更早帧；
   - 验证视觉模型（`supportsImageInput: true`）在 Chat Completions / Anthropic Messages / Responses 三种协议下均收到正确格式图像块；
   - 验证纯文本模型（`supportsImageInput: false` 或 `null`，如 DeepSeek 纯文本模型）完全省略图像且保留文本与 OCR 输出，零协议错误。
5. **UI 交互测试**：验证 `LabsPhoneSettings` 模式状态徽章，以及 `LabsPhoneSettingsPage` 切换三种「协作模式」、两种「指引画布样式」和「语音播报指引 (TTS)」开关的完整交互与状态同步。

---

## 10. 相关文档

- [Labs Android OS Agent Phase 1 架构与规范](2027-01-01-labs-os-agent-phase1.md)
- [项目架构总览](../../architecture/project-architecture-overview.md)
- [本地 Agent 循环边界与解耦](../../architecture/agent-loop-boundaries-and-decoupling.md)
- [Standard 与 Labs 架构边界](2026-12-27-standard-labs-architecture.md)
- [Provider 协议适配与实测矩阵](../../architecture/provider-adapter-runtime-and-live-matrix.md)
