# iPhone 离线语音评估

建议保留 iOS 系统朗读，优先试验设备端听写。模型就绪后，离线识别可以避开弱网、连接超时和服务鉴权失败。它仍依赖麦克风、录音权限和音频路由。设备端识别的准确率和稳定性还需要在目标机型上验证。

## 当前实现与证据

- 朗读使用系统 `AVSpeechSynthesizer`，文本合成在设备上完成。静音开关影响的是播放类别。改用 `playback` 后，用户已在 iPhone 15 Pro Max 上确认静音时可听见朗读。[Apple 语音合成](https://developer.apple.com/documentation/avfoundation/speech-synthesis) · [媒体播放类别](https://developer.apple.com/documentation/avfaudio/avaudiosession/category-swift.struct/playback)
- 听写和连续语音对话使用阿里云 Paraformer 实时识别。冷启动时读取语音配置过早会隐藏两个入口，修复后真机已显示麦克风。开发机通过项目客户端发送一段 16 kHz 单声道合成中文语音，收到了 5 次中间结果和正确的终稿。iOS 模拟器另用同一段合成音频替代麦克风，点击听写后经过实际云端识别，停止后已确认编辑框与草稿都保留终稿。尚未验证真机麦克风的转写结果。
- 用户开始听写后音频即发送给识别服务。手动听写的文字留在草稿。连续语音对话还会自动提交已确认的文字。将听写改为离线后，使用远程聊天模型生成回答仍需联网。

## 选型

| 方案 | 适用情形 | 上线前要验证的条件 |
| --- | --- | --- |
| Apple SpeechAnalyzer 和 SpeechTranscriber | iOS 26 及以上的首选试验方案，支持临时转写和确认结果 | 检查硬件能力、目标中文区域和模型安装状态。初次下载需要网络，系统管理资源，启动时应重新检查。[Apple 设备支持](https://developer.apple.com/documentation/speech/speechtranscriber) · [模型下载与转写事件](https://developer.apple.com/videos/play/wwdc2025/277/) |
| Apple SFSpeechRecognizer | 较旧系统，且该设备和语言支持本地识别 | 先检查 `supportsOnDeviceRecognition`，再启用 `requiresOnDeviceRecognition`。缺少能力时禁用离线路径，验证授权和准确率。[Apple 设备端识别条件](https://developer.apple.com/documentation/speech/sfspeechrecognitionrequest/requiresondevicerecognition) |
| SenseVoiceSmall 与 sherpa-onnx | 需要 iOS 与 Android 共用识别模型时作为对照 | [示例 INT8 权重](https://k2-fsa.github.io/sherpa/onnx/sense-voice/pretrained.html)约 228 MiB，建议按需下载。分段识别需单独验证停顿、首字延迟和末句保留。官方权重允许商用和转换分发，需标明来源和作者并保留模型名，词表及运行时另核许可。[模型商用说明](https://github.com/QwenAudio/SenseVoice/blob/133580cfcb46b306617d74a9128f58d56a8d56ad/MODEL_LICENSE.md#sensevoicesmall-商用说明) |
| 现有阿里云识别 | 本地模型不可用、用户明确选用云端，或用作效果基线 | 明示音频上传。在公开分发前移除安装包内的开发密钥，改用后端鉴权和短期凭证。[阿里云密钥防泄漏建议](https://help.aliyun.com/zh/model-studio/api-key-leak-prevention) |

## 建议验证顺序

1. 先接手动听写。让本地能力检查独立于云端密钥和地址。普通听写和连续对话共用识别服务工厂，复用现有临时文本、终稿、停止和取消接口。按引擎要求协商采样格式。
2. 下载完成后在飞行模式冷启动，验证断网可用。未安装或不支持时说明原因，用户选择云端后再开始新的录音。离线模式下不自动上传已录音频。
3. 在代表性机型上用相同语料对照云端，覆盖普通话、口音、中英混说、数字、专名、噪声和长停顿。比较字错率、空结果率、首次出字及停止到定稿的 P95 延迟、耗电和发热，分开记录首次下载、冷启动和热启动。
4. 验证蓝牙切换、来电、前后台切换、朗读后再次录音和连续多轮。手动听写稳定后再试连续对话。未确认文本不得自动发送，打断后不得串入下一轮，失败时保留可编辑草稿。根据实测结果决定各机型的默认选项。
