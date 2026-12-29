# Three.js 小应用离线运行时

宿主在打开全屏 3D 小应用时加载 [运行时脚本](../../assets/application/three/three.production.min.js)。该脚本包含小应用可用的 Three.js 类型、同版本的 `OrbitControls` 和负责绘制及资源释放的宿主代码。代码和许可证随 App 交付。

- `three@0.180.0` 来自 npm，固定版本和包校验值保存在 `package-lock.json`。对应上游提交为 `0af9729d0c143a86a1d725d6e2c3ad83301f3f34`。 [npm 包](https://registry.npmjs.org/three/-/three-0.180.0.tgz) · [MIT 许可证](../../assets/application/three/LICENSE.three.txt)
- 构建工具为 `esbuild@0.25.10`。输出采用单个内联可安全加载的 IIFE。产物为 525,213 字节，SHA-256 为 `49dbf705d960729e06f4197fdeb23655f3dbafff6e707f5f91bf89c5c566b594`。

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

`mount` 接管场景中的几何体、材质和纹理，退出时释放。传入尺寸明确的 canvas，以及具备可读描述的备用视图和原生 `button`。更新场景后调用返回的 `invalidate()`。视图关闭前可调用 `dispose()`，宿主也会在页面退出时清理。
