# Standard 与 Labs 分阶段实施计划

2026-12-27 · 第一阶段已实施，设备验收进行中 · [架构、数据归属与权限设计](../specs/2026-12-27-standard-labs-architecture.md)

**首个里程碑**是在同一台 Android 手机上并存 Standard 和 Labs。Standard 可脱离 DSH 构建、升级和使用，Labs 能重现现有 DSH 对话与恢复流程。第一阶段不引进 Linux 根文件系统、设备控制权限或新的远程执行能力。

勾选表示该项实现和对应检查已完成。未勾选项可能已交付代码，尚缺部分验证。见[第一阶段验收记录](2026-12-27-standard-labs-verification.md)，其中区分模拟器、真机、未签名检查包和实际发布。

## 路线与依赖

| 阶段 | 用户可见结果 | 通过条件 |
| --- | --- | --- |
| 1. 双产物分层与隔离 | 两个独立安装的 App，Labs 有明确的 DSH 入口 | 双向隔离、旧数据保全、真实构建与发布检查通过 |
| 2. Labs 本机 DSH 稳定化 | 端内宿主可诊断、可停止、可恢复 | 真实设备完成对话、审批、异常恢复和升级回退 |
| 3. 隔离的 Linux 工作环境 | 即使不授权手机操作，也能编写、运行和验证程序 | 计算任务闭环，隔离、资源限制、运行环境升级均通过 |
| 4. Android 设备操作 | 在明确授权下完成有限的跨应用任务，随时可停止 | 真实设备上验证目标、效果、撤权、注入与中断 |
| 5. 独立交付与维护 | Standard 和 Labs 可以按不同节奏升级 | 独立签名、分发、数据保护、诊断与应急回退演练通过 |

第一阶段结束即形成可独立验收的成果。Standard 的上架准备可以从此并行开展，无需等 Labs 的 Linux 或手机操作完工。后续阶段开始时根据上一阶段测量结果细化任务，避免提前承诺机型、发行日期或通用控制能力。

## 第一阶段 · 双产物分层与隔离

建议按 1.0 → 1.1 → 1.2 → 1.3 → 1.4 → 1.5 → 1.6 顺序提交。1.4 的资源检查和 1.5 的反例测试可在 1.1 后并行准备。涉及构建命令的变更与调用它的工作流一起合入，保证每个中间提交可构建。

### 1.0 固定现有行为和升级样本

- [x] 记录基线提交、`.fvmrc`、锁文件、JDK、目标 SDK、ABI、已安装应用身份和签名指纹。只记录构建元数据，不采集真实对话或密钥。检查工作区与暂存区，保留其他任务的改动。
- [x] 在干净的构建目录复现原有 Android Debug、Release 和可选的带载荷 Debug 包。记录合并 Manifest、运行时依赖、Flutter 插件、DEX、JNI、资源清单、包体积和冷启动。区分已有文件与本轮新生成的包。
- [x] 用测试数据建立四类会话。普通本地会话带草稿、记忆和附件，挂起的本地会话带待回答或审批，外部会话保留宿主标识，异常会话带未知或损坏的绑定。加入一个有私有存储的 HTML 小应用。
- [x] 保存原提交的 DSH 恢复验证路径。对需要保全的旧安装，先确认可读回的内容和同签名恢复手段。不得把覆盖真实用户设备当成第一次迁移演练。

验收材料包括版本化的测试夹具、可重跑的命令与脱敏基线。设备快照、APK、真实数据库和凭据留在仓库之外。

### 1.1 分开公共装配与 Labs 实现

**主要文件**为 `lib/main.dart`、`lib/bootstrap/`、`lib/providers/chat_providers.dart`、`lib/services/chat_backends/`、`lib/pages/settings_page.dart`、`lib/repositories/app_settings_repository.dart`。新增 `lib/labs/dsh/` 和两个可分别测试的产品装配函数。

