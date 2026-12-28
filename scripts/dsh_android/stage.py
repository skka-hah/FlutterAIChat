"""Stage the pinned Android DSH debug payload from built component inputs."""

import argparse
import hashlib
import json
import os
from pathlib import Path
import shutil
import subprocess
import tempfile
import zipfile

HERE = Path(__file__).resolve().parent
DSH_COMMIT = "4b399c39a6d1479cd84ca591b4d7c88e24d38a96"
DSH_VERSION = "0.2.3-alpha.2"
FLOCK_SHA256 = "c1aa773c7a62b03ce3973156b928f41773fef9407afd79d71b2f625b5616421f"
CLI = Path("node_modules/@deepseek-ai/dsh/lib/bin.js")
SYSTEM = Path("node_modules/@deepseek-ai/node-addon-system/lib")
JSONL = Path("node_modules/@deepseek-ai/dsh-session-persistence-jsonl/lib")
LOADER = Path("node_modules/node-addon-require-builtin/lib/index.js")
WEB_PRESETS = Path("node_modules/@deepseek-ai/dsh-web-app/presets")
BASE_PATCH = Path("node_modules/@deepseek-ai/dsh-base/cordis.patch.yml")


def digest(path):
    checksum = hashlib.sha256()
    with path.open("rb") as stream:
        for chunk in iter(lambda: stream.read(1024 * 1024), b""):
            checksum.update(chunk)
    return checksum.hexdigest()


def files(root, directory, parents=()):
    resolved = directory.resolve(strict=True)
    if not resolved.is_relative_to(root) or resolved in parents:
        raise ValueError("DSH payload includes an external or cyclic directory link")
    for path in sorted(directory.iterdir()):
        if path.is_dir():
            yield from files(root, path, (*parents, resolved))
        elif path.resolve().is_relative_to(root) and path.is_file():
            if not path.name.endswith(".map"):
                yield path
        elif "tests" not in path.parts and "test" not in path.parts:
            raise ValueError(f"Unexpected DSH payload entry: {path.relative_to(root)}")


def replace_exact(path, old, new, contents=None):
    if contents is None:
        contents = path.read_text()
    if contents.count(old) != 1:
        raise ValueError(f"Pinned DSH patch did not match {path.name}")
    return contents.replace(old, new)


def patch_jsonl(path, *, worker=False):
    require = "require" if worker else 'module.createRequire(import.meta.url)'
    publish = (
        'if (internals.platform === "android") {\n'
        '            publishAndroid(staged, currentPath);\n'
        '        } else {\n'
        '            await internals.fs.link(staged, currentPath);\n'
        '        }'
    )
    contents = replace_exact(path, "await internals.fs.link(staged, currentPath);", publish)
    contents = replace_exact(
        path,
        'published && internals.platform === "win32"',
        'published && (internals.platform === "win32" || internals.platform === "android")',
        contents,
    )
    if not worker:
        contents = replace_exact(
            path,
            "await link(tmp, finalPath);",
            'if (process.platform === "android") publishAndroid(tmp, finalPath);\n'
            '            else await link(tmp, finalPath);',
            contents,
        )
        contents += '\nimport * as module from "node:module";\n'
    contents += f"""
// Android uses an atomic no-replace rename that consumes the staged path.
function publishAndroid(source, destination) {{
    const load = {require};
    const errno = load("./publish-android.node").publish(source, destination);
    if (errno !== 0) {{
        const code = load("node:util").getSystemErrorName(-errno);
        throw Object.assign(new Error(code + ": Android session publication failed"), {{ code }});
    }}
}}
"""
    return contents.encode()


def restricted_preset(path, name):
    """Use a small, reviewed tool catalog for the Labs stability experiment."""
    original = path.read_text()
    if f"id: preset-{name}" not in original or f"id: {name}\n" not in original:
        raise ValueError(f"Unexpected DSH preset: {name}")
    return f"""- insert:
    - id: preset-{name}
      name: '@deepseek-ai/dsh-agent-preset'
      config:
        id: {name}
        order: 1
        plugins:
          - id: persona
            name: '@deepseek-ai/dsh-persona'
            config:
              prefix: You are a helpful assistant powered by the {{{{model}}}} model.
          - id: time-context
            name: '@deepseek-ai/dsh-time-context'
          - id: tool-ask-user
            name: '@deepseek-ai/dsh-tool-ask-user'
          - id: tool-todo
            name: '@deepseek-ai/dsh-tool-todo'
            config:
              allowParallelInProgress: false
""".encode()


