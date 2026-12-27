# iPhone 语音识别对照工具

## 离线复算

在仓库根目录运行以下命令。复算使用 Python 标准库，不访问网络或手机。

```bash
python3 -B tool/ios_asr_lab/score.py tool/ios_asr_lab/observations/manifest.json tool/ios_asr_lab/observations/trials.jsonl
(cd tool/ios_asr_lab && python3 -B -m unittest test_score.py)
```

[实测报告](../../docs/investigations/2026-12-27-offline-speech.md)汇总了两次运行。归档时把原始 `engine` 为 Apple 的行按 `module` 分别命名为 SpeechTranscriber 和 DictationTranscriber，逐条文本、报错和计时保持原值。只保存合成语料的清单和识别记录。重新合成时，系统版本与可用音色会影响音频。

## 真机重测

仅在已获授权的测试机上运行。测试入口使用应用原签名和包名，临时覆盖聊天版。它只读取指定目录的音频，不开麦克风，不读取聊天记录。默认把合成样本发到阿里云，可能产生用量。请确保目录仅含本工具生成的文件。缺模型时测试入口会尝试安装中文模型。

1. 在 macOS 上准备 Flutter 3.35.7、Xcode、iOS 签名和已配对的 iPhone。设置环境变量 `DEVICE_ID`。手机上应已有同包名的开发签名应用，方便在启动测试前复制样本。确认本地 `config/local_defaults.json` 配置有效的阿里云语音识别，使用 16 kHz 和 `wss://dashscope.aliyuncs.com`。不要提交凭证。若默认 Flutter 版本不同，下面使用 `fvm flutter`。
2. 用系统 `say` 与 `afconvert` 生成普通话音频，按 20 毫秒对齐为 16 kHz 单声道小端 PCM16。记录实际选中的音色。构建、复制并启动测试入口。

```bash
python3 tool/ios_asr_lab/generate.py build/ios-asr-lab/samples
flutter build ios --release --no-pub -t tool/ios_asr_lab/compare.dart --dart-define=RUN_SYNTHETIC_ASR=true
BUNDLE_ID="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' build/ios/iphoneos/Runner.app/Info.plist)"
xcrun devicectl device copy to --device "$DEVICE_ID" \
  --domain-type appDataContainer --domain-identifier "$BUNDLE_ID" \
  --source build/ios-asr-lab/samples --destination Library/Caches/asr-samples
bash scripts/ios_install_release.sh "$DEVICE_ID" --skip-build
```

3. 保持手机解锁且应用在前台，直到显示“完成 40”。第一轮每段先本地后云端，第二轮顺序相反。重新启动测试会重写手机上的结果，先导出再重测。

```bash
xcrun devicectl device copy from --device "$DEVICE_ID" \
  --domain-type appDataContainer --domain-identifier "$BUNDLE_ID" \
  --source Library/Caches/asr-results.jsonl --destination build/ios-asr-lab/results.jsonl
python3 -B tool/ios_asr_lab/score.py build/ios-asr-lab/samples/manifest.json build/ios-asr-lab/results.jsonl
```

4. 构建时附加 `--dart-define=LOCAL_ONLY=true` 可仅跑本地 20 次，仍检查配置。此参数不会强制切换 Apple 模块。归档中的备用引擎对照是在单独的测试构建里临时跳过 `ios/Runner/AppleOfflineRecognizer.swift` 的 `model()` 中 SpeechTranscriber 分支，只探测 `DictationTranscriber` 的 `.progressiveLongDictation` 预设。核对结果中的 `module` 为 `dictation`。如复现此实验，先恢复默认模块选择，再重建聊天版。
5. 无论测试成功或中断，均应恢复常规聊天入口。

```bash
flutter build ios --release --no-pub -t lib/main.dart
bash scripts/ios_install_release.sh "$DEVICE_ID" --skip-build
```

## 评分字段

- 每行由样本 `id`、引擎 `engine` 和轮次 `round` 唯一标识。`missingTrials` 只检查文件中已有引擎和轮次，缺失记录不参与评分。另行确认每个引擎两轮各 10 行。
- `successRate` 统计无报错且有非空终稿的比例。`exact` 为归一后整句正确的次数，`exactRate` 为其占总尝试数的比例。`completedRate` 仅看是否报错。`failureRate` 合并报错和空结果。`mismatchRate` 比较每个样本前两次成功的归一文本。
- `cer` 为全体字符编辑距离之和除以参考字符总数，报错或空结果按整句删除计。`cerSuccessful` 只计成功样本。先做 NFKC 和大小写折叠，统一整点写法，去掉空白、标点、控制类字符，再归一中文数字。数词规则只覆盖本组短句，普通词中的“一”也会被转换。简繁字、同音词和“号／日”不合并。
- `setupMs` 从启动会话到就绪，`firstMs` 从开始送帧到第一段非空文字，`finishMs` 从送入末帧到结束会话并处理已排队的结果。只统计成功样本的非负计时，按升序第 ⌈p × n⌉ 个值计算 P50、P95。文件输入绕过麦克风和音频路由。