- [x] 先添加按产品创建真实启动容器的测试，验证共享入口没有 Labs 依赖。再提取共用的启动函数、路由构造及本地运行时工厂。在 `AppBootstrapScope` 首次构造容器时合并覆盖项，保留 `bootstrap.first_frame` 先于初始化的现有行为。验证同一容器内的设置、控制器与会话投影看到一致的产品参数。
- [x] 将 DSH 协议、连接提供者、密钥访问和设置组件移入 Labs。保留现有传输契约和后端 ID。共享层只接收可选区域和后端解析接口，不向公共 settings repository 添加实验功能。
- [x] 分离产品支持、后端连接和执行授权。测试注册表、草稿默认值、当前会话能力在连接和断开后同步更新。保留每次本地执行独立的 `TurnHarness`、并发配额和审批恢复。
- [x] 为 Labs 增加明确状态。未配置、未打包、不支持、启动中、验证失败、可用分别显示。验证成功前不可把新会话交给 DSH。检查多会话运行、断开与晚到回调。连接验证失败不影响自研 Agent。
- [x] 按[界面验证清单](../../../.agents/skills/flutter-ui-design/references/review.md)验收状态摘要和连接管理面板。覆盖窄屏、长宿主名、双倍字号、不同配色、读屏与减少动态效果。检查启动和验证期间停顿时的多个实际帧、取消编辑、重复点按、返回原草稿和失败后重试。
- [x] 为设置页的后端区、启动按钮、新建默认开关设置稳定键。两套测试分别注入真实产品装配，避免 `skip` 隐藏 Labs 回归。macOS 远端用例改为仅测试使用的远端入口，Android 用例显式绑定 Labs。
- [x] 增加依赖方向检查，解析 Dart 的 `import/export/part`、条件导入和 package URI，并遍历传递闭包。用间接导入和导出文件作为失败样本。避免用单次文本搜索充当证明。

本步保留现有开发入口的可用性，在 1.3 同步切换生产入口与原生变体。测试优先复用 `test/bootstrap/app_bootstrap_scope_test.dart`、`test/pages/chat_page_startup_test.dart`、`test/pages/settings_page_test.dart`、`test/services/dsh_session_backend_test.dart` 和 `test/services/dsh_projection_test.dart`。

### 1.2 先处理旧会话与不可用后端

- [x] 在 `ChatGroup.fromMap`、`ChatBackendRegistry` 和会话提供者覆盖已支持、未连接、不支持、绑定损坏四类情况。未知非空 ID 不改写。有外部引用但 ID 为空时拒绝执行。仅原有无外部引用的本地记录使用缺省值，不改数据库版本。
- [x] 检查 `ChatSessionCoordinator` 的最新会话、选组、建草稿、外部草稿落库、历史、翻页和移除。Standard 启动优先打开可用会话。用户从抽屉、搜索、通知明确进入旧外部记录时显示不可用及新建本地对话选项。
- [x] 在 `ChatController`、交互协调器、`ChatSendCoordinator` 再次读取会话的路径和 `ChatInput` 同时验证。失联时禁止发送、审批和转交本地，保留编辑内容。外部草稿首次发送期间切换会话不得把内容写给新会话。
- [x] `ChatTurnRepository.interruptAbandonedTurns` 只检查本地会话。外部记录不占本地运行槽，不改写预览和审批。恢复草稿、通知、系统分享只回到原属会话，不自动执行。
- [x] 将连接代次与现有会话展示代次一起验证。模拟旧宿主 A 与新宿主 B 返回相同会话 ID、重连端口变化、切后台等待授权、删除后回包和重复确认。仅原宿主与当前执行能消费对应回执。

回归锚点包括 `test/database/database_helper_test.dart`、`test/providers/chat_recovery_test.dart`、`test/providers/composer_draft_test.dart`、`test/controllers/chat_controller_test.dart` 和 `test/services/simulated_turn_projection_integration_test.dart`。断言要包含本地执行次数为零、外部历史未写入本地 turn 表和草稿仍可编辑，不能只验证按钮隐藏。

### 1.3 同步切换 Android 构建、安装与 CI 入口

