# 存量手机能力通用化与双端对等补齐设计规范

> **状态**：正式设计规范（Phase 1 可立即并行落地，Phase 2 承接集成接线与 Xcode 扩展配置）
> **适用产品线**：Standard（`com.skka.ai_chat`）为主，Labs（`com.skka.ai_chat.labs`）自动继承所有共享宿主能力；严禁在本文涉及的任一共享宿主层引入 `lib/labs/`、`android/app/src/labs/` 或无障碍/DSH 依赖。
> **架构上位约束**：[宿主能力通用复用与 AI-Native 边界](../../architecture/host-capabilities-and-ai-native-reuse.md)、[本地 Agent 循环与解耦边界](../../architecture/agent-loop-boundaries-and-decoupling.md)、[文件沙盒架构](../../architecture/file-sandbox-architecture.md)、[FlutterAIChat 界面与交互规范](../../../.agents/skills/flutter-ui-design/SKILL.md)。

---

## 1. 现状诊断与目标

### 1.1 存量原生能力的 4 类核心割裂

对当前 Android 与 iOS 原生桥接、Dart 服务层及工具/UI 消费面逐一核查后，存量手机能力存在以下 4 类结构性割裂：

1. **端侧视觉能力（OCR / 条码 / 扫描 PDF OCR）被锁死在单一沙箱与单端实现中**
   - Android [ApplicationVision.kt](../../../android/app/src/main/kotlin/com/skka/ai_chat/ApplicationVision.kt)（ML Kit 中文文本识别 + 条码扫描）与 iOS [ApplicationVision.swift](../../../ios/Runner/ApplicationVision.swift)（Vision `VNRecognizeTextRequest` + `VNDetectBarcodesRequest`）均已实现离线端侧识别，但被硬绑定在私有通道 `ai_chat/application_vision` 下，仅由小应用执行器 [device_actions.dart](../../../lib/services/application/device_actions.dart) 直接调用。
   - Android 在 [ScannedPdfText.kt](../../../android/app/src/main/kotlin/com/skka/ai_chat/ScannedPdfText.kt) 与 [MobileInput.kt](../../../android/app/src/main/kotlin/com/skka/ai_chat/MobileInput.kt) 中实现了纯扫描 PDF（无文本层、未加密且允许复制）的 `PdfRenderer` + ML Kit OCR 本地回退；而 iOS [MobileInput.swift](../../../ios/Runner/MobileInput.swift) 仅读取 `PDFDocument.page(at:)?.string`，缺少基于 PDFKit + Vision 的扫描件 OCR 回退，导致同一份扫描件 PDF 在 Android 可正常提取文字，在 iOS 触发 [document_input.dart](../../../lib/services/attachments/document_input.dart) 报错「没有提取到可读文字」。
   - Agent 工具面完全无法复用端侧本地 OCR 与条码识别，面对会话已持久化图片或工作区图片只能依赖云端多模态模型，延迟高、成本高且无法精确读取二维码/条码载荷。

2. **iOS 与 Android 系统能力不对等、桥接契约分裂，且工具注册表门控未收敛**
   - **`create_reminder`**：Android [MainActivity.kt](../../../android/app/src/main/kotlin/com/skka/ai_chat/MainActivity.kt) 在 `ai_chat/host_tools` 通道支持 `create_reminder`（先尝试 `AlarmClock.ACTION_SET_ALARM`，不可解析时回退 `CalendarContract.Events`）；而 iOS [AppDelegate.swift](../../../ios/Runner/AppDelegate.swift) 中的 `CalendarReader.handleLaunchHostIntent` 仅实现了 `create_calendar_event`，`create_reminder` 直接落入 `default` 返回 `{"status": "unavailable", "message": "unsupported_action"}`，被迫走 [default_tool_adapters.dart](../../../lib/services/default_tool_adapters.dart) 的剪贴板降级，且 [Info.plist](../../../ios/Runner/Info.plist) 缺失提醒事项权限声明（`NSRemindersFullAccessUsageDescription` / `NSRemindersUsageDescription`）。
   - **`save_image_to_gallery`**：Android 在 `ai_chat/host_tools` 中通过 [ConversationFileSave.kt](../../../android/app/src/main/kotlin/com/skka/ai_chat/ConversationFileSave.kt) 使用 `MediaStore`（Android Q+，无需相册读权限）及 SAF 兜底实现统一保存；而 iOS 在 `ai_chat/host_tools` 中未实现该动作，迫使 [chat_attachment_gallery_save_service.dart](../../../lib/services/attachments/chat_attachment_gallery_save_service.dart) 硬编码 `if (platform == TargetPlatform.iOS)` 绕过宿主通道改调第三方插件 `PhotoManager.editor.saveImage`，两端错误码与权限反馈不统一。
   - **工具注册表平台门控缺失**：[ToolDefinition](../../../lib/models/tool/tool_definition.dart) 默认 `supportedPlatforms = const ['android', 'ios', 'web']`。与已显式收窄为 `['android', 'ios']` 的 [list_calendar_events_tool_handler.dart](../../../lib/tools/handlers/list_calendar_events_tool_handler.dart) 不同，[create_reminder_tool_handler.dart](../../../lib/tools/handlers/create_reminder_tool_handler.dart)、[create_calendar_event_tool_handler.dart](../../../lib/tools/handlers/create_calendar_event_tool_handler.dart) 与 [share_result_tool_handler.dart](../../../lib/tools/handlers/share_result_tool_handler.dart) 未声明平台范围，导致 Web 等不支持宿主的平台仍向模型暴露移动端系统工具。

3. **系统外部内容流入缺少高频入口**
   - **Android 划词流入缺失**：[AndroidManifest.xml](../../../android/app/src/main/AndroidManifest.xml) 仅注册了 `ACTION_SEND` / `ACTION_SEND_MULTIPLE`，未在 `MainActivity` 声明接收 `ACTION_PROCESS_TEXT`，[MobileInput.kt](../../../android/app/src/main/kotlin/com/skka/ai_chat/MobileInput.kt) 也未解析 `Intent.EXTRA_PROCESS_TEXT`，用户在外部应用选中文字时无法直接送入 AI Chat 输入框草稿。
   - **iOS 系统分享流入缺失**：[Info.plist](../../../ios/Runner/Info.plist) 与 [MobileInput.swift](../../../ios/Runner/MobileInput.swift) 仅支持 `CFBundleDocumentTypes` 的文件 Open In 交接，缺少 Share Extension，用户无法在 Safari、相册、备忘录等系统分享面板中直接将网页、选中文本、图片或文档送入 AI Chat。

4. **Answer UI 行动面缺少现实行动深链出口**
   - [AnswerUiHostAction](../../../packages/answer_ui/lib/src/contract/answer_ui_core_types.dart) 与 [HostAnswerUiActionPort](../../../lib/widgets/answer_ui/answer_ui_markdown_bridge.dart) 目前仅有 `AnswerUiCopyAction`、`AnswerUiInsertDraftAction`、`AnswerUiOpenPhotoAction` 与 `AnswerUiOpenLinkAction`（经由 [reader_link.dart](../../../lib/widgets/markdown/reader_link.dart) 仅允许 `http`/`https` 网页）。
   - 对于回答中高频产出的电话号码、邮箱、短信草稿、地点导航、倒计时与 `.ics` 日程包，缺少统一安全的现实行动深链服务，用户仍需手动复制搬运。

### 1.2 设计目标

严格遵循 [宿主能力通用复用与 AI-Native 边界](../../architecture/host-capabilities-and-ai-native-reuse.md) 的四项原则（先抽象原子能力、默认全消费面评估并显式收窄、双向 AI-Native 对齐、跨平台对等与能力驱动门控），实现以下目标：

1. **视觉能力一次封装、四面复用**：抽象 `HostVisionService`，在零退化承接小应用 `DeviceActions` 的同时，补齐 iOS 扫描 PDF 本地 OCR，并向 Agent 提供受控只读工具 `extract_image_text` / `scan_image_code`，为输入框快捷扫码/拍文档预留一致底层。
2. **Android / iOS 系统能力契约对等**：在 iOS `ai_chat/host_tools` 补齐 `EventKit` 提醒写入与 `Photos` 相册保存，收口 Dart 侧双端分支，并收敛不支持平台上的系统工具注册。
3. **外部流入直达草稿、绝不越权自动发送**：补齐 Android `ACTION_PROCESS_TEXT` 划词直入草稿，完成 iOS Share Extension（App Group + 内存红线 + 一次性消费）工程规范。
4. **现实行动安全出口统一化**：建立 `HostActionLauncher` 统一承接电话、邮件、短信、地图导航、倒计时与 `.ics` 日程包导出，打通 Answer UI 行动面与后续工具卡片的最后一公里。

---

## 2. 共享宿主能力矩阵

严格依照 [宿主能力通用复用与 AI-Native 边界](../../architecture/host-capabilities-and-ai-native-reuse.md) 的四消费面准入模型，下表定义本次统一与补齐的全部宿主能力：

