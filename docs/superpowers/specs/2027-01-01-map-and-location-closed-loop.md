# 地图组件、按需定位与现实导航闭环设计规范

> **状态**：设计规范（Draft for Implementation）
> **范围**：Standard 与 Labs 共享（严格遵守 Standard/Labs 边界，不引入 Labs 专属设备自动化能力）
> **依赖基线**：[宿主能力通用复用与 AI-Native 边界](../../architecture/host-capabilities-and-ai-native-reuse.md) · [Answer UI 渲染框架边界](../../architecture/answer-ui-framework.md) · [通用远程 MCP 接入与授权边界](../../architecture/remote-mcp-boundary.md) · [Skill 与宿主动作边界](../../architecture/skill-and-host-actions.md) · [界面与交互规范](../../../.agents/skills/flutter-ui-design/SKILL.md)

---

## 1. 背景与目标

### 1.1 问题陈述

当前 FlutterAIChat 在文本问答、联网检索、原生富回答渲染（[packages/answer_ui](../../../packages/answer_ui/pubspec.yaml) 已内置 41 个组件）以及系统日历/提醒/分享等现实宿主能力方面已形成基础闭环，但在**空间感知、地理信息呈现与出行导航接力**场景下仍存在 4 个断层：

1. **缺少按需空间感知**：当用户询问“附近有什么安静的咖啡馆”“从我现在的位置去虹桥站怎么走”时，Agent 无法按需获取当前城市或坐标，只能反问用户手动输入地址。
2. **缺少真实 POI 与路线数据源**：模型仅凭训练记忆或网页碎片回答地点、营业状态、距离与路线时，容易产生地址陈旧、经纬度幻觉或空间折返规划问题。
3. **缺少原生空间视图组件**：现有 Answer UI 支持 `MediaCard`、`Timeline`、`CompareView`、`DataTable` 与基础图表，但面对多地点分布与分日行程路线时，缺少原生 `MapView` 与 `PlaceCard` 空间呈现，用户难以直观判断景点聚类与通勤顺路程度。
4. **缺少现实导航接力闭环**：用户看完推荐地点或攻略后，仍需手动复制地名、切出应用、粘贴到高德/百度/Apple Maps/Google Maps 中二次搜索，违背“Agent 产出的，用户原则上能一键落到现实”的 AI-Native 原则。

### 1.2 核心目标

构建一套**分层解耦、离线可用、多源可插拔、隐私受控**的地图与定位闭环架构：

1. **共享宿主定位层（`HostLocationService`）**：以 Android / iOS 统一 MethodChannel 契约提供按需、单次、可取消、分粗/精两档授权的定位能力，严禁后台常驻采集，严禁将实时坐标写入长期记忆或持久化摘要。
2. **复用通用远程 MCP 获取真实地理数据**：基于现有 [RemoteMcpManager](../../../lib/services/mcp/remote_mcp_manager.dart) 与 [McpCatalogPanel](../../../lib/widgets/settings/mcp_catalog_panel.dart) 引入精选地图 MCP 接入引导与凭据隔离；统一 WGS-84 / GCJ-02 / BD-09 坐标系标注与宿主侧精确转换，严禁模型手算偏移；建立与现有 `photoId` 同构的本轮校验引用机制（`placeId` / `routeId`），杜绝经纬度幻觉。
3. **Answer UI 原生地图与地点组件**：在 [packages/answer_ui](../../../packages/answer_ui/pubspec.yaml) 中新增 `MapView` 与 `PlaceCard`，保持零 `package:ai_chat` 反向依赖与 `answer_ui_core.dart` 零 Flutter 依赖；内置零外网依赖的轻量矢量地图画布与拓扑降级视图，并通过可插拔 `AnswerUiMapPort` 允许宿主按需增强底图；支持与 `Tabs`、`Segmented`、`Timeline`、`$state` 联动及 Port 6 纯文本投影。
4. **现实行动接力（`AnswerUiHostAction` + `ExternalMapLauncher`）**：扩展 `@Navigate` 与 `@OpenPlace` 显式用户动作，打通 Android / iOS 多地图 App（高德、百度、Apple Maps、Google Maps）与系统/网页兜底唤起，所有跳转均由用户显式点击触发且自动完成目标坐标系转换。
5. **攻略工作流收口为 Skill**：将“旅行攻略 / 周末探店 / 本地路线规划”以 Skill 形态沉淀，不造垂直场景专用工具。

### 1.3 非目标

- **不内置重型闭源商业地图 SDK**：避免在应用主包直接耦合高德/百度/Mapbox 等闭源原生 SDK 导致包体膨胀、隐私合规审计扩大与跨平台能力割裂。
- **不提供后台持续定位或地理围栏**：不申请 Android `ACCESS_BACKGROUND_LOCATION` 与 iOS `Always` 定位权限。
- **不放宽小应用沙箱网络隔离**：小应用（`create_application`）HTML 文档的 `connect-src 'none'` 约束（见 [application_document.dart](../../../lib/services/application/application_document.dart)）不得因地图功能而松动。
- **不引入 Labs 专属设备自动化能力**：本方案全部归属 Standard 共享宿主层，不依赖无障碍服务、悬浮窗或 DSH。
- **不保留历史兼容层**：新增契约与组件均面向当前内部版本一步到位，不添加旧 schema 回退解析。

---

## 2. 四消费面适用矩阵（遵循宿主能力复用规范）

严格遵循 [宿主能力通用复用与 AI-Native 边界](../../architecture/host-capabilities-and-ai-native-reuse.md) 的“先抽象原子能力、默认全消费面评估、仅按安全边界显式收窄、双向 AI-Native 对齐、能力驱动门控”五项原则，将本能力拆解为三个领域无关的原子能力分别评估：

### 2.1 能力消费面准入总表

| 共享原子能力 | Agent 工具面（`TurnHarness` / `ToolRuntimeRegistry`） | Answer UI 行动面（`AnswerUiHostAction` 显式点击） | 小应用沙箱面（`ApplicationCapabilities` 白名单） | 用户与系统入口面（输入 / 设置 / 系统交互） |
| --- | --- | --- | --- | --- |
| **1. 按需定位**<br>`HostLocationService` | **受控开放（Phase 1）**<br>注册 `get_current_location` 工具，默认 `requiresConfirmation: true`，明确展示请求精度档位（`coarse`/`precise`）与用途原因；仅在支持原生定位的 Android / iOS 注册，Web/桌面暂不注册。 | **显式收窄：不开放**<br>依据：Answer UI 块是静态/局部响应式回答渲染面，获取设备定位属于隐私信号采集而非回答交付动作；需要基于当前位置再规划时，应通过 `@Draft` 引导用户发起新回合由 Agent 走统一授权链路。 | **Phase 1–2 显式收窄：暂不开放；Phase 3 评估仅开放单次粗略定位**<br>依据：小应用脚本由模型生成且运行于非信任沙箱，精确 GPS 坐标属于高敏个人位置隐私，不得直接暴露给未审计脚本；未来若在 Phase 3 引入，仅允许前台显式用户点按触发的单次 `coarse` 城市级定位且需声明 `uses: ["location"]`，严禁连续追踪。 | **开放（Phase 2/3 可选增强）**<br>设置页「权限与能力」展示当前定位授权状态与系统设置直达；未来可在输入框「+」附件菜单提供显式“附上当前位置（粗略/精确）”单次草稿附着，复用同一 `HostLocationService`。 |
| **2. 地图数据 / POI / 路线查询**<br>`RemoteMcpManager` 精选地图 MCP | **开放（Phase 2）**<br>直接复用现有 [RemoteMcpManager](../../../lib/services/mcp/remote_mcp_manager.dart) 与 [RemoteMcpToolHandler](../../../lib/tools/handlers/remote_mcp_tool_handler.dart) 注入当轮工具表；只读查询工具按 MCP 注解并发安全执行，结果经非信任数据边界投影并提取 `placeId`/`routeId`。 | **显式收窄：不直接调用远端 MCP**<br>依据：Answer UI 块不得在渲染或用户点击时绕过 `TurnHarness` 私自发起网络请求或消耗用户 MCP 额度；Answer UI 仅消费本轮已校验回执投影出的只读 `AnswerUiPlaceAsset` / `AnswerUiRouteAsset`。 | **显式收窄：严禁开放**<br>依据：小应用运行在离线受限沙箱（`connect-src 'none'`），禁止发起任何外部网络请求、访问用户保存的远程 MCP 认证凭据或代理外部 API。 | **开放（Phase 2）**<br>复用设置页 [McpCatalogPanel](../../../lib/widgets/settings/mcp_catalog_panel.dart)「精选服务」入口提供地图 MCP 一键预设配置、凭据安全存储、工具级开关与即时断开撤销。 |
| **3. 外部导航 / 地点深链**<br>`ExternalMapLauncher` | **显式收窄：不直接提供自动拉起导航的工具**<br>依据：外部 App 跳转会中断当前对话前景窗口；模型在思考/多轮规划中不应自动把用户切走。Agent 应通过 Answer UI `PlaceCard` / `MapView` / `@Navigate` 输出可一键点击的导航入口，由用户在阅读完成后决定何时出发。 | **开放（Phase 1）**<br>扩展 `AnswerUiHostAction` 为 `AnswerUiOpenMapAction`（`@Navigate`）与 `AnswerUiOpenPlaceAction`（`@OpenPlace`），经 [HostAnswerUiActionPort](../../../lib/widgets/answer_ui/answer_ui_markdown_bridge.dart) 调用 `ExternalMapLauncher`，严格遵守显式用户点击、坐标系自动转换与多地图降级。 | **Phase 1–2 显式收窄：暂不开放；Phase 3 可受控开放 `map.open`**<br>依据：Phase 1–2 优先聚焦 Answer UI 闭环；由于外部导航属于前台用户显式点击、单次可取消且不泄露本地隐私库的系统接力动作，Phase 3 可在满足 `uses: ["map"]`、仅允许白名单地点参数且每次点击弹窗确认的前提下复用 `ExternalMapLauncher`（绝不开放任意 URL scheme 跳转）。 | **开放（Phase 1–2）**<br>支持用户在默认地图选择面板记住偏好的导航 App（高德 / 百度 / Apple Maps / Google Maps / 每次询问），并在地点详情/复制失败时提供明确兜底。 |