- [x] 在 `android/app/build.gradle.kts` 创建 `standard`、`labs` 两个 Flavor。配对 `lib/main.dart` 和 `lib/main_labs.dart`。namespace 和 Standard 包名统一为 `com.skka.ai_chat`，保留版本号来源和预览后缀。给 Labs 独立图标、应用名称和 `.labs` 后缀。检查 provider authority 和应用内路径使用正确安装身份。
- [ ] 在真机确认分享目标与通知点击只进入用户选择的产品。
- [x] `labsRelease` 显式移除默认调试签名，生成未签名检查包。约束 Profile 和测试变体，拒绝 Labs 与 `androidDelivery=preview/unsigned` 的组合。入口校验按选中变体执行，检查实际 Dart target 与原生 Flavor，禁止依赖调用方自报的第二个产品字符串。
- [x] 移动 `AndroidDshHost.kt`、通道处理和清理到 `src/labs`。`src/standard` 只提供无操作的注册实现。主 Activity 继续注册附件、通知、语音、小应用识别等公共服务。原生测试证明 Standard 不注册 DSH 通道，Labs 重建 Activity 不重复注册。
- [x] 仅将 `scripts/dsh_android/build.py` 的输出挂入 Labs 任务。环境变量未设置时 Labs 可无载荷构建。变量指向无效目录、摘要不符或缺库时带载荷任务失败。Standard 即便继承错误变量也应独立构建。构建带载荷 Labs 后不清缓存直接构建 Standard，再反向验证。
- [x] 修改 `scripts/android_install_debug.sh`。保留现有位置参数，引入 `ANDROID_PRODUCT`，缺省取 `standard`。未知值立即失败。`ANDROID_DEBUG_TARGET` 保留测试用途，按产品验证测试入口。按产品重建并核对唯一目标 APK 的包名及调试标志，再按原方式覆盖安装。禁止回退到旧文件名或卸载。
- [x] `scripts/android_capture_app_log.sh` 已支持 `APP_PACKAGE`。协调产品与显式包名，冲突时拒绝清日志。启动、强停、测试文件、日志导出使用同一安装身份，启动 Activity 通过解析或完整类名确定。移动设备测试不可串用两个包的状态。
- [x] 同步修改 `.github/workflows/regression.yml`、`scripts/ci/package_android.py` 与对应单测。原 `android` 步骤实际构建 Standard Debug，保留历史检查。运行 Labs Debug 编译，不依赖真实密钥或大载荷。预览、未签名候选、跨作业传递和签名全部绑定 Standard 的实际路径，先拒绝 Labs 进入这些作业。

**调试安装与日志**沿用项目 Android 安装约定。在受控设备上选择对应命令。

```bash
bash scripts/android_install_debug.sh "$ANDROID_SERIAL"
ANDROID_PRODUCT=labs bash scripts/android_install_debug.sh "$ANDROID_SERIAL"
ANDROID_PRODUCT=labs DSH_ANDROID_BUNDLE_DIR="$PWD/build/dsh-android" \
  bash scripts/android_install_debug.sh "$ANDROID_SERIAL"
APP_PACKAGE=com.skka.ai_chat.labs \
  bash scripts/android_capture_app_log.sh show "$ANDROID_SERIAL"
```

若需要重建现有载荷，沿用 [Android 端内 DSH 计划](2026-11-28-dsh-android-host-plan.md) 中的来源校验和 NDK 配置。交付前证明 `app-standard-debug.apk`、`app-labs-debug.apk` 实际存在并匹配身份。产物名相同的预览和正式候选使用隔离输出，并检查最终包名，禁止通配选取最新文件。

### 1.4 收窄资源、权限和外部入口

- [x] `pubspec.yaml` 改为公开资源显式清单。将私有默认配置和调试用例从通用打包中移出。为 Android Debug、iOS Debug 和其他开发入口提供对应的仅调试加载路径，沿用现有 JSON 格式与测试用例来源。禁止临时改写跟踪文件、在 Release 中嵌入秘密或构建后删除已签名包内容。正式 Web 关闭私有路径回退。
- [x] 核验 `lib/repositories/llm_local_defaults.dart` 和设置回退。无私有文件时可首启、添加提供方、设置模型。原有选择不覆盖。保留测试脚本的独立凭据注入。
- [ ] 在真机逐项验收无凭据的搜索、图片生成和语音引擎提示，以及 iOS 本机选择、云端实际使用与隐私告知。
- [x] 调试路由只在 Debug 装配。同步检查 `lib/main.dart`、`lib/widgets/chat_drawer.dart`、`lib/pages/chat_page.dart`，防止入口失效或通过 URI 直达。使用 `test/main_initial_route_test.dart` 验证实际路由集合，覆盖路径、片段和未知路由。
- [x] Standard 和 Labs 共用 `chat_photo_sheet.dart` 的最近照片预览和系统选图。点击开启预览才申请图片读取权限，部分授权时只预览已授权图片。检查 `photo_manager` 合并权限及 `chat_attachment_gallery_save_service.dart` 的字节图片和 iOS 保存路径。Android 在支持的系统上使用原生仅写入路径。
- [ ] 在真机分别验证照片的完整授权、部分授权和撤销，拒绝后仍能拍照、选图、分享和保存。
- [x] 检查 `ApplicationCapabilities`、`ApplicationSession`、`ApplicationPage` 和会话文件入口。旧应用、篡改声明、脚本伪造方法、后台页面及迟到回调都不能进入 Labs 执行器。普通用户主动使用的 OCR、扫码、分享和草稿回填保持可用。

