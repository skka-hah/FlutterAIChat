# Standard 与 Labs 双产品架构设计

2026-12-27 · [第一阶段已实施](../plans/2026-12-27-standard-labs-verification.md) · 设计基线 `d456d2b` · [分阶段实施计划](../plans/2026-12-27-standard-labs-implementation-plan.md)

## 1. 产品决定

同一仓库维护两条产品线。**Standard 是能独立使用的 App Agent。Labs 以 DSH Go 的产品形态为参考，逐步提供运行在手机上的 OS Agent。** 两者共享聊天体验和会话协议。产品在构建时确定，会话在创建时选择后端，每次敏感操作都由执行端重新检查授权。

第一阶段交付两种可并存、可独立验证的 Android 产物。把现有 DSH 能力归入 Labs，Standard 在没有任何 DSH 构建输入的机器上也能构建、升级和工作。此时 Labs 仍是内部验证版，尚无完整 Linux、任意脚本执行入口或跨应用操控。商店审核和 Labs 对外分发分别验收。

| 用户任务 | Standard | Labs 第一期 | Labs 后续 |
| --- | --- | --- | --- |
| 自选模型聊天、使用 DeepSeek API、搜索、记忆、文件、Skills | 自研 Agent | 同 Standard | 保持 |
| 生成图表、创建手机小应用、通过系统选择器导入文件 | 沿用应用内能力 | 同 Standard | 保持原授权范围 |
| 与指定 DSH 宿主对话 | 无入口 | 远端连接，选装现有 Android Node 载荷 | 受管理的本机执行环境 |
| 为陌生文件格式写程序、运行、校验和交付 | 仅应用已有工具 | 不增加新的执行权限 | 经隔离的 Linux 工具环境 |
| 跨应用读取界面、填写内容 | 无 | 无 | Android 独立授权，分任务开放 |

“本机”描述 Agent 和工具在哪里执行。使用云端模型时，输入仍可能离开设备。产品必须分别说明模型服务商、运行位置、允许读取的数据和本次外发范围。普通模型设置中的 DeepSeek 与 DSH 后端互不依赖。

## 2. 拆分前的工程与第一期改动

左列记录设计基线 `d456d2b` 的状态，代码链接指向当前文件位置。实施结果见[第一阶段验收记录](../plans/2026-12-27-standard-labs-verification.md)。

| 拆分前 | 第一期改动 |
| --- | --- |
| [启动入口](../../../lib/main.dart)同时负责路由和本地运行时组装。[AppBootstrapScope](../../../lib/bootstrap/app_bootstrap_scope.dart)内部创建唯一的 `ProviderContainer`，首帧后初始化 | 拆薄入口，在该容器创建时注入产品依赖，保留启动顺序。正式构建的路由表排除调试页 |
| [chat_providers.dart](../../../lib/providers/chat_providers.dart)直接引用 DSH，分别处理注册、默认后端和会话能力 | 保留本地默认值。新增可注入的扩展后端解析与状态订阅，覆盖三处选择逻辑 |
| [设置页](../../../lib/pages/settings_page.dart)直接管理密钥、连接与宿主。连接提供者依赖 `kDebugMode` | 把设置组件、[连接管理](../../../lib/labs/dsh/dsh_connection_providers.dart)、密钥存取移到 Labs。普通设置页提供可选区域，不探测 Labs 通道 |
| [Android 构建](../../../android/app/build.gradle.kts)向 `debug` 注入载荷，公共 [MainActivity](../../../android/app/src/main/kotlin/com/skka/ai_chat/MainActivity.kt)用调试标志注册通道 | 分开原生源码、Manifest、依赖和资源。不能以界面隐藏、调试标志或 R8 裁剪作为隔离证明 |
| [pubspec.yaml](../../../pubspec.yaml)把 `config/` 整目录和调试用例列为资源。[Android 交付检查](../../../scripts/ci/package_android.py)只检查指定 APK | 源头排除私有配置，检查最终包、合并清单、插件和编译依赖。开发用配置走单独注入 |
| [会话后端](../../architecture/chat-session-backend-boundary.md)已按会话绑定。现有 [Android 宿主](../../../android/app/src/labs/kotlin/com/skka/ai_chat/AndroidDshHost.kt)直接启动 Bionic Node | 保留当前会话协议、历史与投影。宿主单独演进，不把 Node 子进程当成隔离沙箱 |

