---
name: application-platform
description: FlutterAIChat 独立应用（create_application）平台的架构不变量、跨层同步清单、排障顺序与分层验证 Harness。凡新增、优化、重构或排查独立应用运行时（HTML/React/Three.js/React-Three）、多文件编译器、创作指南与上下文投影、沙箱 SDK、沉浸/工具容器或长等待流式体验时均应使用。仅排查内联 create_visualization 流式渲染问题时改用 create-artifact-render-analysis。
---

# Application Platform Iteration Guide

独立应用横跨 7 个紧耦合层次：工具 Schema 与指南、上下文投影、多文件 Babel 编译器、离线运行时（React/Three/Lucide）、宿主沙箱与 SDK、原生容器与等待体验、真机与真实模型验收。跨层漂移是最高频的退化来源；任何改动都必须守住下方不变量，并通过分层 Harness 验收。

## 7 Non-Negotiable Invariants

1. **契约零漂移、零截断（Runtime / Compiler / SDK / CSS ↔ Guideline ↔ Projector）**
   - 暴露给模型的运行时 API（如 `mountLoop` 参数、`onFrame(dt, elapsed)`、`onResize`、返回句柄）、模块白名单、体积上限、`--app-safe-*` / `--app-capsule-*`、SDK 方法必须经 `ToolResultContextProjector` 完整无截断送达模型。
   - 修改运行时、编译器、文档模板或指南后，必须通过 `test/services/application/application_contract_sync_test.dart`。
2. **离线安全与显式能力边界**
   - 保持 `connect-src 'none'`，禁止外部网络请求与外部 CDN；仅允许离线 `worker-src blob:` 与 Web Audio。
   - 宿主能力模块必须由 `create_application.uses` 显式声明并受 `ToolPolicyService` 约束；编辑源码不可静默扩权。
   - `Delete` 必须阻止删除 `.app.modules/` 及其子文件；运行时或编译错误触发的「让助手修复」**仅追加到聊天草稿，绝不自动发送**。
3. **可自愈失败诊断，且不破坏旧版本与存档**
   - `assets/application/react/compiler.js` 必须返回精确 Babel 首行 syntax 原因、行列号及**伴随模块文件名**。
   - `ToolResultContextProjector._projectFailure` 必须回传工具参数校验修正建议（例如 `invalid_icon_queries`），不得只吐裸错误码，同时不得泄露部分指南正文。
   - 编辑现有应用若编译失败，必须保持旧源码与 4 MiB 本地存储完整无损。
4. **UI 四层边界（宿主克制，舞台自由）**
   - L1 宿主壳（导航栏、入口卡片、沉浸胶囊、菜单、错误卡、等待态）严守 [flutter-ui-design](../flutter-ui-design/SKILL.md)。
   - L3 `utility` 模式默认沿用宿主 `--app-artifact-*` 浅深色令牌；L4 `immersive` 模式解放视觉艺术风格，但必须占满 `100dvh`、遵守 `--app-safe-*` 与 `--app-capsule-width/height` 避让、退出时恢复屏幕方向锁。
5. **120 Hz 等待与流式渲染红线**
   - `ApplicationAuthoringProgressParser` 必须保持 `O(Δ)` 增量扫描，严禁在流式回调中对未闭合 JSON 全量 `jsonDecode`。
   - 等待动效遵循 [motion-design-system.md](../flutter-ui-design/references/motion-design-system.md) 的 120 Hz 规则：复杂背景/磨砂元素单次离屏预烘焙并 LRU 缓存，严禁在 `CustomPainter.paint` 内每帧执行 `TextPainter.layout`、`saveLayer` 或 `ImageFilter.blur`。
6. **多文件生命周期与 GPU 资源回收**
   - 伴随模块存放在 `.app.modules/` 下，修改入口或伴随文件需重编译完整 bundle 并复用原 `instanceId` 存档。
   - 切后台/不可见时 `mountLoop` 自动暂停；退出或 `artifact-dispose` 时释放几何体、材质、纹理与 WebGL 上下文。
7. **分层真实验收，拒绝只靠 Mock 单测收尾**
   - 改编译器/运行时/指南必须覆盖真实 Node Babel 编译；改模型可见契约必须跑至少 1 个真实 LLM 复杂用例；改 WebView/Three/容器必须做真机闭环验证。

## Cross-Layer Sync Matrix