| 共享宿主能力 | 共享底层服务 / 原生桥接 | 消费面 1：Agent 工具面 | 消费面 2：Answer UI 行动面 | 消费面 3：小应用沙箱面 | 消费面 4：用户与系统入口面 | 显式安全收窄依据 | Android / iOS 对等状态（现状 → 目标） |
| --- | --- | --- | --- | --- | --- | --- | --- |
| **端侧图片文字识别（Local OCR）** | `HostVisionService` (`ai_chat/application_vision` `ocr.read`) | **开放**：只读工具 `extract_image_text`（Phase 1 实现，Phase 2 接入注册表） | **收窄不开放** | **开放**：复用 `ocr.read`（需声明 `uses: ocr`） | **开放（Phase 2）**：输入框快捷拍文档提字 | Answer UI 为回答阅读态，无对任意本地图片重新发起 OCR 的交互场景；Agent 仅允许读取当前会话持久化图片附件或当前工作区内图片，禁止越权路径与宿主机路径回传 | Android ML Kit / iOS Vision 均已有原生实现，但锁在小应用 → **双端统一经 `HostVisionService` 四面复用** |
| **端侧条码/二维码识别（Local Barcode Scan）** | `HostVisionService` (`ai_chat/application_vision` `scan.code`) | **开放**：只读工具 `scan_image_code`（Phase 1 实现，Phase 2 接入注册表） | **收窄不开放** | **开放**：复用 `scan.code`（需声明 `uses: scan`） | **开放（Phase 2）**：输入框快捷扫码填草稿 | 同上；条码载荷视为非信任外部文本，不得由模型或宿主自动触发跳转/拨号，必须经用户显式点击 | Android ML Kit / iOS Vision 均已有原生实现，但锁在小应用 → **双端统一经 `HostVisionService` 四面复用** |
| **纯扫描 PDF 本地 OCR 提取** | Android [ScannedPdfText.kt](../../../android/app/src/main/kotlin/com/skka/ai_chat/ScannedPdfText.kt) / iOS `ScannedPdfText.swift` → [mobile_input.dart](../../../lib/services/attachments/mobile_input.dart) & [document_input.dart](../../../lib/services/attachments/document_input.dart) | **间接复用**：通过会话已附加文档的受控摘录进入上下文，不单独新增 PDF OCR 工具 | **收窄不开放** | **收窄不开放** | **开放**：选文档、粘贴、系统分享接收 | 小应用沙箱不开放任意 PDF 渲染以避免高内存与原生 PDF 解析攻击面；加密或禁止复制的 PDF 必须直接拒绝，不绕过 DRM 权限 | Android 已支持 / iOS 缺失 → **Phase 1 双端完全对等（8 页 / 15s / 24000 字上限一致）** |
| **系统提醒事项写入（`create_reminder`）** | `ai_chat/host_tools` (`launchHostIntent: create_reminder`) + [default_tool_adapters.dart](../../../lib/services/default_tool_adapters.dart) | **开放**：[create_reminder_tool_handler.dart](../../../lib/tools/handlers/create_reminder_tool_handler.dart)（需确认，仅 `android`/`ios`） | **开放（Phase 2 扩展）**：回答卡片显式「添加到提醒」按钮 | **收窄不开放** | **收窄不开放** | 小应用脚本属于不可信生成内容，禁止写入用户系统提醒库或闹钟；系统入口无反向发起提醒场景 | Android `AlarmClock`+日历回退 / iOS 返回 `unsupported_action` → **Phase 1 iOS 补齐 `EventKit` `EKReminder` 真写入** |
| **系统相册图片保存（`save_image_to_gallery`）** | `ai_chat/host_tools` (`launchHostIntent: save_image_to_gallery`) + [chat_attachment_gallery_save_service.dart](../../../lib/services/attachments/chat_attachment_gallery_save_service.dart) | **收窄不开放** | **开放**：回答生成图/图片预览页用户显式点击「保存到相册」 | **收窄不开放** | **开放**：会话图片附件详情保存按钮 | Agent 无需静默向用户系统相册批量写入文件；小应用沙箱禁止直接写入用户系统相册以防垃圾图片污染；写入权限仅按需申请「仅添加」，不申请读相册 | Android 走 `ai_chat/host_tools` / iOS 旁路走 `PhotoManager` → **Phase 1 双端统一走 `ai_chat/host_tools` 原生 `PHPhotoLibrary(.addOnly)`** |
| **系统日历事件读写（既有对标项）** | [calendar_reader_service.dart](../../../lib/services/calendar/calendar_reader_service.dart) + `ai_chat/host_tools` | **开放**：`list_calendar_events`（只读）、`create_calendar_event`（需确认，收窄为仅 `android`/`ios`） | **开放（结合 `.ics` / 宿主桥接）**：行程卡片显式入历 | **收窄不开放** | **收窄不开放** | 日历属于个人隐私库，禁止不可信小应用读写；写入操作必须确认或由用户显式点击 | 双端已实现，但 `create_calendar_event` 未收窄 `supportedPlatforms` → **Phase 1 完成平台门控收敛** |
| **外部划词流入（`ACTION_PROCESS_TEXT`）** | Android [MobileInput.kt](../../../android/app/src/main/kotlin/com/skka/ai_chat/MobileInput.kt) → [mobile_input.dart](../../../lib/services/attachments/mobile_input.dart) | **收窄不开放** | **收窄不开放** | **收窄不开放** | **开放**：其他 App 选中文本直达输入框草稿 | 属于操作系统级跨应用输入入口，仅服务用户输入草稿；严禁自动发送消息，仅只读消费不回写修改来源 App 文本 | Android 缺失 / iOS 无对应系统文本菜单扩展机制（由 Share Extension 覆盖） → **Phase 1 Android 落地** |
| **系统分享流入（Share Sheet / Share Extension）** | Android [MobileInput.kt](../../../android/app/src/main/kotlin/com/skka/ai_chat/MobileInput.kt) / iOS Share Extension + [MobileInput.swift](../../../ios/Runner/MobileInput.swift) | **收窄不开放** | **收窄不开放** | **收窄不开放** | **开放**：系统分享面板送入草稿/附件区 | 属于系统入口能力，仅写入当前编辑草稿与待发附件，禁止自动触发会话发送或绕过会话归属校验 | Android 已有 `ACTION_SEND` / iOS 仅支持文件 Open In → **Phase 2 iOS Share Extension 补齐** |
| **通用现实行动深链与 `.ics` 导出** | `HostActionLauncher` + Android `ai_chat/host_tools` (`start_timer`) + `url_launcher` / `share_plus` | **收窄不直接自动拉起**（Agent 通过 Answer UI 结构化动作或受控工具交付，不静默跳出应用） | **开放**：经 [AnswerUiHostAction](../../../packages/answer_ui/lib/src/contract/answer_ui_core_types.dart) 用户显式点击触发 | **收窄不开放**（小应用继续仅开放 `share.text` / `clipboard.writeText`） | **开放**：通用详情页/消息卡片显式动作复用 | 禁止不可信小应用脚本直接发起 `tel:`、`sms:`、`mailto:` 或外部 App 跳转以防钓鱼与骚扰；严禁静默拨号或自动发送；iOS 无公开倒计时深链需显式返回 `unsupported` | 双端缺失统一封装 → **Phase 1 完成 `HostActionLauncher` 与 Answer UI 宿主接入** |

---

## 3. 四大核心模块设计

### 模块 A：共享端侧视觉能力层（`HostVisionService`）

#### A.1 分层架构与通道复用决策

```mermaid
flowchart TD
    subgraph Native["原生端侧推理层（串行后台队列，完全离线）"]
        AK["Android: ApplicationVision.kt\nML Kit 中文 OCR + Barcode"]
        AS["Android: ScannedPdfText.kt\nPdfRenderer + ML Kit OCR"]
        IK["iOS: ApplicationVision.swift\nVision VNRecognizeText + VNDetectBarcodes"]
        IS["iOS: ScannedPdfText.swift\nPDFKit Page Render + VNRecognizeText"]
    end

    subgraph SharedDart["共享宿主视觉服务层"]
        HVS["HostVisionService\n(lib/services/vision/host_vision_service.dart)\n统一校验 / 互斥 / 错误归一化"]
        MI["MobileInput + DocumentInput\n(扫描 PDF 本地文本摘录)"]
    end

    AK --> HVS
    IK --> HVS
    AS --> MI
    IS --> MI

    HVS --> S1["消费面 1: 小应用 DeviceActions\n(ocr.read / scan.code 零退化)"]
    MI --> S2["消费面 2: 附件管线\n(Android / iOS 扫描 PDF 对等)"]
    HVS --> S3["消费面 3: Agent 只读工具\nextract_image_text / scan_image_code"]
    HVS --> S4["消费面 4 (Phase 2): 输入框快捷扫码 / 拍文档"]
```

