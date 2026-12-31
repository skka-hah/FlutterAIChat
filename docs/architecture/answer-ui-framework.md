# Answer UI 渲染框架边界

## 目标

为最终回答提供独立可替换的原生富组件渲染框架，使模型在常规 Markdown 正文中穿插结构化与交互组件，同时保持宿主应用零侵入耦合、流式交互状态稳定以及跨主题、跨端的无障碍与安全边界。

## 核心定义

- **Answer UI 引擎（`AnswerUiEngine`）**：定义于 [answer_ui_ports.dart](../../packages/answer_ui/lib/src/contract/answer_ui_ports.dart) 的顶层可替换契约，统一封装 6 个宿主端口（Prompt、Fence 识别、块渲染、媒体解析、显式用户动作、纯文本投影）。
- **独立框架包（`packages/answer_ui/`）**：物理隔离的 Flutter 包，拆分为纯 Dart 核心入口 [answer_ui_core.dart](../../packages/answer_ui/lib/answer_ui_core.dart) 与 Flutter 渲染入口 [answer_ui.dart](../../packages/answer_ui/lib/answer_ui.dart)。
- **回答呈现密度（`AnswerUiDensity`）**：聊天偏好中的单行呈现策略（`autoRich` / `simpleText`），决定系统提示词是否鼓励主动使用原生组件。
- **块会话（`AnswerUiSession` / `AnswerUiSessionStore`）**：按 `answerId:absoluteLine` 持有响应式 `$state` 与组件局部交互状态，确保流式追加、完成接管与 Markdown 分片重挂时不重置用户已操作的状态。

## 总体架构

```mermaid
flowchart LR
    Prompt["PromptBuilderService"] -->|Port 1| Engine["AnswerUiEngine (packages/answer_ui)"]
    Markdown["FlutterMarkdownImpl"] -->|Port 2 AnswerUiFenceSyntax| Fence["answer-ui 块"]
    Fence -->|Port 3 AnswerUiMarkdownBuilder| Block["AnswerUiBlockView"]
    Block --> Session["AnswerUiSessionStore"]
    Block -->|Port 4 HostAnswerUiMediaPort| Media["AnswerMediaProjector / photoId / artifactId"]
    Block -->|Port 5 HostAnswerUiActionPort| Actions["剪贴板 / 草稿填入 / 图片与链接"]
    Copy["复制 / 朗读 / 引用 / 分支"] -->|Port 6 readableAnswer| Engine
```

## 模块边界

