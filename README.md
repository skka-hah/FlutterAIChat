<div align="center">

<img src="assets/icons/app_launcher_icon.png" alt="Flutter AI Chat" width="76" />

# Flutter AI Chat

**把你常用的 AI 模型装进一个私密、顺手的个人空间——说一句话，拿到能直接用的答案、图解和手机小应用。**

中文 | [English](README.en.md)

[![Regression checks](https://github.com/skka-hah/FlutterAIChat/actions/workflows/regression.yml/badge.svg?branch=main)](https://github.com/skka-hah/FlutterAIChat/actions/workflows/regression.yml)
[![License: MIT](https://img.shields.io/badge/license-MIT-blue.svg)](LICENSE)
[![Flutter 3.35.7](https://img.shields.io/badge/Flutter-3.35.7-02569B?logo=flutter&logoColor=white)](.fvmrc)

[下载 Android 正式版](https://github.com/skka-hah/FlutterAIChat/releases) · [获取分支预览包](https://github.com/skka-hah/FlutterAIChat/actions?query=workflow%3A%22Regression+checks%22+branch%3Amain) · [3 分钟上手](#3-分钟上手) · [项目文档](docs/README.md)

</div>

---

## 平时找 AI 帮忙，你真正想要的是什么？

### 想要结果拿来就能用，而不是看完一大段字再自己动手
查一次周末出行，直接看到清晰的行程卡片和地点，点一下就能衔接地图或日程；遇到抽象难懂的原理，直接在聊天里拖动滑块、拨动图表看明白；临时缺一个读书摘录本、分账器或倒计时，说一声就能现场生成一个留在手机里的离线小应用，下次还能随时打开接着用。

### 手头有什么直接发，不用费劲整理成“标准提示词”
随手拍张纸质账单或书页、丢进几十页 PDF 或演示文稿、录一段口述想法、发一段视频，直接说出你的目的就好。它会帮你读懂材料、上网核实信息，把最终结果整理导出成顺手的文档，或参考你给的图片继续微调出图。

### 把耗时的事交代出去，你该忙什么就忙什么
回答写到一半有了新想法，随时插话补充，或者从某一步另开一条分支，不必推倒重来。有几件需要慢慢查的麻烦事，直接交给内置助手「小伴」在后台帮着跟进，有了进展或需要你拍板时再提醒你回来看。

### 用什么模型、留什么数据、给什么权限，始终由你说了算
填入自己的 API Key，就能按场景自由切换 OpenAI、Claude、Gemini、DeepSeek 等主流模型。聊天记录、文件和可选的长期记忆默认保存在你的设备本地；需要借助 Skill、MCP 服务或手机系统能力时，凡是有实际影响的操作都会先清清楚楚问过你再执行。

---

## 3 分钟上手

1. **安装应用**：Android 用户可直接从 [Releases](https://github.com/skka-hah/FlutterAIChat/releases) 下载正式包，或从 [Actions](https://github.com/skka-hah/FlutterAIChat/actions?query=workflow%3A%22Regression+checks%22+branch%3Amain) 下载带 `preview` 标记的最新预览包；iOS、macOS 与 Web 可按下方命令本地运行。
2. **接入你的模型**：打开「设置 → 模型与运行时」，选择常用预设或填写自定义端点与 API Key，也可让 AI 按用途帮你快速筛选推荐模型。
3. **像平时一样开口试试**：
   - *「帮我规划一个两天的周末城市漫步路线，把地点和节奏理清楚」*
   - *「画一张能拖动月亮的互动图，让我一眼看懂月相为什么会变化」*
   - *「给我做一个可以拍书页记摘录的小应用，平时读书随手就能打开用」*

> **平台与版本说明**：支持 **Android、iOS、macOS 与 Web**（移动端体验最完整）。Android 提供两个可同时安装的独立版本：**Standard** 面向日常稳定使用；**Labs** 额外隔离提供外部后端（DSH）与实验性跨应用协助，数据与权限互不干扰。

---

## 本地构建与参与贡献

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