- **通道复用原则**：
  - 复用既有 `MethodChannel('ai_chat/application_vision')` 及其方法名 `ocr.read`、`scan.code`，避免维护两套重复的原生 ML Kit / Vision 桥接代码，同时确保现有小应用单测（`test/services/application/device_actions_test.dart`）与原生行为零回归。
  - 原生侧保持既有约束：只接收编码后的图片字节 `Uint8List`（`1 <= bytes.length <= 16_777_216`），**不接受任何宿主机文件路径或 `content://` URI**；解码前先读取尺寸并按长边 `2560px` 降采样，正确应用 EXIF 方向；在 Android 后台 TaskQueue / iOS 串行 `DispatchQueue` 上执行。
  - 在 Dart 侧新建 `lib/services/vision/host_vision_service.dart` 作为唯一访问 `ai_chat/application_vision` 的共享服务。

#### A.2 `HostVisionService` Dart 契约

```dart
enum HostVisionErrorCode {
  invalidArgument, // 空字节、超 16 MiB、非有效图片编码
  notFound,        // 识别成功但未检测到文字或有效条码
  unavailable,     // 非移动平台、缺少原生通道、或原生依赖缺失 (LinkageError)
  busy,            // 同实例并发互斥冲突（调用方未排队时可选抛 busy）
  failed,          // 解码损坏或底层推理异常
}

class HostVisionException implements Exception {
  const HostVisionException(this.code, [this.message]);
  final HostVisionErrorCode code;
  final String? message;
}

class HostVisionOcrResult {
  const HostVisionOcrResult({
    required this.text,
    required this.lines,
  });
  final String text;          // lines.join('\n')
  final List<String> lines;   // 按原生阅读顺序返回的行列表
}

class HostVisionBarcodeResult {
  const HostVisionBarcodeResult({
    required this.value,
    required this.format,     // qr / ean8 / ean13 / upca / upce / code39 / code93 / code128 / codabar / itf / pdf417 / aztec / dataMatrix / microQr / microPdf417 / unknown
  });
  final String value;
  final String format;
}
```

核心接口与行为不变量：
- `static const int maxImageBytes = 16 * 1024 * 1024;`
- `static bool get platformSupported => !kIsWeb && (defaultTargetPlatform == TargetPlatform.android || defaultTargetPlatform == TargetPlatform.iOS);`
- `Future<HostVisionOcrResult> recognizeText(Uint8List imageBytes)`：
  - 前置校验 `imageBytes.isEmpty || imageBytes.length > maxImageBytes` → 抛 `HostVisionException(HostVisionErrorCode.invalidArgument)`。
  - 非支持平台直接抛 `HostVisionException(HostVisionErrorCode.unavailable)`。
  - 统一捕获 `MissingPluginException` → `unavailable`；`PlatformException` 按错误码精确映射 `invalid_argument` / `not_found` / `unavailable` / `busy` / 其余 `failed`。
  - 返回 `lines` 过滤空串后若为空，归一化为 `HostVisionException(HostVisionErrorCode.notFound)`。
- `Future<HostVisionBarcodeResult> scanBarcode(Uint8List imageBytes)`：
  - 同样校验字节上限与平台支持，校验返回 Map 包含非空 `String value` 与 `String format`，缺失或类型异常归一化为 `failed`。
- **并发与串行化**：`HostVisionService` 内置可选的轻量异步串行锁（默认开启 `serializeRequests: true`），确保当 Agent 批量并发调用多个 `extract_image_text`（因工具声明 `isConcurrencySafe: true`）时，请求按 FIFO 顺序进入原生端侧推理引擎，既不压爆移动设备内存，也不产生无意义的 `busy` 抖动。

#### A.3 消费面 1：小应用 `DeviceActions` 零退化复用

- 在 [device_actions.dart](../../../lib/services/application/device_actions.dart) 中通过构造函数注入 `HostVisionService? visionService`（默认实例化 `HostVisionService()`），移除直接持有的 `static const _vision = MethodChannel('ai_chat/application_vision')`。
- `ocr.read` 调用 `_visionService.recognizeText(image)`，成功返回 `{'text': res.text, 'lines': res.lines}`；`scan.code` 调用 `_visionService.scanBarcode(image)`，成功返回 `{'value': res.value, 'format': res.format}`。
- `HostVisionException` 严格映射回既有 `PlatformException(code: ...)` 枚举值（`invalid_argument`、`not_found`、`unavailable`、`busy`、`failed`），保持 [capabilities.dart](../../../lib/services/application/capabilities.dart) 暴露给小应用 JS 的 Promise 错误码 100% 不变。

#### A.4 消费面 2：iOS 扫描 PDF 本地 OCR 补齐（与 Android 对等）

在 `ios/Runner/ScannedPdfText.swift` 新增独立模块，并在 [MobileInput.swift](../../../ios/Runner/MobileInput.swift) 的 `extract(_:name:)` 中接入：

1. **触发前提（与 Android [MobileInput.kt](../../../android/app/src/main/kotlin/com/skka/ai_chat/MobileInput.kt) 100% 对齐）**：
   - 仅当 `PDFDocument(data: data)` 成功加载，且 `!pdf.isLocked && pdf.allowsCopying` 通过后，先遍历最多 100 页读取原生文本层 `page.string`。
   - 仅当原生提取结果去除空白后为空（`text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty`）时，才回退调用 `ScannedPdfText.extract(pdf: pdf, maxText: characterLimit)`。
   - 加密或禁止复制的 PDF 在前置阶段即抛出错误，**绝不通过光栅化 OCR 绕过文档复制保护**。
2. **资源与预算常量（与 [ScannedPdfText.kt](../../../android/app/src/main/kotlin/com/skka/ai_chat/ScannedPdfText.kt) 逐项对齐）**：
   - `maxPages = 8`（最多 OCR 前 8 页）
   - `maxEdge: CGFloat = 2200`（最长边上限 2200px）
   - `maxPixels: Double = 3_000_000`（单页像素面积上限 300 万像素，按 `min(edgeScale, areaScale)` 计算缩放比，防止超大海报 PDF OOM）
   - `totalSeconds: TimeInterval = 15.0`（整体 OCR 总预算 15 秒）
   - `pageSeconds: TimeInterval = 5.0`（单页 OCR 预算 5 秒，结合剩余总预算取较小值）
   - `maxText = 24000`（总字符上限，与 `MobileInput.characterLimit` 和 `DocumentInput.maxCharacters` 一致）
3. **渲染与识别细节**：
   - 使用全局 `DispatchSemaphore(value: 1)` 保证同一时刻最多一个扫描 PDF OCR 任务执行（若已被占用且无法获取，直接返回 `Excerpt(text: "", truncated: true)`，与 Android `active.tryAcquire()` 语义一致）。
   - 每页在 `autoreleasepool` 内通过 `CGContext`（RGB 8-bit、白色背景填充、`page.draw(with: .mediaBox, to: ctx)`，考虑 `page.rotation`）渲染为 `CGImage`，立即送入 `VNImageRequestHandler(cgImage:)` + `VNRecognizeTextRequest`（`.accurate`，语言列表优先 `["zh-Hans", "zh-Hant", "en-US"]` 按 `supportedRecognitionLanguages` 过滤，与 [ApplicationVision.swift](../../../ios/Runner/ApplicationVision.swift) 共享语言选择逻辑）。
   - 页间使用 `"\n\n"` 拼接；若 `processed < pdf.pageCount` 或输出超过 `maxText` 或因超时/并发/异常提前中止，均将 `truncated` 置为 `true`。
4. **Dart 层契约零改动**：
   - [MobileInput.swift](../../../ios/Runner/MobileInput.swift) 继续返回 `["name": name, "size": data.count, "pdfText": truncatedText, "truncated": truncated]`，与 [document_input.dart](../../../lib/services/attachments/document_input.dart) 既有解码逻辑无缝衔接，草稿、历史记录与模型上下文共享同一截断摘录与 `truncated` 标记。

#### A.5 消费面 3：Agent 只读视觉工具（`extract_image_text` / `scan_image_code`）

新增两个原子、只读、离线的 Agent 工具处理器（Phase 1 独立实现并完备单测，Phase 2 接入注册表与投影层）：
- `lib/tools/handlers/extract_image_text_tool_handler.dart`
- `lib/tools/handlers/scan_image_code_tool_handler.dart`

**共同元数据契约**：
- `supportedPlatforms: ['android', 'ios']`
- `requiresConfirmation: false`（纯本地只读推理，无副作用）
- `isConcurrencySafe: true`（可与其他只读工具并行调度，底层由 `HostVisionService` 串行队列保护）
- `canReadAlongsideQuestion: true`
- 同步提供英文为主、中文结构对齐的 `localizedTitle` 与 `localizedDescriptionForModel`（遵循 AGENTS.md 提示词双语规范）。

**输入 Schema（`argumentSchema`）**：

| 工具名 | 参数 | 类型 | 必填 | 说明 |
| --- | --- | --- | --- | --- |
| `extract_image_text` | `image_path` | `string` | 是 | Agent 沙盒内图片路径（本会话已持久化图片附件路径如 `/workspaces/<wsId>/attachments/persisted/...`、`/workspaces/<wsId>/attachments/generated/...`，或当前工作区内的图片文件路径）。 |
| `extract_image_text` | `max_chars` | `integer` | 否 | 最大返回字符数（范围 `200..24000`，默认 `8000`）。 |
| `scan_image_code` | `image_path` | `string` | 是 | Agent 沙盒内图片路径（同上）。 |

