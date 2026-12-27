# iPhone 语音识别对照工具

## 离线复算

在仓库根目录运行以下命令。复算使用 Python 标准库，不访问网络或手机。

```bash
python3 -B tool/ios_asr_lab/score.py tool/ios_asr_lab/observations/manifest.json tool/ios_asr_lab/observations/trials.jsonl
(cd tool/ios_asr_lab && python3 -B -m unittest test_score.py)
```

已安装 Flutter 依赖时，可运行 `flutter test --no-pub test/scripts/ios_asr_lab_test.dart`。测试使用模拟配置，检查默认本机模式和云端对照条件，不读取本地密钥或连接识别服务。

[实测报告](../../docs/investigations/2026-12-27-offline-speech.md)汇总了两次运行。归档时把原始 `engine` 为 Apple 的行按 `module` 分别命名为 SpeechTranscriber 和 DictationTranscriber，逐条文本、报错和计时保持原值。只保存合成语料的清单和识别记录。重新合成时，系统版本与可用音色会影响音频。

## 真机重测

测试版使用当前 iOS 聊天版的 Bundle ID 和签名，会临时替换聊天入口。仅在获授权的测试机上运行。它只识别样本目录里的合成语音，不开麦克风，不读取聊天记录。缺少 Apple 中文模型时会尝试联网安装。

| 构建与选择 | 行为 | 结束提示 |
| --- | --- | --- |
| 默认或 `LOCAL_ONLY=true` | 仅 Apple 本机识别，无需云端配置 | 完成 20 |
| Debug 且显式指定 `LOCAL_ONLY=false` | 逐段对照 Apple 与阿里云，第一轮本机优先，第二轮云端优先 | 完成 40 |
| Release 或 Profile 指定 `LOCAL_ONLY=false` | 不读取开发配置，直接停止 | 云端对照仅支持 Debug |

### 准备测试机和样本

在 macOS 上准备 Flutter 3.35.7、Xcode、有效开发签名和已配对的 iPhone。若默认 Flutter 版本不同，以下 `flutter` 命令使用 `fvm flutter`。将 `DEVICE_ID` 设为 CoreDevice 标识，将 `FLUTTER_DEVICE_ID` 设为 `flutter devices` 中同一台 iPhone 的标识。

用系统 `say` 和 `afconvert` 生成 10 段 16 kHz 单声道 PCM16。确认样本目录只包含本工具生成的文件。先构建并安装常规签名聊天版以准备应用数据容器，再复制样本。请勿使用未签名的 CI 验收产物。

```bash
flutter pub get --enforce-lockfile
python3 -B tool/ios_asr_lab/generate.py build/ios-asr-lab/samples
bash scripts/ios_install_release.sh "$DEVICE_ID" --no-launch
BUNDLE_ID="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' build/ios/iphoneos/Runner.app/Info.plist)"
xcrun devicectl device copy to --device "$DEVICE_ID" \
  --domain-type appDataContainer --domain-identifier "$BUNDLE_ID" \
  --source build/ios-asr-lab/samples --destination Library/Caches/asr-samples
```

### 选一种测量方式

默认用 Release 测本机。保持手机解锁、应用在前台。测试入口只在 iOS 且 `RUN_SYNTHETIC_ASR=true` 时启动。

```bash
flutter run --release -d "$FLUTTER_DEVICE_ID" -t tool/ios_asr_lab/compare.dart \
  --dart-define=RUN_SYNTHETIC_ASR=true --dart-define=LOCAL_ONLY=true
```

如需对照，以下 Debug 命令会把合成语音发送到阿里云，可能产生用量。先确认允许上传且本机未设置 `CI`，在 `config/local_defaults.json` 的 `speechInput` 中启用 `aliyun`、配置可用密钥、16 kHz 采样率及 `wss://dashscope.aliyuncs.com` 下的识别端点。仅使用项目现有的 Debug 资源注入。不要通过命令行传密钥、提交配置或分发含开发配置的构建。缺失或错误配置会显示“配置无效”，不会开始测量。

```bash
flutter run --debug -d "$FLUTTER_DEVICE_ID" -t tool/ios_asr_lab/compare.dart \
  --dart-define=RUN_SYNTHETIC_ASR=true --dart-define=LOCAL_ONLY=false
```

### 导出与恢复

等待对应的完成标记，再退出 `flutter run`。重测会覆盖手机里的结果，先导出并另存。配置检查失败时旧结果可能仍在，不能当作本轮数据。

```bash
xcrun devicectl device copy from --device "$DEVICE_ID" \
  --domain-type appDataContainer --domain-identifier "$BUNDLE_ID" \
  --source Library/Caches/asr-results.jsonl --destination build/ios-asr-lab/results.jsonl
python3 -B tool/ios_asr_lab/score.py build/ios-asr-lab/samples/manifest.json build/ios-asr-lab/results.jsonl
```

无论测试成功或中断，都应重新构建并安装常规聊天版。不要用 `--skip-build` 复用测试产物。

```bash
bash scripts/ios_install_release.sh "$DEVICE_ID"
```

### 历史实验与当前工具

归档报告的 Release 云端对照早于开发配置隔离。当前仅 Debug 支持云端对照，耗时不能直接与历史 Release 比较。归档的备用引擎实验曾临时改动原生模块选择，单独运行 DictationTranscriber。当前 `LOCAL_ONLY` 只控制是否对照云端，实际 Apple 模块见结果中的 `module` 字段。

## 评分字段

- 每行由样本 `id`、引擎 `engine` 和轮次 `round` 唯一标识。`missingTrials` 只检查文件中已有引擎和轮次，缺失记录不参与评分。另行确认每个引擎两轮各 10 行。
- `successRate` 统计无报错且有非空终稿的比例。`exact` 为归一后整句正确的次数，`exactRate` 为其占总尝试数的比例。`completedRate` 仅看是否报错。`failureRate` 合并报错和空结果。`mismatchRate` 比较每个样本前两次成功的归一文本。
- `cer` 为全体字符编辑距离之和除以参考字符总数，报错或空结果按整句删除计。`cerSuccessful` 只计成功样本。先做 NFKC 和大小写折叠，统一整点写法，去掉空白、标点、控制类字符，再归一中文数字。数词规则只覆盖本组短句，普通词中的“一”也会被转换。简繁字、同音词和“号／日”不合并。
- `setupMs` 从启动会话到就绪，`firstMs` 从开始送帧到第一段非空文字，`finishMs` 从送入末帧到结束会话并处理已排队的结果。只统计成功样本的非负计时，按升序第 ⌈p × n⌉ 个值计算 P50、P95。文件输入绕过麦克风和音频路由。
