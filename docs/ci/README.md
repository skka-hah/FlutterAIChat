# 历史故障与回归检查

[Regression checks](../../.github/workflows/regression.yml) 在推送、拉取请求、合并队列和手动触发时运行。只要有一条已登记的测试未成功执行，即使其他检查仍可覆盖 90% 的记录，任务也会失败。

## 审计范围

以开始审计时的 `513f713` 为主线快照，使用 `git log --all` 查看当时本地可见的 991 个提交，包括其他分支。排除 47 个合并提交后，944 条提交记录按标题整理为 563 组线索。相同标题只用于初筛，结合提交说明、实际改动、旧测试和现有断言核对。同一故障的镜像提交、修复和补测合并计数。一个提交同时解决多个可独立复现的问题时，分别列出。单纯的功能新增、样式偏好、依赖升级和重构不计入分母。审计时未找到可补充的仓库 Issue。

首批清单记录了 251 个提交中的 209 个可辨识故障。表中“有检查”表示现在有针对该故障的断言通过，或者相应的类型检查、构建、路径检查通过。原始记录不足、入口已移除或只能间接验证的情况保留在分母里。

| 清单 | 历史故障 | 有检查 | 缺口 |
| --- | ---: | ---: | ---: |
| [应用、资源和调试](history/app.tsv) | 22 | 20 | 2 |
| [会话和消息](history/chat.tsv) | 57 | 56 | 1 |
| [协议、工具和持久化](history/runtime.tsv) | 83 | 81 | 2 |
| [渲染和交互](history/visuals.tsv) | 47 | 43 | 4 |
| 合计 | 209 | 200 | 9 |

**首次映射率为 95.7%**。192 条由离线测试保护，6 条由静态分析保护，另有 Android 构建和私有路径扫描各 1 条。统计按故障计数，单个测试可以验证多个行为。计算时用整数比较，避免四舍五入掩盖低于 90% 的结果。

历史版本只做了抽样回放，不能据此断言 95.7% 的旧版本故障都已在原环境中实测拦截。提交记录也无法反映从未入库或报告过的问题。故障和断言的语义关联需要人工复核，脚本检查对应的测试是否真的运行成功。

## 如何验证一条保护有效

1. 优先使用类型检查和现有 lint 规则。比如恢复 `c7d4441` 修复前的参数后，分析器会拒绝把 `Duration` 传给 `Curve`。分析范围包括测试替身和工具脚本。
2. 交互、排序和生命周期问题用实际可观察的结果断言。回退 `23d7f92` 时，宽屏角落点击仍然通过。改为在手机宽度下点击弹窗正上方，两种高度模式都会在旧实现上失败，恢复后通过。
3. 对无法单独回退的历史改动，在临时副本中注入同类故障后再恢复。本轮对聊天逻辑注入 10 处错误，命中 11 条新增测试，包括分页顺序、摘要归属和工具调用合并。协议和工具链另做了 5 次独立注入，分别破坏分段空白、并行参数索引、调用 ID、相邻结果分组和网页提取提示，每次都只有对应测试失败。
4. 对重现依赖设备或外部服务的案例，记录验证边界。模拟的消息流能验证事件顺序，无法证明原生 WebView 的触控行为。

## 尚未覆盖的 9 项

- 应用层缺少三种流式协议从用量事件到统计日志的完整验证，以及旧设置页切换空草稿提供方的等价入口测试。
- 原全量清空历史的入口已删除，原操作的二次确认没有可执行测试。
- 运行时仍缺工具访问策略的生产装配检查，以及 Web 缺省配置回退到托管路径的检查。
- 渲染层仍缺旧版 Flutter 与公式依赖组合、原生 WebView 触摸冲突、窄屏 SVG 标签排布、浏览器重复上报相同尺寸的验证。

## 本地复核

在仓库根目录使用 `.fvmrc` 指定的 SDK。如果本机版本不同，用 `fvm flutter` 和 `fvm dart` 执行对应命令。Android 构建需要 JDK 17 和 Android SDK。设置 `ANDROID_HOME`，并确保 SDK 中已安装 Build Tools 36.0.0 和含 `apkanalyzer` 的 Command-line Tools，供 Flutter 复核 AAB 符号文件。依赖下载可能需要联网，测试本身不需要提供方密钥。真实提供方契约测试继续按 [AGENTS.md](../../AGENTS.md) 单独运行。