**安全路径解析与越权防护（强制约束）**：
1. 必须经由 [FileToolPathPolicy](../../../lib/services/file_tools/file_tool_path_policy.dart) 的 `normalizeSandboxPath(imagePath, cwd: context.cwd)` 规范化路径，拒绝空路径、`\x00`、越界 `..` 逃逸与宿主机真实绝对路径。
2. **目录作用域收窄**：
   - 允许：当前会话解析工作区 `/workspaces/<resolvedWorkspaceId>/...` 内的图片文件（含 `attachments/persisted/...` 与 `attachments/generated/...`）。
   - **明确禁止**：`/memories/...`、`/skills/...`、其他无关工作区 `/workspaces/<otherWorkspaceId>/...`（避免跨工作区越权读取图片）。若 `context.workspace` 存在，必须校验 `normalizedAgentPath` 位于 `context.workspace!.rootAgentPath` 下；若会话持久化附件采用 [ChatAttachmentHostFileResolver](../../../lib/services/attachments/chat_attachment_host_file_resolver.dart) 校验规则，则同时验证文件存在、为常规文件且后缀/魔数属于允许的静态图片格式（`jpg` / `jpeg` / `png` / `webp`）。
3. **字节上限校验**：读取前检查 `file.length()` 位于 `1..16_777_216`，超限直接返回 `image_too_large`，避免内存峰值。
4. **隐私与路径脱敏**：返回给模型的 `ToolResult.data` 与 `summary` 中**只允许出现 `agentPath`**（如 `/workspaces/.default/attachments/persisted/...`），**严禁出现任何宿主机绝对路径**。

**结构化输出契约**：
- `extract_image_text` 成功：
  - `status`: `ToolExecutionStatus.success`
  - `data`: `{'status': 'ok', 'imagePath': agentPath, 'text': clippedText, 'lineCount': lines.length, 'truncated': truncated, 'source': 'on_device_ocr'}`
- `extract_image_text` 未检测到文字（`HostVisionErrorCode.notFound`）：
  - `status`: `ToolExecutionStatus.success`（推理正常完成，图片确无可读文字，避免触发不必要的重试循环）
  - `summary`: `'未在图片中识别到可读文字'`
  - `data`: `{'status': 'not_found', 'imagePath': agentPath, 'text': '', 'lineCount': 0, 'truncated': false, 'message': 'No readable text was detected in the image by on-device OCR. Do not fabricate text.'}`
- `scan_image_code` 成功：
  - `status`: `ToolExecutionStatus.success`
  - `data`: `{'status': 'ok', 'imagePath': agentPath, 'value': res.value, 'format': res.format, 'source': 'on_device_barcode'}`
- `scan_image_code` 未检测到条码（`HostVisionErrorCode.notFound`）：
  - `status`: `ToolExecutionStatus.success`
  - `summary`: `'未在图片中识别到二维码或条码'`
  - `data`: `{'status': 'not_found', 'imagePath': agentPath, 'message': 'No barcode or QR code was detected in the image.'}`
- 不可用/失败（`unavailable` / `failed` / 路径非法 / 文件不存在）：返回 `ToolExecutionStatus.failure` 与对应稳定 `errorMessage`（`invalid_image_path`、`path_outside_workspace`、`file_not_found`、`unsupported_image_format`、`image_too_large`、`vision_unavailable`、`vision_failed`）。

#### A.6 消费面 4：用户输入面扩展预留（Phase 2）

- 在 [chat_photo_sheet.dart](../../../lib/widgets/chat_photo_sheet.dart) 的移动端附件底部面板中，可新增「扫码填入」与「拍文档提字」两个 `AppActionTile`（遵循 [flutter-ui-design](../../../.agents/skills/flutter-ui-design/SKILL.md)，图标统一使用 `LucideIcons` + `AppIcon`）。
- 底层调用 `ImagePicker` 拍照/选图后直接复用 `HostVisionService`，将识别到的条码文本或 OCR 文字**仅追加填入当前输入框草稿**，用户可审阅修改后自行发送；临时拍照文件沿用清理策略立即回收。

---

### 模块 B：iOS / Android 系统能力对等补齐

#### B.1 iOS `create_reminder`（`EventKit` `EKReminder` 真写入）

当前 [AppDelegate.swift](../../../ios/Runner/AppDelegate.swift) 中的 `CalendarReader` 已持有 `EKEventStore` 与串行队列，并注册了 `MethodChannel(name: "ai_chat/host_tools")`。Phase 1 将其重构扩展为统一的 `HostToolsBridge`（保留 `listCalendarEvents` 与 `launchHostIntent` 原有方法签名，外部零破坏）：

1. **请求参数与校验**：
   - `action == "create_reminder"`
   - 读取并校验：
     - `title`: 必填非空字符串（trim 后为空 → 返回 `{"status": "failed", "message": "missing_title"}`）。
     - `dueAt` / `dueTimeMillis`：优先读取 `dueTimeMillis`（`Int64`，由 [default_tool_adapters.dart](../../../lib/services/default_tool_adapters.dart) 补充传入，避免时区/小数秒解析歧义），兼容回退解析 `dueAt` ISO-8601 字符串（支持带/不带 fractional seconds）；两者均无效 → 返回 `{"status": "failed", "message": "invalid_due_at"}`。
     - `note`: 可选字符串（trim 后非空则写入 `reminder.notes`）。
2. **权限申请策略（按需申请，绝不提前索权）**：
   - 在 [Info.plist](../../../ios/Runner/Info.plist) 补充：
     - `NSRemindersFullAccessUsageDescription`：`在你明确确认创建提醒事项时，将提醒保存到系统「提醒事项」。`
     - `NSRemindersUsageDescription`：`在你明确确认创建提醒事项时，将提醒保存到系统「提醒事项」。`
   - 运行时分支：
     - `#available(iOS 17.0, *)`：检查 `EKEventStore.authorizationStatus(for: .reminder)`；若为 `.fullAccess` 或 `.writeOnly` 直接执行写入；若为 `.notDetermined` 调用 `store.requestFullAccessToReminders`（注意 iOS 17 中 `EKReminder` 写入若仅用 `writeOnly` 在部分系统版本读取 `defaultCalendarForNewReminders` 存在兼容性限制，按官方推荐与日历创建保持一致使用 `requestFullAccessToReminders` 并在授权回调后调用 `store.reset()`）；其余状态（`.denied` / `.restricted`）返回 `{"status": "failed", "message": "reminder_permission_denied"}`。
     - iOS 16 及以下：`.authorized` 直接执行；`.notDetermined` 调用 `store.requestAccess(to: .reminder)` 并 `store.reset()`；其余返回 `reminder_permission_denied`。
3. **写入逻辑与返回值**：
   - 在串行后台队列 `queue.async` 中执行，主线程回调 `result(payload)`：
     - 获取目标列表：`store.defaultCalendarForNewReminders() ?? store.calendars(for: .reminder).first(where: { $0.allowsContentModifications })`；不存在则返回 `{"status": "failed", "message": "no_writable_reminder_list"}`。
     - 构造 `EKReminder(eventStore: store)`：设置 `calendar`、`title`、`notes`、`dueDateComponents = Calendar.current.dateComponents([.year, .month, .day, .hour, .minute, .second], from: dueDate)`，并添加 `reminder.addAlarm(EKAlarm(absoluteDate: dueDate))` 确保系统在到点时弹出提醒通知。
     - 调用 `try store.save(reminder, commit: true)`：
       - 成功：`{"status": "launched", "message": "eventkit_reminder_saved"}`。
       - 异常：`{"status": "failed", "message": "eventkit_reminder_save_failed"}`。
4. **Dart 层 [default_tool_adapters.dart](../../../lib/services/default_tool_adapters.dart) 对齐**：
   - `buildDefaultReminderCreator` 在 `arguments` 中新增 `'dueTimeMillis': parsedDueAt.millisecondsSinceEpoch`（保留已有 `title`、`dueAt`、`note`、`hour`、`minutes`，确保 Android 侧零改动兼容）。
   - 响应处理对齐 `buildDefaultCalendarEventCreator` 模式：
     - 当 `result.status == HostIntentStatus.launched && result.message == 'eventkit_reminder_saved'` 时，返回 `summary: '已添加到系统提醒事项：$title'`，`launchMode: 'eventkit_saved'`。
     - 当 `result.status == HostIntentStatus.failed && result.message == 'reminder_permission_denied'` 时，**不再伪装为剪贴板静默成功**，返回 `ToolExecutionStatus.failure`（`errorMessage: 'permission_denied'`，`summary: '未获得系统提醒事项权限，请在系统设置中开启后重试'`，`data: {'reason': 'permission_denied', ...}`），与 [list_calendar_events_tool_handler.dart](../../../lib/tools/handlers/list_calendar_events_tool_handler.dart) 的权限拒绝契约保持一致。
     - 当 `result.status == HostIntentStatus.unavailable` 时，保留既有剪贴板兜底逻辑。

#### B.2 iOS `save_image_to_gallery`（`Photos` `PHPhotoLibrary` 统一桥接）