### 2.2 双向 AI-Native 与跨平台对等约束

- **人能用的，Agent 也能用**：一旦实现 `HostLocationService` 与地图 MCP，底层服务统一收敛于 `lib/services/location/` 与 `lib/services/mcp/`，严禁将定位封装在某一个页面或某一个工具处理器内部。
- **Agent 产出的，用户一键落到现实**：Agent 查到的每个真实 POI 与分日行程均通过 `PlaceCard` / `MapView` + `@Navigate` / `@OpenPlace` 直达外部导航，同时与现有 `create_calendar_event` / `create_reminder` 衔接，实现「查地点 -> 看地图 -> 定日程 -> 去导航」完整闭环。
- **能力驱动门控（禁止暴露必败工具）**：
  - `get_current_location` 仅在 Android 与 iOS 原生宿主注册（与 [default_tool_runtime_registry.dart](../../../lib/tools/default_tool_runtime_registry.dart) 中 `supportsApps` 门控模式一致）；Web、macOS、Windows、Linux 尚未提供原生定位桥接前，**不得**向模型注册 `get_current_location`，避免模型调用必然返回 `unsupported` 的工具。
  - 地图 MCP 工具在 Web 端按 [远程 MCP 边界](../../architecture/remote-mcp-boundary.md) 默认隐藏；移动端/桌面端按连接状态、连接修订号（`connectionRevision`）与代次（`generation`）动态暴露。
  - `MapView`、`PlaceCard` 与 `ExternalMapLauncher`（网页兜底）在所有平台均可工作，不因缺少定位或缺少地图 MCP 而崩溃。

---

## 3. 分层架构与核心契约

### 3.1 总体分层架构

```mermaid
flowchart TD
    subgraph L5["层 5：场景工作流（Skill 边界）"]
        Skill["出行 / 探店攻略 Skill（纯指令编排，无专用工具）"]
    end

    subgraph L4["层 4：现实行动接力"]
        ActionPort["HostAnswerUiActionPort (@Navigate / @OpenPlace)"]
        Launcher["ExternalMapLauncher (多地图探测 / 选择面板 / 网页兜底)"]
        Transform["GeoCoordTransform (WGS-84 / GCJ-02 / BD-09 纯 Dart 转换)"]
    end

    subgraph L3["层 3：Answer UI 原生地图与地点组件 (packages/answer_ui)"]
        Catalog["UiComponentCatalog (MapView / PlaceCard / @Navigate / @OpenPlace)"]
        Canvas["OfflineVectorMapCanvas (零外网轻量矢量画布 + 拓扑降级)"]
        MapPort["AnswerUiMapPort (宿主可选底图增强端口)"]
        TextProj["UiTextProjector (Port 6 readableAnswer 纯文本投影)"]
    end

    subgraph L2["层 2：真实地理数据源与本轮校验"]
        McpMgr["RemoteMcpManager + McpCatalogPanel 精选地图预设"]
        GeoProj["GeoReceiptProjector (本轮 placeId / routeId 校验与防幻觉)"]
    end

    subgraph L1["层 1：共享宿主定位层"]
        LocSvc["HostLocationService (统一 Dart 契约 / 超时 / 取消 / 错误码)"]
        LocTool["GetCurrentLocationToolHandler (TurnHarness + ToolPolicyService)"]
        Native["Android LocationBridge.kt / iOS LocationBridge.swift (ai_chat/host_tools)"]
    end

    Skill -.指令编排.-> LocTool
    Skill -.指令编排.-> McpMgr
    Skill -.指令编排.-> Catalog
    LocTool --> LocSvc --> Native
    McpMgr --> GeoProj
    LocSvc --> Transform
    GeoProj -->|"AnswerUiGeoResolver (placeId / routeId)"| Catalog
    Catalog --> Canvas
    Catalog -.可选插拔.-> MapPort
    Catalog --> TextProj
    Catalog --> ActionPort --> Launcher --> Transform
```

---

### 3.2 层 1：共享宿主定位层（`HostLocationService`）

#### 3.2.1 模块位置与通道复用策略

参照现有只读日历宿主能力 [CalendarReaderService](../../../lib/services/calendar/calendar_reader_service.dart)、[CalendarReader.kt](../../../android/app/src/main/kotlin/com/skka/ai_chat/CalendarReader.kt) 与 [AppDelegate.swift](../../../ios/Runner/AppDelegate.swift) 的结构，在以下位置沉淀共享定位服务与双端原生桥接：

- 共享 Dart 服务：`lib/services/location/host_location_service.dart`
- 坐标系工具：`lib/services/location/geo_coord_transform.dart`
- Agent 工具处理器：`lib/tools/handlers/get_current_location_tool_handler.dart`
- Android 原生桥接：`android/app/src/main/kotlin/com/skka/ai_chat/LocationBridge.kt`（在 [MainActivity.kt](../../../android/app/src/main/kotlin/com/skka/ai_chat/MainActivity.kt) 中实例化并挂载到 `HOST_TOOLS_CHANNEL = "ai_chat/host_tools"`）
- iOS 原生桥接：`ios/Runner/LocationBridge.swift`（在 [AppDelegate.swift](../../../ios/Runner/AppDelegate.swift) 的 `configureFlutter` 中挂载到 `"ai_chat/host_tools"`）

> **设计取舍**：复用已存在的 `"ai_chat/host_tools"` MethodChannel 分发方法，但在原生侧独立拆分 `LocationBridge.kt` 与 `LocationBridge.swift`，避免膨胀 `MainActivity.kt` / `AppDelegate.swift`，并保持与 `CalendarReader` 一致的生命周期清理（`dispose()`）与 `onRequestPermissionsResult` 回调路由。

#### 3.2.2 统一 MethodChannel 协议

通道名称：`ai_chat/host_tools`

| 方法名 | 入参（Map） | 返回值（Map） | 说明 |
| --- | --- | --- | --- |
| `getLocationPermissionState` | `{}` | `{ "status": "granted_precise" \| "granted_coarse" \| "denied" \| "permanently_denied" \| "service_disabled" \| "unsupported" }` | 只读探测当前授权与系统定位开关状态，**绝不**触发系统弹窗。 |
| `getCurrentLocation` | `{ "requestId": String, "precision": "coarse" \| "precise", "timeoutMillis": int, "allowPermissionPrompt": bool, "includeAdminArea": bool }` | 见下方 `LocationSnapshot` 结构与错误码表 | 按需单次获取当前位置；`timeoutMillis` 范围 `3000..15000`（默认 `10000`）。 |
| `cancelLocationRequest` | `{ "requestId": String }` | `{ "cancelled": bool }` | 中止指定 `requestId` 的定位等待与原生监听，释放定位硬件功耗。 |

成功返回体（`status == "ok"`）：

```json
{
  "status": "ok",
  "requestId": "loc_a1b2c3d4",
  "latitude": 31.2304,
  "longitude": 121.4737,
  "coordSystem": "wgs84",
  "accuracyMeters": 1200.0,
  "effectivePrecision": "coarse",
  "capturedAt": "2027-01-01T02:45:00.000Z",
  "stale": false,
  "adminArea": {
    "countryCode": "CN",
    "country": "中国",
    "province": "上海市",
    "city": "上海市",
    "district": "黄浦区"
  }
}
```

#### 3.2.3 两档授权模型与隐私最小化处理

| 档位 | `precision` | Android 权限与实现 | iOS 权限与实现 | 脱敏与降级语义 |
| --- | --- | --- | --- | --- |
| **粗略城市/区域级（默认）** | `coarse` | 请求 `Manifest.permission.ACCESS_COARSE_LOCATION`；优先 `LocationManager.getCurrentLocation(NETWORK_PROVIDER / FUSED_PROVIDER)`（API 30+）或最近 5 分钟内缓存位置；若系统可用且无 GMS 依赖冲突，也可在有 GMS 时优先 Fused，缺失 GMS 自动回落原生 `LocationManager` | 请求 `requestWhenInUseAuthorization()`；使用 `kCLLocationAccuracyKilometer`（或系统已设 `reducedAccuracy`），绝不调用 `requestTemporaryFullAccuracyAuthorization` | Dart 宿主层在 `precision == coarse` 时，即使系统返回更高精度，也主动将经纬度截断至小数点后 **2 位**（约 1.1 km 粒度），并将 `effectivePrecision` 标为 `"coarse"`，`accuracyMeters` 不低于 `1000.0`，避免无必要泄露用户精确门牌位置。 |
| **精确坐标级（按需升级）** | `precise` | 同时请求 `ACCESS_FINE_LOCATION` + `ACCESS_COARSE_LOCATION`（遵循 Android 12+ 规范）；优先高精度定位（GPS/Fused），单次定位成功后立即注销监听 | 已获 WhenInUse 后，若 `accuracyAuthorization == .reducedAccuracy`，按需发起一次性临时精确申请（若用户拒绝，不反复弹框，继续以粗略位置返回）；精度设为 `kCLLocationAccuracyNearestTenMeters` | 若用户仅授予粗略权限（Android 12+ 用户在系统弹窗中选择了「大致位置」，或 iOS 关闭了「精确位置」），**严禁**死循环重复弹窗，应如实返回可用位置并标记 `effectivePrecision: "coarse"`，由模型告知用户当前仅为大致区域结果。 |