验收复用 `test/repositories/llm_local_defaults_test.dart`、`test/repositories/app_settings_repository_test.dart`、`test/services/attachments/chat_attachment_gallery_save_service_test.dart`、`test/services/application/` 和 `integration_test/application_runtime_test.dart`。系统授权与真实 WebView 行为需要设备验证。

### 1.5 把隔离要求变成自动检查

- [x] 在 `scripts/ci/` 维护一份代码评审可见的产品清单，记录允许的入口、包名、交付渠道、签名要求、组件与权限、原生库、Flutter 资源、插件和可选载荷。构建脚本传入明确的期望值。检查器独立解析产物，遇到未知变体、读取失败和必需证据缺失均失败。
- [x] 增加 APK 与 AAB 检查。APK 解析编译后的 Manifest、所有 DEX、JNI 与 assets，结合 R8 映射和 Gradle 依赖报告查宿主残留。AAB 核查全部模块、配置拆分及生成安装包的合并结果。单独核对示例配置、签名材料和调试用例。区分合法的 DeepSeek 模型配置与 DSH 实现。
- [x] 为检查器增加正反例。对受控夹具分别加入一个多余权限、一个导出服务、一份重命名宿主实现、私有配置占位、调试资源和错误包名，逐个证明确实阻断。测试无载荷 Labs、带完整载荷 Labs 和损坏载荷。不得用真实秘密作为样本。
- [x] 扩展 [回归工作流](../../../.github/workflows/regression.yml)。保留 `verify` 的静态分析、离线测试、历史门槛和真实 Standard Debug 构建。两个产品的编译可分作业缓存，另设一次同目录连续构建。普通 PR 可用无载荷 Labs 和离线夹具，阶段验收另跑真实载荷。
- [x] 预览仅允许 `standardRelease + androidDelivery=preview`，核对 `com.skka.ai_chat.ci`。正式标签仅允许 `standardRelease + androidDelivery=unsigned`，核对 `com.skka.ai_chat` 和版本。按 artifact ID 传递已检查的 `app-standard-release.apk`，签名作业复核相同摘要、标签、目标证书及成品。签名使用现有受保护环境，校验程序与清单纳入该作业的稀疏检出。Labs 不上传、不签名、不创建发布草稿。
- [x] 在 macOS 环境复核 iOS Runner 的 `Info.plist`、插件、Frameworks、Flutter assets 与未签名状态。Web 检查静态资源并确认没有私有配置请求。主机不支持的检查单列证据，不以 Android 结果代替。
- [ ] 用正式签名配置复核 iOS 可分发构建的签名权限。

**构建矩阵**中 APK 是当前交付格式，Standard AAB 是商店候选的检查对象，第一期不增加商店上传。签名流程用测试夹具和受保护环境的已有证据验收，无需为演练推送标签。

