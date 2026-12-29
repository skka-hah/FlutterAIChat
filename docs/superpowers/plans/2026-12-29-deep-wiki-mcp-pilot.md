# DeepWiki MCP 首轮实施

从设置的「精选组件」进入 MCP 目录。DeepWiki 详情说明查询用途、数据流向和当前连接状态。点击连接后验证服务的只读工具，已连接时可以从同一页断开。

- 客户端仅访问固定的 HTTPS Streamable HTTP 端点。连接验证 `read_wiki_structure` 及其仓库名参数结构。查询时先匿名访问 GitHub API 核实仓库公开，再将经核实的仓库名发送给 DeepWiki。
- 工具 `deepwiki_read_structure` 只由原生本地会话装配。模型目录和实际调用同时检查工具策略、当前任务和连接版本。断开立即取消进行中的传输，重连后由新任务获取新版本。停止任务仅取消该任务的查询。
- 工具回执有长度上限，包含主题和 DeepWiki 来源链接。原工具调用 ID 与结果一起回放给下一次规划，主题作为外部资料处理。

## 验收入口

- [离线协议测试](../../../test/services/mcp/deep_wiki_mcp_client_test.dart)覆盖 JSON 和 SSE、公开性检查、工具参数校验、超时及取消。
- [Android 真机用例](../../../integration_test/deep_wiki_mcp_runtime_test.dart)分别记录模拟服务验收和公开 `flutter/flutter` 仓库查询。模拟服务覆盖连接失败重试、拒绝非公开仓库、断开、重连拒绝旧请求及新任务读取。
- 从 Standard 正式设置入口核对目录、详情、连接和断开的可见反馈。

## 实测结果

Huawei ABR-AL00 的 Android 12 Standard 正式入口通过目录切换、独立详情、连接披露、实际连接和断开。返回 MCP 目录显示未连接，再切回 Skills 保留原目录。

同机集成用例的模拟服务分支通过非公开仓库拒绝和断开重连的旧请求隔离。真实分支读取 `flutter/flutter`，返回 37 行主题，首项为 `1 Overview`，来源为 [DeepWiki Flutter 目录](https://deepwiki.com/flutter/flutter)。离线 TurnHarness 另行核对未连接时的模型目录和已连接时的同调用 ID 回执。真实模型对自然任务是否主动选用该工具仍待验证。
