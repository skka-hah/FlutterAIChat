"""Verify P3-B binary/bundle size inspection and comparison without external builds."""

import contextlib
import importlib.util
import io
import json
from pathlib import Path
import tempfile
import unittest
import zipfile


ROOT = Path(__file__).resolve().parents[2]
SCRIPT_PATH = ROOT / "scripts/perf_bundle_size.py"


def load_module():
    spec = importlib.util.spec_from_file_location("perf_bundle_size", SCRIPT_PATH)
    if spec is None or spec.loader is None:
        raise FileNotFoundError(SCRIPT_PATH)
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


class PerfBundleSizeTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.sizer = load_module()

    def test_inspects_android_apk_zip_categories_without_leaking_host_paths(self):
        with tempfile.TemporaryDirectory() as folder:
            apk = Path(folder) / "SECRET_DIR_app-standard-release.apk"
            with zipfile.ZipFile(apk, "w", compression=zipfile.ZIP_DEFLATED) as zf:
                zf.writestr("classes.dex", b"d" * 2000)
                zf.writestr("lib/arm64-v8a/libflutter.so", b"n" * 4000)
                zf.writestr("assets/flutter_assets/kernel_blob.bin", b"f" * 3000)
                zf.writestr("res/drawable/icon.png", b"r" * 1000)
                zf.writestr("AndroidManifest.xml", b"m" * 500)

            report = self.sizer.inspect_artifact(
                apk,
                kind="android_apk",
                product="standard",
                build_mode="release",
                build_revision="a" * 40,
                build_source="clean",
            )
            self.assertEqual(report["reportKind"], "artifact_size_report")
            self.assertEqual(report["artifactKind"], "android_apk")
            self.assertEqual(report["totalBytes"], apk.stat().st_size)
            self.assertEqual(report["uncompressedBytes"], 10500)
            cats = report["categories"]
            self.assertEqual(cats["dex"]["uncompressedBytes"], 2000)
            self.assertEqual(cats["nativeLibs"]["uncompressedBytes"], 4000)
            self.assertEqual(cats["flutterAssets"]["uncompressedBytes"], 3000)
            self.assertEqual(cats["resources"]["uncompressedBytes"], 1000)
            self.assertEqual(cats["other"]["uncompressedBytes"], 500)
            encoded = json.dumps(report)
            self.assertNotIn(str(folder), encoded)
            self.assertNotIn("SECRET_DIR", encoded)

    def test_inspects_web_release_directory_categories(self):
        with tempfile.TemporaryDirectory() as folder:
            web_dir = Path(folder) / "web_release"
            (web_dir / "assets").mkdir(parents=True)
            (web_dir / "main.dart.js").write_bytes(b"j" * 5000)
            (web_dir / "canvaskit.wasm").write_bytes(b"w" * 3000)
            (web_dir / "assets" / "font.ttf").write_bytes(b"a" * 1500)
            (web_dir / "index.html").write_bytes(b"h" * 500)

            report = self.sizer.inspect_artifact(
                web_dir,
                kind="web_dir",
                product="standard",
                build_mode="release",
                build_revision="b" * 40,
                build_source="clean",
            )
            self.assertEqual(report["totalBytes"], 10000)
            self.assertEqual(report["categories"]["javascript"]["bytes"], 5000)
            self.assertEqual(report["categories"]["wasm"]["bytes"], 3000)
            self.assertEqual(report["categories"]["assets"]["bytes"], 1500)
            self.assertEqual(report["categories"]["other"]["bytes"], 500)

    def test_inspects_ios_app_separating_flutter_assets_inside_frameworks(self):
        with tempfile.TemporaryDirectory() as folder:
            app = Path(folder) / "Runner.app"
            (app / "Frameworks" / "App.framework" / "flutter_assets").mkdir(parents=True)
            (app / "Frameworks" / "Flutter.framework").mkdir(parents=True)
            (app / "Runner").write_bytes(b"b" * 1000)
            (app / "Frameworks" / "Flutter.framework" / "Flutter").write_bytes(b"f" * 4000)
            (app / "Frameworks" / "App.framework" / "flutter_assets" / "AssetManifest.bin").write_bytes(b"a" * 2000)

            report = self.sizer.inspect_artifact(
                app,
                kind="ios_app",
                product="standard",
                build_mode="release",
                build_revision="c" * 40,
                build_source="clean",
            )
            self.assertEqual(report["totalBytes"], 7000)
            self.assertEqual(report["categories"]["binary"]["bytes"], 1000)
            self.assertEqual(report["categories"]["frameworks"]["bytes"], 4000)
            self.assertEqual(report["categories"]["flutterAssets"]["bytes"], 2000)

    def test_compare_size_reports_detects_growth_and_rejects_mismatched_kinds(self):
        with tempfile.TemporaryDirectory() as folder:
            root = Path(folder)
            base_apk = root / "base.apk"
            cand_apk = root / "cand.apk"
            with zipfile.ZipFile(base_apk, "w", compression=zipfile.ZIP_STORED) as zf:
                zf.writestr("classes.dex", b"d" * 1000)
            with zipfile.ZipFile(cand_apk, "w", compression=zipfile.ZIP_STORED) as zf:
                zf.writestr("classes.dex", b"d" * 2000)

            base_rep = self.sizer.inspect_artifact(
                base_apk,
                kind="android_apk",
                product="standard",
                build_mode="release",
                build_revision="a" * 40,
                build_source="clean",
            )
            cand_rep = self.sizer.inspect_artifact(
                cand_apk,
                kind="android_apk",
                product="standard",
                build_mode="release",
                build_revision="b" * 40,
                build_source="clean",
            )
            diff = self.sizer.compare_size_reports(
                base_rep, cand_rep, max_delta_bytes=500
            )
            self.assertEqual(diff["status"], "regressed")
            self.assertEqual(diff["deltaBytes"], cand_rep["totalBytes"] - base_rep["totalBytes"])

            pass_diff = self.sizer.compare_size_reports(
                base_rep, cand_rep, max_delta_bytes=2000
            )
            self.assertEqual(pass_diff["status"], "passed")

            bad_kind = dict(cand_rep, artifactKind="android_aab")
            incomp = self.sizer.compare_size_reports(base_rep, bad_kind)
            self.assertEqual(incomp["status"], "incomparable")

    def test_cli_inspect_and_error_handling_never_leak_paths(self):
        with tempfile.TemporaryDirectory() as folder:
            missing = Path(folder) / "SECRET_MISSING.apk"
            out, err = io.StringIO(), io.StringIO()
            with contextlib.redirect_stdout(out), contextlib.redirect_stderr(err):
                code = self.sizer.main([
                    "inspect",
                    str(missing),
                    "--kind",
                    "android_apk",
                    "--product",
                    "standard",
                    "--build-mode",
                    "release",
                ])
            self.assertEqual(code, 1)
            self.assertNotIn("SECRET_MISSING", err.getvalue())
            self.assertNotIn(str(folder), err.getvalue())


if __name__ == "__main__":
    unittest.main()