def stage(args):
    flock_source, payload, node, headers = (
        path.resolve(strict=True) for path in
        (args.flock_source, args.payload, args.node, args.node_headers)
    )
    if digest(flock_source) != FLOCK_SHA256 or not (payload / CLI).is_file():
        raise ValueError("Expected the pinned flock source and built Web payload")
    package = json.loads((payload / CLI.parent.parent / "package.json").read_text())
    if package["version"] != DSH_VERSION:
        raise ValueError("Unexpected DSH payload version")
    version_lines = set((headers / "node_version.h").read_text().splitlines())
    if not {
        "#define NODE_MAJOR_VERSION 24",
        "#define NODE_MINOR_VERSION 22",
        "#define NODE_PATCH_VERSION 3",
    } <= version_lines:
        raise ValueError("Expected Node 24.22.3 headers")

    libraries = {}
    for line in (HERE / "node.sha256").read_text().splitlines():
        checksum, name = line.split()
        source = node / name
        if digest(source) != checksum:
            raise ValueError(f"Node payload checksum changed: {name}")
        if name.startswith("assets/"):
            libraries[name.removeprefix("assets/")] = source

    output = args.output.resolve()
    output.mkdir(parents=True, exist_ok=True)
    with tempfile.TemporaryDirectory(prefix=".stage-", dir=output) as temporary:
        work = Path(temporary)
        for source, filename in (
            (flock_source, "system-android-arm64.node"),
            (HERE / "publish.c", "publish-android.node"),
        ):
            subprocess.run([
                args.compiler, "-x", "c", "-shared", "-fPIC", "-O2", "-Wl,-z,max-page-size=16384",
                "-DNAPI_VERSION=8", "-I", headers, source, "-o", work / filename,
            ], check=True)

        overlays = {
            LOADER: (HERE / "require-builtin.cjs").read_bytes(),
            SYSTEM / "flock.js": replace_exact(
                payload / SYSTEM / "flock.js",
                "    const { platform, arch } = process;",
                """    const { platform, arch } = process;
    if (platform === 'android' && arch === 'arm64') {
        binding = createRequire(import.meta.url)('./system-android-arm64.node');
        return binding;
    }""",
            ).encode(),
            JSONL / "index.js": patch_jsonl(payload / JSONL / "index.js"),
            JSONL / "worker.cjs": patch_jsonl(payload / JSONL / "worker.cjs", worker=True),
            SYSTEM / "system-android-arm64.node": (work / "system-android-arm64.node").read_bytes(),
            JSONL / "publish-android.node": (work / "publish-android.node").read_bytes(),
            BASE_PATCH: replace_exact(
                payload / BASE_PATCH,
                "    - id: plugin-manager\n"
                "      name: '@deepseek-ai/dsh-plugin-manager'\n"
                '      disabled: !!js "!ctx.get(\'profileContext\')"',
                "    - id: plugin-manager\n"
                "      name: '@deepseek-ai/dsh-plugin-manager'\n"
                "      disabled: true",
            ).encode(),
        }
        for name in ("standard", "ptc", "minimal", "cordis"):
            preset = WEB_PRESETS / f"{name}.patch.yml"
            overlays[preset] = restricted_preset(payload / preset, name)
        archive = work / "dsh-android.zip"
        with zipfile.ZipFile(archive, "w", compression=zipfile.ZIP_DEFLATED) as bundle:
            for source in files(payload, payload / "node_modules"):
                relative = source.relative_to(payload)
                if relative not in overlays:
                    add_file(bundle, relative.as_posix(), source)
            for relative, contents in sorted(overlays.items()):
                bundle.writestr(entry(relative.as_posix()), contents)
            for relative, source in sorted(libraries.items()):
                add_file(bundle, relative, source)

        assets = output / "assets"
        jni = output / "jniLibs/arm64-v8a"
        assets.mkdir(exist_ok=True)
        jni.mkdir(parents=True, exist_ok=True)
        (work / "dsh-android.sha256").write_text(digest(archive) + "\n")
        shutil.copyfile(node / "lib/arm64-v8a/libnode.so", work / "libdsh_node.so")
        os.replace(work / "libdsh_node.so", jni / "libdsh_node.so")
        os.replace(archive, assets / archive.name)
        os.replace(work / "dsh-android.sha256", assets / "dsh-android.sha256")
    print("Staged Android DSH debug bundle")


def entry(name):
    info = zipfile.ZipInfo(name)
    info.compress_type = zipfile.ZIP_DEFLATED
    return info


def add_file(archive, name, source):
    with source.open("rb") as stream, archive.open(entry(name), "w") as member:
        shutil.copyfileobj(stream, member)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    for name in ("flock-source", "payload", "node", "node-headers", "compiler", "output"):
        parser.add_argument(f"--{name}", type=Path, required=True)
    try:
        stage(parser.parse_args())
    except (ValueError, OSError, subprocess.CalledProcessError) as error:
        parser.exit(1, f"Cannot stage Android DSH bundle: {error}\n")