> **关键平台实现细节**：
> 1. **Android 无 GMS 兼容性**：中国大陆大量 Android 真机缺少 Google Play Services。`LocationBridge.kt` **必须**以 Android 原生 `LocationManager`（API 31+ 优先 `FUSED_PROVIDER`，API 30 使用 `getCurrentLocation`，低版本使用带超时的单次 `requestSingleUpdate` 并行竞争 `GPS_PROVIDER` / `NETWORK_PROVIDER`）为默认底座，不强制引入 `play-services-location` 依赖，确保 100% 标准 Android 机型开箱即用。
> 2. **反向地理编码（`includeAdminArea`）**：Android 使用 `Geocoder`（异步回调 API 33+，低版本放入单线程 `worker`），iOS 使用 `CLGeocoder.reverseGeocodeLocation`。反地理编码受 3 秒独立超时保护，失败或无网时仅省略 `adminArea` 字段，**不得**导致整体定位失败。
> 3. **Manifest 与 Info.plist 最小声明**：
>    - [AndroidManifest.xml](../../../android/app/src/main/AndroidManifest.xml) 仅新增前台权限 `android.permission.ACCESS_COARSE_LOCATION` 与 `android.permission.ACCESS_FINE_LOCATION`，**严禁**声明 `ACCESS_BACKGROUND_LOCATION`。
>    - [Info.plist](../../../ios/Runner/Info.plist) 仅新增 `NSLocationWhenInUseUsageDescription`（中文清晰说明：“仅在你明确要求查找附近地点、天气或规划出发路线时，按需获取一次当前位置，不会在后台持续定位。”），**严禁**声明 `NSLocationAlwaysAndWhenInUseUsageDescription`。

#### 3.2.4 超时、取消、并发互斥与归属失效

- **单次单飞互斥**：`HostLocationService` 为每次请求生成唯一 `requestId`（16 位随机 hex），内部维护当前活跃请求表。同一时刻最多允许 1 个需要弹窗的前台定位请求，避免重复拉起系统权限对话框（并发冲突直接返回 `busy` 或复用同精度在途请求）。
- **超时与取消**：Dart 侧与原生侧双端设超时计时器（默认 10s，上限 15s）。当调用方传入的 `ownerCancellation` 触发或 `ownerActive()` 返回 `false`（用户停止生成、切换会话、连接失效或页面销毁）时：
  1. 立即通过 `cancelLocationRequest(requestId)` 通知原生停止硬件定位监听；
  2. Dart 侧标记该 `requestId` 为已作废；
  3. 原生随后到达的任何迟到权限回调或定位回调**必须**被静默丢弃，不得写入当前会话或覆盖新请求。
- **后台委派保护**：当个人助手后台委派子任务（[assistant_worker_capabilities.dart](../../../lib/services/assistant_worker_capabilities.dart)）或非前台执行路径调用 `HostLocationService` 时，必须传入 `allowPermissionPrompt: false`；未授权时直接返回 `permission_denied`，绝不打断用户当前页面弹出系统权限框。

#### 3.2.5 归一化错误码表

| `LocationReadStatus` | 协议值（`wireValue`） | 典型成因 | Agent / UI 预期行为 |
| --- | --- | --- | --- |
| `ok` | `ok` | 成功获取定位（含粗略降级） | 正常返回 `LocationSnapshot`，若请求 `precise` 实际得 `coarse` 需显式提示模型 |
| `permissionDenied` | `permission_denied` | 用户本次拒绝授权，或 `allowPermissionPrompt == false` 且尚未授权 | 严禁编造位置；模型可温和询问用户手动提供城市或地点 |
| `permissionPermanentlyDenied` | `permission_permanently_denied` | Android 勾选不再询问 / iOS `denied` 或 `restricted` | 提示用户可前往系统设置开启定位，或直接说出目标城市/地点 |
| `serviceDisabled` | `service_disabled` | 系统全局位置开关（GPS/定位服务）已关闭 | 提示用户系统定位未开启，改用手动提供位置 |
| `timeout` | `timeout` | 室内无信号或定位超过 `timeoutMillis` 未收敛 | 停止硬件监听，建议改用 `coarse` 或由用户告知位置 |
| `cancelled` | `cancelled` | 回合停止、会话切换或调用方取消 | 静默终止，不伪造结果 |
| `busy` | `busy` | 已有另一项定位授权/采样正在进行 | 提示稍后重试 |
| `unsupported` | `unsupported` | 当前宿主平台未实现原生定位插件 | 正常情况已在工具注册表收敛，防御性降级 |
| `failed` | `failed` | 其他平台异常或返回体损坏 | 返回安全错误码，不泄露原生异常堆栈 |

#### 3.2.6 Agent 工具 `get_current_location` 与记忆/摘要防泄漏规则

- **工具定义（`GetCurrentLocationToolHandler`）**：
  - `name`: `'get_current_location'`
  - `supportedPlatforms`: `const ['android', 'ios']`
  - `requiresConfirmation`: `true`（默认需在聊天确认卡片中向用户展示请求的精度档位与原因；遵循 [ToolPolicyService](../../../lib/services/tool_policy_service.dart)，在 conservative/balanced 模式下请求确认，若用户显式加入 trusted 列表才免确认，且系统 OS 首次权限框仍由系统把关）
  - `requiresBoundApproval`: `true`
  - `isConcurrencySafe`: `false`
  - `argumentSchema`：
    - `precision`: `string` enum `['coarse', 'precise']`，默认 `'coarse'`（说明：查城市/天气/大范围攻略优先用 `coarse`；仅在周边步行门店或精确出发导航时使用 `precise`）
    - `includeAdminArea`: `boolean`，默认 `true`
    - `reason`: `string`（必填，简洁说明本次定位用途，最长 80 字，直接显示在确认卡片主体中）
- **实时位置严禁落入长期记忆与持久化摘要（硬性隐私边界）**：
  1. **上下文投影标注**：[ToolResultContextProjector](../../../lib/services/tool_result_context_projector.dart) 在投影 `get_current_location` 结果时，必须加注瞬时标记：
     `[EPHEMERAL_LOCATION | valid for this turn only | coordSystem=wgs84 | precision=coarse|precise]`，提醒模型该坐标仅代表本轮采样时刻，不可跨天或跨会话假定用户位置不变，也严禁将其当作长期偏好写入记忆。
  2. **长期记忆拦截**：[MemorySession](../../../lib/services/memory/memory_session.dart) 的自动记忆形成逻辑仅读取用户文本消息（已天然排除工具输出），同时在 `_saveInstruction` 与本地写入守卫中明确：**实时经纬度坐标与瞬时定位结果属于敏感瞬时数据，严禁写入 `/memories/MEMORY.md` 或任何主题记忆**（仅当用户在自然语言消息中明确表达长期稳定居住地如“我常住杭州”时，方可按既有规则记为城市级偏好，且不得附带经纬度）。
  3. **持久化摘要脱敏**：[SessionSummaryService](../../../lib/services/session_summary_service.dart) 在生成历史压缩摘要时，明确规则：**严禁在持久化摘要中保留任何经纬度数值、精确门牌定位或瞬时定位快照**；若历史对话与某城市相关，摘要仅允许保留高阶任务语义（例如“用户曾规划上海周末咖啡路线”），防止旧坐标在后续新任务中产生隐私留存与错误引导。

---

### 3.3 层 2：真实地理数据源（优先复用 `RemoteMcpManager`）

#### 3.3.1 精选地图 MCP 接入与凭据隔离

不另造一套“地图专用 HTTP 客户端 + 地图专用 API Key 设置表”，而是**直接复用现有通用远程 MCP 基础设施**（[remote_mcp_server.dart](../../../lib/models/mcp/remote_mcp_server.dart)、[remote_mcp_client.dart](../../../lib/services/mcp/remote_mcp_client.dart)、[remote_mcp_manager.dart](../../../lib/services/mcp/remote_mcp_manager.dart) 与 [mcp_catalog_panel.dart](../../../lib/widgets/settings/mcp_catalog_panel.dart)）：

1. **「精选服务」地图 MCP 预设目录**：
   - 在 [McpCatalogPanel](../../../lib/widgets/settings/mcp_catalog_panel.dart) 的「精选服务」区（现有 `DeepWikiCatalogCard` 同级），新增「地图与出行 MCP」精选预设模板，例如：
     - **高德地图 MCP（Streamable HTTP）**：预设官方 Streamable HTTP 端点模板、坐标系默认提示 `GCJ-02`、所需凭据获取指引说明；
     - **百度地图 MCP（Streamable HTTP）**：预设官方 Streamable HTTP 端点模板、坐标系默认提示 `BD-09`、所需凭据获取指引说明；
     - **通用自定义地图 MCP**：直达现有 [RemoteMcpServerFormPage](../../../lib/widgets/settings/remote_mcp_server_form_page.dart)，兼容 OSM / Mapbox / Google Places 等任何标准 Streamable HTTP MCP 服务。
