# Flutter AI Chat

[![Regression checks](https://github.com/skka-hah/FlutterAIChat/actions/workflows/regression.yml/badge.svg?branch=main)](https://github.com/skka-hah/FlutterAIChat/actions/workflows/regression.yml)
[![License: MIT](https://img.shields.io/badge/license-MIT-blue.svg)](LICENSE)
[![Flutter 3.35.7](https://img.shields.io/badge/Flutter-3.35.7-02569B?logo=flutter&logoColor=white)](.fvmrc)
[![Platforms](https://img.shields.io/badge/platforms-Android%20%7C%20iOS%20%7C%20macOS%20%7C%20Web-4CAF50)](#快速开始)

中文 | [English](README.en.md)

**Flutter AI Chat** 是一款本地优先、自带模型密钥（BYOK）的跨平台个人 AI 工作台。

我们的目标很直接：打造一个**真正归属于用户自己、贴近日常工作与生活的个人 AI 空间**——在这里，对话不只是交流想法，还能自然沉淀为可交互的回答、长期复用的个人小工具，以及可托付、可跟进的实际行动。

[获取 Android 预览包 (Actions)](https://github.com/skka-hah/FlutterAIChat/actions?query=workflow%3A%22Regression+checks%22+branch%3Amain) · [下载正式版 (Releases)](https://github.com/skka-hah/FlutterAIChat/releases) · [更新日志](CHANGELOG.md) · [安全策略](SECURITY.md)

## 产品思路

### 让表达形态服从任务本身
一段简洁的文字、一个可操作的原生交互界面、一张能亲手调节的图解，或是一个留在手机里反复使用的离线小应用——我们希望 AI 按问题本身选择最顺手的呈现方式，让结果拿来就能用。

### 贴近真实资料与现实生活，把主导权留给你
日常产生的语音、照片、文档和外部信息可以自然进入同一段对话；需要连接更广阔的能力时，通过开放的 Skill、MCP 与系统能力按需延伸。与此同时，数据默认保存在你的本机，模型与密钥由你自由选择，有实际影响的操作始终由你明确确认。

### 顺应人的思考与工作节奏
处理复杂事务时，你可以随时插话纠偏、另起分支或并行查证，也可以把需要持续跟进的事情交给内置的个人助手「小伴」，等有结果或需要你决定时再回来查看。

### 日常体验与前沿探索各自独立
Android 提供 **Standard** 与 **Labs** 两个独立安装的版本。**Standard** 专注稳定、克制、应用内闭环的日常体验；**Labs** 作为隔离的试验场，用来探索外部后端与更深度的设备协作。两版拥有独立的应用 ID、本地数据与系统授权，互不干扰。架构边界详见 [会话后端边界](docs/architecture/chat-session-backend-boundary.md)。

## 快速开始

支持 **Android**、**iOS**、**macOS** 与 **Web**（移动端拥有完整的本地能力与原生体验，桌面与 Web 侧重跨端使用与预览）。

1. **获取应用**：Android 用户可从 [Releases](https://github.com/skka-hah/FlutterAIChat/releases) 下载正式版，或在 [Actions](https://github.com/skka-hah/FlutterAIChat/actions?query=workflow%3A%22Regression+checks%22+branch%3Amain) 下载带 `preview` 标记的分支预览包；其他平台可按下方步骤本地运行。
2. **接入模型**：在「设置 → 模型与运行时」选择常用供应商预设或填入自定义端点与 API Key（支持主流多协议兼容接口），保存并选择要使用的模型。
3. **开始使用**：直接发消息、添加资料或语音输入，按需在对话中调用 Skill 或在设置中连接 MCP 服务。

## 本地运行与验证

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

## 进一步了解

架构设计、详细能力边界、测试与发布流程维护在项目文档库中：

[文档索引](docs/README.md) · [更新日志](CHANGELOG.md) · [测试规范](docs/testing/README.md) · [构建与发布](docs/ci/README.md) · [仓库协作规则](AGENTS.md) · [贡献指南](CONTRIBUTING.md) · [安全策略](SECURITY.md) · [许可证 (MIT)](LICENSE)