在 `HostToolsBridge`（[AppDelegate.swift](../../../ios/Runner/AppDelegate.swift)）中新增 `action == "save_image_to_gallery"` 处理分支，直接与 Android [ConversationFileSave.kt](../../../android/app/src/main/kotlin/com/skka/ai_chat/ConversationFileSave.kt) 保持契约对等：

1. **参数契约（与 Android 逐字段一致）**：
   - `sourcePath`（`String?`）与 `imageBytes`（`FlutterStandardTypedData?`）**必须二选一**，禁止同时为空或同时存在；`imageBytes` 若存在必须非空。
   - `fileName`（`String`）必填非空；`mimeType`（`String`）必须以 `"image/"` 开头。
   - 校验失败返回 `FlutterError(code: "invalid_image", message: nil, details: nil)`（与 Android `reply.error("invalid_image", null, null)` 一致）。
2. **仅写权限按需申请（绝不触发读相册权限）**：
   - [Info.plist](../../../ios/Runner/Info.plist) 已存在 `NSPhotoLibraryAddUsageDescription`（`将你选择的图片保存到相册。`）。
   - 仅在用户点击保存、方法被调用时按需检查权限：
     - `#available(iOS 14, *)`：检查 `PHPhotoLibrary.authorizationStatus(for: .addOnly)`；`.authorized` / `.limited` 直接写入；`.notDetermined` 调用 `PHPhotoLibrary.requestAuthorization(for: .addOnly)`；拒绝/受限返回 `{"status": "failed", "message": "photo_add_permission_denied"}`。
     - iOS 13 兜底：使用 `PHPhotoLibrary.authorizationStatus()` / `requestAuthorization`。
3. **后台写入与文件完整性**：
   - 在后台队列读取 `sourcePath` 文件字节或使用 `imageBytes.data`（先校验 `data` 可解码为有效图片或非空有效字节流，避免写入损坏资产）。
   - 使用 `PHPhotoLibrary.shared().performChanges`：
     - 创建 `let request = PHAssetCreationRequest.forAsset()`
     - 配置 `let options = PHAssetResourceCreationOptions(); options.originalFilename = fileName`
     - 调用 `request.addResource(with: .photo, data: data, options: options)`
   - 完成回调切回主线程：
     - 成功：`{"status": "launched", "message": "image_saved"}`
     - 失败：`{"status": "failed", "message": "gallery_save_failed"}`
4. **Dart 层 [chat_attachment_gallery_save_service.dart](../../../lib/services/attachments/chat_attachment_gallery_save_service.dart) 收口**：
   - 删除 `if (platform == TargetPlatform.iOS)` 对 `PhotoManager.editor.saveImage` 的特判代码及 `package:photo_manager/photo_manager.dart` 导入。
   - Android 与 iOS 统一走 `_launchIntent(HostIntentRequest(action: 'save_image_to_gallery', arguments: ...))`。
   - 对返回的 `result.message == 'photo_add_permission_denied'` 映射为精准提示：
     - `isSuccess: false`、`message: '未获得照片写入权限，请在系统设置中允许添加到相册'`、`errorCode: 'permission_denied'`。

#### B.3 工具注册表能力门控收敛

遵循 [宿主能力通用复用与 AI-Native 边界](../../architecture/host-capabilities-and-ai-native-reuse.md) 第 4 条「不得向模型暴露必然返回 `unsupported` 的工具」：

1. **Phase 1 静态平台收窄（零冲突立即生效）**：
   - [create_reminder_tool_handler.dart](../../../lib/tools/handlers/create_reminder_tool_handler.dart)：在 `ToolDefinition` 中显式设置 `supportedPlatforms: ['android', 'ios']`。
   - [create_calendar_event_tool_handler.dart](../../../lib/tools/handlers/create_calendar_event_tool_handler.dart)：显式设置 `supportedPlatforms: ['android', 'ios']`。
   - [share_result_tool_handler.dart](../../../lib/tools/handlers/share_result_tool_handler.dart)：显式设置 `supportedPlatforms: ['android', 'ios']`（Web/Desktop 当前不提供一致的系统分享面板体验）。
   - `extract_image_text` / `scan_image_code`：创建之初即声明 `supportedPlatforms: ['android', 'ios']`。
   - 经由 [start_app.dart](../../../lib/bootstrap/start_app.dart) 中已有的 `runtimeRegistry.getDefinitionsForPlatform(_resolveRuntimePlatform())` 自动过滤，Web 与桌面端立即不再向模型暴露上述工具。
2. **Phase 2 宿主能力驱动门控（`HostCapabilityProfile`）**：
   - 在 `lib/services/host/host_capability_profile.dart` 定义不可变能力声明对象：
     - `supportsLocalVision`（Android/iOS 为 `true`）
     - `supportsSystemReminders`（Android/iOS 为 `true`）
     - `supportsSystemCalendar`（Android/iOS 为 `true`）
     - `supportsSystemShare`（Android/iOS 为 `true`）
     - `supportsApplications`（对齐 `ApplicationCapabilities.platformSupported`）
   - 在 [buildDefaultToolRuntimeRegistry](../../../lib/tools/default_tool_runtime_registry.dart) 中接受可选 `HostCapabilityProfile? hostCapabilities`，在注册阶段直接按能力开关决定是否注册对应 `ToolHandler`（效仿当前 `supportsApps` 的注册表边界省略模式），确保既不暴露给 Planner，也防止旧轮次/异常工具调用绕过注册表。

---

### 模块 C：系统外部内容流入补齐

#### C.1 Android `ACTION_PROCESS_TEXT` 划词直入草稿

1. **Manifest 声明（[AndroidManifest.xml](../../../android/app/src/main/AndroidManifest.xml)）**：
   - 在 `MainActivity` 中增加独立 `<intent-filter>`（不与 `ACTION_SEND` 混写，便于显示清晰的划词菜单名称）：
     ```xml
     <intent-filter android:label="问 AI Chat">
         <action android:name="android.intent.action.PROCESS_TEXT" />
         <category android:name="android.intent.category.DEFAULT" />
         <data android:mimeType="text/plain" />
     </intent-filter>
     ```
   - 保持 `MainActivity` 既有 `android:launchMode="singleTop"`，确保热唤起触发 `onNewIntent(intent)` 并由现有 `mobileInput?.capture(intent)` 接收。
2. **原生接收与边界控制（[MobileInput.kt](../../../android/app/src/main/kotlin/com/skka/ai_chat/MobileInput.kt)）**：
   - 新增内部暂存字段 `private var processText: String? = null` 与 `private var processTextTruncated = false`。
   - `capture(intent)` 新增分支处理 `intent.action == Intent.ACTION_PROCESS_TEXT`：
     - 读取 `intent.getCharSequenceExtra(Intent.EXTRA_PROCESS_TEXT)?.toString()?.trim()`。
     - 若非空，按 `MAX_TEXT`（`24000` 字符）安全截断（不劈裂代理对），记录 `processText` 与 `processTextTruncated`。
     - **只读原则**：无论 `EXTRA_PROCESS_TEXT_READONLY` 为何值，均不回写 `Activity.RESULT_OK` 覆盖来源 App 的选中文字。
     - 立即清空 `intent.action = null` 防止旋转/重建重复触发，随后通过 `channel.invokeMethod("incoming", null)` 通知 Flutter。
   - `hasShared` 返回 `incoming.isNotEmpty() || sharedText != null || processText != null || skipped > 0`。
   - `takeShared` 消费时：
     - 若 `processText != null`，在返回列表中加入结构化条目 `mapOf("draftText" to text, "truncated" to truncated)`，随后清空暂存字段。
     - 保留原有 `ACTION_SEND` 纯文本转 `Shared.txt` 或按需共存逻辑，不影响既有 `ACTION_SEND` 附件单测。
3. **Dart 桥接与草稿归属保护（[mobile_input.dart](../../../lib/services/attachments/mobile_input.dart) + [chat_input.dart](../../../lib/widgets/chat_input.dart)）**：
   - 在 `MobileInput` 新增结构化接收结果（保持既有 `MobileInput.read(...)` 签名向后兼容）：
     ```dart
     class MobileInputReadResult {
       const MobileInputReadResult({
         this.attachments = const [],
         this.draftTexts = const [],
         this.draftTextTruncated = false,
       });
       final List<ChatAttachment> attachments;
       final List<String> draftTexts;
       final bool draftTextTruncated;
     }
     ```
     提供 `MobileInput.readWithDraft(String method, ...)`（原有 `MobileInput.read` 内部委托并仅返回 `attachments`）。
   - 在 [chat_input.dart](../../../lib/widgets/chat_input.dart) 的 `_acceptSharedFiles` 中：
     - 当收到 `draftTexts` 时，仍严格执行 `mounted && ownsDraft()` 与初始化就绪门控。
     - 若当前会话不支持文件附件但支持输入草稿（例如外部后端会话），**允许写入 `draftTexts`**，仅对同时携带的文件附件做拒绝提示。
     - 合并策略：若当前草稿为空则直接填入；若已有未发送草稿，则以 `\n\n` 拼接到末尾并同步 `composerDocumentControllerProvider`，将光标置于末尾。
     - 若 `draftTextTruncated == true`，弹出轻提示 `SnackBar('选中文本较长，已截取前 24000 字填入草稿')`。
     - **铁律**：仅填草稿，**严禁自动提交或触发发送管线**。