| 修改内容 | 必须同步核对的文件 |
| --- | --- |
| Three.js 运行时 (`tool/application_three/runtime.mjs`) | 重建 `assets/application/three/three.production.min.js` → 核对 `create_application_guideline_tool_handler.dart` → 核对 `application_react_compiler_test.dart` 与真机 `application_runtime_test.dart` |
| React 多文件编译器 (`assets/application/react/compiler.js`) | 核对 `application_react_compiler.dart` 体积/路径限制 → 核对 `artifact_source_publisher.dart` → 核对 `tool_result_context_projector.dart` 错误投影 → 跑 Node 真编译单测 |
| 创作指南 / 图标检索 (`create_application_guideline_tool_handler.dart`, `artifact_icon_lookup.dart`, `application_ui_guide.dart`) | 核对 `tool_result_context_projector.dart` 字符上限（零 `[truncated]`）→ 核对中英文 `ToolDefinition` 一致性 → 跑 `application_contract_sync_test.dart` 与 `--live` 复测 |
| 沙箱模板与避让变量 (`application_document.dart`, `application_inspection.dart`) | 核对 `application_ui_guide.dart` → 核对 `application_page.dart` 安全区与可拖拽胶囊联动 (`__setArtifactSafeArea`) → 核对 `allowAutomation: false` 不注入 `artifact-interact` → 核对 `application_session_test.dart` 与 `application_inspection_test.dart` |
| 原生快照与离屏自检 (`ApplicationSnapshot`, `application_snapshot_service.dart`, `application_headless_inspector.dart`, `inspect_application_tool_handler.dart`) | 核对 iOS `snapshotWidth / displayScale` 与 Android `PixelCopy` 1 MiB 封顶 → 核对快照走 `ChatAttachmentStorageService.persistImageBytes`（`/attachments/persisted/`）→ 核对离屏空内存存储、禁用设备动作、WebGL `close` 释放、`ToolPolicyService` 联锁与 `ToolResultContextProjector` 非可信数据隔离 |
| 宿主 SDK (`capabilities.dart`, `device_actions.dart`, `application_session.dart`) | 同步签名、参数校验、手势门禁、节流、拒绝/取消语义与 `application_session_test.dart` |
| 流式等待进度与动效 (`application_authoring_progress_parser.dart`, `artifact_authoring_loading.dart`) | 核对 `test/perf/application_complex_benchmark_test.dart` 的线性扫描耗时与单次 sprite 烘焙断言 |

## Common Failure Triage Order

1. **真实对话出现 `React 应用编译失败`**：
   - 先看 `app.log` 中 `create_application` 失败的 `errorMessage`、`message`、`line`、`column` 与实际提交的源码行长度（是否把 JSX 压缩成了单行、或伴随模块路径不匹配）。
   - 检查模型在下一轮是否拿到了精确的文件名与 Babel 原因并一次修复；若反复失败，检查 `ToolResultContextProjector._projectFailure` 是否截断或丢失关键字段。
2. **模型规划耗时极长或误调 `LS` / `Grep` / `web_search` / 多次重查指南**：
   - 直接抽取真实请求体中的 `role: tool` 投影文本和模型 `reasoning_content`：优先排查指南是否被投影器截断、API 签名是否缺失、或 `icon_queries` 报错建议是否未透传。
3. **真机打开白屏、HUD 被胶囊遮挡或 WebGL 异常**：
   - 检查 `app.log` 中 `[ApplicationPage]` 的 `threeReady` / `threeFallback` / `error` 事件，再查 `--app-safe-*`、`--app-capsule-width/height` 与 `runtime.mjs` 生命周期。
4. **等待动画掉帧或流式卡顿**：
   - 运行 `test/perf/application_complex_benchmark_test.dart`，检查 `debugSpriteBakeCount == 1` 与 60 KiB 流式解析耗时。

## Tiered Verification Harness

按改动范围运行 [scripts/verify_application_platform.sh](../../../scripts/verify_application_platform.sh)：

```bash
# 1. 离线必跑（契约同步 + 真实 Babel/Three Node 编译 + 复杂多文件/120Hz 基准 + analyze + 边界检查）
bash scripts/verify_application_platform.sh --offline

# 2. 真实 LLM 端到端验证（接入真实 Node Babel 编译器，默认跑 3 个复杂用例）
bash scripts/verify_application_platform.sh --live <provider_id> [case_id] [chatCompletions|responses|anthropic]

# 3. 真机 WebView 闭环验证清单（改 runtime.mjs / application_document.dart / ApplicationPage 后必跑）
bash scripts/verify_application_platform.sh --ios <IOS_DEVICE_UDID>
```

复杂回归基准夹具与真机/实测用例统一维护在：
- `integration_test/fixtures/complex_applications/`（3D 霓虹射击、2D+Worker 黑白棋、多视图本地存储账单台）
- `test/perf/application_complex_benchmark_test.dart`（`@Tags(['perf'])`）
- `assets/debug/test_cases.json`（`app-complex-*` 与 `application-control` 反例）
