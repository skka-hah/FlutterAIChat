# App 内嵌 DSH 可行性调研

> 本文记录 2026-11-24 的原型和当时的验证范围。后续实现已归入 Labs，构建方式与设备验证见 [Android 端内宿主计划](../plans/2026-11-28-dsh-android-host-plan.md)和[双产品验收记录](../plans/2026-12-27-standard-labs-verification.md)。

## 结论

Android arm64 模拟器上的 `targetSdk 36` 原型已完成端内 DSH 的真实模型对话和重启恢复。探针 Activity 启动 DSH 子进程，通过设备回环 Gateway 提交请求，收到流式片段和 `completed` 终态。强制停止 App 后旧 Gateway 关闭，重新启动并更换端口后，按原会话 ID 读回了持久化的回复和 turn 终态。

DSH Go 提供了端内与远程共用 Flutter 客户端的公开先例。我们的原型也直接通过现有 Gateway 探针完成验收。现阶段的工作重点是把可运行的实验载荷改造成可复现、可升级的 Android 宿主和 DSH 构建。

## 可复用的部分

| 对象 | 端内接入 |
| --- | --- |
| `DshGatewayTransport` | 继续连接同一 Gateway 协议，地址和进程凭证由 App 管理的宿主交付 |
| `DshSessionBackend` 与每会话投影 | 沿用会话命令、历史、流式预览和交互映射 |
| Flutter 聊天页 | 沿用消息和交互组件 |
| DSH 连接配置 | 增加端内宿主生命周期，使用独立于回环端口的稳定宿主 ID。当前远程绑定采用 origin |

最小 DSH 组合需要模型调用、会话持久化、Session Controller、Gateway、连接认证和 Remote Events。Session Controller 还有工作区、文件和附件服务依赖，裁剪 profile 时需核对启动依赖。优先从 Web profile 验证这套协议。上游 `sdk-minimal` 使用 stdio JSON-RPC，采用它需要额外的协议适配。

[Labs 传输实现](../../../lib/labs/dsh/gateway_transport.dart) · [Labs 连接入口](../../../lib/labs/dsh/dsh_connection_providers.dart) · [DSH Web profile][web] · [Session Controller][controller] · [SDK minimal][sdk]

## 移动宿主方案

| 方案 | 已知证据与限制 |
| --- | --- |
| Android PRoot + Ubuntu + Linux Node | DSH Go 有 arm64 侧载包，v1.3.0 APK 约 239 MB。其构建使用 target SDK 28，并明确标注该产物不用于 Google Play。Android 10 起，目标 API 29 及以上的普通 App 受私有可写目录执行限制。我们当前 Flutter 工具链默认 target SDK 36。适合作为内部侧载可行性的参考 |
| Android APK 自带 Node 子进程 | 已通过此轮闭环。APK 安装时放置 Bionic Node 可执行文件，Activity 从安装器管理的原生库目录启动它。实验使用 Node 24.22.3 的 Termux 载荷及锁定共享库。发布前需要建立可审计、可复现的构建及升级流程 |
| Android NDK 构建 Node 共享库，由 App 进程加载 | Node 24.22.3 的 arm64 共享库配置通过，macOS 交叉构建在宿主工具使用 Android libuv 源文件时失败。上游提供 Android 构建入口，Android 不在其受支持平台列表内。通用 Node.js Mobile 公开发行版停在 18.20.4，低于固定 DSH 版本的要求 |
| iOS 进程内 Node | DSH Go 记录了 NodeMobile 24.22.1、`--jitless` 与签名 framework，并记录自签包在部分设备运行本机对话。签名、工具能力、系统挂起和商店发行需要单独验证 |

DSH Go 采用 AGPL-3.0，本轮只参考其公开的架构与构建记录。上游 DSH 固定版本没有发布 Android 或 iOS 的 SDK runtime 包。

[DSH Go 架构][go-arch] · [Android 构建][go-android] · [iOS 运行记录][go-ios] · [发布资产][go-release] · [Android 执行限制][android-exec] · [Node 版本要求][dsh-node] · [Node Android 构建][node-build] · [Node.js Mobile 发行版][node-mobile] · [DSH runtime 发布矩阵][dsh-runtime]

## Android 原型证据

| 实验 | 结果 |
| --- | --- |
| Android 15 arm64、target SDK 36 | JNI、回环 TCP、App 私有数据重启读回通过 |
| APK 自带 Node 24.22.3 | Node 子进程启动、`node:sqlite` 和加密模块通过 |
| DSH 文件锁 | 上游 `flock.c` 原样编为 Android Node-API 扩展。双描述符验证锁竞争、释放和重启读回通过 |
| 固定版本 DSH Web profile | 原版在启动时缺少 Android 版 `node-addon-require-builtin`。探针用 `--expose-internals` 和限定模块的临时适配通过加载，Gateway 认证、WebSocket、会话创建和历史读取通过 |
| JSONL 首次写入 | 加载 Android 文件锁后，上游用硬链接发布会话文件仍收到 `EACCES`。实验将首写发布替换为 `renameat2(RENAME_NOREPLACE)`，保留目录同步。验证目标已存在时返回 `EEXIST`，已有文件内容保持原样 |
| 真实会话 | 由探针 Activity 启动端内 DSH。真实 DeepSeek 模型产生流式片段并完成。强制停止后旧 Gateway 关闭，换端口后使用原会话 ID 读回已持久化的回复和 turn 终态 |

