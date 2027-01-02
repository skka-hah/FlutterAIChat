# Flutter AI Chat

[![Regression checks](https://github.com/skka-hah/FlutterAIChat/actions/workflows/regression.yml/badge.svg?branch=main)](https://github.com/skka-hah/FlutterAIChat/actions/workflows/regression.yml)
[![License: MIT](https://img.shields.io/badge/license-MIT-blue.svg)](LICENSE)
[![Flutter 3.35.7](https://img.shields.io/badge/Flutter-3.35.7-02569B?logo=flutter&logoColor=white)](.fvmrc)
[![Platforms](https://img.shields.io/badge/platforms-Android%20%7C%20iOS%20%7C%20macOS%20%7C%20Web-4CAF50)](#跨端支持)

中文 | [English](README.en.md)

**不止于生成一段文字，而是把对话变成能直接使用的成果与行动。**

Flutter AI Chat 是一款本地优先、自带密钥（BYOK）的跨平台个人 AI 工作台。大多数聊天应用止步于在封闭生态里吐出一段纯文本，其余整理、核对、操作与落地仍要用户手动搬运；本项目围绕一个明确的目标构建——**让你在手机和电脑上，用自己选择的模型，安全、异步地把真实问题真正办成。**

[获取 Android 预览包 (Actions)](https://github.com/skka-hah/FlutterAIChat/actions?query=workflow%3A%22Regression+checks%22+branch%3Amain) · [下载正式版 (Releases)](https://github.com/skka-hah/FlutterAIChat/releases) · [更新日志](CHANGELOG.md) · [安全策略](SECURITY.md)

## 界面预览

从一次自然对话，到正文里的可操作图解，再到可长期复用的手机小应用：

| 开始一段对话 | 拖动月亮观察月相 | 把书页整理成摘录 |
| --- | --- | --- |
| ![新对话首页，可选模型、发送消息和语音输入](assets/readme/chat-home.png) | ![交互月相图，可拖动月亮查看地球上看到的月相](assets/readme/interactive-answer.png) | ![摘录本小应用，可选取书页并把摘录带回对话](assets/readme/reading-notes.png) |

## 核心理念与产品设计

Flutter AI Chat 的所有能力并非零散堆砌，而是围绕四条一以贯之的设计原则展开：

### 1. 按任务交付“能用的成果”，而不是一味吐文字
不同问题天然对应不同的最佳交付形态，AI 应按目标选择合适的界面表达，而不是把一切压成大段正文：
- **直接在回答里操作**：用原生交互组件（时间轴、清单、流程图、地图与地点卡等）组织信息，支持一键复制、填入草稿或直达系统操作。
- **边看边探索**：对复杂原理或数据生成内联交互图解，在消息流里直接拖动、调节参数，并穿插当轮查证的图片。
- **沉淀为可复用的小工具**：遇到需要反复使用的场景（如摘录本、分账、计时器、3D 互动演示），直接生成带独立本地存储的离线小应用，随时从对话或作品库重新打开。

### 2. 扎根你的真实资料与现实世界，同时守住安全边界
好用的个人助手不该被关在“纯文本真空”里，也不该越权替你做决定：
- **读懂手头的资料，也能交出成品**：直接结合语音、照片、PDF（含移动端本机扫描识别）、办公文档与视频发起任务，联网核对来源，并把结果整理导出为可用文档或配合参考图生成视觉素材。
- **用开放方式连接现实能力**：通过可复用的 **Skill** 固化工作流，通过开放的 **远程 MCP** 与系统共享能力（定位、日历、提醒、离线视觉与分享）把建议落到现实行动。
- **显式授权是底线**：浏览或生成绝不静默触发操作；写入、删除、调用设备与外部服务均需按需授权与明确确认。

### 3. 从“干等回复”走向“多线程异步协作”
现实中的工作很少是一问一答就结束的，聊天交互应当顺应人的思考节奏：
- **随时介入，不必重来**：生成过程中可继续排队或立即纠偏；从任意已完成节点另起分支探索不同方案；复杂查证可同轮并行展开。
- **交给助手去办，好了提醒你**：内置可定制的个人助手「小伴」承接持续调研与任务交办；跨对话通知与待办视图汇总所有新结果与待确认项，不必反复切会话盯着进度。

### 4. 模型自由、数据归你、边界清晰
- **BYOK 与多协议自由**：自由配置 OpenAI、Anthropic、Gemini 及兼容端点，按会话切换模型与推理深度，不被单一平台或订阅锁定。
- **本地优先**：对话历史、附件、作品、小应用存档与可选的长期记忆默认保存在你的设备本机；仅在你明确发起请求时与所选模型或 MCP 服务通信。
- **主线克制，探索隔离**：通过 Standard 与 Labs 双轨分离日常稳定体验与前沿实验能力。

## Standard 与 Labs

| Android 版本 | 定位 |
| --- | --- |
| **Standard** | 日常主力版本：完整覆盖本地 Agent 工作台、多模态资料、原生富回答、交互图解、小应用、Skill、远程 MCP、小伴与共享宿主能力，严守应用内安全边界。 |
| **Labs** | 前沿实验版本：在 Standard 基础上隔离承载外部/端内 DSH 会话后端与实验性 Android OS Co-Pilot 跨应用协助。 |

两版拥有独立的应用 ID、本地存储与系统权限，可同时安装、互不干扰。架构边界见 [会话后端边界](docs/architecture/chat-session-backend-boundary.md)。

## 快速上手

1. **安装或运行**：Android 用户可在 [Releases](https://github.com/skka-hah/FlutterAIChat/releases) 获取正式版，或在 [Actions](https://github.com/skka-hah/FlutterAIChat/actions?query=workflow%3A%22Regression+checks%22+branch%3Amain) 下载分支预览包；其他平台按下方命令本地构建。
2. **接入你的模型**：在「设置 → 模型与运行时」选择常用预设或自定义地址，填入 API Key 并探测模型；也可使用 AI 推荐快速筛选，或单独配置生图模型。
3. **开始一项真实任务**：发一段话、传一份资料或口述想法；在顶部随时切换模型与推理强度，需要时通过 `/名称` 调用 Skill 或在设置中连接 MCP 服务。

## 跨端支持

| 能力维度 | Android (Standard) | iOS | macOS | Web |
| --- | :---: | :---: | :---: | :---: |
| 多协议 BYOK 模型（OpenAI / Anthropic / Gemini 及兼容） | 支持 | 支持 | 支持 | 支持 |
| 多模态资料（照片、文档/PPTX 提取与导出、联网查证） | 支持（含本机 OCR） | 支持（含本机 OCR） | 支持 | 支持（无本机 OCR） |
| 原生富回答、交互图解、离线小应用与作品库 | 支持 | 支持 | 预览 | 基础预览 |
| 小伴交办、并发查证、分支对话与跨对话通知 | 支持 | 支持 | 支持 | 支持 |
| Skill、远程 MCP 与系统宿主能力 | 支持 | 支持 | 部分宿主能力 | 受浏览器沙箱限制 |
| 一次性后台定时文本任务 | 支持 | — | — | — |

## 开发与验证

环境要求：Flutter `3.35.7`（固定于 [`.fvmrc`](.fvmrc)，推荐使用 [FVM](https://fvm.app/)）。

```bash
git clone https://github.com/skka-hah/FlutterAIChat.git
cd FlutterAIChat
fvm flutter pub get --enforce-lockfile
fvm flutter run -t lib/main.dart
```

离线回归检查：

```bash
python3 scripts/lint_private_paths.py --all
python3 -B -m unittest discover -s scripts/ci -p 'test_*.py'
python3 -B scripts/ci/test_health_report.py --check-baseline scripts/ci/test_health_baseline.json
fvm dart analyze analysis_options.yaml lib test integration_test scripts tool
fvm dart run tool/check_product_imports.dart
unset RUN_LIVE_SKILL_TEST
fvm flutter test --no-pub --exclude-tags live-headless-agent
```

更多工程与社区文档：
[贡献指南](CONTRIBUTING.md) · [安全策略](SECURITY.md) · [许可证 (MIT)](LICENSE) · [更新日志](CHANGELOG.md) · [文档索引](docs/README.md) · [测试规范](docs/testing/README.md) · [构建与发布](docs/ci/README.md) · [仓库协作规则](AGENTS.md)