2. **凭据隔离与 URL Query 密钥脱敏扩展**：
   - 严格沿用 [远程 MCP 边界](../../architecture/remote-mcp-boundary.md)：所有服务配置与凭据仅存储在 `AppSettingsRepository` 的独立键 `mcp.remote_servers_json` 中，绝不写入 `additionalConfig`、`LLMConfig`、日志、`ToolResult.data` 或 `local_defaults.json`。
   - **针对国内地图 MCP 常见 Query Key 认证的协议对齐**：当前 `RemoteMcpAuthMode` 支持 `none` / `bearer` / `customHeader`；而部分地图 MCP（如高德/百度部分公开端点）采用查询参数传 Key（例如 `?key=<secret>` 或 `?ak=<secret>`）。为避免用户被迫把明文 Key 写进 `endpointUrl` 导致编辑回显泄漏，在 Phase 2 扩展 `RemoteMcpAuthMode.queryParam`（配合 `authParamName`，如 `key`/`ak`，校验正则 `^[A-Za-z0-9_-]{1,32}$`），由 `RemoteMcpClient` 在发起请求时将 `authSecret` 注入请求 URI 查询串，而持久化展示与列表仍只展示脱敏后的 `originPreview`，表单绝不回显明文密钥，完全守住现有凭据边界！
3. **注解审批与非信任边界**：
   - 地图查询工具若远端声明 `readOnlyHint: true && destructiveHint != true`，按现有 `RemoteMcpToolHandler` 策略自动并发安全、免逐次弹窗；未标注只读的工具仍强制要求确认。
   - 所有地图 MCP 返回文本继续遵守 12,000 runes 调用上限、3,000 runes 上下文投影上限与「外部非信任数据」提示。

#### 3.3.2 坐标系边界与统一转换层（`GeoCoordTransform`）

中国大陆与海外地图存在显著坐标系偏移（WGS-84 与 GCJ-02/BD-09 偏差可达 300–700 米）。本架构确立以下**坐标铁律**：

1. **显式标注**：系统内所有坐标值必须封装为不可变对象 `GeoCoordinate(double lat, double lng, GeoCoordSystem coordSystem)`，严禁传递裸 `(lat, lng)` 二元组。
2. **严禁模型手算转换**：模型不得自行估算或换算 GCJ-02 / BD-09 / WGS-84 偏移；所有转换由纯 Dart 零依赖算法模块 `lib/services/location/geo_coord_transform.dart` 执行：
   - `wgs84ToGcj02` / `gcj02ToWgs84`（含中国大陆粗略地理围栏判断，境外坐标直通不变）
   - `gcj02ToBd09` / `bd09ToGcj02`
   - `wgs84ToBd09` / `bd09ToWgs84`
   - `convert(GeoCoordinate coord, GeoCoordSystem target)` 统一入口
3. **数据源坐标系归属规则**：
   - `HostLocationService`（Android / iOS 原生定位）产出永远标注为 `GeoCoordSystem.wgs84`。
   - 地图 MCP 服务可在 `RemoteMcpServerConfig`（或精选预设元数据）携带可选 `defaultCoordSystem`（高德预设 `gcj02`、百度预设 `bd09`、未指定默认 `wgs84`）；若单条工具结果显式声明 `coordSystem`/`crs`，以结果声明为准。
   - **出参消费对齐**：
     - 同一 `MapView` 内所有已校验点位与折线在渲染前由宿主统一归一化到单一坐标系（例如存在国内 `gcj02` 点位时统一归一至 `gcj02`，否则统一 `wgs84`），避免同一张图上“用户当前位置（WGS-84）”与“高德门店（GCJ-02）”错位几百米。
     - `ExternalMapLauncher` 在拉起外部地图 App 前按目标 App 规范自动转换到目标系（见 3.5.3 节）。

#### 3.3.3 本轮校验引用机制（`placeId` / `routeId`，对齐现有 `photoId` 机制）

完全对齐 [AnswerMediaProjector](../../../lib/services/presentation/answer_media_projector.dart) 与 [web_search_images.dart](../../../lib/services/web_search_images.dart) 的“工具回执 -> 确定性短 ID -> 模型引用 -> 宿主按本轮回执校验还原”模式，彻底防止模型编造经纬度：

1. **提取与稳定 ID 生成（`GeoReceiptProjector`）**：
   - 扫描本轮已完成且成功的地理相关工具回执（`mcp__*` 地图工具结果、`get_current_location` 成功结果），通过结构化适配器提取标准 `ResolvedAnswerPlace` 与 `ResolvedAnswerRoute`：
     - **地点（`ResolvedAnswerPlace`）**：`id`（`pl_` + SHA-256 前 10 位小写 hex，基于 `normalizedName + roundedCoord + address`）、`name`、`address`、`coordinate`（`GeoCoordinate`）、`category`、`sourceLabel`（如 `高德地图 MCP`、`本机定位`）、可选 `openingHours` / `rating` / `phone`（不含敏感密钥）。
     - **路线（`ResolvedAnswerRoute`）**：`id`（`rt_` + SHA-256 前 10 位小写 hex）、`label`、`mode`（`walking | transit | driving | cycling`）、`distanceMeters`、`durationSeconds`、`polyline`（`List<GeoCoordinate>`，按 Douglas-Peucker 抽稀至每条路线 <= 120 个顶点以保障渲染流畅与内存上限）、`stopPlaceIds`、`sourceLabel`。
   - 如同 `AnswerMediaProjector._photos` 对同 ID 冲突去重（`ambiguous` 丢弃），若同一短 ID 出现不兼容坐标冲突则判为歧义并丢弃。
2. **向模型暴露引用清单**：
   - [ToolResultContextProjector](../../../lib/services/tool_result_context_projector.dart) 在投影已解析出地点/路线的工具结果时，在受限上下文中追加紧凑索引行，例如：
     `[Verified Geo Refs] pl_3f9a1c0b2e="西湖断桥" (gcj02) | pl_8d2e4f1a9c="灵隐寺" | rt_7c1a90e2b4="步行 1.8km / 24分钟"`
   - 系统提示词明确告知模型：**当本轮存在 `pl_*` / `rt_*` 时，`MapView`、`PlaceCard` 与 `@Navigate` 必须引用对应 ID；严禁自行编造坐标数字或凭空拼凑 `pl_*` ID**。
3. **两态呈现与幻觉拦截**：
   - **已校验引用（Verified）**：宿主凭本轮 `placeId` / `routeId` 还原真实坐标、折线与数据源标签；`MapView` 按真实相对地理坐标绘制 Pin 与路线，`PlaceCard` 可显示准确距离/耗时，`@Navigate` 携带精确坐标 + 地名唤起地图 App。
   - **未校验或无地图 MCP 降级（Name-only / Unverified）**：
     - 如果用户未接入任何地图 MCP，模型仍可在 `PlaceCard` 中仅提供 `title` 与 `address`（不传 `place` ID），或在 `MapView` 中提供仅含地名与日期标签的站点列表；
     - 此时宿主**明确标记为未校验地理实体**：`MapView` 自动切换为「顺序站点拓扑示意图 / 地点列表视图」（绝不显示虚假坐标轴与比例尺），`@Navigate` 降级为按「地名 + 地址关键词」拉起外部地图 App 搜索（不传经纬度）；
     - 若模型在 `MapView`/`PlaceCard` 中传入不存在于本轮回执的伪造 `placeId` 或试图塞入未校验的原始 `lat`/`lng` 字段，引擎直接忽略未校验坐标并回落为纯地名展示，确保绝不会把伪造坐标送入导航 App。

---

### 3.4 层 3：Answer UI 原生地图与地点组件（`packages/answer_ui`）

#### 3.4.1 包隔离与端口扩展边界

严格保持 [Answer UI 渲染框架边界](../../architecture/answer-ui-framework.md) 中的物理隔离红线：

- [packages/answer_ui/pubspec.yaml](../../../packages/answer_ui/pubspec.yaml) 继续只依赖 `flutter` SDK，**零** `package:ai_chat` 依赖、**零**网络请求包、**零**原生地图插件依赖。
- [answer_ui_core.dart](../../../packages/answer_ui/lib/answer_ui_core.dart) 继续保持**零 `dart:ui` / `package:flutter` 依赖**，新增纯 Dart 契约全部定义于 [answer_ui_core_types.dart](../../../packages/answer_ui/lib/src/contract/answer_ui_core_types.dart)：
  - `AnswerUiGeoPoint`（`lat`, `lng`, `coordSystem`）
  - `AnswerUiPlaceAsset`（`id`, `name`, `address`, `point?`, `category`, `sourceLabel`, `verified`）
  - `AnswerUiRouteAsset`（`id`, `label`, `mode`, `distanceMeters?`, `durationSeconds?`, `points`, `stopIds`, `sourceLabel`）
  - `AnswerUiGeoResolver`（纯 Dart 接口：`resolvePlace(String placeId)`、`resolveRoute(String routeId)`，与现有 `AnswerUiPhotoResolver` 并列，供 Port 6 文本投影与非 UI 单测使用）
  - `AnswerUiNavigationMode`（`driving | walking | transit | cycling | auto`）
  - `AnswerUiOpenMapAction` / `AnswerUiOpenPlaceAction`（扩展 `sealed class AnswerUiHostAction`）