实验用 host 侧 Dart 探针经 ADB 连接设备回环 Gateway。模拟器直连上游时 DNS 失败，真实模型请求经主机的 DeepSeek HTTPS CONNECT 转发及显式根 CA 完成，TLS 校验保持启用。DSH 在模拟器内运行，实验载荷与补丁留在本地构建目录。移动发行、真机、Flutter UI 及多会话并发尚待验证。

[原生模块版本锁][dsh-lock] · [原生文件锁加载器][dsh-flock] · [JSONL 首写发布][dsh-jsonl] · [Termux Node 构建配方][termux]

## 后续实施顺序

1. 固定 Android Node、DSH 及依赖版本，建立载荷构建脚本。将三处原型适配收口为可维护的 Android 构建，覆盖模块加载、文件锁和 JSONL 发布。审查原子发布用于会话重写及恢复的其他路径，验证同一会话的写入互斥。评估 `renameat2` 对 Android API 30 的要求及产品最低版本。
2. 把 Android 宿主接入 Flutter 调试构建。宿主管理冷启动、就绪、关闭、持久化目录和凭证。使用稳定的宿主 ID 绑定会话，端口只用于连接。继续用同一个 `DshGatewayTransport` 和 `DshSessionBackend`。
3. 在模拟器验证两会话并发、停止、问答和重启恢复，并记录启动耗时、常驻内存和打包体积。原始实验载荷来自完整 Web profile，包含桌面相关依赖，正式载荷需按启用的工具清单裁剪。

[web]: https://github.com/deepseek-ai/deepseek-harness/blob/4b399c39a6d1479cd84ca591b4d7c88e24d38a96/packages/bundle/web-app/cordis.patch.yml
[controller]: https://github.com/deepseek-ai/deepseek-harness/blob/4b399c39a6d1479cd84ca591b4d7c88e24d38a96/packages/api/session-controller/src/index.ts#L109
[sdk]: https://github.com/deepseek-ai/deepseek-harness/blob/4b399c39a6d1479cd84ca591b4d7c88e24d38a96/packages/bundle/sdk-minimal/README.zh.md
[go-arch]: https://github.com/ccch1mneyyy/dsh-Go/blob/3b286cabaa489d0746e49d3bd816a2dc444369f0/docs/architecture.md
[go-android]: https://github.com/ccch1mneyyy/dsh-Go/blob/3b286cabaa489d0746e49d3bd816a2dc444369f0/app/android/app/build.gradle.kts#L82
[go-ios]: https://github.com/ccch1mneyyy/dsh-Go/blob/3b286cabaa489d0746e49d3bd816a2dc444369f0/app/ios/README.md#L90
[go-release]: https://github.com/ccch1mneyyy/dsh-Go/releases/tag/v1.3.0
[android-exec]: https://developer.android.com/about/versions/10/behavior-changes-10#execute-permission
[dsh-node]: https://github.com/deepseek-ai/deepseek-harness/blob/4b399c39a6d1479cd84ca591b4d7c88e24d38a96/package.json
[node-build]: https://github.com/nodejs/node/blob/v24.22.3/BUILDING.md#android
[node-mobile]: https://github.com/nodejs-mobile/nodejs-mobile/releases/tag/v18.20.4
[dsh-runtime]: https://github.com/deepseek-ai/deepseek-harness/blob/4b399c39a6d1479cd84ca591b4d7c88e24d38a96/python/sdk-runtime/README.md
[dsh-lock]: https://github.com/deepseek-ai/deepseek-harness/blob/4b399c39a6d1479cd84ca591b4d7c88e24d38a96/pnpm-lock.yaml#L27175
[dsh-flock]: https://github.com/deepseek-ai/deepseek-harness/blob/4b399c39a6d1479cd84ca591b4d7c88e24d38a96/native/system/packages/entry/src/flock.ts#L12
[dsh-jsonl]: https://github.com/deepseek-ai/deepseek-harness/blob/4b399c39a6d1479cd84ca591b4d7c88e24d38a96/packages/session/session-persistence-jsonl/src/index.ts#L1415
[termux]: https://github.com/termux/termux-packages/blob/a224e5d63071c6ddc4de3d81163441779c6cc8d7/packages/nodejs-lts/build.sh