#### C.2 iOS Share Extension 设计方案（Phase 2 独立交付单元）

> **交付标注**：本小节涉及在 Xcode 工程中新建 `ShareExtension` Target、配置 App Group 与签名 Entitlements，明确划归 **Phase 2** 独立交付，不阻塞 Phase 1 任意代码开发。

1. **工程与容器配置**：
   - 新增 iOS Target：`AIChatShareExtension`（Bundle ID：`com.skka.ai_chat.ShareExtension`；与主 App `com.skka.ai_chat` 保持同前缀规则）。
   - 主 App 与扩展共同启用 App Group：`group.com.skka.ai_chat`（需在主 App 与扩展的 `.entitlements` 及 Apple Developer Profile 中成对配置）。
   - 主 App [Info.plist](../../../ios/Runner/Info.plist) 注册内部私有 URL Scheme（如 `aichat`），仅用于 Share Extension 唤起主 App，不暴露通用外部命令执行能力。
2. **扩展进程架构与 120 MB 内存红线控制**：
   - 扩展必须采用纯原生 Swift 轻量 `UIViewController`（**严禁在扩展进程初始化 `FlutterEngine`**，确保峰值内存控制在 `<= 35 MB`，远离 iOS 120 MB 强杀阈值）。
   - 支持接收类型（`NSExtensionActivationRule` 显式谓词，禁止通配 `TRUEPREDICATE`）：
     - 网页链接（`UTType.url`）、纯文本（`UTType.plainText`）、图片（`jpeg`/`png`/`webp`，最多 4 张）、文档（`pdf`/`docx`/`xlsx`/`txt`/`csv`/`md`，最多 4 个）。
   - 流式落盘，不做重处理：
     - 校验单批最多 4 项、单文件 `<= 12 MiB`（超限项计入 `skipped`）。
     - 通过 `FileManager.default.copyItem` 或分块流式写入 App Group 容器目录 `SharedInbox/<UUID>/`；**不在扩展进程内解码大图、不运行 Vision OCR、不解析 PDF**。
     - 原子写入 `SharedInbox/<UUID>/manifest.json`（包含 `version: 1`、`createdAt`、`draftText`、`files: [{fileName, relativePath, uti, byteSize}]`、`skipped`）。
3. **主 App 唤醒、一次性消费与临时文件清理边界**：
   - 扩展写完 `manifest.json` 后调用主 App URL `aichat://share-import?batch=<UUID>`，随后立即 `extensionContext?.completeRequest(returningItems: nil)` 退出扩展进程释放内存。
   - 主 App [SceneDelegate](../../../ios/Runner/AppDelegate.swift) 拦截 `aichat://share-import`，校验 `batch` 为合法 UUID（防止路径遍历），交由 [MobileInput.swift](../../../ios/Runner/MobileInput.swift) 入队并触发 `incoming`。
   - 主 App 在 `takeShared` 消费该批次时，复用现有 `MobileInput.extract(_:name:)` 管线（含 Phase 1 补齐的 `ScannedPdfText.swift`），消费完成后在 `defer` 块中**立即删除整个 `SharedInbox/<UUID>/` 目录**。
   - **孤儿目录回收**：主 App 启动初始化 `MobileInput` 时，在后台队列扫描 `SharedInbox/`，自动清理创建时间早于 24 小时或缺少有效 `manifest.json` 的残留批次目录，防止用户中途取消或进程被杀导致共享容器存储泄露。
   - 同样遵循**仅填充草稿与附件区、严禁自动发送**的不变量。

---

### 模块 D：通用现实行动深链服务（`HostActionLauncher`）

#### D.1 服务边界与请求契约

在 `lib/services/host/host_action_launcher.dart` 建立 Standard 共享宿主服务，统一承载所有「从应用内显式跳往现实世界」的安全深链与文件导出动作，同时服务 **Answer UI 行动面**、消息卡片与后续受控输出场景。

```dart
enum HostActionStatus {
  launched,      // 已成功拉起系统应用或分享面板
  cancelled,     // 用户主动取消（如关闭分享面板）
  invalidInput,  // 参数校验不通过或协议不在白名单内
  unsupported,   // 当前宿主平台或设备无对应处理能力（如 iOS 倒计时、无地图/拨号器）
  failed,        // 拉起异常或临时文件写入失败
}

class HostActionResult {
  const HostActionResult({
    required this.status,
    this.errorCode,
    this.userMessage,
  });
  final HostActionStatus status;
  final String? errorCode;
  final String? userMessage;
}

sealed class HostActionRequest {
  const HostActionRequest();
}

final class HostDialAction extends HostActionRequest {
  const HostDialAction({required this.phoneNumber});
  final String phoneNumber;
}

final class HostEmailAction extends HostActionRequest {
  const HostEmailAction({required this.to, this.subject, this.body});
  final String to;
  final String? subject;
  final String? body;
}

final class HostSmsAction extends HostActionRequest {
  const HostSmsAction({required this.phoneNumber, this.body});
  final String phoneNumber;
  final String? body;
}

final class HostMapNavigationAction extends HostActionRequest {
  const HostMapNavigationAction({
    required this.label,
    this.latitude,
    this.longitude,
    this.query,
  });
  final String label;
  final double? latitude;
  final double? longitude;
  final String? query;
}

final class HostStartTimerAction extends HostActionRequest {
  const HostStartTimerAction({
    required this.durationSeconds,
    this.label,
  });
  final int durationSeconds;
  final String? label;
}

final class HostExportIcsAction extends HostActionRequest {
  const HostExportIcsAction({
    required this.title,
    required this.startAt,
    this.endAt,
    this.location,
    this.notes,
  });
  final String title;
  final DateTime startAt;
  final DateTime? endAt;
  final String? location;
  final String? notes;
}
```

#### D.2 六类动作的平台实现与安全规则