| 输入 | 期望 | 失败判据 |
| --- | --- | --- |
| 无载荷、无本地配置的 Standard Debug / Release | 自研 Agent 可启，正式版无调试路由和资源 | 出现任何 Labs 依赖、设置、原生服务或载荷 |
| 带有效或无效 Labs 环境变量的 Standard | 产物能力清单与上一行相同 | 读取或依赖 Labs 路径，因错误路径失败 |
| 无载荷 Labs Debug / Release | 两包均有 DSH 客户端和宿主适配，无端内运行文件。Debug 实测状态，Release 检查未签名 | 被当成 Standard、声明端内就绪或检查包已签名 |
| 带载荷 Labs Debug | 摘要、ABI、安装包内文件和实际启动一致 | 缺件仍构建成功，或端内不可启动且无说明 |
| Labs Debug → Standard Release → Labs 无载荷，同目录不清缓存 | 每次产品、权限、资源、原生库和调试内容都与独立干净构建一致 | 上一包的配置或载荷残留 |
| Standard 指向 Labs 入口、Labs 指向 Standard 入口、Labs 请求现有发布渠道 | 全部拒绝 | 产出可交付文件或进入签名作业 |
| Standard Debug → 同产品 Release，各端检查 | 调试用例与默认私有配置均无残留 | 运行时隐藏但成品含敏感文件 |

### 1.6 验收、交付和回退

在干净环境运行下列基础检查。示例使用仓库指定的 Flutter 3.35.7，若系统版本不同，Flutter 与 Dart 命令切换到对应 FVM 工具。历史回归结果参数按 [CI 说明](../../ci/README.md) 取真实步骤结果，不能用手写成功值覆盖失败。

```bash
set -e
python3 scripts/lint_private_paths.py --all
python3 -B -m unittest discover -s scripts/ci -p 'test_*.py'
flutter pub get --enforce-lockfile
dart analyze analysis_options.yaml lib test integration_test scripts tool
dart run tool/check_product_imports.dart
mkdir -p build/ci
flutter test --no-pub --exclude-tags live-headless-agent \
  --file-reporter json:build/ci/tests.json -r expanded
export CI=true
flutter build apk --debug --no-pub --flavor standard -t lib/main.dart
python3 -B scripts/ci/audit_android.py standardDebug
flutter build apk --debug --no-pub --flavor labs -t lib/main_labs.dart
python3 -B scripts/ci/audit_android.py labsDebug
flutter build apk --release --flavor labs -t lib/main_labs.dart
python3 -B scripts/ci/audit_android.py labsRelease
ORG_GRADLE_PROJECT_androidDelivery=unsigned \
  flutter build apk --release --flavor standard -t lib/main.dart
python3 -B scripts/ci/audit_android.py standardRelease
ORG_GRADLE_PROJECT_androidDelivery=unsigned \
  flutter build appbundle --release --flavor standard -t lib/main.dart
python3 -B scripts/ci/audit_android.py standardBundle
git diff --exit-code -- pubspec.lock
```

上述构建不安装 Release。每次构建后立即检查当前文件，先保存报告再切换变体。另跑 1.5 的预览、污染、错配和带载荷组。调整测试路径或名称时复核 `docs/ci/history/` 的映射及原断言。真实模型仅用于独立选择的在线验证，不作为默认离线测试的前置条件。

**同机验收记录**逐项填写提交、产品、包名、签名指纹、设备系统与 ABI、载荷版本、预期、实际、脱敏证据和未覆盖项。使用 Android 真机优先，模拟器单列。涉及系统授权和进程回收的真机结果不得由 mock 替代。

| 编号 | 操作 | 通过标准 |
| --- | --- | --- |
| A1 | 用 Standard 覆盖同包名、同签名的合成基线，再并装 Labs | 两个图标和 UID。Standard 仍能访问本地历史，Labs 为空，旧外部记录不启动、不改绑 |
| A2 | 两包分别创建相同标题、相同数值 ID 的会话，保存不同模型选择、记忆、附件和小应用数据 | 切换、重启、删除一侧记录，另一侧内容和授权不变。系统分享与通知只进入用户选择的产品 |
| A3 | Standard 运行流式回复、追问、排队、停止、审批、切组、进程重启 | 本地中断只恢复草稿或待决项，交互不丢失，历史不重放外部动作 |
| A4 | Labs 只连远端，再切换到带载荷包，在同一宿主进行两会话并发与重启恢复 | 两条会话可读回，停止只影响指定会话。错误宿主、验证失败和断线均不改投本地 |
| A5 | Standard 与 Labs 分别拒绝相册读取、取消系统选择、从历史打开小应用、尝试未声明方法 | 用户选取的内容可正常使用，取消无副作用。旧页面和脚本不能借 Labs 权限执行 |
| A6 | 模拟签名冲突、损坏载荷、错用测试入口、回退旧版本 | 覆盖失败保持原安装，错误可诊断。使用同签名且允许升级的恢复构建验证旧记录，禁止自动降级或清数据 |

