# Android 端内 DSH 调试接入计划

1. 为固定版本的 DSH 载荷增加 Android 打包入口，锁定 Node 与共享库，应用三处已验证的适配。载荷仅加入明确指定目录的 Labs Debug 构建。
2. 用 Android 宿主管理回环 Gateway 的启动与退出，将进程级凭证传给现有 Flutter Gateway 客户端。端内会话按本机数据目录的稳定身份绑定。
3. 用 Android 模拟器验证打包产物、Flutter 接线、真实模型流式回复及重启恢复。验证范围从文本会话开始，再覆盖问答和并行会话。

实验依据见 [App 内嵌 DSH 可行性调研](../specs/2026-11-24-dsh-embedded-feasibility.md)。

## 构建调试包

Android 宿主需要 arm64 和 Android 11 或更新版本。`scripts/dsh_android/build.py` 从锁定输入组装载荷。它校验 Termux arm64 包、Node 24.22.3 源码和固定上游提交中的文件锁源码，并通过 npm 锁文件安装 DSH 0.2.3-alpha.2 及其生产依赖。打包阶段会校验解出的 Node 和共享库，并编译文件锁及 JSONL 原子发布模块。

构建机器需要 Python 3.10 或更新版本、curl、npm、支持读取 Debian 包的 tar 及 Android NDK。设置 `ANDROID_NDK_COMPILER` 指向 NDK 的 `aarch64-linux-android30-clang`。默认缓存位于 `build/dsh-android-cache`，输入已经缓存时可加 `--offline-npm`，让 npm 只使用本地缓存。

```bash
python3 scripts/dsh_android/build.py \
  --compiler "$ANDROID_NDK_COMPILER" \
  --output build/dsh-android
ANDROID_PRODUCT=labs DSH_ANDROID_BUNDLE_DIR="$PWD/build/dsh-android" \
  bash scripts/android_install_debug.sh "$ANDROID_EMULATOR_SERIAL"
```

在 Labs 的「设置 → Agent 后端」先单独配置 DeepSeek API Key，再单独启动「端内 DSH」。API Key 保存在应用本地设置中，清空后启动会使用 DSH 已有凭据。开启「新对话使用 DSH」后，新会话交给当前 DSH 宿主。重开应用后从同一设置入口启动宿主，即可访问原会话。远程入口继续接受电脑端启动地址，端内和远程的会话各自归属原宿主。

Labs 使用独立安装身份，不能直接访问 Standard 或分包前原应用目录中的会话。请保留原安装数据。升级与恢复边界见[第一阶段验收记录](2026-12-27-standard-labs-verification.md)。

## 验证记录

- 使用已校验的缓存和 `npm ci --offline`，从空的临时工作目录重建了调试载荷。在 Android 15 arm64 模拟器上，`integration_test/dsh_android_test.dart` 通过设置和聊天 UI 使用真实 DeepSeek 模型，覆盖文本回复、结构化问答、并发会话中只停止指定会话，以及强制停止 App 后重启宿主并读回两条历史。
- JSONL 首写与历史格式迁移使用 `renameat2(RENAME_NOREPLACE)` 原子发布。在同一模拟器上，通过已打包的持久化后端将 Zstandard 压缩的 v0 历史迁移到当前格式，核对了旧文件字节，并在独立进程中读回事件。另在原生发布模块验证了目标已存在时返回 `EEXIST` 并保留两份文件。
- 长会话重写、正式分发和 Android 真机仍待验证。
