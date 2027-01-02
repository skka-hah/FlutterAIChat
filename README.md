# Flutter AI Chat

[![Regression checks](https://github.com/skka-hah/FlutterAIChat/actions/workflows/regression.yml/badge.svg?branch=main)](https://github.com/skka-hah/FlutterAIChat/actions/workflows/regression.yml)
[![License: MIT](https://img.shields.io/badge/license-MIT-blue.svg)](LICENSE)
[![Flutter 3.35.7](https://img.shields.io/badge/Flutter-3.35.7-02569B?logo=flutter&logoColor=white)](.fvmrc)
[![Platforms](https://img.shields.io/badge/platforms-Android%20%7C%20iOS%20%7C%20macOS%20%7C%20Web-4CAF50)](#跨端支持)

中文 | [English](README.en.md)

一款跨平台、自带密钥（BYOK）的 AI 对话与本地 Agent 工作台。用语音、照片、文档或视频发起对话，让助手查证资料、联动现实服务，并将回答呈现为原生交互组件、内联图解或可反复打开的手机小应用。

[获取 Android 预览包 (Actions)](https://github.com/skka-hah/FlutterAIChat/actions?query=workflow%3A%22Regression+checks%22+branch%3Amain) · [下载正式版 (Releases)](https://github.com/skka-hah/FlutterAIChat/releases) · [更新日志](CHANGELOG.md) · [安全策略](SECURITY.md)

## 界面预览

| 开始一段对话 | 拖动月亮观察月相 | 把书页整理成摘录 |
| --- | --- | --- |
| ![新对话首页，可选模型、发送消息和语音输入](assets/readme/chat-home.png) | ![交互月相图，可拖动月亮查看地球上看到的月相](assets/readme/interactive-answer.png) | ![摘录本小应用，可选取书页并把摘录带回对话](assets/readme/reading-notes.png) |

画面来自近期开发中的界面截图和示例回放。

## 核心能力

- **多协议模型与可控推理（BYOK）。** 支持 OpenAI Responses、OpenAI Chat Completions、Anthropic Messages 与 Google Gemini 四类协议及兼容端点；支持流式预览、按会话调节推理强度、AI 推荐可用模型、独立生图模型与参考图编辑。
- **原生富回答、交互图解与手机小应用。**
  - **原生交互组件（Answer UI）**：回答正文可直接穿插时间轴、清单、流程图、地点与地图卡片等原生组件，支持一键复制、填入草稿或跳转系统动作。
  - **内联交互图解**：在消息流内直接操作 HTML / SVG 图表与参数（如拖动月亮观察月相变化），并穿插本轮查证的照片。
  - **离线小应用与作品库**：生成 React / Three.js 离线小应用（摘录本、分账工具、计时器、3D 互动件等），按应用隔离本地存储，调用相机、相册或分享前需显式确认；移动端侧栏提供跨对话作品库、收藏与数据清理。
- **多模态资料、文档导出与联网查证。** 支持拍照、选图以及 PDF、表格、Word、PPTX 等本地文档解析与导出，Android 与 iOS 均支持本机扫描 PDF OCR；支持文档逐页视觉审阅与视频帧检查；联网检索自动附带来源，并可复用当前对话先前读取的网页节选。
- **小伴交办、并发工作流与跨对话通知。**
  - **个人助手「小伴」**：在 Android、iOS、macOS 的 Standard 侧栏进入，可自定义名称、性格与模型，向其交办调研任务并持续补充。
  - **不中断的长任务协作**：生成中随时排队或立即引导补充；从已完成问答新建独立分支；同轮委派只读子任务并发查证；跨对话横幅与收件箱实时提醒新结果与待确认事项。
  - **一次性后台任务**：Android Standard 支持在聊天中直接安排一次性定时文本任务，并在执行前随时查看或修改。
- **Skill、通用远程 MCP 与宿主能力。**
  - **Skill 生态**：预装 `/skill-creator` 等内置 Skill，支持在聊天中整理并创建本地 Skill、浏览精选目录或从公开 GitHub 仓库安装，在本地会话使用 `/名称` 显式调用。
  - **通用远程 MCP**：支持接入自定义 Streamable HTTP MCP 服务（Header / Query 参数鉴权、按工具启停与风险分级审批），并内置 DeepWiki、高德地图、百度地图等精选预设。
  - **现实宿主能力与语音/记忆**：按需授权使用定位、日历、提醒事项、离线视觉识别与系统分享；支持语音转写（部分 iPhone 支持纯本机转写）与朗读；长期记忆默认关闭，可独立开启召回与整理。

## Standard 与 Labs

| Android 版本 | 定位与适用人群 |
| --- | --- |
| **Standard** | 面向日常使用的主力版本：完整对话、多模态资料、Answer UI、交互图解、小应用、Skill、远程 MCP、小伴与共享宿主能力。 |
| **Labs** | 面向尝鲜与实验用户：包含 Standard 全部能力，并额外提供 DSH 远端/端内宿主连接及实验性 Android OS Co-Pilot 跨应用操作辅助。 |

两版使用独立的应用 ID、本地数据目录与系统授权，可并行安装互不干扰。架构隔离详见 [会话后端边界](docs/architecture/chat-session-backend-boundary.md)。

## 快速上手

1. **获取应用**：Android 用户可直接从 [Releases](https://github.com/skka-hah/FlutterAIChat/releases) 下载正式包，或在 [Actions](https://github.com/skka-hah/FlutterAIChat/actions?query=workflow%3A%22Regression+checks%22+branch%3Amain) 下载带 `preview` 标记的预览包；其他平台可按下方步骤本地构建。
2. **配置模型供应商**：打开「设置 → 模型与运行时」添加供应商（支持 OpenAI、Anthropic、DeepSeek、OpenRouter、Gemini 等预设或自定义地址），填入 API Key 后探测模型，也可使用「AI 推荐模型」快速筛选，或单独配置生图模型。
3. **开始对话**：直接发送消息，或通过输入框添加照片、文档、语音；点击顶部模型栏可随时切换当前会话的模型与推理强度。

> 隐私说明：聊天记录、附件、长期记忆与小应用数据默认保存在本机；使用远程模型或远程 MCP 服务时，相关请求会发送至你自行配置的服务端。

## 跨端支持

| 能力 | Android (Standard) | iOS | macOS | Web |
| --- | :---: | :---: | :---: | :---: |
| 多协议模型（Responses / Chat Completions / Anthropic / Gemini） | 支持 | 支持 | 支持 | 支持 |
| 照片、本地文档/PPTX 提取与导出、联网检索与分支对话 | 支持（含本机 OCR） | 支持（含本机 OCR） | 支持 | 支持（无本机 OCR） |
| Answer UI 原生富回答、交互图解、React/3D 小应用与作品库 | 支持 | 支持 | 预览 | 基础预览 |
| 小伴任务交办、并行子任务与跨对话通知 | 支持 | 支持 | 支持 | 支持 |
| Skill 目录、通用远程 MCP 与宿主能力（定位/日历/提醒/视觉） | 支持 | 支持 | 部分宿主能力 | 离线/宿主受限 |
| 一次性后台文本任务 | 支持 | — | — | — |

## 开发与构建

环境要求：Flutter `3.35.7`（固定于 [`.fvmrc`](.fvmrc)，推荐使用 [FVM](https://fvm.app/)）。

```bash
git clone https://github.com/skka-hah/FlutterAIChat.git
cd FlutterAIChat
fvm flutter pub get --enforce-lockfile
fvm flutter run -t lib/main.dart
```

常用离线回归检查：

```bash
python3 scripts/lint_private_paths.py --all
python3 -B -m unittest discover -s scripts/ci -p 'test_*.py'
python3 -B scripts/ci/test_health_report.py --check-baseline scripts/ci/test_health_baseline.json
fvm dart analyze analysis_options.yaml lib test integration_test scripts tool
fvm dart run tool/check_product_imports.dart
unset RUN_LIVE_SKILL_TEST
fvm flutter test --no-pub --exclude-tags live-headless-agent
```

更多工程与治理文档：
[贡献指南](CONTRIBUTING.md) · [安全策略](SECURITY.md) · [许可证 (MIT)](LICENSE) · [更新日志](CHANGELOG.md) · [文档索引](docs/README.md) · [测试规范](docs/testing/README.md) · [构建与发布](docs/ci/README.md) · [仓库协作规则](AGENTS.md)
