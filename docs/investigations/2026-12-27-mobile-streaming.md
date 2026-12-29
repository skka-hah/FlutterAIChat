# iPhone 长回答流式回放

同一台 iPhone 上，固定历史和输出后，正文持续增长时 UI 线程的构建耗时下降。栅格化耗时略有上升。这个对照只覆盖本地投影和正文展示，不能推断网络、模型速度、完整聊天页滚动帧率或其他设备的表现。

## 测量结果

各版本连续回放四次，第一轮预热，其余三轮合并样本。耗时单位为毫秒。P95 取升序样本的第 `ceil(0.95 × 样本数)` 个值。

| 指标 | 基线 | 优化后 |
| --- | ---: | ---: |
| 单次更新的投影 P95 | 2.320 | 0.192 |
| UI 构建中位数 | 10.414 | 7.061 |
| UI 构建 P95 | 18.716 | 11.351 |
| UI 构建超过 16.67 毫秒的帧 | 54 / 365 | 0 / 366 |
| 栅格化 P95 | 0.725 | 0.968 |
| 发出更新到该帧结束的 P95 | 32.571 | 21.224 |

16.67 毫秒只用作统一参照。帧结束等待包含调度时间，UI 构建时长与实际掉帧数不能直接换算。所有轮次的最终正文都与原文完全相同。

## 对照条件

- Flutter 3.35.7，iOS Release，独立签名测试包。基线取 `a24d320`。实验在同一基线上替换时间线投影、正文显示和可见性计时实现。未传入跟踪 ID，离屏计时由组件测试单独验证。
- 使用 [固定历史](../../test/support/streaming_timeline_fixture.dart) 的 200 轮对话、40 个工具结果和一条待回答的提问，共 441 条消息。10 个已保存 HTML 的读取使用内存替身，基线每轮调用 1,200 次，优化后预热时调用 10 次，历史列表不变化时后续为零。该项只反映调用次数。
- 在同一 Riverpod 容器中注入历史。每次替换预览快照并读取 `chatTimelineProjectionProvider`，把末尾正文送入 `FinalResponseBlock`。使用浅色主题、左右各 14 逻辑像素边距的底部对齐滚动视图。只显示当前回答，不绘制整份历史。
- 每轮以约 33 毫秒间隔发送 120 次累积更新，第 i 次截取原文前 `floor(长度 × i / 120)` 个字符，每次至少等待本帧结束。最后一次更新后切换为完成状态。用 `FrameTiming.buildDuration` 和 `rasterDuration` 记录 UI 与栅格化时间，另以单调时钟记录投影耗时及到 `endOfFrame` 的等待。
- 正文由 56 节标题、加粗段落、列表、12 张表格及 14 个代码块组成，共 10,853 个 UTF-16 单元。交互组件、块级公式和跨段引用会保留整篇解析，应另行测量。交互组件独占首段时的选择保持由 [组件测试](../../test/widgets/inline_components_test.dart) 覆盖。

## 回归入口

`flutter test --no-pub test/providers/streaming_timeline_projection_test.dart test/widgets/markdown/streamed_markdown_test.dart test/widgets/inline_components_test.dart test/widgets/chat_blocks/final_response_visibility_test.dart` 检查投影复用、内容一致性、输入保持与计时边界。自动化不设硬件耗时断言。
