"""Provision a private mobile installation. Consent is granted only in the app."""

import argparse
import json
import os
from pathlib import Path
import re
import shlex
import subprocess
import tempfile

from android_product import identify


def read_credential():
    """Accept only a write-only token for the diagnostics dataset."""
    path = Path.home() / ".config" / "flutteraichat" / "axiom" / "ingest.json"
    if path.is_symlink() or path.stat().st_mode & 0o077:
        raise ValueError("The diagnostics credential must be a private file.")
    data = json.loads(path.read_text(encoding="utf-8"))
    allowed = {"flutter-ai-chat": {"ingest": ["create"]}}
    if (data.get("datasetCapabilities") != allowed or data.get("orgCapabilities")
            or data.get("viewCapabilities")
            or not re.fullmatch(r"xaat-[a-zA-Z0-9_-]{20,100}", data.get("token", ""))):
        raise ValueError("Expected only the dataset ingest capability.")
    return data["token"].encode("ascii")


def android(credential, serial):
    """Send token bytes through stdin to run-as on a debuggable installation."""
    _, package = identify(os.environ.get("ANDROID_PRODUCT"))
    adb = ["adb"] + (["-s", serial] if serial else [])
    command = (
        "umask 077 && mkdir -p no_backup && "
        "cat > no_backup/diagnostics.tmp && "
        f"test $(wc -c < no_backup/diagnostics.tmp) -eq {len(credential)} && "
        "mv no_backup/diagnostics.tmp no_backup/diagnostics.token"
    )
    subprocess.run(adb + ["shell", "-T", shlex.join(["run-as", package, "sh", "-c", command])],
                   input=credential, check=True)


def ios(credential, serial):
    """Use the private caches directory, which is excluded from iOS backups."""
    with tempfile.TemporaryDirectory() as directory:
        source = Path(directory) / "diagnostics.token"
        source.write_bytes(credential)
        subprocess.run([
            "xcrun", "devicectl", "device", "copy", "to", "--device", serial,
            "--domain-type", "appDataContainer",
            "--domain-identifier", "com.skka.aichat.personaldebug",
            "--source", str(source), "--destination", "Library/Caches/diagnostics.token",
        ], check=True)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("platform", choices=["android", "ios"])
    parser.add_argument("--serial", help="Required for iOS or multiple Android devices")
    args = parser.parse_args()
    if args.platform == "ios" and not args.serial:
        parser.error("Provide --serial for the signed personal iOS installation.")
    try:
        credential = read_credential()
        if args.platform == "android":
            android(credential, args.serial)
        else:
            ios(credential, args.serial)
    except (OSError, ValueError, TypeError, subprocess.CalledProcessError):
        parser.error("Provisioning failed. Check the private ingest file and installed product.")
    print("Credential installed. Restart the app and check Settings → 诊断日志.")


if __name__ == "__main__":
    main()