```bash
set -e
python3 scripts/lint_private_paths.py --all
python3 -B -m unittest discover -s scripts/ci -p 'test_*.py'
flutter pub get --enforce-lockfile
dart analyze analysis_options.yaml lib test integration_test scripts tool
dart run tool/check_product_imports.dart
mkdir -p build/ci
unset RUN_LIVE_SKILL_TEST
flutter test --no-pub --exclude-tags live-headless-agent \
  --file-reporter json:build/ci/tests.json -r expanded
CI=true flutter build apk --debug --no-pub --flavor standard -t lib/main.dart
CI=true python3 -B scripts/ci/audit_android.py standardDebug
android/gradlew -p android :app:testStandardDebugUnitTest -Ptarget=lib/main.dart
python3 scripts/ci/check_history.py build/ci/tests.json --checks \
  paths=success lockfile=success analyze=success android=success
```

最后一行只在前面的命令全部成功后执行。GitHub Actions 从各步骤的实际结果取得参数。Flutter 报告必须来自同一工作目录和同一次完整运行。隐藏项、跳过项、残缺报告、失败项和其他文件里的同名测试均不能代替已登记的用例。

## 真实请求的测试入口

普通测试不自动选择本机服务。离线回归显式排除 `live-headless-agent`，即使当前终端已设置服务商也不会执行这些用例。GitHub 技能安装测试还需要单独设置 `RUN_LIVE_SKILL_TEST=1`，离线运行前取消该变量。

仅在需要验证真实上游时，提供一个明确的服务商 ID。可用 `LIVE_LLM_LOCAL_DEFAULTS_PATH` 指定与本地默认配置同格式的文件。指定后若文件无效，测试直接失败。未指定时可读取项目内的 `config/local_defaults.json`。不要在报告里打印凭据或文件内容。以下示例会调用上游并可能产生费用。

```bash
# 先跑一次模拟契约，再按顺序测试指定的两种协议
bash scripts/run_live_llm_contract_tests.sh minimax-openai minimax-anthropic
# ID 没有协议提示时，给紧随其后的一个 ID 显式指定 chat-completions、anthropic 或 responses
bash scripts/run_live_llm_contract_tests.sh --api-style responses "$RESPONSES_PROVIDER_ID"
```

直接执行单个用例时，按协议设置 `HEADLESS_LIVE_PROVIDER_CHAT_COMPLETIONS`、`HEADLESS_LIVE_PROVIDER_ANTHROPIC` 或 `HEADLESS_LIVE_PROVIDER_RESPONSES`，并传入具体测试文件。仅传标签不会授权请求。带场景开关的测试还需相应开关。查看[真实协议覆盖范围](../architecture/provider-adapter-runtime-and-live-matrix.md)，确认实际执行了首轮决策和工具往返。

### Agent 提示缓存探测

[缓存探测](../../test/integration/chat_send_live/chat_send_live_cache_probe_test.dart)使用合成对话和临时工作区。先运行模拟契约，再用明确指定的服务商运行真实请求。以下命令使用 DeepSeek 的 Chat Completions 接口。

```bash
flutter test --no-pub test/models/llm/configurable_http_llm_test.dart
HEADLESS_LIVE_PROVIDER_CHAT_COMPLETIONS=deepseek-openai \
  flutter test --no-pub --tags live-headless-agent \
  --plain-name 'planner cache probe' \
  test/integration/chat_send_live/chat_send_live_cache_probe_test.dart
```

探测通过正常聊天入口执行文件读取和同会话追问。逐次输出供应商报告的 token 数，以及与前次请求相同的连续请求区段数和序列化 JSON 字节数。后者用于定位应用侧的前缀变化，供应商使用自己的分词和缓存规则。首次调用、工具回放和追问分别标记。零命中是有效的供应商计数，缺少计数会让探测失败。去掉名称筛选可同时运行独立的辅助摘要缓存对照。