已有本地样本中，Android Release APK 没有 Node 载荷，但仍保留 DSH 宿主实现。Android 和 iOS 的本地 Release 样本还含 `config/local_defaults.json`。这些是旧产物的观察结果，不能代表当前提交或已发布的包。第一阶段须从同一提交重新构建并取证。

## 3. 依赖方向与运行时装配

```mermaid
flowchart TB
    S["Standard 入口"] --> Boot["共享启动与聊天界面"]
    L["Labs 入口"] --> Boot
    L --> Ext["Labs 设置、连接与宿主适配"]
    Ext -. "注入实现" .-> Port["扩展后端接口"]
    Boot --> Registry["ChatBackendRegistry"]
    Registry --> Local["LocalAgentSessionBackend"]
    Registry --> Port
    Local --> Loop["TurnHarness 和应用内工具"]
    Ext --> DSH["DshSessionBackend"]
    DSH --> Gateway["指定宿主的 Gateway"]
    Gateway --> Remote["远端 DSH"]
    Gateway --> Node["现有 Android Node 宿主"]
    Gateway -. "后续" .-> Linux["隔离的 Linux 工作环境"]
    Linux -. "结构化请求" .-> Device["独立授权的 Android 操作服务"]
```

图中虚线表示注入关系或未来能力。Standard 的导入图到扩展接口为止。只有 Labs 能提供 DSH 实现。两个产品均不能让远端 DSH、网页或生成的小应用直接调用手机操作服务。

### 3.1 Dart 代码归属

下表为目标布局。已有中立类型留在原位，新增目录只承接实际发生的分离。

| 文件或目录 | 责任 |
| --- | --- |
| `lib/main.dart` | Standard 默认入口。保留现有非 Android 启动和测试调用习惯 |
| `lib/main_labs.dart` | Android Labs 入口，唯一装配 Labs 全部依赖的产品入口 |
| `lib/bootstrap/` | 共享启动、产品装配参数、路由构造和当前 `AppRuntime`。接收注入，不导入 Labs 实现 |
| `lib/providers/chat_providers.dart`、`lib/services/chat_backends/` | 现有公共协议、注册表、本地后端、按会话投影和错误处理 |
| `lib/labs/dsh/` | 移入现有 DSH 连接、协议实现、宿主接口、设置组件和专属凭据访问。按通信、生命周期、展示分文件 |
| `lib/pages/settings_page.dart` | 仅渲染已注入的设置区域。区域为空时不留下标题、分隔和占位 |
| `integration_test/` | 显式选择产品。macOS 远端 DSH 验证走独立测试入口，不把 Labs 装进默认桌面入口 |

**装配契约**

以下为建议的接口形状，实施时优先复用已有 Provider。静态集合只能由产品入口提供。UI 和发送两侧读取同一份会话可用状态。

| 接口 | 谁提供 | 读写边界 |
| --- | --- | --- |
| `ProductComposition` | 两个入口各自创建 | 只读标识、容器覆盖项和可选设置区域。不可从本地设置反序列化 |
| `additionalBackendProvider(id)` | 公共默认空，Labs 覆盖支持的 ID | 返回当前 `ChatSessionBackend?`。注册表按请求读取，UI 订阅。实例销毁时取消流、计时器和连接 |
| `sessionAvailabilityProvider(group)` | 共享会话层，宿主匹配交给后端 | 区分可用、暂未连接、本产品不支持、绑定无效。连接切换时旧结果作废，不能仅靠 `canStop` 等布尔值推断能否发送 |
| `defaultChatBackendIdProvider` | 现有提供者，Labs 可覆盖 | 只决定新草稿。草稿已选外部后端后，提交时再次验证原绑定 |
| `ChatBackendPresentationSink` | 现有会话投影 | 只接受所属会话的历史、预览、状态与交互。没有授予系统权限的接口 |

