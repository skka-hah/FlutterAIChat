"""Fetch locked inputs and build an Android arm64 DSH debug payload."""

import argparse
import os
from pathlib import Path
import shutil
import subprocess
import tarfile
import tempfile
from types import SimpleNamespace

from stage import DSH_COMMIT, FLOCK_SHA256, HERE, digest, stage

TERMUX = "https://packages.termux.dev/apt/termux-main/pool/main/"
NODE_ARCHIVE = "node-v24.22.3.tar.xz"
NODE_ARCHIVE_SHA256 = "48ca3aa8a9b02133356922ef4fc80200e00598c80a4ef446f7c39a459222593d"
FLOCK = "native/system/packages/entry/src/flock.c"
TERMUX_PREFIX = "./data/data/com.termux/files/usr/"


def download(cache, url, checksum):
    name = cache / url.rsplit("/", 1)[-1]
    if name.is_file() and digest(name) == checksum:
        return name
    with tempfile.TemporaryDirectory(dir=cache) as temporary:
        staged = Path(temporary) / name.name
        subprocess.run([
            "curl", "--fail", "--location", "--silent", "--show-error",
            "--retry", "2", "--max-time", "180", "--output", staged, url,
        ], check=True)
        if digest(staged) != checksum:
            raise ValueError(f"Checksum mismatch for {name.name}")
        os.replace(staged, name)
    return name


def unpack_node(cache, work):
    outputs = {}
    for line in (HERE / "node.sha256").read_text().splitlines():
        _, name = line.split()
        member = "bin/node" if name.startswith("lib/") else "lib/" + Path(name).name
        outputs[TERMUX_PREFIX + member] = work / name
    for line in (HERE / "termux.sha256").read_text().splitlines():
        checksum, package = line.split()
        deb = download(cache, TERMUX + package, checksum)
        with tempfile.TemporaryFile() as data:
            subprocess.run(["tar", "-xOf", deb, "data.tar.xz"], stdout=data, check=True)
            data.seek(0)
            with tarfile.open(fileobj=data) as archive:
                for member in archive:
                    destination = outputs.get(member.name)
                    if destination is not None:
                        destination.parent.mkdir(parents=True, exist_ok=True)
                        with archive.extractfile(member) as source, destination.open("wb") as target:
                            shutil.copyfileobj(source, target)


def build(args):
    cache = args.cache.resolve()
    cache.mkdir(parents=True, exist_ok=True)
    with tempfile.TemporaryDirectory(prefix="dsh-android-", dir=cache) as temporary:
        work = Path(temporary)
        unpack_node(cache, work)
        node_archive = download(
            cache, f"https://nodejs.org/dist/v24.22.3/{NODE_ARCHIVE}", NODE_ARCHIVE_SHA256,
        )
        subprocess.run(["tar", "-xf", node_archive, "-C", work, "node-v24.22.3/src"], check=True)
        flock = download(
            cache, f"https://raw.githubusercontent.com/deepseek-ai/deepseek-harness/{DSH_COMMIT}/{FLOCK}",
            FLOCK_SHA256,
        )
        payload = work / "web"
        shutil.copytree(HERE / "npm", payload)
        options = ["--offline"] if args.offline_npm else []
        subprocess.run([
            "npm", "ci", "--ignore-scripts", "--no-audit", "--no-fund",
            "--omit=dev", "--os=android", "--cpu=arm64", *options,
        ], cwd=payload, check=True)
        stage(SimpleNamespace(
            flock_source=flock, payload=payload, node=work,
            node_headers=work / "node-v24.22.3/src",
            compiler=args.compiler.resolve(strict=True), output=args.output,
        ))


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--compiler", type=Path, required=True)
    parser.add_argument("--cache", type=Path, default=Path("build/dsh-android-cache"))
    parser.add_argument("--output", type=Path, default=Path("build/dsh-android"))
    parser.add_argument("--offline-npm", action="store_true")
    try:
        build(parser.parse_args())
    except (ValueError, OSError, subprocess.CalledProcessError, tarfile.TarError) as error:
        parser.exit(1, f"Cannot build Android DSH bundle: {error}\n")
