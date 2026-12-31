#!/usr/bin/env python3
"""Inspect and compare Android APK/AAB, Web, and iOS .app bundle sizes."""

import argparse
from datetime import datetime, timezone
import hashlib
import json
from pathlib import Path
import re
import sys
import zipfile


ALLOWED_KINDS = frozenset(("android_apk", "android_aab", "web_dir", "ios_app"))
ALLOWED_PRODUCTS = frozenset(("standard", "labs"))
ALLOWED_BUILD_MODES = frozenset(("debug", "profile", "release"))
ALLOWED_BUILD_SOURCES = frozenset(("clean", "dirty", "unknown"))
SHA_RE = re.compile(r"^[0-9a-f]{40}$")
MAX_JSON_BYTES = 4 * 1024 * 1024


class BundleSizeError(Exception):
    """Fixed error message safe to print without exposing host paths."""


def _sha256_file(path):
    digest = hashlib.sha256()
    with path.open("rb") as handle:
        while True:
            chunk = handle.read(65536)
            if not chunk:
                break
            digest.update(chunk)
    return digest.hexdigest()


def _classify_zip_member(name):
    if name.endswith(".dex") or "/dex/" in name:
        return "dex"
    if name.startswith("lib/") or "/lib/" in name or name.endswith(".so"):
        return "nativeLibs"
    if "flutter_assets/" in name:
        return "flutterAssets"
    if name.startswith("res/") or "/res/" in name or name.endswith(".arsc"):
        return "resources"
    return "other"


def _classify_web_member(rel_posix):
    lower = rel_posix.lower()
    if lower.endswith(".wasm"):
        return "wasm"
    if lower.endswith(".js") or lower.endswith(".mjs"):
        return "javascript"
    if lower.startswith("assets/") or lower.startswith("icons/"):
        return "assets"
    return "other"


def _classify_ios_member(rel_posix):
    if "Frameworks/" in rel_posix:
        return "frameworks"
    if "flutter_assets/" in rel_posix:
        return "flutterAssets"
    if "/" not in rel_posix and rel_posix == "Runner":
        return "binary"
    return "other"


def inspect_artifact(
    target_path,
    *,
    kind,
    product,
    build_mode,
    build_revision=None,
    build_source="unknown",
):
    """Measure artifact byte sizes and category breakdowns without leaking paths."""
    if kind not in ALLOWED_KINDS:
        raise BundleSizeError("Unsupported artifact kind.")
    if product not in ALLOWED_PRODUCTS:
        raise BundleSizeError("Unsupported product.")
    if build_mode not in ALLOWED_BUILD_MODES:
        raise BundleSizeError("Unsupported build mode.")
    if build_source not in ALLOWED_BUILD_SOURCES:
        raise BundleSizeError("Unsupported build source.")
    if build_revision is not None and (
        not isinstance(build_revision, str) or not SHA_RE.fullmatch(build_revision)
    ):
        raise BundleSizeError("buildRevision must be a 40-character lowercase SHA.")

    target = Path(target_path)
    if not target.exists():
        raise BundleSizeError("Target artifact does not exist.")

    collected_at = (
        datetime.now(timezone.utc)
        .isoformat(timespec="milliseconds")
        .replace("+00:00", "Z")
    )

    if kind in ("android_apk", "android_aab"):
        if not target.is_file():
            raise BundleSizeError("Android artifact must be a file.")
        categories = {
            name: {"compressedBytes": 0, "uncompressedBytes": 0, "fileCount": 0}
            for name in ("dex", "nativeLibs", "flutterAssets", "resources", "other")
        }
        uncompressed_total = 0
        try:
            with zipfile.ZipFile(target, "r") as zf:
                for info in zf.infolist():
                    if info.is_dir():
                        continue
                    cat = _classify_zip_member(info.filename)
                    categories[cat]["compressedBytes"] += info.compress_size
                    categories[cat]["uncompressedBytes"] += info.file_size
                    categories[cat]["fileCount"] += 1
                    uncompressed_total += info.file_size
        except (OSError, zipfile.BadZipFile):
            raise BundleSizeError("Target Android artifact is not a valid archive.") from None

        return {
            "schemaVersion": 1,
            "reportKind": "artifact_size_report",
            "artifactKind": kind,
            "product": product,
            "buildMode": build_mode,
            "buildRevision": build_revision,
            "buildSource": build_source if build_revision is not None else "unknown",
            "collectedAtUtc": collected_at,
            "sha256": _sha256_file(target),
            "totalBytes": target.stat().st_size,
            "uncompressedBytes": uncompressed_total,
            "categories": categories,
        }

    if not target.is_dir():
        raise BundleSizeError("Directory artifact target must be a directory.")

    classifier = _classify_web_member if kind == "web_dir" else _classify_ios_member
    cat_names = (
        ("javascript", "wasm", "assets", "other")
        if kind == "web_dir"
        else ("frameworks", "flutterAssets", "binary", "other")
    )
    categories = {name: {"bytes": 0, "fileCount": 0} for name in cat_names}
    total_bytes = 0
    try:
        for file_path in sorted(target.rglob("*")):
            if not file_path.is_file() or file_path.is_symlink():
                continue
            size = file_path.stat().st_size
            rel = file_path.relative_to(target).as_posix()
            cat = classifier(rel)
            categories[cat]["bytes"] += size
            categories[cat]["fileCount"] += 1
            total_bytes += size
    except OSError:
        raise BundleSizeError("Cannot traverse artifact directory.") from None

    return {
        "schemaVersion": 1,
        "reportKind": "artifact_size_report",
        "artifactKind": kind,
        "product": product,
        "buildMode": build_mode,
        "buildRevision": build_revision,
        "buildSource": build_source if build_revision is not None else "unknown",
        "collectedAtUtc": collected_at,
        "totalBytes": total_bytes,
        "categories": categories,
    }