- 在 [answer_ui_ports.dart](../../../packages/answer_ui/lib/src/contract/answer_ui_ports.dart) 中：
  - 扩展 `AnswerUiMediaPort`（或新增并列 `AnswerUiGeoPort implements AnswerUiGeoResolver` 挂载到 `AnswerUiHostServices.geo`，推荐**新增独立 `AnswerUiGeoPort`**，避免破坏已有只实现照片/可视化的测试桩，且职责更清晰）。
  - 新增可选端口 **`AnswerUiMapPort`** 挂载到 `AnswerUiHostServices.map`：
    ```dart
    abstract interface class AnswerUiMapPort {
      /// Optional host-supplied map canvas renderer (e.g. tile or native preview).
      /// Return null to fall back to the built-in offline vector canvas.
      Widget? buildMapCanvas(
        BuildContext context,
        AnswerUiMapCanvasRequest request,
      );
    }
    ```
    其中 `AnswerUiMapCanvasRequest` 包含：已归一化的 `places`、`routes`、`activeDay`、`selectedPlaceId`、`onSelectPlace`、`onNavigatePlace`、`theme`、`strings`。
  - 扩展 `AnswerUiTextProjectionPort.projectReadableText` 接收可选 `{AnswerUiPhotoResolver? media, AnswerUiGeoResolver? geo}`，保证 Port 6 在复制/朗读/分支引用时完整投影地点与路线信息。

#### 3.4.2 DSL 签名、Props 与 `UiComponentCatalog` 定义

在 [standard_catalog.dart](../../../packages/answer_ui/lib/src/registry/standard_catalog.dart) 新增 2 个 Layer A 语义组件（分类 `category: 'geo'`，并在 [prompt_generator.dart](../../../packages/answer_ui/lib/src/registry/prompt_generator.dart) 中英双语表加入 `'geo': '地图与地点'` / `'Maps & Places'`），同时在 `ActionButton` 的说明与 [session.dart](../../../packages/answer_ui/lib/src/runtime/session.dart) 中扩展 `@Navigate` 与 `@OpenPlace` 动作：

1. **`MapView`（多点分布与分日路线地图视图）**
   - `tier`: `UiComponentTier.semantic`，`category`: `'geo'`
   - 位置式签名：`MapView(places, routes?, day?, selected?, title?, height?)`
   - Props 规范：

| Prop | `UiPropKind` | 必填 | 说明与安全上限 |
| --- | --- | --- | --- |
| `places` | `list` | 是 | 元素支持字符串 `placeId`（如 `"pl_3f9a1c0b2e"`），或对象 `{id?, title?, label?, tag?, day?, note?, address?}`；单块最多渲染 **30 个**点位，超限截断并提示。 |
| `routes` | `list` | 否 | 元素支持字符串 `routeId`（如 `"rt_7c1a90e2b4"`），或对象 `{id?, label?, day?, mode?, stops:[placeId\|title,...]}`；单块最多 **8 条**路线。 |
| `day` | `anyScalar` | 否 | 当前高亮分组/日期值（通常绑定 `$day`，如 `"Day 1"` 或 `"全部"`）；非 `"all"`/`"全部"` 时高亮匹配 `day` 的路线与点位，其余点位淡化保留空间参照。 |
| `selected` | `stateBinding` | 否 | 绑定 `$selected` 状态变量；点击地图 Pin 时自动更新 `$selected`，点击下方列表或 `ActionButton(@Set($selected, ...))` 时地图自动平滑聚焦该 Pin。 |
| `title` | `string` | 否 | 可选地图标题（不与外层 Markdown 标题重复）。 |
| `height` | `enumValue` | 否 | `['compact', 'standard', 'tall']`，默认 `'standard'`（180 / 240 / 300 逻辑像素）。 |

2. **`PlaceCard`（地点详情与一键导航卡片）**
   - `tier`: `UiComponentTier.semantic`，`category`: `'geo'`
   - 位置式签名：`PlaceCard(title, place?, address?, category?, meta?, photo?, summary?, actions?)`
   - Props 规范：

| Prop | `UiPropKind` | 必填 | 说明与安全上限 |
| --- | --- | --- | --- |
| `title` | `string` | 是 | 地点名称。 |
| `place` | `string` | 否 | 本轮已校验 `placeId`（`pl_*`）；解析成功时自动绑定真实坐标、数据源角标与精确导航参数；缺省时仅以 `title + address` 提供关键词导航。 |
| `address` | `string` | 否 | 人类可读地址（若 `place` 已解析出地址则优先宿主校验地址，缺省再回退此字段）。 |
| `category` | `string` | 否 | 紧凑分类/评分短标（如 `"精品咖啡 · 4.8"`），以 `Badge` 风格低噪呈现。 |
| `meta` | `list` | 否 | `[[k, v], ...]` 紧凑键值规格（最多 4 项，如营业时间、人均、交通耗时）。 |
| `photo` | `string` | 否 | 本轮已校验 `photoId`（复用现有 `AnswerUiMediaPort.resolvePhoto`）。 |
| `summary` | `string` | 否 | 1–2 句推荐理由或避坑提示。 |
| `actions` | `nodeList` | 否 | 附加显式按钮列表；若未传 `actions`，只要具备 `place` 或 `title`，组件默认自带一个标准「导航」动作按钮（触发 `AnswerUiOpenMapAction`）和一个次要「查看」或「复制地址」入口。 |

3. **新增显式动作语法（`@Navigate` / `@OpenPlace`）**：
   - `@Navigate(target, mode?)`：`target` 可为已校验 `placeId`（`"pl_..."`）或地点名称/地址字符串；`mode` 可选 `"driving" | "walking" | "transit" | "cycling"`（默认 `"auto"`）。
   - `@OpenPlace(target)`：在外部地图中打开地点详情页/大头针标注，不直接进入路线规划。
   - 求值安全：在 [evaluator.dart](../../../packages/answer_ui/lib/src/runtime/evaluator.dart) 与 [session.dart](../../../packages/answer_ui/lib/src/runtime/session.dart) 中作为内置受控宿主动作处理，**绝不**执行任何网络请求或自动发送消息。

#### 3.4.3 与 `Tabs` / `Segmented` / `Timeline` / `$state` 联动示例

以下示例展示模型如何在常规 Markdown 回答中自然穿插 `MapView`、`Segmented`、`Timeline` 与 `PlaceCard`，并由共享 `$day` 与 `$selected` 状态实时联动：

```ui
$day = "Day 1"
$selected = "pl_3f9a1c0b2e"

switcher = Segmented($day, "行程视图", [["全部", "all"], ["Day 1 西湖线", "Day 1"], ["Day 2 运河线", "Day 2"]])

map = MapView(
  [
    {id: "pl_3f9a1c0b2e", title: "断桥残雪", day: "Day 1", tag: "1"},
    {id: "pl_8d2e4f1a9c", title: "孤山公园", day: "Day 1", tag: "2"},
    {id: "pl_5a7b9c1d3e", title: "小河直街", day: "Day 2", tag: "1"}
  ],
  [
    {id: "rt_7c1a90e2b4", label: "Day 1 环湖步行", day: "Day 1", mode: "walking"},
    {label: "Day 2 运河漫步", day: "Day 2", mode: "walking", stops: ["pl_5a7b9c1d3e"]}
  ],
  $day,
  $selected,
  "杭州两日路线总览",
  "standard"
)

day1List = Stack([
  Timeline([
    ["09:00", "断桥残雪", "从北山街入口进入，人流较少"],
    ["11:00", "孤山公园", "沿白堤步行约 20 分钟"]
  ]),
  PlaceCard(
    "断桥残雪",
    "pl_3f9a1c0b2e",
    "杭州市西湖区白堤东端",
    "自然景观",
    [["建议停留", "45 分钟"], ["交通", "地铁 1 号线龙翔桥站"]],
    null,
    "晨光下视野开阔，适合作为环湖起点。",
    [
      ActionButton("在地图高亮", @Set($selected, "pl_3f9a1c0b2e"), "quiet", "map-pin"),
      ActionButton("步行导航", @Navigate("pl_3f9a1c0b2e", "walking"), "primary", "navigation")
    ]
  )
], "sm")

day2List = PlaceCard(
  "小河直街历史文化街区",
  "pl_5a7b9c1d3e",
  "杭州市拱墅区小河直街",
  "历史街区 · 咖啡探店",
  [["建议停留", "2 小时"], ["贴士", "傍晚灯笼亮起更出片"]]
)

detail = $day == "Day 2" ? day2List : day1List
root = Stack([switcher, map, detail], "md")
```

> **状态保活机制**：上述 `$day` 与 `$selected` 均由祖先 `FinalResponseBlock` 持有的 [AnswerUiSessionStore](../../../packages/answer_ui/lib/src/runtime/session.dart) 按 `answerId:absoluteLine` 持久保活；流式生成尚未结束时用户即可点击切换日期与 Pin，流式完成接管时不会重置用户选择。

#### 3.4.4 渲染策略：内置零外网矢量画布 + 可插拔 `AnswerUiMapPort` + 降级视图

为兼顾**零外网可用性、多平台一致性、流畅多点/路线渲染、无商业 SDK 绑定**与**不破坏小应用 `connect-src 'none'` 隔离**，`MapView` 采用三态分层渲染架构：