| 层级 | 路径 | 职责与限制 |
| --- | --- | --- |
| 独立框架包 | [packages/answer_ui](../../packages/answer_ui/pubspec.yaml) | 词法/流式解析、受限求值、组件目录、Prompt 生成、纯文本投影、主题与文案 Token（`AnswerUiThemeData` / `AnswerUiStrings`）、41 个原生渲染器。不得反向依赖 `package:ai_chat` |
| 语法层 | [answer_ui_fence_syntax.dart](../../lib/models/chat/answer_ui_fence_syntax.dart) | 仅依赖 `package:markdown`，识别顶层 ` ```ui ` / `~~~ui` 围栏。供模型、服务与 UI 共用，不得引入 Flutter Widget 依赖 |
| 宿主引擎装配 | [host_answer_ui_engine.dart](../../lib/services/answer_ui/host_answer_ui_engine.dart) | 提供 `answerUiEngineProvider` 与 `answerUiDensityProvider`，向 [start_app.dart](../../lib/bootstrap/start_app.dart)、[chat_dependency_providers.dart](../../lib/providers/chat_dependency_providers.dart) 与界面层注入当前引擎 |
| 宿主桥接层 | [answer_ui_markdown_bridge.dart](../../lib/widgets/answer_ui/answer_ui_markdown_bridge.dart) | 实现 `AnswerUiPhase`、`AnswerUiMarkdownBuilder`、`HostAnswerUiMediaPort`、`HostAnswerUiActionPort`、主题映射 `answerUiThemeFromAppSpec` 与 `readableAnswer` |
| 媒体投影层 | [answer_media_projector.dart](../../lib/services/presentation/answer_media_projector.dart) | 仅依据本轮已成功的本地工具回执索引 `photoId` 与 `artifactId`，仅认领从 `root` 可达且显式嵌入的 `EmbedVisualization` 产物 |

## 数据与渲染流

1. **提示词生成**：[PromptBuilderService](../../lib/services/prompt/prompt_builder_service.dart) 通过 `AnswerUiEngine.buildSystemPrompt` 按当前语言与 `AnswerUiDensity` 注入组件目录与穿插式排版规则；组件签名与能力清单仅由 `UiComponentCatalog` 单源维护。
2. **流式增量挂载**：[FlutterMarkdownImpl](../../lib/widgets/markdown/flutter_markdown_impl.dart) 按字符与精确行号偏移封存已完成分片；每个 `answer-ui` 块由祖先 [FinalResponseBlock](../../lib/widgets/chat_blocks/final_response_block.dart) 持有的 `AnswerUiSessionStore` 保持状态。
3. **媒体与可视化归属**：`HostAnswerUiMediaPort` 在整条回答维度按 `(artifactId -> slotKey)` 绑定可视化归属权，确保同一节点在交互重建时持续显示，同时阻止同回答内的重复节点或第二个 `ui` 块重复挂载 `ArtifactBlock`。
4. **纯文本投影**：复制、朗读、划词引用与创建分支统一通过 `readableAnswer` 经由引擎 Port 6 投影为自然可读文本，不暴露原始 DSL 源码。

## 约束与禁止事项

- `packages/answer_ui/` **不得**引入任何 `package:ai_chat` 导入；`answer_ui_core.dart` **不得**引入 `dart:ui` 或 `package:flutter`。
- `lib/models/` 与 `lib/services/` **不得**导入 `lib/widgets/answer_ui/`；解析 `ui` 围栏仅允许引用 [answer_ui_fence_syntax.dart](../../lib/models/chat/answer_ui_fence_syntax.dart)。
- 宿主层 **必须**通过 `answerUiEngineProvider` 获取活动引擎，仅允许在无 `ProviderScope` 的独立控件上下文回退 `defaultHostAnswerUiEngine`。
- 交互动作（`@Copy`、`@Draft`）**只应**由用户显式点击触发，**不得**自动发送消息、绕过工具确认或覆盖用户已有草稿。
- 所有未声明媒体 ID、网络图片 URL 均 **必须**经过宿主当轮回执校验；DSL 求值 **必须**受语句数、字节数、组件深度与表达式深度上限约束。
- 面向阅读纸面的内联组件（`Timeline`、`Flowchart`、`Checklist`、`Accordion`）**不得**额外套外层卡片边框；嵌套在 `UiSurfaceScope` 内的子控件 **不得**渲染双层卡片边框。

## 验证要求

- 框架包验证：`cd packages/answer_ui && fvm dart analyze && fvm flutter test`（覆盖解析、流式容错、安全深度、状态保持、纯文本投影、多语言文案与 320px/1.4x 窄屏大字号渲染）。
- 宿主依赖与契约验证：`fvm dart run tool/check_product_imports.dart`、[inline_components_test.dart](../../test/widgets/inline_components_test.dart)、[prompt_builder_service_test.dart](../../test/services/prompt/prompt_builder_service_test.dart) 与 [documentation_test.dart](../../test/scripts/documentation_test.dart)。
- 端上验收：通过已登记入口 [answer_ui_android_test.dart](../../integration_test/answer_ui_android_test.dart) 在 Android 设备验证真实模型输出渲染、交互状态与偏好切换。

## 相关文档

- [项目架构总览](project-architecture-overview.md)
- [流式消息预览与投影链路](streaming-message-preview-and-projection-pipeline.md)
- [Answer UI 框架设计提案与实测记录](../superpowers/specs/2026-12-31-answer-ui-framework-design.md)