对其他模型沿用首轮、原生工具回放、同会话追问和精确重复的对照步骤，按接口调整用量字段、最小可缓存输入、缓存有效期及断点。OpenAI 的自动缓存通过相同起始前缀和读取量核对。Claude 的显式断点还需核对写入及下一次的读量。兼容协议的实际行为以接入的服务商为准。[OpenAI](https://developers.openai.com/api/docs/guides/prompt-caching) · [Claude](https://platform.claude.com/docs/en/build-with-claude/prompt-caching)

复现 DeepSeek 的时钟布局对照时，用同一任务测试尾部时钟、同轮保留时钟和跨轮保留时钟。探针只改写合成测试请求的时钟位置，并用每组独立的合成 `user_id` 隔离冷缓存。 [DeepSeek 缓存规则](https://api-docs.deepseek.com/guides/kv_cache/)

```bash
HEADLESS_LIVE_PROVIDER_CHAT_COMPLETIONS=deepseek-openai RUN_LIVE_PLANNER_CACHE_PREFIX_AB=1 \
  flutter test --no-pub --tags live-headless-agent --plain-name 'DeepSeek native planner cache prefix A/B' \
  test/integration/chat_send_live/chat_send_live_cache_probe_test.dart
```

本地 [Skill 实测](../../test/integration/chat_send_live/chat_send_live_skills_test.dart) 使用独立的测试目录。可指定 `HEADLESS_LIVE_PROVIDER_CHAT_COMPLETIONS=deepseek-openai`，验证自然请求选择 Skill、长指令用 `Read` 续读、无关请求直接回答，以及多行显式调用能说明缺少脚本执行能力。

### 模型推荐预算对照

[模型推荐实测](../../test/integration/model_recommendation_live_test.dart) 需要单独开启，明确指定目录供应商和一个协议的分析模型供应商，并配置 Tavily。可用 `MODEL_RECOMMENDATION_LIVE_ANALYST_MODEL` 在选定供应商内指定模型 ID。以下命令会发起真实目录、模型和网页请求。

```bash
RUN_LIVE_MODEL_RECOMMENDATION=1 \
MODEL_RECOMMENDATION_LIVE_CATALOG_PROVIDER="$CATALOG_PROVIDER_ID" \
HEADLESS_LIVE_PROVIDER_RESPONSES="$ANALYST_PROVIDER_ID" \
MODEL_RECOMMENDATION_LIVE_ANALYST_MODEL=gpt-6-luna \
flutter test --no-pub test/integration/model_recommendation_live_test.dart
```

从目录接口实际获取并在内存中冻结一份目录。两档使用同一分析模型、用途和目录，经正常 `TurnHarness` 调用模型和联网工具。分析模型按当前目录选出至多 12 个可用模型，优先覆盖主流系列、用途有实质差异的活跃代际和档位，并核对影响选择的多模态、生图等关键能力。每个模型 ID 只出现一次，系列与用途标签写在对应条目上。次要能力缺乏证据时允许保持未知。

测试逐项核对推荐 ID 与冻结目录中的精确 ID，检查重复项和数量上限。日志报告本次实际选出的系列、各系列的模型数、经筛选的模型 ID 及用途标签。实时目录可能变化，系列覆盖按每次返回的数据记录。日志还包含目录及推荐耗时、请求数、关键字段覆盖，以及上游明确返回的输入、输出和缓存输入 token。缺失用量保留为空。两档参数用于对照，产品默认值依据多次实测确定。

## 手机小应用与交互图解验收

离线测试覆盖应用注册、会话隔离、额度、创建与重开、授权和迟到回调。实际 WebView 和系统识别能力可在 iOS 模拟器上分别运行以下测试。

```bash
flutter test -d "$IOS_SIMULATOR_ID" integration_test/application_runtime_test.dart
flutter test -d "$IOS_SIMULATOR_ID" integration_test/application_vision_test.dart
```

真实模型用例从[调试用例库](../../assets/debug/test_cases.json)读取原始提问。分别传入 `application-plant-log`、`application-book-excerpt` 和 `application-reading` 检查保存型应用、设备能力和纯阅读反例。每次使用全新对话。此检查止于创建和文件读取，设备交互另行验证。

```bash
HEADLESS_APPLICATION_CASE=application-book-excerpt \
HEADLESS_LIVE_PROVIDER_CHAT_COMPLETIONS="$PROVIDER_ID" \
flutter test --tags live-headless-agent test/integration/chat_send_live/chat_send_live_application_test.dart
```

交互图解可以用真实模型生成，也可以把已导出的 `visual.html` 放到 Android 调试版回放。先核对可读首帧、拖动反馈和纵向滚动，再检查最终内容与历史回放。真实模型用例需显式选择服务商。

```bash
HEADLESS_VISUAL_CASE=explain-moon-orbit HEADLESS_VISUAL_EXPORT=1 \
  HEADLESS_LIVE_PROVIDER_ANTHROPIC="$PROVIDER_ID" \
  flutter test --tags live-headless-agent test/integration/chat_send_live/chat_send_live_artifact_test.dart
```

在 Android 真机回放时，设置 `VISUAL_SAMPLE` 为已导出 HTML 的路径。结束后恢复普通 Standard 调试入口。

```bash
ANDROID_DEBUG_TARGET=integration_test/artifact_replay_test.dart bash scripts/android_install_debug.sh "$ANDROID_SERIAL"
adb -s "$ANDROID_SERIAL" shell am force-stop com.skka.ai_chat
adb -s "$ANDROID_SERIAL" shell run-as com.skka.ai_chat mkdir -p files
adb -s "$ANDROID_SERIAL" shell -T 'run-as com.skka.ai_chat sh -c "cat > files/visual-replay.html"' < "$VISUAL_SAMPLE"
bash scripts/android_capture_app_log.sh clear "$ANDROID_SERIAL"
adb -s "$ANDROID_SERIAL" shell am start -n com.skka.ai_chat/.MainActivity
# 等待测试完成后读取测试进程输出，最后恢复普通调试入口
adb -s "$ANDROID_SERIAL" logcat --pid="$(adb -s "$ANDROID_SERIAL" shell pidof com.skka.ai_chat)" -d -s flutter
bash scripts/android_install_debug.sh "$ANDROID_SERIAL"
```

需要区分 DOM 提交、画面实际可见与最终接管时，参阅[可视化渲染诊断](../../.agents/skills/create-artifact-render-analysis/SKILL.md)。文档排版可用 [Markdown 调试案例](../../lib/debug/layout_debug_cases.dart)单独复核。

## 功能演进时如何更新检查

先说明原故障让用户失去了什么，再选择能观察到这个结果的边界。默认值和措辞可以变化。用户指定的交付形式、访问权限、协议字段和调用配对等约定仍要精确检查。

| 保护目标 | 应当通过的变化 | 仍应拦截的故障 |
| --- | --- | --- |
| 模型收到用户的回答 | 模型改问不同问题，用户自填答案 | 回答丢失、串到另一调用或被重复提交 |
| 请求遵循预算策略 | 调整模型配置或服务端上限 | 忽略配置、超过上限或所有模型写死同一个值 |
| 读到完整的会话历史 | 改变分页大小和查询实现 | 跨页遗漏、重复或把最早消息当作最新消息 |
| 用户能使用交付结果 | 改写提示语、换用其他入口或布局 | 复制了错误内容、无法展开详情或来源丢失 |

离线测试可以验证提示词和工具参数准确到达模型。模型是否恰当选择工具、是否需要追问、解释是否充分，按 [通用聊天能力优化](../../.agents/skills/improve-ai-chat/SKILL.md) 用自然请求和反例评估。模拟的规划决定只用于验证应用如何处理该决定。

同一个历史问题可以改由新测试保护。保留故障记录，更新到能验证同一风险的新断言。测试文件和完整名称用于定位本次报告里的执行结果，允许随重构同步更新。旧功能下线且没有等价保护时列为缺口，覆盖率如实反映变化。

## 更新清单

每行五列，用制表符分隔。依次填写修复提交的短哈希（多个用逗号分隔）、独立故障描述、测试文件、包含分组的完整测试名、能够阻止复发的具体断言。可在 JSON 报告的 `testStart.test.name` 找到完整名称。

- 静态或构建检查在第三列填写 `@analyze`、`@paths`、`@android` 或 `@lockfile`，第四列填 `-`。只有该步骤能够识别故障时才使用。
- 缺少直接保护时第三、四列都填 `-`，末列记录原因。脚本检查各类的基线条数、重复描述、实际通过记录和总体比例。
- 重命名、拆分或合并测试时先复核断言，再更新对应项。新增故障沿用原有四类。调整审计基线时同步核对表格与 [校验脚本](../../scripts/ci/check_history.py) 中的最低条数。

## Android 隔离验收

APK、AAB、预览和签名作业按 [android_policy.json](../../scripts/ci/android_policy.json) 固定使用 Build Tools 36.0.0。可用 `sdkmanager "build-tools;36.0.0"` 并行安装该版本。更新前用实际调试包和签名校验测试核对 `aapt`、`aapt2` 与 `apksigner` 的输出格式。缺少指定工具时直接报错，运行器新增版本不改变审计结果。

入口、包名和允许的调试测试见 [android_targets.json](../../scripts/android_targets.json)。[成品策略](../../scripts/ci/android_policy.json)限定渠道、签名类型、权限、组件、插件、原生库和资源。检查器核对实际编译依赖、编译后的 Manifest、全部 DEX、Flutter 快照与资源、JNI 和 Release 映射。AAB 还会通过当前 Android Gradle 插件自带的 bundletool 生成通用包及拆分包，核对各模块与拆分。构建后立即检查，下一次构建可能覆盖同路径文件或依赖报告。

```bash
set -e
export CI=true
flutter build apk --debug --flavor labs -t lib/main_labs.dart
python3 -B scripts/ci/audit_android.py labsDebug
android/gradlew -p android :app:testLabsDebugUnitTest -Ptarget=lib/main_labs.dart
flutter build apk --release --flavor labs -t lib/main_labs.dart
python3 -B scripts/ci/audit_android.py labsRelease
ORG_GRADLE_PROJECT_androidDelivery=unsigned \
  flutter build appbundle --release --flavor standard -t lib/main.dart
python3 -B scripts/ci/audit_android.py standardBundle
ORG_GRADLE_PROJECT_androidDelivery=unsigned \
  flutter build apk --release --flavor standard -t lib/main.dart
python3 -B scripts/ci/audit_android.py standardRelease
```

两个 Android 产品共用图片读取权限。审计要求 `READ_MEDIA_IMAGES`、`READ_MEDIA_VISUAL_USER_SELECTED` 和仅到 API 32 的 `READ_EXTERNAL_STORAGE`，禁止额外组件、视频读取、全盘访问及无障碍控制服务。Google Play 对 `READ_MEDIA_IMAGES` 有[单独的审核要求](https://support.google.com/googleplay/android-developer/answer/16935362?hl=zh-Hans)。送审前要说明系统选图为何无法满足核心功能。若仅提供自定义预览且无法证明必要性，需调整送审构建的权限、入口和对应检查。

常规验证不设置 `DSH_ANDROID_BUNDLE_DIR`。在有真实载荷的受控环境额外运行下面两行，紧接着在同一输出目录重建 Standard 和无载荷 Labs，确认没有残留。标准包即使继承不存在的载荷路径也应能独立构建。

```bash
CI=true DSH_ANDROID_BUNDLE_DIR="$PWD/build/dsh-android" \
  flutter build apk --debug --flavor labs -t lib/main_labs.dart
python3 -B scripts/ci/audit_android.py labsDebug --payload
```

覆盖升级的基线、Standard 和恢复构建必须使用相同的 `com.skka.ai_chat`、兼容的版本号和相同签名。改名前的安装保留原数据，不能用作本次覆盖升级基线。仅在全新专用模拟器上运行 [升级夹具](../../scripts/android_product_fixture.py)。用相同的 `--serial "$ANDROID_SERIAL" --state build/drill.json` 依次运行 `begin`、`seed`、`verify-standard`、`verify-labs`。在步骤之间用相应源码的 `bash scripts/android_install_debug.sh "$ANDROID_SERIAL"` 分别覆盖安装基线、Standard、Labs，最后一个加 `ANDROID_PRODUCT=labs`。安装后由夹具首次启动。演练回退时使用允许覆盖且签名一致的恢复构建，再运行 `verify-recovery`。夹具检查模拟器启动身份、UID、APK 摘要、真实冷启动与合成数据。保留状态文件，不得借用个人设备或删除原应用数据。

## iOS 和 Web 隔离验收

- 在安装了 Xcode 和 CocoaPods 的 macOS 主机运行 `bash scripts/build_ios_release.sh`。Flutter 3.35.7 的普通 iOS 构建仍可能登记 `integration_test`。脚本在独立目录中校验锁文件，按实际依赖图去掉该插件和仅由它引入的包，重新核对 Dart 与 Pod 锁、原生登记、Frameworks、隐私声明和资源。当前校验的 Bundle ID 为 `com.skka.aichat.personaldebug`。只输出未签名的 Runner，正式签名、描述文件与真机行为仍需另验。
- iOS 默认使用签名 Release。真机安装运行 `bash scripts/ios_install_release.sh "$IOS_DEVICE_ID"`，调试或集成测试需要时才使用 Debug。若当前 Xcode 报部署目标低于支持范围，可为本次本机构建通过 `XCODE_XCCONFIG_FILE` 提供临时配置，覆盖为该 Xcode 支持的最低版本。该构建的最低系统版本随之提高。脚本安装后把本机 `config/local_defaults.json` 同步到 app 私有 `Library/Application Support/local_defaults.json`，再验证并启动；该文件不进入 Release app bundle。缺少本机文件时写入空默认值，清除上次测试配置。
- iOS 启动使用 Scene 生命周期。场景创建 Flutter 控制器后注册插件与原生通道。修改启动配置时运行 `RunnerTests` 中的场景配置测试，并在真机 Release 上确认首帧和启动日志。
- 运行 `bash scripts/build_web_release.sh`，仅使用脚本打印的新目录。脚本按清单复制公开输入，检查成品文件与入口。工作区的 `web/` 可能存在开发者本地文件，普通 `build/web` 不可直接发布。用干净浏览器上下文在 `http://127.0.0.1:7357` 检查首启、模型设置和网络请求，确认没有读取私有默认值和调试用例。

## Android 交付

只有 Standard Release 可进入预览和正式签名。交付入口固定选取 `app-standard-release.apk`，预览和候选分开保存。Labs Release 仅作未签名检查。源码树只保留构建配置。APK 和签名材料都不提交到 Git。两条交付路径都依赖 `verify` 中的静态检查、离线测试、Debug 编译和历史覆盖校验。

| 用途 | 触发条件 | 交付方式 |
| --- | --- | --- |
| 分支验收 | 推送分支或在分支上手动运行 | [Actions](https://github.com/skka-hah/FlutterAIChat/actions?query=workflow%3A%22Regression+checks%22+event%3Apush+is%3Asuccess) 中选择目标提交，下载 Artifacts 下的 `*-preview` 压缩包，保留 14 天 |
| 版本发布 | 推送与 `pubspec.yaml` 一致的 `vX.Y.Z` 标签 | 生成 [GitHub Release](https://github.com/skka-hah/FlutterAIChat/releases) 草稿，人工核对后发布 |

验收包以 Release 模式编译，使用运行器的调试签名。应用名带 `(CI)`，包名为 `com.skka.ai_chat.ci`，与本地应用的数据分开。不同运行器生成的签名可能不同，验收包不保证可覆盖升级。历史示例包和本地默认构建使用调试签名，与正式签名不兼容。保留需要的数据，遇到签名冲突时不要直接卸载。

每份下载包含 `FlutterAIChat-版本+构建号-提交前12位-渠道.apk` 和同名 `.apk.sha256`。在解压目录运行 `shasum -a 256 -c *.apk.sha256`，Linux 也可使用 `sha256sum -c *.apk.sha256`。核对提交号和摘要后再安装。校验文件用于确认下载完整性。

### 准备正式版本

1. 为仓库配置受保护的 `android-release` 环境，限制为受信任的版本标签并启用审批。只从已审阅的提交创建标签。将正式签名库独立备份，后续升级沿用同一密钥。
2. 在该环境设置 Secrets `ANDROID_KEYSTORE_BASE64`（签名库的单行 Base64）、`ANDROID_KEY_ALIAS`、`ANDROID_STORE_PASSWORD`、`ANDROID_KEY_PASSWORD`。在同一环境的 Variables 中设置正式证书的 SHA-256 指纹 `ANDROID_CERT_SHA256`。可用 `keytool -list -v -keystore "$KEYSTORE" -alias "$KEY_ALIAS"` 核对，支持带冒号的指纹。
3. 提升 `pubspec.yaml` 中的版本和 Android 构建号。例子为 `1.2.0+12` 对应 `v1.2.0`。推送标签前确认该提交的分支检查通过。正式包使用 `com.skka.ai_chat`。
4. CI 使用 `ORG_GRADLE_PROJECT_androidDelivery=unsigned` 构建，经检查的未签名中间包在 Actions 保留 1 天，仅用于交接。独立的签名任务再次核对标签指向并调用 `apksigner` 签名并校验证书。版本不一致、包可调试、混入本地配置、密钥缺失、证书不符或使用调试证书均会阻止创建草稿。核对草稿中的版本说明、签名、校验文件和真机安装结果后再发布。普通分支和拉取请求没有发布权限。

本地可在仅含公开示例配置的干净检出中复核验收包。设置好 `ANDROID_HOME`，使用与 CI 相同的 SDK。Flutter 切换到 Release 模式时需要重新生成插件注册文件，构建后检查锁文件保持不变。

```bash
set -e
flutter pub get --enforce-lockfile
export ORG_GRADLE_PROJECT_androidDelivery=preview
flutter build apk --release --flavor standard -t lib/main.dart
git diff --exit-code -- pubspec.lock
GITHUB_SHA="$(git rev-parse HEAD)" python3 scripts/ci/package_android.py preview
```