| 渲染模式 | 触发条件 | 实现机制 | 交互与信息呈现 |
| --- | --- | --- | --- |
| **模式 A：宿主增强底图（可选）** | 宿主注入了 `AnswerUiMapPort` 且 `buildMapCanvas(...)` 返回非空 Widget（且存在 >= 1 个已校验坐标） | 由宿主决定底图来源（例如 Phase 2/3 可选接入的合规静态/瓦片底图或平台原生轻量地图预览），外层标题、日期筛选联动、底部选中地点摘要条与导航动作仍由 `packages/answer_ui` 统一包裹 | 完整地理路网底图 + 分日路线 + 可点 Pin + 一键导航 |
| **模式 B：内置离线矢量画布（Phase 1 默认）** | 未注入 `AnswerUiMapPort`、处于离线/弱网状态、或宿主底图加载失败，且存在 >= 1 个已校验坐标 | `packages/answer_ui` 自研 `OfflineVectorMapCanvas`（纯 Flutter `CustomPainter` + `InteractiveViewer`，零网络依赖）：<br>1. 将所有已校验点位/折线做局部 Web Mercator 投影与安全留白自适应缩放；<br>2. 以 `AnswerUiThemeData` 语义色绘制微暖纸面背景、柔和坐标网格、右上指北标与左下动态比例尺（`200 m` / `1 km`）；<br>3. 按 `day` 使用 `chartPalette` 区分不同日期路线（实线=驾车/公交，虚线=步行/骑行），带方向箭头与编号 Pin；<br>4. 未选中日期的路线与 Pin 降至 28% 透明度，选中日期保持 100% 且自动缩放到当日包围盒 | 支持双指缩放/单指拖拽、点选 Pin 联动 `$selected`、右上角一键「重置视角」（44×44 触区）与底部紧凑选中卡片（含「导航」按钮） |
| **模式 C：顺序拓扑/站点列表降级视图** | 没有任何已校验坐标（例如用户未接入地图 MCP，仅有模型给出的地名清单），或桌面/极端小屏用户切换为「列表视图」 | 渲染无坐标系的顺序站点路线条：按日/序展示编号圆点、连接线、站点名、地址摘要与每个站点的显式「去地图搜索」按钮；绝不伪造经纬度网格与比例尺 | 清晰表达行程先后顺序，一键拉起外部地图按关键词搜索，支持 320px/1.4x 无障碍阅读 |

**为何绝不破坏小应用 `connect-src 'none'` 隔离**：
- `MapView` 与 `PlaceCard` 属于 Answer UI 原生 Flutter Widget 树，完全不运行在 `webview_flutter` 沙箱内；
- 小应用沙箱继续维持 [application_document.dart](../../../lib/services/application/application_document.dart) 的严格 CSP（`connect-src 'none'`、`img-src data: blob:`），绝不为地图瓦片放开小应用外网权限。

#### 3.4.5 纯文本投影（Port 6 `readableAnswer`）

在 [text_projector.dart](../../../packages/answer_ui/lib/src/registry/text_projector.dart) 中扩展 `MapView` 与 `PlaceCard` 的纯文本投影，确保全文复制、TTS 朗读、划词引用与创建分支输出自然可读文本且不暴露 DSL 或内部 ID：

- **`MapView` 投影格式**：
  ```text
  杭州两日路线总览
  [路线] Day 1 环湖步行（步行 · 1.8 km · 约 24 分钟）
  1. 断桥残雪（Day 1）· 杭州市西湖区白堤东端
  2. 孤山公园（Day 1）· 杭州市西湖区孤山路
  3. 小河直街（Day 2）· 杭州市拱墅区小河直街
  ```
- **`PlaceCard` 投影格式**：
  ```text
  断桥残雪 [自然景观]
  地址：杭州市西湖区白堤东端
  - 建议停留：45 分钟
  - 交通：地铁 1 号线龙翔桥站
  晨光下视野开阔，适合作为环湖起点。
  ```
- 若地点来自已校验地图数据源，在 `PlaceCard` 或 `MapView` 末尾按 `AnswerUiStrings` 追加来源说明（如 `地点来源：高德地图 MCP`），与 `Photo` 的 `photoSourcePrefix` 保持一致。

#### 3.4.6 UI 设计、主题与无障碍合规（遵循 `flutter-ui-design` Skill）

严格落实 [界面与交互规范](../../../.agents/skills/flutter-ui-design/SKILL.md)：

1. **视觉层次与无双层边框**：
   - 遵循 Claude 微暖中性纸面语言：`MapView` 采用单层轻边界容器（`radiusMd`、1px `theme.subtleBorder`、柔和 `theme.surfaceSubtle` 底板）；在 `UiSurfaceScope` 内嵌的 `PlaceCard` 遵循现有无双层卡片边框约束，避免套娃描边与重阴影。
   - 颜色严格取自 `AnswerUiThemeData`（由 [answer_ui_markdown_bridge.dart](../../../lib/widgets/answer_ui/answer_ui_markdown_bridge.dart) 的 `answerUiThemeFromAppSpec` 1:1 映射 `AppThemeSpec`），在 Claude 与 Olive Paper 等全部内置主题下，正文、地址、Pin 序号与状态标签对比度均 >= 4.5:1。
2. **触区与按压反馈**：
   - 地图上的每个 Pin 视觉直径为 26–30px（选中态 32px），但透明点击热区**必须**扩张至 >= 44×44 逻辑像素；相邻过近 Pin 优先按视觉层级与距离最近原则命中，或支持放大分离。
   - 地图右上角控制键（重置视角 / 切换列表视图）、底部摘要条导航按钮、`PlaceCard` 动作按钮触区均 >= 44×44 逻辑像素，彼此不重叠。
   - 所有可点击元素统一复用 `packages/answer_ui` 的 [UiPressable](../../../packages/answer_ui/lib/src/widgets/shared_ui_primitives.dart)：指针按下瞬间叠加 12% 前景色着色，独立按钮配合 `pressedScale: 0.97`，整行/卡片使用 `pressedScale: 1.0` 仅着色；系统开启减少动态效果（`MediaQuery.disableAnimationsOf`）时取消缩放与位移动效，保留静态高亮态。
3. **图标统一与窄屏大字号适配**：
   - 图标统一经 `packages/answer_ui` 语义图标映射至宿主 `LucideIcons`（`map-pin`、`navigation`、`compass`、`route`、`list`、`locate-fixed`），严禁混排 Material / Cupertino 图标。
   - 在 320px 窄屏 + 1.4x 系统字号下：`PlaceCard` 标题行使用 `Expanded` + 最多 2 行折行，分类 `Badge`、`meta` 键值与 `actions` 按钮均采用自适应 `Wrap` 换行，绝不发生水平裁切或 `RenderFlex overflow`。
   - 读屏语义：`MapView` 根节点提供整体摘要语义（例如“杭州两日路线总览，共 3 个地点，2 条路线”），每个 Pin 与导航按钮提供清晰 `Semantics(button: true, label: ...)`，并支持一键切换到纯列表视图方便读屏用户逐项浏览。

---

### 3.5 层 4：现实行动接力（`AnswerUiHostAction` + `ExternalMapLauncher`）

#### 3.5.1 `AnswerUiHostAction` 扩展

在 [answer_ui_core_types.dart](../../../packages/answer_ui/lib/src/contract/answer_ui_core_types.dart) 的 `sealed class AnswerUiHostAction` 中新增两个显式现实动作：

```dart
/// Explicit user request to launch turn-by-turn or route navigation in an external map app.
final class AnswerUiOpenMapAction extends AnswerUiHostAction {
  const AnswerUiOpenMapAction({
    required this.label,
    this.address = '',
    this.place,
    this.mode = AnswerUiNavigationMode.auto,
  });

  final String label;
  final String address;
  /// Non-null only when resolved against a turn-verified geo receipt.
  final AnswerUiPlaceAsset? place;
  final AnswerUiNavigationMode mode;
}

/// Explicit user request to inspect a place pin in an external map app.
final class AnswerUiOpenPlaceAction extends AnswerUiHostAction {
  const AnswerUiOpenPlaceAction({
    required this.label,
    this.address = '',
    this.place,
  });

  final String label;
  final String address;
  final AnswerUiPlaceAsset? place;
}
```

宿主 [HostAnswerUiActionPort](../../../lib/widgets/answer_ui/answer_ui_markdown_bridge.dart) 收到这两个动作后，统一委托给共享服务 `ExternalMapLauncher`，不直接拼装 URL。

#### 3.5.2 共享导航唤起服务（`ExternalMapLauncher`）

路径：`lib/services/location/external_map_launcher.dart`（复用仓库已安装的 `url_launcher: ^6.3.2` 与 [reader_link.dart](../../../lib/widgets/markdown/reader_link.dart) 的安全链接原则）。

核心职责：
1. **入参清洗与注入防护**：
   - 地点名 `label` 与地址 `address` 去除控制字符并限制 <= 120 runes，所有参数严格使用 `Uri.encodeQueryComponent` 编码；
   - 仅接受合法有限数值范围的经纬度（`lat ∈ [-90, 90]`, `lng ∈ [-180, 180]`），且仅在 `place?.verified == true` 时附带坐标，未校验实体一律退回关键字搜索模式；
   - 严禁接受任意自定义 scheme 或未白名单域名的跳转目标。
2. **可用地图 App 探测与偏好管理**：
   - 用户偏好存储于 `AppSettingsRepository`（独立设置键 `map.preferred_app`，枚举 `ask | amap | baidu | apple | google | system`，默认 `ask`）。
   - 每次显式点击时探测当前设备上可用的地图提供方：
     - 若已保存偏好且该 App 当前可用：直接拉起；
     - 若偏好为 `ask` 且检测到 >= 2 个可用地图 App：通过项目统一底部面板 `showAppBottomSheet` + `AppActionTile` 展示可用列表（含「记住我的选择」单选开关）；
     - 若仅检测到 1 个可用地图 App：直接拉起，减少多余步骤（符合 `flutter-ui-design` “能由已有意图安全确定的动作省去重复选择”原则）；
     - 若无任何专用地图 App：自动降级至系统通用 `geo:`（Android）或安全 HTTPS 地图网页。

#### 3.5.3 双端地图 App 协议与坐标系映射矩阵

