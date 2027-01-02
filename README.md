<div align="center">

<img src="assets/icons/app_launcher_icon.png" alt="Flutter AI Chat" width="76" />

# Flutter AI Chat

**跨平台个人 AI 助手与 Personal Agent 客户端**

融合多模态理解、交互式回答、即时小应用与后台任务协作，在保障本地安全与隐私的前提下，帮你更直接地把问题落到结果。

中文 | [English](README.en.md)

[![Regression checks](https://github.com/skka-hah/FlutterAIChat/actions/workflows/regression.yml/badge.svg?branch=main)](https://github.com/skka-hah/FlutterAIChat/actions/workflows/regression.yml)
[![License: MIT](https://img.shields.io/badge/license-MIT-blue.svg)](LICENSE)
[![Flutter 3.35.7](https://img.shields.io/badge/Flutter-3.35.7-02569B?logo=flutter&logoColor=white)](.fvmrc)

[下载 Android 正式版](https://github.com/skka-hah/FlutterAIChat/releases) · [获取预览包 (Actions)](https://github.com/skka-hah/FlutterAIChat/actions?query=workflow%3A%22Regression+checks%22+branch%3Amain) · [快速开始](#快速开始) · [项目文档](docs/README.md)

</div>

---

## 核心功能

### 1. 交互式回答与个人小应用
根据任务需要呈现更易理解和操作的界面，而非只有静态文本：
- **原生富组件回答**：直接呈现行程卡片、地图地点、时间轴、清单等原生组件，支持一键复制或跳转系统应用。
- **内联交互图解**：在对话内直接渲染可拖动、可调节参数的 HTML / SVG 交互图解，辅助理解复杂概念与数据。
- **即时小应用**：按需生成可离线运行、自带独立本地存储的个人小应用（如读书摘录、分账工具、计时器、3D 演示），可随时从对话或作品库重新打开。

### 2. 多模态输入与文档处理
- **全场景输入**：直接支持 **拍照 / 图片、PDF（含 Android / iOS 本机扫描 OCR）、Word / PPTX / 表格、语音转写与视频**。
- **查证与交付**：支持联网检索并附带来源引用、将结果整理导出为本地文档，以及基于参考图进行图片生成与编辑。

### 3. Personal Agent「小伴」与多任务协作
- **Personal Agent「小伴」**：内置可自定义名称、性格与模型的个人助手，可在后台帮你持续推进资料调研与多步任务，随时接收补充要求，并在产生结果或需要确认时通知你。
- **灵活协作**：回答生成中支持排队与立即纠偏、从历史节点新建分支、同轮并行查证；Android Standard 支持直接安排一次性后台定时文本任务。

### 4. Skill、MCP 与设备能力扩展
- **Skill 工作流**：支持安装精选或 GitHub Skill、在对话中通过 `/skill-creator` 将常用方法沉淀为 Skill，并用 `/名称` 快速调用。
- **MCP 与本机能力**：支持接入自定义远程 MCP 服务及地图、DeepWiki 等预设，按需联动定位、日历、提醒事项、离线视觉与系统分享等系统能力。

### 5. 安全与隐私可控
- **本地优先存储**：聊天记录、附件、小应用数据与可选长期记忆默认保存在本机设备。
- **API Key 直连**：自带密钥（BYOK）直接连接 OpenAI、Claude、Gemini、DeepSeek 等模型服务商，不经过第三方服务器中转。
- **高风险操作显式确认**：文件删除、外部服务调用、设备权限与小应用能力均在执行前明确弹窗授权，浏览与生成不会静默触发任何操作。

---

## 快速开始

支持 **Android、iOS、macOS 与 Web**（移动端体验最完整）。

1. **安装**：Android 用户可在 [Releases](https://github.com/skka-hah/FlutterAIChat/releases) 下载正式版，或在 [Actions](https://github.com/skka-hah/FlutterAIChat/actions?query=workflow%3A%22Regression+checks%22+branch%3Amain) 下载带 `preview` 标记的预览包；其他平台按下方命令本地构建。
2. **配置模型**：打开「设置 → 模型与运行时」，选择常用服务商预设或自定义端点填入 API Key，也支持按用途由 AI 自动推荐模型。
3. **版本说明**：Android 提供两个可同时安装的独立版本——**Standard** 面向日常稳定使用；**Labs** 独立提供外部后端（DSH）与实验性跨应用协助，数据与权限互不干扰。

---

## 本地构建与验证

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

更多细节见：[文档索引](docs/README.md) · [更新日志](CHANGELOG.md) · [测试规范](docs/testing/README.md) · [构建与发布](docs/ci/README.md) · [仓库协作规则](AGENTS.md) · [贡献指南](CONTRIBUTING.md) · [安全策略](SECURITY.md) · [MIT 许可证](LICENSE)