| 动作类型 | 校验与脱敏规则 | Android 实现 | iOS 实现 | 禁止事项与降级 |
| --- | --- | --- | --- | --- |
| **拨号（`HostDialAction`）** | 仅允许 `[+\d\s\-().#*]` 且含至少 3 位数字、总长 `<= 32`；清洗空格与分隔符后构造 `Uri(scheme: 'tel', path: sanitized)` | `launchUrl(uri, mode: LaunchMode.externalApplication)` 打开系统拨号盘 | 同左，系统弹出拨号确认 / 打开电话 | **严禁**申请 `CALL_PHONE` 静默直拨；**严禁**使用 `telprompt:` 非标协议 |
| **邮件（`HostEmailAction`）** | 校验合法邮箱格式（无换行/CRLF 注入）；`subject`/`body` 长度上限 8000 字，使用 RFC 3986 percent-encoding（空格编码为 `%20` 而非 `+`） | `mailto:` 外链唤起默认邮件客户端草稿页 | 同左 | 仅预填草稿，禁止自动发送；无邮件客户端时返回 `unsupported` 与清晰提示 |
| **短信（`HostSmsAction`）** | 号码校验同拨号；`body` 上限 2000 字 | `sms:<num>?body=<encoded>` | `sms:<num>&body=<encoded>`（或 iOS 标准 `Uri(scheme: 'sms', path: num, queryParameters: {'body': body})` 兼容验证） | 仅打开系统短信编辑草稿，严禁申请 `SEND_SMS` 权限或静默发送 |
| **地图导航（`HostMapNavigationAction`）** | 若提供经纬度必须成对有效（`lat ∈ [-90, 90]`、`lng ∈ [-180, 180]`，非 `NaN`/无穷大）；否则 `query` 或 `label` 必须非空 | 优先拉起 `geo:<lat>,<lng>?q=<encoded>`（无坐标时 `geo:0,0?q=<encoded>`）；若返回 `false` 降级 `https://www.google.com/maps/search/?api=1&query=...` 或通用地图网页 | 优先拉起 Apple Maps Universal Link `https://maps.apple.com/?q=<encoded>&ll=<lat>,<lng>`（系统已装 Apple Maps 时原生接管，未装时安全落回网页） | 严禁注入未校验的第三方私有 URL Scheme |
| **系统倒计时（`HostStartTimerAction`）** | `durationSeconds ∈ [1, 86400]`，`label` 长度 `<= 120` | 通过 `ai_chat/host_tools` → `launchHostIntent(action: "start_timer")` 发起 `AlarmClock.ACTION_SET_TIMER`（`EXTRA_LENGTH`、`EXTRA_MESSAGE`、`EXTRA_SKIP_UI = false`） | 显式返回 `HostActionStatus.unsupported`（`errorCode: 'ios_timer_unsupported'`，`userMessage: 'iOS 暂不支持从应用内直接启动系统倒计时，建议改用提醒事项'`） | Android 必须 `EXTRA_SKIP_UI = false` 让用户可见确认；iOS 绝不伪造成功 |
| **`.ics` 日程导出（`HostExportIcsAction`）** | `title` 非空；`endAt` 省略时默认 `startAt + 1h`，且必须 `>= startAt` | 本地纯 Dart 生成符合 RFC 5545 的 `.ics`（UTC `DTSTAMP`/`DTSTART`/`DTEND`、转义 `\` `,` `;` `\n`、按 75 字节折行），写入系统临时目录后经 `SharePlus.instance.share(ShareParams(files: [XFile(path, mimeType: 'text/calendar')]))` 分享；结束后回收临时文件 | 同左（附带 iPad `sharePositionOrigin` 锚点，系统分享面板可直接选「添加到日历」） | 禁止将 `.ics` 永久残留于工作区或缓存目录；用户关闭面板返回 `cancelled` 而非失败 |

#### D.3 Answer UI 行动面桥接设计

- **纯 Dart 契约扩展**（[answer_ui_core_types.dart](../../../packages/answer_ui/lib/src/contract/answer_ui_core_types.dart)）：
  - 保持 `packages/answer_ui` 零 Flutter 依赖。新增 `AnswerUiHostExternalAction`（继承自 `AnswerUiHostAction`），以纯 Dart 枚举 `AnswerUiExternalActionKind`（`dial`、`email`、`sms`、`mapNavigation`、`startTimer`、`exportIcs`）和只读字段 map `payload` 描述现实行动意图，不直接依赖宿主服务类。
- **宿主桥接**（[answer_ui_markdown_bridge.dart](../../../lib/widgets/answer_ui/answer_ui_markdown_bridge.dart)）：
  - 在 `HostAnswerUiActionPort` 中注入可选 `HostActionLauncher? actionLauncher`（默认实例 `HostActionLauncher()`）。
  - 处理 `AnswerUiHostExternalAction` 时，将 `payload` 反序列化为对应的 `HostActionRequest` 并调用 `actionLauncher.launch(request)`。
  - 若返回 `invalidInput` / `unsupported` / `failed` 且 `context.mounted`，按 [flutter-ui-design](../../../.agents/skills/flutter-ui-design/SKILL.md) 规范使用浮动 `SnackBar` 呈现安全中文说明（不泄露原始内部异常栈或未校验 URL）；`cancelled` 保持静默不打扰。
  - 既有 `AnswerUiOpenLinkAction` 继续走 [reader_link.dart](../../../lib/widgets/markdown/reader_link.dart) 的 `http`/`https` 白名单链路，不放宽普通 Markdown 链接的协议限制。

---

## 4. 分阶段实施拆解（Phase 1 / Phase 2）

### 4.1 工作区冲突隔离约束

当前仓库工作区已存在进行中的 Labs / 个人助手未提交修改，主要涉及以下文件：
- `lib/tools/default_tool_runtime_registry.dart`
- `lib/bootstrap/start_app.dart`
- `lib/bootstrap/product_composition.dart`
- `lib/services/tool_policy_service.dart`
- `lib/services/tool_result_context_projector.dart`
- `lib/controllers/chat_send_coordinator.dart`
- `lib/labs/phone/**`、`android/app/src/labs/**`

**Phase 1 强约束**：所有 Phase 1 并行开发 Track **严格不修改上述任一未提交文件**，且**不依赖在 Xcode 中新建 Target 或变更签名配置**，可立即分为 4 个独立 Track 并行推进与独立验收。

### 4.2 Phase 1：立即可并行落地的 4 条开发轨道

#### Track 1A：共享端侧视觉层 + iOS 扫描 PDF OCR + Agent 视觉工具处理器

| 类型 | 文件路径 | 核心改动与契约 |
| --- | --- | --- |
| 新增 | `lib/services/vision/host_vision_service.dart` | 实现 `HostVisionService`、`HostVisionOcrResult`、`HostVisionBarcodeResult`、`HostVisionErrorCode`、`HostVisionException`、16 MiB 校验与串行队列 |
| 修改 | [device_actions.dart](../../../lib/services/application/device_actions.dart) | 注入 `HostVisionService`，移除直接 `_vision` MethodChannel 调用，保持错误码与返回结构零退化 |
| 新增 | `ios/Runner/ScannedPdfText.swift` | 实现基于 `PDFKit` + `Vision` 的扫描 PDF 本地 OCR（8 页 / 2200px / 300 万像素 / 15s 总预算 / 5s 单页 / 24000 字 / 信号量互斥） |
| 修改 | [MobileInput.swift](../../../ios/Runner/MobileInput.swift) | PDF 原生文本层为空且通过 `!isLocked && allowsCopying` 时调用 `ScannedPdfText.extract` 回退 |
| 新增 | `lib/tools/handlers/extract_image_text_tool_handler.dart` | 实现 `extract_image_text` 只读工具处理器（双语定义、沙盒与当前工作区路径边界校验、`HostVisionService` 调用、结构化结果） |
| 新增 | `lib/tools/handlers/scan_image_code_tool_handler.dart` | 实现 `scan_image_code` 只读工具处理器（同上边界校验与结构化条码结果） |
| 新增单测 | `test/services/vision/host_vision_service_test.dart` | 覆盖正常 OCR/扫码、空字节与超 16 MiB、`not_found`/`unavailable`/`busy`/`failed` 错误归一化、并发调用串行排队 |
| 新增单测 | `test/tools/handlers/vision_tool_handlers_test.dart` | 覆盖参数校验、工作区内持久化图片正常识别、`not_found` 非报错态、拒绝 `/memories/` `/skills/` 跨工作区与宿主机路径、拒绝超大或非图片文件、输出不含宿主机路径 |
| 回归单测 | `test/services/application/device_actions_test.dart` | 验证既有小应用 `ocr.read` / `scan.code` 全部测试零修改通过 |

#### Track 1B：iOS 系统能力对等补齐（Reminder + Gallery）与平台门控收敛

| 类型 | 文件路径 | 核心改动与契约 |
| --- | --- | --- |
| 修改 | [AppDelegate.swift](../../../ios/Runner/AppDelegate.swift) | `CalendarReader` 升级为 `HostToolsBridge`，补齐 `create_reminder`（`EventKit` `EKReminder` + iOS 17/旧版权限兼容）与 `save_image_to_gallery`（`Photos` `.addOnly` 按需申请 + `PHAssetCreationRequest`） |
| 修改 | [Info.plist](../../../ios/Runner/Info.plist) | 补齐 `NSRemindersFullAccessUsageDescription` 与 `NSRemindersUsageDescription` |
| 修改 | [chat_attachment_gallery_save_service.dart](../../../lib/services/attachments/chat_attachment_gallery_save_service.dart) | 移除 iOS `PhotoManager.editor` 旁路，双端统一走 `ai_chat/host_tools` `save_image_to_gallery`，补充 `photo_add_permission_denied` 精确提示 |
| 修改 | [default_tool_adapters.dart](../../../lib/services/default_tool_adapters.dart) | `buildDefaultReminderCreator` 传递 `dueTimeMillis`，识别 `eventkit_reminder_saved` 直写语义，区分 `reminder_permission_denied`（返回失败而非剪贴板伪成功） |
| 修改 | [create_reminder_tool_handler.dart](../../../lib/tools/handlers/create_reminder_tool_handler.dart) | 显式收窄 `supportedPlatforms: ['android', 'ios']` |
| 修改 | [create_calendar_event_tool_handler.dart](../../../lib/tools/handlers/create_calendar_event_tool_handler.dart) | 显式收窄 `supportedPlatforms: ['android', 'ios']` |
| 修改 | [share_result_tool_handler.dart](../../../lib/tools/handlers/share_result_tool_handler.dart) | 显式收窄 `supportedPlatforms: ['android', 'ios']` |
| 更新单测 | `test/services/attachments/chat_attachment_gallery_save_service_test.dart` | 改为验证 iOS 通过 `ai_chat/host_tools` `save_image_to_gallery` 保存、覆盖 `photo_add_permission_denied` 与缺失文件分支 |
| 更新/新增单测 | `test/services/default_tool_adapters_test.dart`、`test/tools/handlers/host_platform_gating_test.dart` | 验证 `eventkit_reminder_saved`、`reminder_permission_denied`、Android 闹钟/日历回退，以及 `create_reminder` / `create_calendar_event` / `share_result` 在 `web`/`macos`/`windows`/`linux` 下不被 `getDefinitionsForPlatform` 暴露 |

#### Track 1C：Android `ACTION_PROCESS_TEXT` 划词直入草稿

| 类型 | 文件路径 | 核心改动与契约 |
| --- | --- | --- |
| 修改 | [AndroidManifest.xml](../../../android/app/src/main/AndroidManifest.xml) | 为 `MainActivity` 新增 `ACTION_PROCESS_TEXT` + `text/plain` 的 `<intent-filter>` |
| 修改 | [MobileInput.kt](../../../android/app/src/main/kotlin/com/skka/ai_chat/MobileInput.kt) | 捕获 `ACTION_PROCESS_TEXT`（`EXTRA_PROCESS_TEXT`），按 24000 字截断并在 `takeShared` 中输出 `draftText` + `truncated`，消费后清空 `intent.action` |
| 修改 | [mobile_input.dart](../../../lib/services/attachments/mobile_input.dart) | 新增 `MobileInputReadResult` 与 `MobileInput.readWithDraft(...)`，兼容原有 `MobileInput.read(...)` |
| 修改 | [chat_input.dart](../../../lib/widgets/chat_input.dart) | `_acceptSharedFiles` 消费 `draftTexts` 填入/拼接当前会话草稿，遵守 `ownsDraft()` 与初始化门控，严禁自动发送 |
| 更新单测 | `test/services/mobile_input_test.dart`、`test/widgets/chat_input_test.dart` | 覆盖 `draftText` 空草稿填入、已有草稿拼接、超长截断提示、会话切换丢弃（`ownsDraft` 失效）以及验证绝不触发发送回调 |

#### Track 1D：通用现实行动深链服务（`HostActionLauncher`）与 Answer UI 桥接

| 类型 | 文件路径 | 核心改动与契约 |
| --- | --- | --- |
| 新增 | `lib/services/host/host_action_launcher.dart` | 实现 `HostActionLauncher`、`HostActionRequest` 6 类密封动作、协议白名单校验、RFC 5545 `.ics` 生成与临时文件回收 |
| 修改 | [MainActivity.kt](../../../android/app/src/main/kotlin/com/skka/ai_chat/MainActivity.kt) | `ai_chat/host_tools` 的 `launchHostIntent` 新增 `start_timer`（`AlarmClock.ACTION_SET_TIMER`，`EXTRA_SKIP_UI = false`） |
| 修改 | [answer_ui_core_types.dart](../../../packages/answer_ui/lib/src/contract/answer_ui_core_types.dart) | 扩展纯 Dart 契约 `AnswerUiHostExternalAction` 与 `AnswerUiExternalActionKind`（零 Flutter 依赖） |
| 修改 | [answer_ui_markdown_bridge.dart](../../../lib/widgets/answer_ui/answer_ui_markdown_bridge.dart) | `HostAnswerUiActionPort` 接入 `HostActionLauncher` 处理 `AnswerUiHostExternalAction` 并提供安全失败 `SnackBar` |
| 新增单测 | `test/services/host/host_action_launcher_test.dart` | 覆盖 6 类动作的合法构造、非法号码/邮箱/经纬度/时长拒绝、Android/iOS 地图与倒计时平台差异、`.ics` 转义与临时文件清理、取消态不报错 |
| 新增单测 | `test/widgets/answer_ui/answer_ui_host_action_bridge_test.dart` | 验证 Answer UI 触发 `AnswerUiHostExternalAction` 委托至 `HostActionLauncher` 及失败提示、取消静默行为 |

### 4.3 Phase 2：集成接线、Xcode 扩展 Target 与真机复核

1. **视觉工具注册表与运行链路接线**（待工作区既有未提交文件稳定合入后执行）：
   - 在 [default_tool_runtime_registry.dart](../../../lib/tools/default_tool_runtime_registry.dart) 注册 `ExtractImageTextToolHandler` 与 `ScanImageCodeToolHandler`（由 `HostCapabilityProfile.supportsLocalVision` 门控）。
   - 同步更新 `lib/tools/core/tool_display_names.dart`、`lib/widgets/animations/tool_action_glyph.dart`、[tool_policy_service.dart](../../../lib/services/tool_policy_service.dart)、`lib/services/tool_result_context_projector.dart`、`lib/utils/diagnostics/diagnostic_event.dart` 与 [start_app.dart](../../../lib/bootstrap/start_app.dart)。
   - 新增工具回合集成测试，验证在 `TurnHarness` 中模型对附件图片调用 `extract_image_text` / `scan_image_code` 的完整闭环与上下文投影脱敏。
2. **宿主能力驱动门控（`HostCapabilityProfile`）**：
   - 在 `lib/services/host/host_capability_profile.dart` 与 [default_tool_runtime_registry.dart](../../../lib/tools/default_tool_runtime_registry.dart) 落地能力对象，彻底以运行时能力声明驱动所有宿主工具注册。
3. **iOS Share Extension Target 工程落地**：
   - 在 Xcode 新建 `AIChatShareExtension` Target、配置 App Group `group.com.skka.ai_chat`、实现流式入箱与 `MobileInput.swift` 一次性消费及 24h 孤儿清理，并在真机通过 `bash scripts/ios_install_release.sh` 验证 Safari/相册/备忘录分享链路。
4. **消费面 4 输入框快捷扫码/拍文档 UI 与 Answer UI 现实行动 DSL 渲染**：
   - 在 [chat_photo_sheet.dart](../../../lib/widgets/chat_photo_sheet.dart) 落地扫码与拍文档快捷入口。
   - 在 `packages/answer_ui` 组件目录中按需暴露地点导航、联系、倒计时与入历按钮，消费 `AnswerUiHostExternalAction`。

---

## 5. 安全、隐私与回归验收标准

### 5.1 权限与隐私红线

- **冷启动零索权**：应用冷启动、切换会话、打开设置页或浏览历史消息时，严禁触发提醒事项、日历、相册写入或相机权限弹窗；所有系统权限仅在用户显式点击或确认对应工具调用时按需申请。
- **权限拒绝与取消语义真实**：
  - 用户拒绝提醒或相册写入权限时，必须明确返回 `permission_denied` 并引导前往系统设置，**严禁伪造成功态或静默覆盖用户剪贴板**。
  - 用户在分享面板、选择器或确认框取消时，保持原状态且不展示误导性错误提示。
- **沙盒路径与数据最小化**：
  - `extract_image_text` 与 `scan_image_code` 仅允许读取当前会话所属工作区内的图片文件，严格拒绝 `/memories/`、`/skills/`、跨工作区路径与宿主机绝对路径，返回值中不得泄露任何宿主机路径。
  - OCR 文本、条码载荷、外部划词文本与分享文本均为非信任输入：OCR/条码结果仅作当轮受控工具上下文投影，不得未经用户明确要求写入长期记忆；外部流入文本仅填入可编辑草稿，**严禁自动发送**。
- **无静默现实副作用**：`HostActionLauncher` 严格白名单校验协议，禁止静默拨号（无 `CALL_PHONE`）、禁止静默发短信（无 `SEND_SMS`）、禁止静默发邮件、Android 倒计时强制 `EXTRA_SKIP_UI = false`。
- **Standard / Labs 严格隔离**：所有新增共享宿主能力全部位于 Standard 路径（`lib/services/`、`lib/tools/`、`android/app/src/main/`、`ios/Runner/`），不引用 `lib/labs/` 或 `android/app/src/labs/`。

### 5.2 自动化校验基线

每个 Track 落地与合并前，必须通过以下全部离线校验命令：

```bash
dart analyze analysis_options.yaml lib test integration_test scripts tool
dart run tool/check_product_imports.dart
flutter test test/scripts/documentation_test.dart
flutter test test/scripts/model_execution_boundary_test.dart
python3 scripts/lint_private_paths.py
unset RUN_LIVE_SKILL_TEST
flutter test --no-pub --exclude-tags live-headless-agent
```

### 5.3 Android / iOS 真机验收清单

- **Android 真机（经 `bash scripts/android_install_debug.sh "$ANDROID_SERIAL"` 安装 Standard Debug）**：
  1. 在浏览器或备忘录中长按选中一段文字 → 点击系统菜单「问 AI Chat」→ 唤起应用并填入当前会话输入框草稿（冷启动与热唤起各验一次），确认未自动发送；已有草稿时正确拼接。
  2. 点击 Answer UI / 测试入口触发 `HostActionLauncher`：电话仅打开拨号盘、邮件/短信仅打开预填草稿、地图正确唤起导航、`start_timer` 打开系统时钟确认页（不跳过 UI）、`.ics` 导出拉起系统分享面板且退出后无临时文件残留。
  3. 回归验证已有小应用 `ocr.read` / `scan.code`、扫描件 PDF 导入、`create_reminder` 与 `save_image_to_gallery` 行为无退化。
- **iOS 真机（经 `bash scripts/ios_install_release.sh "$IOS_DEVICE_ID"` 安装签名 Standard Release）**：
  1. **扫描件 PDF OCR**：导入一份纯图片扫描版 PDF（无文本层、未加密），确认本地提取到可读文字并正确展示截断状态；导入加密/禁止复制 PDF 确认被安全拒绝。
  2. **`create_reminder`**：首次确认创建提醒弹出系统提醒事项权限弹窗，允许后在系统「提醒事项」App 中可见标题、备注与到点闹钟；系统设置关闭权限后重试，确认返回明确权限拒绝提示而非伪成功。
  3. **`save_image_to_gallery`**：在会话图片/生成图点击「保存到相册」，确认仅申请「仅添加照片」权限并成功写入系统相册；关闭写入权限后重试，确认给出精确权限提示。
  4. **`HostActionLauncher`**：验证电话/邮件/短信/Apple Maps 跳转与 `.ics` 分享添加到日历；验证倒计时返回 `unsupported` 清晰提示而不崩溃或伪造成功。
  5. **小应用回归**：确认打开声明 `ocr` / `scan` 的小应用，拍照识别与扫码结果与重构前完全一致。
