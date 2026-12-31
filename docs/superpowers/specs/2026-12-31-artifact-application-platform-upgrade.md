# Artifact 与 Application 平台升级方案

## 目标

将 FlutterAIChat 的 `create_application` 从“单文件轻表单容器”演进为支持**高渲染力 2D/3D 小游戏、复杂多模块应用与可自愈迭代闭环**的本地微应用平台，同时保持离线优先、实例隔离、最小权限与原生安全边界。

## 核心问题与设计原则

1. **突破单文件与静态视图上限**：支持多文件模块拆分与端侧合并编译，支持 `react` 与 `three` 组合（React UI/HUD + Three.js 渲染画布），开放完整核心版 Three.js 与宿主托管的连续帧循环 `mountLoop`。
2. **容器形态适配应用类型**：提供 `utility`（默认工具模式）与 `immersive`（全屏沉浸舞台模式，配合安全区 CSS 变量、悬浮胶囊和横竖屏锁定），避免把游戏和富交互应用装进带固定边距的表单壳里。
3. **运行期可诊断与一键自愈**：不再吞掉运行异常；采集脱敏后的结构化错误（类型、消息、行列），在应用页提供「让助手修复」「继续优化」「重新加载」「清空数据」和源码查看/复制闭环，严守“仅写入对话草稿、绝不自动发送”的原则。
4. **保持安全与离线边界**：不向页面开放外网访问（`connect-src 'none'`）、任意工具或凭据；仅放开同源离线 `worker-src blob:` 与程序化 Web Audio；所有设备能力仍要求声明 `uses`、用户手势触发与宿主确认。

## UI 一致性与风格自由度边界

明确区分“必须统一的宿主外壳”和“允许百花齐放的内容画布”，避免用表单视觉规范束缚小游戏与创意应用，同时守住产品级信任感与可用性底线：

| 层级 | 范围 | 必须遵循项目规范（强一致） | 允许自由多风格（强表现） |
| --- | --- | --- | --- |
| **宿主原生壳（Host Chrome）** | 聊天卡片、作品库、原生顶栏、沉浸悬浮胶囊、更多菜单、源码页、报错条、权限确认 Sheet、清空数据弹窗 | 严格遵循 `flutter-ui-design`：Claude 暖中性纸面与 shadcn/ui 组件语义、`AppThemeSpec` 语义色、≥44×44 触区、`AppPressFeedback`、减动效、对比度 ≥4.5:1、不自动发送草稿 | 不允许随应用换肤（宿主承载安全边界与产品一致性） |
| **内联可视化（`create_visualization`）** | 聊天回复正文内的 SVG / HTML 图解与轻交互 | 继承宿主 `--app-artifact-*` 背景/文字/字体，无重复标题与独立外框，纵向滚动归聊天列表 | 信息图构图、图表视觉表达与领域插画风格 |
| **独立工具应用（`display: "utility"`）** | 记账、待办、计算器、扫码/OCR、表单与效率工具 | 默认沿用 `--app-artifact-*` 自动适配浅/深色主题、尊重原生顶栏与边距、≥44px 触控、可读对比度、键盘避让与减动效 | 在保证可读性与触控前提下，允许按业务场景定制品牌色、排版密度与视觉气质 |
| **沉浸舞台应用（`display: "immersive"`）** | 2D/3D 小游戏、互动沙盒、视觉模拟、音乐合成器、创意画布 | 仅守工程与可用性底线：尊重 `--app-safe-top/right/bottom/left` 并避让右上角悬浮胶囊区、触控可达无 hover 依赖、HUD 相对实际背景清晰可读、尊重减动效、严格离线与权限边界 | 完全释放美术与交互风格：任意世界观与调色板（像素风、赛博霓虹、3D 低多边形、水墨、科幻深空、拟物仪表等）、自定义 HUD、着色器光照、程序化音效与动效 |

## 分阶段演进

### 第一阶段：容器体验、沉浸模式与自愈闭环（本轮落地）

- **展示与方向模型**（`lib/models/artifact/application_display.dart`）：
  - `ApplicationDisplayMode`: `utility`（默认）与 `immersive`。
  - `ApplicationOrientation`: `auto`（默认）、`portrait`、`landscape`。
  - `ApplicationRuntimeError`: 脱敏、有界的运行时错误结构，支持面向用户的可读展示和面向助手的结构化修复草稿生成。
- **结构化错误捕获与回流**：
  - 沙箱内捕获 `error` 与 `unhandledrejection` 的消息与行列号（长度截断、无宿主机路径），通过 `ApplicationSession` 回传 `ApplicationPage`。
  - 启动期错误展示具体原因与「让助手修复」「重试」操作；运行期错误以非阻塞浮层提示，保留未保存状态并支持一键带入对话草稿修复。
- **沉浸舞台容器（`ApplicationPage`）**：
  - `immersive` 模式隐藏原生 `AppBar`，画布铺满视口并通过 `--app-safe-top/right/bottom/left` 暴露安全区，右上角提供符合 `flutter-ui-design` 规范的半透明悬浮胶囊（退出 + `AppMenuButton` 更多菜单）。
  - 更多菜单统一提供：重新加载、让助手修改、查看源码/复制源码、清空应用数据（经 `ConfirmDialog` 确认）。
  - 退出或销毁页面时自动恢复系统默认屏幕方向。