**调用顺序与约束**

1. 入口交给共享启动函数一组不可变的产品参数，包括产品标识、Riverpod overrides 和可选设置区域。由 `AppBootstrapScope` 合并启动探针与这些覆盖项。禁止再建平行容器。共享服务和 `ChatController` 不持有产品分支。
2. 公共注册表始终包含 `LocalAgentSessionBackend`。沿用 `resolveAdditional` 获得扩展实现，默认返回空。静态的“产品支持此后端”和动态的“连接可用”分别表达。注册表按调用读取当前实例，能力提供者订阅连接变化，避免控制器捕获失效连接。后端 ID 冲突立即失败。
3. `defaultChatBackendIdProvider` 只选择下一份草稿。`chatBackendCapabilitiesProvider` 按当前会话和实际连接计算可用控件。应用启动默认本地，新对话切换不改变当前草稿和历史会话。已选择的外部后端断线时暂停提交，用户可以显式新建本地对话。
4. `ChatBackendCapabilities` 用于呈现。发送、停止、交互、分页、历史、附件入口还要在控制器或后端核验归属。保留 `ChatSessionBackend`、`ChatBackendPresentationSink`、`ChatBackendSessionCreator` 和 `ChatBackendSessionObserver`。不要求外部后端生成本地 turn、event 或摘要。
5. 本地发送继续由 `ChatSendCoordinator`、`AgentRunManager`、每次尝试新建的 `TurnHarness` 负责。共享层不增加第二套规划循环。默认工具注册、临时构造的工具服务、Skills 和模型配置均不能启用 Labs 执行器。

### 3.2 入口与原生变体配对

Android 采用一个产品维度，`standard` 与 `labs` 独立于 `debug/release` 和交付渠道。定义 `P = com.skka.ai_chat`，Standard 的应用 ID 和两个产品的 Kotlin namespace 均为 `P`。后缀仅改变安装身份。

| 变体 | Dart 入口 | 安装身份 | 交付约定 |
| --- | --- | --- | --- |
| `standardDebug` | `lib/main.dart` | `P` | 同包名、同签名的本地调试版本可覆盖升级 |
| `labsDebug` | `lib/main_labs.dart` | `P.labs` | 独立安装，验证 DSH |
| `standardRelease` 分支预览 | `lib/main.dart` | `P.ci` | 现有预览签名及过期策略 |
| `standardRelease` 正式候选 | `lib/main.dart` | `P` | 现有标签、受保护签名与草稿流程 |
| `labsRelease` | `lib/main_labs.dart` | `P.labs` | 第一期只生成未签名内部检查包，不安装、不上传，显式取消默认的调试签名 |

同一个产品的本地 Debug 和正式包可能同 ID 不同证书，不能承诺覆盖安装。两条产品线使用不同应用名、图标和私有数据目录。未来 Labs 正式发行单独管理签名、版本和分发环境。开发机可沿用调试证书，不能用同一调试签名证明调用方身份。

交付白名单只接受表中的 Standard 预览和正式渠道。现有 `androidDelivery=preview/unsigned` 两条路径都拒绝 Labs。`labsRelease` 用独立的无签名配置。若生成 Profile，沿用所属产品的非 Debug 权限和资源限制。Profile、测试变体及未登记组合均不得进入分发链。