def compare_size_reports(baseline, candidate, *, max_delta_bytes=None):
    """Compare two artifact size reports with strict environment matching."""
    reasons = []
    for label, rep in (("baseline", baseline), ("candidate", candidate)):
        if not isinstance(rep, dict) or rep.get("reportKind") != "artifact_size_report":
            reasons.append(f"{label}_invalid_report")
            continue
        if rep.get("buildMode") == "debug":
            reasons.append(f"{label}_debug_build")
        if rep.get("buildSource") != "clean":
            reasons.append(f"{label}_non_clean_source")

    if isinstance(baseline, dict) and isinstance(candidate, dict):
        for field in ("artifactKind", "product", "buildMode"):
            if baseline.get(field) != candidate.get(field):
                reasons.append(f"mismatch_{field}")

    if reasons:
        return {
            "schemaVersion": 1,
            "reportKind": "artifact_size_comparison",
            "status": "incomparable",
            "incomparableReasons": reasons,
        }

    base_total = baseline["totalBytes"]
    cand_total = candidate["totalBytes"]
    delta_bytes = cand_total - base_total
    delta_pct = None if base_total == 0 else round((delta_bytes / base_total) * 100.0, 3)

    if max_delta_bytes is None:
        status = "observed"
    elif delta_bytes > max_delta_bytes:
        status = "regressed"
    else:
        status = "passed"

    return {
        "schemaVersion": 1,
        "reportKind": "artifact_size_comparison",
        "status": status,
        "incomparableReasons": [],
        "artifactKind": baseline["artifactKind"],
        "product": baseline["product"],
        "buildMode": baseline["buildMode"],
        "baselineRevision": baseline.get("buildRevision"),
        "candidateRevision": candidate.get("buildRevision"),
        "baselineTotalBytes": base_total,
        "candidateTotalBytes": cand_total,
        "deltaBytes": delta_bytes,
        "deltaPct": delta_pct,
        "maxDeltaBytes": max_delta_bytes,
    }


def _read_json(path):
    try:
        with Path(path).open("rb") as handle:
            raw = handle.read(MAX_JSON_BYTES + 1)
    except OSError:
        raise BundleSizeError("Cannot read size report file.") from None
    if len(raw) > MAX_JSON_BYTES:
        raise BundleSizeError("Size report file exceeds size limits.")
    try:
        return json.loads(raw.decode("utf-8"))
    except (UnicodeDecodeError, ValueError):
        raise BundleSizeError("Size report file contains invalid JSON.") from None


def main(argv=None):
    parser = argparse.ArgumentParser(description=__doc__)
    subparsers = parser.add_subparsers(dest="command", required=True)

    inspect_p = subparsers.add_parser("inspect", help="Measure one built artifact")
    inspect_p.add_argument("target", help="Path to APK, AAB, web dir, or .app dir")
    inspect_p.add_argument("--kind", required=True, choices=sorted(ALLOWED_KINDS))
    inspect_p.add_argument("--product", required=True, choices=sorted(ALLOWED_PRODUCTS))
    inspect_p.add_argument("--build-mode", required=True, choices=sorted(ALLOWED_BUILD_MODES))
    inspect_p.add_argument("--build-revision")
    inspect_p.add_argument("--build-source", default="unknown", choices=sorted(ALLOWED_BUILD_SOURCES))

    cmp_p = subparsers.add_parser("compare", help="Compare two artifact size reports")
    cmp_p.add_argument("baseline")
    cmp_p.add_argument("candidate")
    cmp_p.add_argument("--max-delta-bytes", type=int)

    args = parser.parse_args(argv)
    try:
        if args.command == "inspect":
            out = inspect_artifact(
                args.target,
                kind=args.kind,
                product=args.product,
                build_mode=args.build_mode,
                build_revision=args.build_revision,
                build_source=args.build_source,
            )
            exit_code = 0
        else:
            out = compare_size_reports(
                _read_json(args.baseline),
                _read_json(args.candidate),
                max_delta_bytes=args.max_delta_bytes,
            )
            status = out["status"]
            exit_code = 0 if status in ("passed", "observed") else (1 if status == "regressed" else 2)
    except BundleSizeError as error:
        print(error, file=sys.stderr)
        return 1
    print(json.dumps(out, indent=2))
    return exit_code


if __name__ == "__main__":
    raise SystemExit(main())