- **入口卡片与作品库视觉升级**：
  - 在聊天卡片（`_ApplicationCard`）和作品库（`ArtifactLibraryPage`）用克制的图标与轻量标签区分 `3D`、`React`、`沉浸` 等形态，保持 44×44 触区、按压反馈与大字号适配。

### 第二阶段：可组合高渲染力运行时与多文件工程能力（本轮落地核心底座）

- **可组合运行时（`ApplicationRuntime`）**：
  - 新增 `reactThree180`（wire 值 `react-18.3.1+three-0.180.0`，扩展名 `.jsx`），打破 `react` 与 `three` 互斥限制。
- **Three.js 渲染与游戏循环升级（`tool/application_three/runtime.mjs`）**：
  - 保留原有 `mount` 按需静态查看接口完全兼容。
  - 扩展 `window.artifact3d.THREE` 核心导出（`BufferGeometry`、`InstancedMesh`、`ShaderMaterial`、`CanvasTexture`、`Raycaster`、`Clock`、`Fog`、光照/阴影/材质/粒子/曲线及 `OrbitControls`）。
  - 新增 `window.artifact3d.mountLoop({canvas, scene, camera, onFrame, ...})`：宿主托管 `requestAnimationFrame` 连续帧循环，提供限幅 `dt`（防后台切回跳变）、可选 `OrbitControls`、阴影与色调映射、DPR 上限保护、前后台/切源码自动暂停与退出时完整 GPU 资源释放。
- **React 编译器增强（`assets/application/react/compiler.js`）**：
  - 原生支持 `import { ... } from 'lucide-react'`（复用宿主已内置的离线 Lucide 几何表，零额外包体）。
  - 在 `react-three` 运行时下支持 `import * as THREE from 'three'` 与 `import { mount, mountLoop, OrbitControls } from 'artifact/3d'`。
  - 支持多文件虚拟模块打包（可选 `files` 映射，相对路径 `./...` 导入与 `export`，编译为单个离线自包含 IIFE），放宽预算至单入口/源码 128 KiB、编译输出 400 KiB（HTML 清理上限同步提升至 400 KiB）。
- **离线样式、多线程与触觉/存储扩展**：
  - 宿主注入轻量离线原子化实用样式（布局、间距、圆角、排版、阴影等，映射至 `--app-artifact-*` 主题变量）。
  - CSP 放开 `worker-src blob:`，支持离线 Web Worker 承载物理/棋类 AI/模拟计算；Web Audio API 离线可用。
  - 扩展 `haptics` 隐式模块：保留 `haptics.tap()`，新增 `haptics.impact('light'|'medium'|'heavy')`、`haptics.selection()`、`haptics.notification('success'|'warning'|'error')`。
  - `ApplicationStore` 实例存储上限从 256 KiB 提升至 4 MiB，满足复杂应用与游戏存档需求。
- **创作协议与工具 Schema（中英文对齐）**：
  - `create_application` 支持 `runtime`（`html` / `react` / `three` / `react-three`）、`display`（`utility` / `immersive`）、`orientation`（`auto` / `portrait` / `landscape`）及可选 `files` 伴随模块映射。
  - `create_application__guideline` 与 `ApplicationUiGuide` 提供按形态分层的移动端设计、游戏循环、3D 渲染与多文件组织指引。

### 第三阶段：后续深化演进（规划留痕）

1. **本地虚拟资源托管**：Android `WebViewAssetLoader` + iOS `WKURLSchemeHandler` 替代 `iframe srcdoc` 全量内联，支持更大体量工程与受控本地媒体渲染。
2. **发布前无头冒烟自检与自动封面**：编译后在零权限无头 WebView 中试跑首屏，自动拦截白屏/启动异常供 Agent 自愈，并捕获首屏低分辨率缩略图供聊天卡片与作品库展示。
3. **高差异化原生能力**：受控 `artifact.ai`（应用内调用当前配置模型，带授权与预算护栏）、`motion`（节流陀螺仪/重力感应）、桌面端（macOS/Web）纯应用运行支持，以及 `ArtifactPreviewSurface` 职责拆分瘦身。

## 验证要求

- `fvm dart analyze analysis_options.yaml lib test integration_test scripts tool` 零告警。
- `fvm dart run tool/check_product_imports.dart` 通过（Standard 不引入 Labs 依赖）。
- 单元测试与 Widget 测试覆盖：
  - `ApplicationDocument`、`ApplicationSession`、`ApplicationStore`、`DeviceActions`（结构化错误、沉浸模式、新触觉、CSP `worker-src blob:`、`react-three` 组合与权限隔离）；
  - `compiler.js` 的 Node 级自动化测试（`lucide-react`、`three`、`artifact/3d`、多文件相对导入、非法导入与语法错误诊断）；
  - `CreateApplicationToolHandler` 与 `CreateApplicationGuidelineToolHandler`（中英文 schema、新参数校验、多文件编译与回放投影）；
  - `ApplicationPage`、`ArtifactBlock`、`ArtifactLibraryPage`（沉浸胶囊、错误详情与「让助手修复」写入草稿不自动发送、方向恢复、大字号布局与无障碍语义）。
- `python3 scripts/lint_private_paths.py` 通过，且 CI 资源策略测试通过。