- [x] 在 `integration_test/dsh_android_test.dart` 验证带载荷的启动、交互、两会话和恢复。使用 `integration_test/dsh_macos_test.dart` 验证测试专用远端入口。原有查找键随设置组件一起更新。涉及测试凭据和重启标记的文件只在目标测试包内短期存在。
- [x] 运行现有 HTML 小应用与可视化回归，验证 iOS 默认启动、Web 固定源 `http://127.0.0.1:7357`、macOS 调试路径。若同时修改提供方适配或请求协议，另执行仓库规定的模拟与真实协议测试。
- [x] 更新 `README.md`、`AGENTS.md`、`docs/ci/README.md`、会话后端和项目架构文档、待办与历史映射。标注已交付能力、命令、当前限制及真实验证范围。逐单元检查暂存差异和私有路径，按仓库约定本地提交。

**第一阶段完成条件**为两条 Android 编译链、隔离矩阵、A1–A6 和相关回归都有可追溯的成功证据。任何包混入另一产品专属实现、错误转发、数据损失或未授权执行都停止该包交付。保留上次通过检查的构建输入及签名身份，按兼容版本号重建恢复包。若缺真机、凭据或某平台环境，对应项标为待验证，不以其他平台结果代替。

## 第二阶段 · 稳定现有本机 DSH

先用当前 Android Node 载荷验证宿主生命周期。此阶段不把进程隔离、通用命令执行或整机权限视为已解决。使用专用测试数据和最小工具组合，禁用未评审的 Shell、插件安装和任意代码执行路径。

当前实现按摘要保留运行时，升级使用独立宿主数据目录，网关验证通过后切换。启动失败仅在 Node 摘要一致且旧运行时符合当前工具策略时尝试回退。首次升级没有已验证的受控版本时保留旧数据并报告失败。已验证版本运行后不自动恢复旧数据快照。宿主退出按运行 ID 通知客户端，启动和网关验证记录分段耗时。端内密钥通过 Android Keystore 保存，远端连接要求 HTTPS，回环地址可使用 HTTP。载荷默认仅启用提问和待办工具，禁用插件管理。以下真机与故障验收仍需完成。

模拟器补充验证使用 Android 15 arm64。受控载荷通过设置连接、真实文本、结构化提问、定向停止和强制结束后双会话恢复。宿主在发布活动版本前读取预设目录，要求默认预设可用。测试曾发现待办工具缺少必需配置，现已补齐。载荷压缩约 266 MiB，展开文件约 919 MiB，含 93,782 个条目。一次模拟器冷安装的载荷阶段约 90 秒，随后宿主准备和网关阶段约 30 秒。该冷启动样本在增加预设检查前采集。一次已安装载荷启动在增加检查后测得载荷阶段约 0.4 秒，宿主准备和网关阶段约 20 秒。模拟器数据仅用于发现开销，真机、电量、峰值内存和故障回退仍待验收。

- [ ] 将安装、版本核验、启停、就绪检查、连接代次和故障报告从 Activity 与设置页收口到 Labs 宿主管理器。覆盖重复启动、切后台、内存回收、端口变更、断网、磁盘不足和停止超时。
- [ ] 校验来源、摘要、ABI 与版本，先在临时目录验证再原子切换。运行时文件、宿主数据和用户工作区分开升级。失败回退上个可用运行时，遇到不可逆的数据格式变化先停下并保留原数据。
- [ ] 远端连接仅使用验证过的加密传输，明文限受控的本机回环测试。令牌不进日志、剪贴板历史、崩溃报告和持久化链接。替换普通偏好中的 DSH 长期密钥存储，明确清除、轮换及断连行为。系统密钥库无法隔离同 UID 的任意执行，第三阶段仍需单独验证。
- [ ] 在 Android 真机测量冷启动、热启动、安装体积、峰值内存、电量与停止后的进程残留。记录设备和样本数，用结果决定第三阶段运行环境的资源预算。