- Android 构建脚本显式传 `--flavor` 和 `--target`。Gradle 按实际参与构建的 variant 校验入口，错配或未指定产品的批量任务不得产出可交付包。只允许调试构建使用登记的测试入口。CI 独立复核。`--dart-define`、首选项、远端配置都不能切换产品。
- `src/main` 只含公共宿主。`src/standard` 和 `src/labs` 分别实现同名注册入口。Standard 无操作，Labs 管理 DSH 通道的注册和销毁。`AndroidDshHost.kt`、专属 Manifest、资源和 JNI 归 Labs，依赖使用 `labsImplementation`。不向公共 `debug` 源码集放 Labs 内容。[Android 构建变体](https://developer.android.com/build/build-variants) · [Flutter Android Flavor](https://docs.flutter.dev/deployment/flavors)
- 只在选中的 Labs 任务解析 `DSH_ANDROID_BUNDLE_DIR`。未指定时提供远端连接，指定时核验 ZIP、摘要、ABI、Node 与配套库，错误导致该任务失败。JNI 解压与符号保留选项也要验证作用域。若现有 Gradle 工具无法限定到变体，拆独立 Android 应用模块，不能静默改变 Standard 的打包策略。
- 同一 `pubspec.yaml` 会让两个变体共享 Flutter 插件注册。第一期只共享经过审查的插件。未来有无法按变体裁剪的 Labs 专用插件时，拆分两个薄 Flutter 应用工程与共享 Dart 包，分别维护依赖，不复制聊天业务。
- iOS、Web 和桌面沿用默认入口。不给全平台设置默认 Flavor，不要求现有 Runner 新建同名 scheme。首期交付范围不包括 iOS Labs。

## 4. 会话、连接与数据生命周期

### 4.1 用户看到的状态

Standard 没有 DSH 设置。Labs 在一级设置固定显示“Agent 后端”及新会话默认值，说明当前连接和不可用原因。点开共享底部面板管理远端地址、端内宿主和新会话偏好。选择宿主、启动宿主和改变默认值是三个独立动作。保留原会话的模型选择与草稿，不在聊天顶部增加第二套后端选择器。

连接与验证只在活动行显示持续进度，交给用户决定时停动。关闭面板后能从设置摘要看到实际结果。旧外部会话提示“此版本无法使用该会话的后端”，用户可以返回列表或明确新建对话。不能发送时保留原编辑状态，避免把发送动作解释成停止。按[界面与交互规范](../../../.agents/skills/flutter-ui-design/SKILL.md)复用设置控件与反馈。

| 状态 | 用户能做什么 | 必须阻止的行为 |
| --- | --- | --- |
| 未包含端内载荷、设备不支持或校验失败 | 看见具体原因，可选择远端或本地 Agent | 不下载替代载荷，不声称端内服务已运行 |
| 未连接、启动中、验证中 | 未连接时可配置，处理中可查看进度。验证使用只读请求 | 不提前启用 DSH 新会话，不允许重复启动 |
| 已验证 | 显示宿主类型，用户可开启“新对话使用 DSH” | 不更改已存在会话和正在编辑的草稿 |
| 断线、换宿主、停止或授权失效 | 保留草稿，提示重连原宿主。可显式新建本地会话 | 不自动改投其他后端，不将中断请求再次提交 |
| 本产品不支持已存后端 | 保留会话目录项，说明本版不可用，可另建本地会话 | 不尝试拉起进程，不把不可访问显示成空历史或已删除 |

Labs 的新建偏好和连接令牌沿用进程内语义。冷启动不自动连接或恢复系统动作。断开、切换宿主时清除新建偏好，重新验证后由用户选择。运行中、等待回答或审批的会话必须计入宿主占用，不能只检查当前可见会话。换宿主前明确结束相关任务或取消切换。强制断开时标注结果未知，不能假称远端任务已取消。

连接管理器持有连接代次、宿主身份和订阅。切换时先使旧代失效，再取消订阅和关闭传输。晚到的验证结果、历史页、审批和流式帧都要核对代次与会话。沿用会话删除时的 `chatBackendPresentationGenerationProvider`，连接变化不影响其他本地会话。端内重启通过稳定宿主标识识别原会话，端口变化不能改变归属。

**第一期的信任范围。** Labs 复用现有实验宿主，只在受控环境处理测试数据。其子进程仍能接触同一 Labs 应用身份下的资源。此阶段保证的是两款 App 间的隔离，尚不能把 Labs 内的任意程序视为安全。端内载荷不自动启动，远端连接只接受用户明确配置的宿主，凭据不写入可导出日志。

### 4.2 存储、升级与回退

| 对象 | 归属和规则 |
| --- | --- |
| SQLite、SharedPreferences、模型配置、记忆、Skills、日志、附件、工作空间、小应用数据 | 各产品私有。禁用跨包共享容器、共享 UID 和公共可写根。导入只接收用户明确选取的文件，检查备份、恢复、导出组件和临时文件授权 |
| 本地会话 | 保持 `backend_id=local_agent` 和现有数据库结构。只为本地会话恢复 `ChatTurn`、待决交互、运行槽和草稿，不清理外部会话的恢复记录 |
| DSH 会话 | 应用保存会话目录和不透明的 `backend_session_id`。宿主持有日志、执行和交互。删除目录引用不宣称已删除宿主记录 |
| 旧包中的 DSH 数据 | Standard 不读取旧密钥、不运行旧载荷、不擦除宿主数据。保留绑定和目录元数据，不添加兼容运行时。Labs 独立初始化，不复制旧数据库、凭据或授权 |
| 文件和历史 | 保持 `workspaceId` 的现有语义。展示对话实际关联的文件，不枚举共享目录。Linux 根、App 文件根与 HTML 实例存储均不互相映射 |

**切换包名与升级。** 换用 `com.skka` 前缀后，Android 在独立的沙箱中安装新应用。旧安装中的会话、设置、授权和宿主数据不会自动迁入。保留旧安装和恢复所需的构建输入，跨包迁移另行设计。同包名升级演练只使用签名相同、版本允许覆盖的合成基线。

所有非空未知后端 ID 原样保留。缺少后端 ID 且存在外部绑定属于异常记录，阻止执行。真正无外部绑定的历史本地记录保持现有缺省语义。检查 [会话选择与创建](../../../lib/controllers/chat_session_coordinator.dart)、[发送与交互](../../../lib/controllers/chat_controller.dart)、[启动恢复](../../../lib/repositories/chat_turn_repository.dart) 以及通知、搜索和系统分享入口。启动优先选择可用会话或新本地草稿，禁止把不可用会话的输入搬到新草稿。

## 5. 权限、资源与交付边界

### 5.1 Standard 的能力上限

- 保留联网、按需听写和通知、用户主动选图、拍照、文档、保存、分享，以及交由系统界面确认的日历等能力。按平台核准最终清单。拒绝某项授权时仅停用相应能力。
- Android 两版共用附件面板和图片读取权限。打开时只查询授权状态，点击「开启照片预览」才申请权限。完整或部分授权后只查询系统允许访问的最近 24 张图片，拒绝后仍可系统选图或拍照。共用清单声明 `READ_MEDIA_IMAGES` 和 `READ_MEDIA_VISUAL_USER_SELECTED`，旧版 `READ_EXTERNAL_STORAGE` 限 API 32 及以下。保留 iOS 必需的用途说明。
- 送审前按[Google Play 照片访问规则](https://support.google.com/googleplay/android-developer/answer/16935362?hl=zh-Hans)评估核心用途和系统选择器的局限。用户主动授权和自定义预览本身不能证明广泛读取的必要性。
- 维持 [HTML 小应用](2026-12-27-html-applications.md) 的七类模块上限。工具目录、指南、历史打开、SDK 注入和执行端都受同一限制。原生执行前后复核前台实例、原会话、用户同意和禁用项。`chat.attach` 只追加可编辑草稿。两个产品的 `window.artifact` 均不可获取 Shell、任意宿主通道或手机操控授权。
- Standard 禁止 DSH 客户端、宿主和下载入口、Linux 根文件系统、通用命令执行桥、跨应用读屏及操控服务。无障碍自动化、悬浮窗、录屏服务、全盘访问、安装其他应用等不进入第一期任一产品。后续如需新增，只能在 Labs 逐项评审。普通无障碍语义和朗读继续保留。

### 5.2 默认配置和调试资源

正式包从公开资源清单构建，取消整目录收集 `config/`。示例配置只作示例，不能成为运行时凭据。开发机的 `config/local_defaults.json`、自动化脚本和显式的 `LIVE_LLM_LOCAL_DEFAULTS_PATH` 继续使用原有 schema。开发配置通过仅本地调试可用的加载器注入，不提交、不传入构建日志、不进入可分发包。Web 正式版不从默认相对 URL 探测私有配置。

无默认配置时允许正常首启与手动配置模型。已有选择保持不变。缺少语音、搜索、生图凭据时显示真实可用性，禁止静默切到其他供应商。调试页只注册到调试路由表，同时约束抽屉、初始路径、URI 片段和快捷入口。调试用例沿用 `assets/debug/test_cases.json` 单一来源。Android 可用 Debug 专属生成资源目录与加载器，其他平台仅在本地调试构建注入。按构建模式独立输出，避免只按产品分资源导致 Release 复用残留。

### 5.3 验证证据

| 检查地点 | 可判定的失败 |
| --- | --- |
| Dart 静态依赖和实际启动容器 | 任一 Standard 变体可到达 Labs 实现、后端或设置。任一产品的非 Debug 变体开放调试路由或用例 |
| Gradle 变体及合并清单 | Labs 库、服务、导出组件、权限、共享目录或签名配置进入 Standard。含插件和传递依赖 |
| APK、AAB 和 iOS 产物 | 身份、证书、调试标志、DEX、原生库、资源和插件与对应产物清单不符。不能只凭字符串缺失判断代码已移除 |
| 运行与升级 | 两包串数据、同 ID 会话串回调、跨产品错误投递、未授权工具可执行、旧记录被改写或无法按预期保全 |

检查由 CI 传入期望产品和渠道，拒绝产物自报身份作为唯一证据。记录提交、工具链、包名、版本、摘要、证书指纹、依赖和权限差异，不记录令牌、用户文本、绝对路径或真实配置。签名后的成品再核验一次。第一期只沿用现有 Standard 发布链。未来选择其他商店或格式时，按实际交付格式复核。

## 6. OS Agent 的后续边界

[此前端内可行性调研](2026-11-24-dsh-embedded-feasibility.md)与 [Android 宿主验证记录](../plans/2026-11-28-dsh-android-host-plan.md)证明了端内会话可行。参考的 [DSH Go 架构](https://github.com/ccch1mneyyy/dsh-Go/blob/3b286cabaa489d0746e49d3bd816a2dc444369f0/docs/architecture.md#L175-L218) 将 PRoot、Ubuntu 和 Node 用于 Linux 用户空间，另有[原生手机执行路径](https://github.com/ccch1mneyyy/dsh-Go/blob/3b286cabaa489d0746e49d3bd816a2dc444369f0/docs/architecture.md#L320-L331)。本项目借鉴职责划分，自行验证运行环境、兼容性和发行许可。

### 6.1 运行环境

1. 保留现有 Gateway 和会话协议。把环境安装、完整性校验、启动、健康检查、停止、升级回退交给 Labs 宿主管理。使用“未安装、核验中、就绪、运行中、停止中、失败”状态，失败可重试，重复操作幂等。拒绝把远端 URL 当成本机身份。
2. **先验证强隔离，再接受模型生成的程序。** 普通子进程与宿主共享权限。PRoot、独立目录和不同端口均不能单独保证数据隔离。优先验证独立应用 UID 的执行宿主，或有同等强制边界的受限运行环境。评估独立安装成本。不能证明阻止读取宿主密钥、历史和其他任务时，只运行固定的测试程序。[Android 应用沙箱](https://source.android.com/docs/security/app-sandbox)
3. 在项目当前目标 SDK 下比较现有 Node 加受控工具集与 Linux 用户空间。后者需验证进程执行、包管理、文件语义、ABI、内存、耗电、升级和端侧体积。原型的低目标 SDK 不能直接当作可复用的发布配置。保留 Standard 的目标 SDK。遇到系统限制时调整运行方案。[Android 可执行文件限制](https://developer.android.com/about/versions/10/behavior-changes-10) · [代码完整性建议](https://developer.android.com/privacy-and-security/risks/dynamic-code-loading)
4. 运行环境只见任务显式导入的输入与配额内输出。代码、持久工具环境、每会话工作区、临时文件、导出结果分开管理。禁止默认挂载 App 根、记忆、其他会话或设备存储。经校验的结果沿现有文件服务返回。安装依赖、网络外发、持久化和删除分别授权，默认禁止未声明的网络访问。做不到强制限制时不开放相应执行模式。

### 6.2 Android 设备操作

手机操作服务与 Linux 任务之间只交换有限的结构化动作。持有高权限的一方独立校验真实调用方、已授权任务、目标、数据和时限。不可把本地 Gateway 的令牌、模型输出、普通工具的“始终信任”或 DSH 的一次审批直接兑换成系统权限。

| 请求与回执 | 执行规则 |
| --- | --- |
| 调用者、产品、后端、宿主、会话、执行代次、一次性请求 ID | 由可信宿主绑定上下文，校验调用身份与作用域。重复请求不得重复产生副作用 |
| 动作类型、目标应用、可见参数、数据去向、到期条件 | 只接受已登记动作。先展示用户可核对的效果，确认后再次读取目标状态。变更、过期、撤权、锁屏或停止均拒绝 |
| 结果、状态证据、失败原因 | 分开记录拒绝、取消、已发起、已验证完成和结果未知。断线后不自动重放，禁止声称未知操作成功 |

沿用非模态决策面板展示任务与审批。屏幕文字、网页和脚本输出均视为不可信数据。默认不外发整屏、验证码和个人通信。首批任务排除支付、登录凭据、权限变更和不可逆动作。用户能随时停止，撤销后排队动作失效，迟到结果不能继续驱动下一步。记录最少量脱敏审计信息。

两条产品线分别做渠道评审。Google Play 对自主使用无障碍服务有明确约束，Apple 对运行时代码、原生能力暴露、数据共享另有要求。双包只能解决工程隔离，不能保证审核结果。[Google Play 无障碍服务政策](https://support.google.com/googleplay/android-developer/answer/10964491) · [Apple 审核指南](https://developer.apple.com/app-store/review/guidelines/)

## 7. 需要实测后决定的事项

| 问题 | 决策时点 | 证据不足时的处理 |
| --- | --- | --- |
| 共享 Flutter 工程能否完整排除 Labs 插件及其原生打包设置 | 第一期第一次双变体构建 | 拆薄应用壳，保持共享业务和会话协议 |
| 旧开发包用户是否需要跨包迁移端内会话 | 移除原安装前 | 保留原包和数据，另行评估用户主动导出与导入 |
| Labs 采用哪种 Linux 技术、是否需要单独安装执行宿主 | 第三阶段原型评审 | 继续使用受控的 DSH 宿主，不宣称已有通用 Linux |
| 首批手机动作、支持机型、公开发行渠道及签名 | 设备实测和发行评审 | 保持内部测试，不影响 Standard 发布 |
