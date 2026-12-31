# Flutter AI Chat

[![Regression checks](https://github.com/skka-hah/FlutterAIChat/actions/workflows/regression.yml/badge.svg?branch=main)](https://github.com/skka-hah/FlutterAIChat/actions/workflows/regression.yml)
[![License: MIT](https://img.shields.io/badge/license-MIT-blue.svg)](LICENSE)
[![Flutter 3.35.7](https://img.shields.io/badge/Flutter-3.35.7-02569B?logo=flutter&logoColor=white)](.fvmrc)
[![Platforms](https://img.shields.io/badge/platforms-Android%20%7C%20iOS%20%7C%20macOS%20%7C%20Web-4CAF50)](#跨端支持)

中文 | [English](README.en.md)

在手机和电脑上使用自己配置的 AI 模型。可以用语音、照片和文档开始对话，让助手查找资料、比较方案，或把答案做成能操作的图解和小应用。

[获取 Android 预览包 (Actions)](https://github.com/skka-hah/FlutterAIChat/actions?query=workflow%3A%22Regression+checks%22+branch%3Amain) · [下载正式版 (Releases)](https://github.com/skka-hah/FlutterAIChat/releases) · [更新日志](CHANGELOG.md) · [安全策略](SECURITY.md)

## 界面预览

| 开始一段对话 | 拖动月亮观察月相 | 把书页整理成摘录 |
| --- | --- | --- |
| ![新对话首页，可选模型、发送消息和语音输入](assets/readme/chat-home.png) | ![交互月相图，可拖动月亮查看地球上看到的月相](assets/readme/interactive-answer.png) | ![摘录本小应用，可选取书页并把摘录带回对话](assets/readme/reading-notes.png) |

画面来自近期开发中的界面截图和示例回放。

## 可以用来做什么

- **带着资料提问。** 拍照、选择照片或添加 PDF、表格和文档。文档会在本机提取文字，Android 也支持识别纯扫描 PDF。发送前可核对节选。联网检索后，可以查看引用网页，也可以请模型复用当前对话中先前读取的网页节选。
- **在长任务中随时补充。** 回答生成时可以排队发送下一条消息，也可以立即补充要求。助手需要澄清或确认操作时，从输入区的待处理入口查看。
- **找小伴提问和交办工作。** 在 Android、iOS 和 macOS 的 Standard 会话侧栏点小伴头像进入。可以交办文本和公开网页调研，也可以补充原任务。应用进程运行期间，任务在各自的对话继续，从回执、小伴设置或通知打开。右上角可改小伴的名字、性格和模型。点头像会播放短动作，小伴也会在处理问题和需要你补充信息时做出反应。 [小伴](docs/superpowers/specs/2026-12-30-personal-assistant-delegation.md)
- **收取其他对话的进度。** 聊天顶部的横幅提示新结果和待回应事项，默认 4 秒后收起，也可上滑或左右滑忽略。侧栏的「全部通知」可查看历史和未读。点结果可跳到原对话中的对应答复或作品。还可在侧栏按「待我处理」「进行中」或「有新结果」筛选对话。
- **从一组问答另起话题。** 长按本地对话里已完成的普通提问，选「从这里新建分支」，勾选要引用的提问或回答。预览后生成可编辑的草稿，由你决定是否发送。附件和操作授权不会带过去。
- **委派同一轮的独立查证。** 子任务各自读取分配的工作区文件，并把结论和来源交回本轮。可在对话设置中选择同时执行一个或两个子任务。
- **在正文中看照片和交互图解。** 照片和图解可以放在相关说明旁。在聊天里就能操作图表、调节参数或展开阅读。可以试试「画一张能拖动月亮的图，让我看看月相为什么会变化」。
- **在手机上创建可反复打开的小应用。** 例如摘录本、分账工具、间歇计时器或可旋转查看的 3D 部件。可以要求用 React 制作，从聊天卡片或「对话文件」打开。应用需要拍照、选图或分享时会由手机界面请你确认。带回对话的文字先进入草稿。 图解和应用生成时在聊天列表中显示代码输入动效；长时间没有新内容会暂停书写并显示等待状态。图解预览就绪后在原位显示，应用完成后可打开。
- **跨对话找作品。** 在 Android 和 iOS 的侧栏底部，点设置左侧的四格图标，按名称或对话标题搜索作品和小应用。你可以收藏常用项目，跳回生成它的那条消息，或在小应用的「更多」菜单里单独清空它保存的本机数据。
- **用语音聊，也能回查之前的内容。** 支持语音转写、编辑后发送和朗读。在支持的 iPhone 上可以选择仅在本机转写。聊天记录保存在本机，可搜索正文并跳回对应消息。长期记忆默认关闭，可以分别开启自动召回和自动整理。
- **使用 Skill 和 MCP。** 支持本地 Skill 的客户端预装 `/skill-creator`，可以在聊天中把一套做法整理成 Skill 并确认保存。预装 Skill 由应用维护，其他已安装的 Skill 可在设置中启停。还可以在设置浏览精选 Skill 或从公开 GitHub 仓库安装，在本地会话用 `/名称` 调用。聊天中的读取回执显示 Skill 名称，点开可读指令。客户端连接 DeepWiki 后，本地会话可以查公开 GitHub 仓库的文档目录。 [Skill 安装与调用边界](docs/architecture/file-sandbox-architecture.md) · [DeepWiki 连接与验收](docs/superpowers/plans/2026-12-29-deep-wiki-mcp-pilot.md)
- **安排一次性文本任务。** Android Standard 在聊天中直接安排明确提出的后台任务。同一对话可安排多项。点聊天里的任务卡可查看完整正文，修改尚未执行任务的名称、内容和本机时间。任务沿用原会话执行时选用的模型，并将任务内容与结果追加到原对话。 [个人任务 Android 首轮](docs/superpowers/plans/2026-12-29-personal-task-android-pilot.md)

## Standard 与 Labs

| Android 版本 | 适合谁 |
| --- | --- |
| **Standard** | 日常聊天、资料处理、交互图解和小应用。支持拍照、系统选图和主动授权后的最近照片预览。 |
| **Labs** | 想试用 DSH 的用户。包含 Standard 的功能，还能连接自己运行的 DSH，或在受支持的 Android 设备上试用端内宿主。 |

两版可同时安装，聊天、设置和系统授权独立。早期版本更换包名后会作为新应用安装，旧聊天和设置需要从原应用查看。Standard 的能力范围是应用内任务。Labs 的端内宿主目前用于实验性 DSH 会话，内置 Linux 和整机操作仍在规划中。[Labs 调试与安装说明](docs/superpowers/plans/2026-11-28-dsh-android-host-plan.md)

## 开始使用

1. Android 用户可从发布页下载安装包。试用分支版本时，登录 GitHub 并在对应运行记录的 Artifacts 下载带 `preview` 的压缩包。
2. 打开「设置 → 模型与运行时」，添加供应商。可选 OpenAI、Anthropic、DeepSeek 或 OpenRouter 预填连接地址与协议，填写 API Key 后保存并探测可用模型。也可手动配置其他连接。可以在每段对话顶部切换模型。
   从已保存的供应商菜单打开「AI 推荐模型」，按用途查看当前主流系列与版本的推荐列表。排队和运行时均可停止，确认选中项后才保存到供应商配置。
   展开模型能力可查看上下文、模态和资料来源，也可按模型设置推理强度。应用启动时先用本地缓存，首次使用或距上次成功检查满 24 小时后后台获取 models.dev 的公开参考资料。供应商资料和手动设置优先。打开「设置 → 模型与运行时 → 生图模型」，可以独立添加和配置生图模型，并为生图工具选择默认模型。
   点顶部模型名称，在选择面板内滑动调整当前会话的推理强度。选用模型时沿用它设置的档位。没有具体档位时显示「自动」。
3. 发一条消息。也可以点输入区的「＋」加资料，或点麦克风口述。使用远程模型时，发送的内容会交给所选供应商处理。

## 跨端支持

| 能力 | Android (Standard) | iOS | macOS | Web |
| --- | :---: | :---: | :---: | :---: |
| 多协议模型（OpenAI Responses / Chat Completions / Anthropic） | 支持 | 支持 | 支持 | 支持 |
| 拍照、照片、本地 PDF/文档提取、联网检索与分支对话 | 支持 | 支持 | 支持 | 支持（无本机扫描 OCR） |
| 交互图解、React/3D 小应用与跨对话作品库 | 支持 | 支持 | 预览 | 基础预览 |
| 小伴任务委派、性格定制与跨对话通知 | 支持 | 支持 | 支持 | 支持 |
| Skill 目录与 DeepWiki MCP | 支持 | 支持 | 支持 | Skill 离线受限 |
| 一次性后台文本任务 | 支持 | — | — | — |

## 开发与构建

环境要求：Flutter `3.35.7`（见 [`.fvmrc`](.fvmrc)，推荐使用 [FVM](https://fvm.app/)）。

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
fvm dart analyze analysis_options.yaml lib test integration_test scripts tool
fvm dart run tool/check_product_imports.dart
fvm flutter test --no-pub --exclude-tags live-headless-agent
```

更多贡献规范、安全披露、架构设计与交付细节见：
[贡献指南](CONTRIBUTING.md) · [安全策略](SECURITY.md) · [许可证 (MIT)](LICENSE) · [更新日志](CHANGELOG.md) · [文档索引](docs/README.md) · [构建与发布](docs/ci/README.md) · [仓库协作规则](AGENTS.md)