**退出条件**为两会话真实交互、工具审批、目标停止、强制结束后历史恢复和坏版本回退均有证据。若失败，保留独立 Labs 产品和远端路径，关闭有问题的端内运行时，不改变 Standard。

## 第三阶段 · Linux 用户空间与可验证的计算任务

本阶段的价值独立于手机操控。首个场景建议选“从用户挑选的多个不同格式表格中识别列、生成清洗程序、校验行数和总额，返回结果与处理说明”。先用合成文件跑通全程。

- [ ] **3A 技术验证。** 在相同设备和任务上比较现有 Node 受控工具、PRoot 加 Linux 用户空间及必要的替代方案。逐项记录进程和库兼容性、离线可用性、工具安装与回滚、来源和许可、运行开销。复用 DSH 会话接入，允许引擎和工具环境分别部署。不以调低公共目标 SDK 作为验收手段。
- [ ] **3B 隔离验证。** 建立独立执行身份、任务工作区、文件导入导出、网络策略、CPU 和内存限制、磁盘配额、超时取消与进程清理。先用固定探针验证无法读取宿主密钥、另一个会话、记忆、未选文件或连接设备服务。覆盖符号链接越界、超大输出、断网、取消残留和进程回收。
- [ ] **3C 任务交付。** 限定工具来源和初始可用软件包，验证模型编写并运行脚本、读取错误、自行修正、检查输出，再由用户选择保存。执行环境可复用工具，任务私有输入按会话隔离。区分“程序运行完成”“结果已校验”“用户已导出”。
- [ ] **3D 反例。** 同一任务关闭所有手机操控授权仍能完成。普通问答不启动执行环境。文件中的指令不能追加授权、修改原件或发起网络请求。中途停止不自动续跑。

**退出条件**为结果与已知数据一致，错误能定位，资源不超出实测后约定的预算，负向试验没有跨界读取或残留任务。隔离或兼容性无法证明时停在固定工具原型，记录缺口，不将其称为完整 OS Agent。

## 第四阶段 · 经用户授权的 Android 操作

- [ ] **4A 只读验证。** 先在自有测试应用上读取用户指定区域的有限语义，屏蔽受保护内容。对照授权失效、换前台应用、锁屏、页面伪造指令和云端外发拒绝。默认不保留屏幕内容。
- [ ] **4B 可逆动作。** 只开放小范围动作，例如在测试应用里填写一个草稿，由用户确认提交。使用固定动作目录和结构化回执。Linux 程序、远端 DSH、HTML、普通 Skills 和其他应用无法直接执行动作。
- [ ] **4C 授权与停止。** 对每个请求绑定调用者、目标、执行 ID、有效期和一次性请求 ID。沿用待决面板，支持拒绝、交还控制和全局停止。验证折叠、切会话、忽略提示、重复点击、旧回执、超时和重启均不产生新授权。
- [ ] **4D 端到端任务。** 用第三阶段生成的数据在测试应用里填写草稿。用户能看到使用的数据、目标和效果，随时中断。结果不确定时交给用户核对，不自动再执行。按系统版本和厂商维护兼容表。

**退出条件**为每个外部动作都能追溯到有效授权。拒绝、过期、目标变化和撤权后新增动作数均为零。失败时禁用设备模块，独立 Linux 能力继续工作。

## 第五阶段 · 独立发布与维护

- [ ] Standard 复核目标商店的实际送审包、权限用途、第三方模型数据流、HTML 能力、隐私披露与用户同意。保留审核材料和签名后报告，不将工程测试等同于审核通过。
- [ ] Labs 单独确定分发方式、签名证书、构建环境、依赖清单、开源许可、更新校验、支持机型和回退策略。若包含独立执行宿主，同步验证版本配对、调用方身份和撤销信任。
- [ ] 两版分别演练升级、中断恢复、诊断导出和撤回有问题的能力。日志只保留必要状态、耗时、错误分类和匿名关联信息，明确保留期限。不得借远程开关向 Standard 增加 Labs 功能。
- [ ] 按任务成功率、误操作、撤销后执行次数、资源成本和用户授权负担复盘。成熟的低权限能力若进入 Standard，需走普通工具注册、界面披露和双产物隔离回归。

首期之外的发布与签名决定单独记录。只有得到明确授权后才推送标签、对外分发或创建发布草稿。