| 目标提供方 | 平台 | 目标坐标系（由 `GeoCoordTransform` 自动转换） | 导航 / 路线深链格式（有校验坐标） | 地点搜索兜底（无坐标 / Name-only） | Manifest / Info.plist 声明要求 |
| --- | --- | --- | --- | --- | --- |
| **高德地图** | Android / iOS | **`GCJ-02`** | Android: `androidamap://route/plan/?dlat={lat}&dlon={lng}&dname={name}&dev=0&t={mode}`<br>iOS: `iosamap://path?dlat={lat}&dlon={lng}&dname={name}&dev=0&t={mode}` | `androidamap://poi?keywords={q}`<br>`iosamap://poi?name={q}` | Android `<queries>` 声明 scheme `androidamap`；iOS `LSApplicationQueriesSchemes` 声明 `iosamap` |
| **百度地图** | Android / iOS | **`BD-09`** | `baidumap://map/direction?destination=name:{name}\|latlng:{lat},{lng}&coord_type=bd09ll&mode={mode}&src=com.skka.ai_chat` | `baidumap://map/geocoder?address={q}&src=com.skka.ai_chat` | Android `<queries>` 声明 scheme `baidumap`；iOS `LSApplicationQueriesSchemes` 声明 `baidumap` |
| **Apple Maps** | iOS（及 Web 网页兜底） | 中国大陆 **`GCJ-02`**，海外 **`WGS-84`** | `https://maps.apple.com/?daddr={lat},{lng}&q={name}&dirflg={d\|w\|r}` | `https://maps.apple.com/?q={q}` | iOS 系统原生支持，无需额外 query scheme |
| **Google Maps** | Android / iOS | **`WGS-84`**（海外） / **`GCJ-02`**（中国大陆） | Android: `google.navigation:q={lat},{lng}` 或 `https://www.google.com/maps/dir/?api=1&destination={lat},{lng}&travelmode={mode}`<br>iOS: `comgooglemaps://?daddr={lat},{lng}&directionsmode={mode}` | `https://www.google.com/maps/search/?api=1&query={q}` | Android `<queries>` 声明 package `com.google.android.apps.maps`；iOS `LSApplicationQueriesSchemes` 声明 `comgooglemaps` |
| **系统通用 / 网页兜底** | Android / Desktop / Web | **`WGS-84`**（`geo:` / OSM）或 **`GCJ-02`**（高德 Web） | Android: `geo:{lat},{lng}?q={lat},{lng}({name})`<br>Web 兜底：`https://uri.amap.com/navigation?to={lng},{lat},{name}&mode={mode}`（国内）或 `https://www.openstreetmap.org/directions?to={lat}%2C{lng}`（海外） | `geo:0,0?q={q}` 或 `https://www.openstreetmap.org/search?query={q}` | Android `<queries>` 声明 `ACTION_VIEW` + `geo` scheme |

> **显式无静默与失败兜底**：若所有原生 scheme 与网页拉起均返回 `false` 或抛出异常，界面仅弹出浮动 `SnackBar`（如“未找到可用地图应用，已提供地址复制”并附「复制地址」按钮），绝不静默吞错，也不暴露原始异常信息。

---

### 3.6 层 5：攻略工作流 Skill 边界

严格遵循 [Skill 与宿主动作边界](../../architecture/skill-and-host-actions.md) 的选型准绳：

- **为何必须作为 Skill 而非专用工具落地**：
  - “周末探店”“3 天城市旅行攻略”“地铁沿线打卡规划”属于**领域方法、编排步骤与输出格式约定**，不包含任何新的系统或外部原子操作。
  - 所有真实操作均已由通用原子能力覆盖：`AskUserQuestion`（澄清偏好/天数/预算）+ `get_current_location`（按需知晓出发地）+ 已连接地图 MCP（查真实 POI、距离与路线）+ `web_search` / `image_search`（补充营业变化、口碑、实拍 `photoId`）+ Answer UI `MapView`/`PlaceCard`/`Tabs`/`Timeline`（空间与行程呈现）+ `@Navigate`（导航接力）+ `create_calendar_event` / `create_reminder`（日程沉淀）。
  - 因此**严禁**新增 `plan_travel_itinerary` 或 `recommend_nearby_food` 等垂直业务工具。
- **精选 Skill 职责边界（示例：`/travel-guide`）**：
  - 存放于可选精选 Skill 目录（或 `/skills/installed/`），不绑定 `requiredPreinstalledSkillId` 宿主动作——即使用户未加载该 Skill，在日常聊天中仍可自由使用定位、地图 MCP、`MapView` 与导航按钮。
  - Skill 指令核心规范：
    1. 行程超 1 天且偏好不明时，先用 `AskUserQuestion` 确认节奏、交通方式与必去点；
    2. 需要“附近/从这里出发”时优先调用 `get_current_location(precision: "coarse")`（仅步行微距场景再升级 `precise`）；
    3. 已连接地图 MCP 时，先批量查询真实 POI 与路线，按地理片区聚类分日，避免跨城折返；回答中使用 `MapView` + `PlaceCard` 引用真实 `placeId` / `routeId`；
    4. 未连接地图 MCP 时，诚实告知未接入实时地图数据，降级输出地名版 `PlaceCard` / `MapView`（仅关键词搜索导航），严禁编造经纬度或精确步行分钟数；
    5. 结尾提供“一键导入系统日历”或“调整节奏”的可选 `@Draft` / 工具衔接。

---

## 4. 分阶段实施拆解（Phase 1 / Phase 2 / Phase 3）

每个阶段拆分为可独立开发、独立测试、独立本地提交的最小单元，保证主干随时可编译、可验证。

### Phase 1：离线核心底座（零第三方 API Key 可 100% 完成与单测验收）

Phase 1 不依赖任何第三方地图账号或商业 API Key，所有模块均可离线实现并通过全量单元/Widget 测试验证：

| 单元 | 交付物与关键路径 | 独立验证命令与验收标准 |
| --- | --- | --- |
| **1A. 坐标系与地理基础模型** | 新增 `lib/services/location/geo_coord_transform.dart`（`GeoCoordSystem`、`GeoCoordinate`、WGS-84 / GCJ-02 / BD-09 互转、中国大陆围栏判定、Haversine 距离与 Douglas-Peucker 折线抽稀）与单测 `test/services/location/geo_coord_transform_test.dart`。 | `fvm flutter test test/services/location/geo_coord_transform_test.dart`；北上广深/港澳台/海外样本点互转精度误差 < 10 米，非法经纬度拒绝。 |
| **1B. Answer UI 地图与地点组件（独立包）** | 在 `packages/answer_ui/` 中：<br>- 扩展 [answer_ui_core_types.dart](../../../packages/answer_ui/lib/src/contract/answer_ui_core_types.dart)（`AnswerUiPlaceAsset`、`AnswerUiRouteAsset`、`AnswerUiGeoResolver`、`AnswerUiOpenMapAction`、`AnswerUiOpenPlaceAction`、双语 `AnswerUiStrings` 地图文案）<br>- 扩展 [answer_ui_ports.dart](../../../packages/answer_ui/lib/src/contract/answer_ui_ports.dart)（`AnswerUiGeoPort`、`AnswerUiMapPort`）<br>- 扩展 [standard_catalog.dart](../../../packages/answer_ui/lib/src/registry/standard_catalog.dart)、[prompt_generator.dart](../../../packages/answer_ui/lib/src/registry/prompt_generator.dart)、[session.dart](../../../packages/answer_ui/lib/src/runtime/session.dart)、[text_projector.dart](../../../packages/answer_ui/lib/src/registry/text_projector.dart)<br>- 新增 `packages/answer_ui/lib/src/widgets/geo_renderers.dart`（`MapView` 含 `OfflineVectorMapCanvas` 与顺序拓扑降级视图、`PlaceCard`）并注册到 [standard_renderer_registry.dart](../../../packages/answer_ui/lib/src/widgets/standard_renderer_registry.dart)。 | `cd packages/answer_ui && fvm dart analyze && fvm flutter test`；验证零 `package:ai_chat` 导入、`answer_ui_core.dart` 零 Flutter 依赖、`$day`/`$selected` 联动、流式更新状态保活、无坐标降级、Port 6 纯文本投影、320px/1.4x 窄屏大字号无溢出与 44px 触区。 |
| **1C. 外部导航接力与宿主动作接线** | 新增 `lib/services/location/external_map_launcher.dart` 与地图选择面板；在 [answer_ui_markdown_bridge.dart](../../../lib/widgets/answer_ui/answer_ui_markdown_bridge.dart) 接入 `AnswerUiOpenMapAction` / `AnswerUiOpenPlaceAction`；更新 [AndroidManifest.xml](../../../android/app/src/main/AndroidManifest.xml) `<queries>` 与 [Info.plist](../../../ios/Runner/Info.plist) `LSApplicationQueriesSchemes`；新增 `test/services/location/external_map_launcher_test.dart`。 | 验证高德（GCJ-02）、百度（BD-09）、Apple Maps、Google Maps 与 `geo:`/网页兜底 URL 构造与坐标系转换、未安装 App 降级、多 App 弹窗与偏好记忆、URL 特殊字符防注入。 |
| **1D. 共享宿主定位服务与原生桥接** | 新增 `lib/services/location/host_location_service.dart`、`lib/tools/handlers/get_current_location_tool_handler.dart`、Android `android/app/src/main/kotlin/com/skka/ai_chat/LocationBridge.kt`、iOS `ios/Runner/LocationBridge.swift`；接入 [MainActivity.kt](../../../android/app/src/main/kotlin/com/skka/ai_chat/MainActivity.kt)、[AppDelegate.swift](../../../ios/Runner/AppDelegate.swift)、[default_tool_runtime_registry.dart](../../../lib/tools/default_tool_runtime_registry.dart)（仅 Android/iOS 注册）、[ToolResultContextProjector](../../../lib/services/tool_result_context_projector.dart)（`[EPHEMERAL_LOCATION]` 标注）及记忆/摘要过滤规则；更新 Manifest 与 Info.plist 前台定位声明；新增完整离线单测。 | `fvm flutter test test/services/location/ test/tools/handlers/get_current_location_tool_handler_test.dart` + `fvm dart run tool/check_product_imports.dart`；覆盖粗/精脱敏、超时取消、迟到回调丢弃、后台禁止弹窗、记忆与摘要不泄漏坐标。 |

