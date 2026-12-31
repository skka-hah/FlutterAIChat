# Three.js 小应用离线运行时

宿主在打开全屏 3D 小应用（`three` 或 `react-three`）时加载 [运行时脚本](../../assets/application/three/three.production.min.js)。该脚本通过 `window.artifact3d` 暴露小应用可用的 Three.js 核心类型（`THREE`）、同版本的 `OrbitControls`，以及负责按需绘制（`mount`）、连续帧循环（`mountLoop`）与 GPU 资源释放的宿主代码。代码和许可证随 App 交付。

- `three@0.180.0` 来自 npm，固定版本和包校验值保存在 `package-lock.json`。对应上游提交为 `0af9729d0c143a86a1d725d6e2c3ad83301f3f34`。 [npm 包](https://registry.npmjs.org/three/-/three-0.180.0.tgz) · [MIT 许可证](../../assets/application/three/LICENSE.three.txt)
- 构建工具为 `esbuild@0.25.10`。输出采用单个内联可安全加载的 IIFE。产物为 594,278 字节，SHA-256 为 `d4d120ad2b237e5b2b7dfb85249ca55140f00b85dc46ca8c24e3a683f1942f0f`。

在仓库根目录运行以下命令可重建脚本和许可证。构建依赖仅安装到临时目录。

```bash
python3 - <<'PY'
from pathlib import Path
from shutil import copyfile
from subprocess import run
from tempfile import TemporaryDirectory

source = Path('tool/application_three')
assets = Path('assets/application/three')
with TemporaryDirectory(prefix='application-three-') as folder:
    stage = Path(folder)
    for name in ('package.json', 'package-lock.json', 'build.mjs', 'runtime.mjs'):
        copyfile(source / name, stage / name)
    run(['npm', 'ci', '--ignore-scripts', '--no-audit', '--no-fund'], cwd=stage, check=True)
    with (stage / 'scene.js').open('wb') as output:
        run(['npm', 'run', '--silent', 'build'], cwd=stage, stdout=output, check=True)
    copyfile(stage / 'scene.js', assets / 'three.production.min.js')
    copyfile(stage / 'node_modules/three/LICENSE', assets / 'LICENSE.three.txt')
PY
```

## 导出接口（`window.artifact3d`）

- `THREE`：冻结的 Three.js 核心对象，包含常用几何体、材质（含 `ShaderMaterial`）、`BufferGeometry`、`InstancedMesh`、光照与阴影常量、粒子、纹理（含 `CanvasTexture` / `DataTexture` / `CubeTexture`）、曲线、雾效、`Raycaster` 与 `Clock`。
- `OrbitControls`：与 `three@0.180.0` 同版本的轨道控制器构造函数，可供高级场景直接实例化，或通过 `mount` / `mountLoop` 自动托管。
- `mount({canvas, scene, camera, resetButton, fallback, target})`：按需静态查看接口。接管场景中的几何体、材质和纹理，退出时释放。传入尺寸明确的 canvas，以及具备可读描述的备用视图和原生 `button`。更新场景后调用返回的 `invalidate()`。视图关闭前可调用 `dispose()`，宿主也会在页面退出时清理。
- `mountLoop({canvas, scene, camera, onFrame, onResize, resetButton, fallback, target, orbit, shadows, toneMapping, maxPixelRatio})`：宿主托管的连续帧循环接口，适用于 3D 游戏和实时动画：
  - `onFrame(dt, elapsed)` 每帧调用，其中 `dt` 限幅至 `0.05` 秒以防切回前台或卡顿导致物理跳变；页面隐藏或宿主发送 `artifact-visibility: false` 时自动暂停并在恢复时重置时间戳（零 `dt` 尖峰）。
  - `resetButton` 与 `fallback` 为可选项；`orbit` 默认关闭，可传 `true` 或配置对象开启阻尼 `OrbitControls`；`shadows` 开启 `PCFSoftShadowMap`；`toneMapping` 支持 `true`（`ACESFilmicToneMapping`）或枚举值；`maxPixelRatio` 默认 `2`（范围 `[1, 2]` 且受 2048px 缓冲区上限保护）。
  - 返回冻结控制句柄 `{invalidate, pause, resume, setPaused, isPaused, controls, renderer, dispose}`：`dispose()` 释放控制器与场景 GPU 资源（含材质、`InstancedMesh` 与着色器 uniform 纹理）且保留 `<canvas>` 供组件重挂，页面退出、宿主销毁或 WebGL 回退时额外释放 WebGL 上下文。