### Phase 2：真实地理数据源闭环与本轮防幻觉校验

| 单元 | 交付物与关键路径 | 独立验证命令与验收标准 |
| --- | --- | --- |
| **2A. 精选地图 MCP 预设与 Query Key 脱敏** | 扩展 [remote_mcp_server.dart](../../../lib/models/mcp/remote_mcp_server.dart) 与 [remote_mcp_client.dart](../../../lib/services/mcp/remote_mcp_client.dart) 支持 `RemoteMcpAuthMode.queryParam` 及可选 `defaultCoordSystem`；在 [mcp_catalog_panel.dart](../../../lib/widgets/settings/mcp_catalog_panel.dart) 「精选服务」增加高德/百度等地图 MCP 快捷配置入口。 | 运行现有 `remote_mcp_*_test.dart` 与 `mcp_catalog_panel_test.dart` 并新增 queryParam 凭据脱敏、防重定向泄露与撤销中断用例。 |
| **2B. 本轮地理回执投影（`placeId` / `routeId`）** | 新增 `lib/services/presentation/geo_receipt_projector.dart` 并在 [AnswerMediaProjector](../../../lib/services/presentation/answer_media_projector.dart)、[answer_ui_markdown_bridge.dart](../../../lib/widgets/answer_ui/answer_ui_markdown_bridge.dart) 与 [ToolResultContextProjector](../../../lib/services/tool_result_context_projector.dart) 打通 `HostAnswerUiGeoPort`（与 `photoId` 同构校验，统一坐标系归一化）。 | 覆盖多 MCP 工具输出解析、同 ID 冲突丢弃、伪造 `placeId` 拦截降级、流式接管与历史回放一致还原。 |
| **2C. 宿主可选底图增强（按需）** | 如需更丰富的路网视觉，可在宿主实现 `HostAnswerUiMapPort`（例如合规静态图或平台轻量地图预览）并通过 `AnswerUiHostServices.map` 注入；断网、加载失败或不支持平台零缝回落 `OfflineVectorMapCanvas`。 | 验证在线增强与离线回落切换无闪屏、不重置 `$selected`/`$day` 状态。 |

### Phase 3：攻略工作流 Skill、生态评估与双端真机验收

| 单元 | 交付物与关键路径 | 独立验证与验收标准 |
| --- | --- | --- |
| **3A. 出行/探店攻略精选 Skill** | 提供精选 Skill 包（仅指令与排版检查清单，无新增专用工具），串联 `AskUserQuestion` + 定位 + 地图 MCP + `MapView`/`PlaceCard` + `@Navigate` + 日历提醒。 | 结合多模型实测与回归用例验证：有地图 MCP 时精确引用 `placeId`/`routeId`；无地图 MCP 时诚实降级不编造坐标。 |
| **3B. 跨消费面扩展评估（可选）** | 评估输入框“附上当前位置”快捷入口与小应用沙箱 `uses: ["location", "map"]` 受控子集（须单独过隐私与沙箱评审，维持 `connect-src 'none'`）。 | 覆盖小应用未声明拒绝、取消不伪造成功、单次前台触发校验。 |
| **3C. Android / iOS 真机闭环验收** | 在物理 Android（`bash scripts/android_install_debug.sh`）与 iOS（`bash scripts/ios_install_release.sh`）设备完成真实定位权限、真实地图 MCP 查询与真实高德/百度/Apple Maps 拉起验收，并在 `assets/debug/test_cases.json` 登记手工回归用例。 | 通过第 5 节全量双端验收矩阵与 `flutter test --no-pub --exclude-tags live-headless-agent`。 |

---

## 5. 安全、隐私与双端验收矩阵

所有阶段合入前均需对照下表完成自动化或真机核验，并在交付时运行基础门禁：`dart analyze`、`dart run tool/check_product_imports.dart`、`python3 scripts/lint_private_paths.py` 与 `flutter test test/scripts/documentation_test.dart`。

| 验收维度 | 覆盖场景 | 预期行为与硬性断言 | 验收层级 |
| --- | --- | --- | --- |
| **1. 权限拒绝与永久拒绝** | Android 首次拒绝、二次永久拒绝；iOS 选择「不允许」或受限；系统定位总开关关闭；后台委派任务调用定位。 | 返回精确错误码（`permission_denied` / `permission_permanently_denied` / `service_disabled`）；后台路径 `allowPermissionPrompt: false` 严禁弹系统框；模型严禁编造城市或坐标，温和引导用户手动告知地点。 | 单测 + Android/iOS 真机 |
| **2. 精 / 粗定位切换** | 默认调用 `coarse`；Android 12+ 用户仅授「大致位置」但工具请求 `precise`；iOS 关闭「精确位置」。 | `coarse` 模式下经纬度强制截断至 2 位小数；用户仅授粗略权限时绝不死循环强弹窗，如实回传 `effectivePrecision: "coarse"` 并供模型说明精度限制。 | 单测 + Android 12+/iOS 真机 |
| **3. 无网与无 MCP 降级** | 飞行模式/断网；用户未配置任何地图 MCP；设备未安装高德/百度/Google Maps。 | 无校验坐标时 `MapView` 自动切换为「顺序站点拓扑/列表视图」，不显示虚假坐标轴与比例尺；已有已校验坐标但断网时 `OfflineVectorMapCanvas` 正常渲染缩放；无第三方地图 App 时自动降级 `geo:` / 安全 HTTPS 网页或浮动提示 + 一键复制地址。 | Widget 测试 + 真机 |
| **4. 坐标系偏移校验** | WGS-84 定位点与高德 GCJ-02 / 百度 BD-09 POI 同图渲染；点击 `@Navigate` 分别拉起高德、百度、Apple Maps、Google Maps；模型试图在 DSL 中手写未校验经纬度。 | 互转算法误差 < 10 米；同图渲染自动归一至同一坐标系无百米漂移；外部拉起按目标 App 自动转系；未校验 `placeId` 或原始坐标被拦截降级为关键词模式，绝不送假坐标去导航。 | 纯 Dart 单测 + 真机实测导航落点 |
| **5. 迟到回调、取消与归属失效** | 定位等待期间停止生成/切换会话/App 退后台；定位超 10s；地图 MCP 挂起确认期间用户断开服务、禁用单工具或改密。 | 立即触发 `cancelLocationRequest` 停止定位硬件；超时与迟到回调被丢弃，不污染任何会话；MCP 递增 `generation` 并中止在途客户端，挂起调用恢复时被阻止（`mcp_revoked`）。 | 单测（确定性 Barrier） |
| **6. 隐私与上下文隔离** | 检查定位后的上下文投影、会话自动压缩摘要、长期记忆自动形成以及远程 MCP 密钥存储与日志。 | `ToolResultContextProjector` 带 `[EPHEMERAL_LOCATION]` 标注；`SessionSummaryService` 与 `MemorySession` 产物不含任何经纬度或瞬时位置快照；MCP 密钥（含 `queryParam`）绝不出现在日志、`originPreview`、`ToolResult.data` 或编辑页明文回显中。 | 单测 + `app.log` 抽检 |
| **7. 小应用沙箱与产品边界隔离** | 打开小应用检查 CSP 与 `window.artifact`；检查 Standard 入口导入图。 | 小应用仍保持 `connect-src 'none'`；未声明能力不可调用，小应用无法读取定位或访问 MCP；`dart run tool/check_product_imports.dart` 通过，Standard 不含 Labs 依赖且无 `ACCESS_BACKGROUND_LOCATION`。 | 静态脚本 + 单测 |
| **8. UI、主题与无障碍验收** | 320px 窄屏 + 1.4x 系统字号；Claude 与 Olive Paper 双主题；开启系统「减少动态效果」；朗读与全文复制。 | `MapView` 与 `PlaceCard` 零 `RenderFlex overflow`；所有 Pin 与按钮触区 >= 44×44 且不重叠；按压反馈由 `UiPressable` 即时触发、减动模式无位移动效；嵌套表面无双层卡片边框；文字对比度 >= 4.5:1；Port 6 `readableAnswer` 输出干净可读的路线与地点文本。 | `packages/answer_ui` Widget 测试 + 真机目测 |

---

## 6. 相关文档

- [宿主能力通用复用与 AI-Native 边界](../../architecture/host-capabilities-and-ai-native-reuse.md)
- [Answer UI 渲染框架边界](../../architecture/answer-ui-framework.md)
- [Answer UI 框架设计规范](./2026-12-31-answer-ui-framework-design.md)
- [通用远程 MCP 接入与授权边界](../../architecture/remote-mcp-boundary.md)
- [Skill 与宿主动作边界](../../architecture/skill-and-host-actions.md)
- [界面与交互规范](../../../.agents/skills/flutter-ui-design/SKILL.md)
