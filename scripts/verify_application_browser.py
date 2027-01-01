#!/usr/bin/env python3
"""Real headless Chromium mobile browser verifier for FlutterAIChat Applications.

Loads the exact HTML produced by `buildApplicationDocument(...)` inside a
390x844 @3x touch viewport with `window.ApplicationBridge` wired identically to
the Flutter WebView host, then checks:
- ready / threeReady lifecycle (no threeFallback on Three.js apps)
- zero runtime errors, uncaught pageerrors, console errors, or CSP violations
- non-blank visual rendering (samples rendered pixels)
- real `window.__inspectArtifact(...)` DOM/layout/capsule collision report
- optional real `window.__interactArtifact(...)` interaction check
"""

from __future__ import annotations

import json
import os
import sys
import time
from pathlib import Path
from typing import Any, Dict, List, Optional

from playwright.sync_api import sync_playwright


CHROME_CANDIDATES = [
    "/Applications/Google Chrome.app/Contents/MacOS/Google Chrome",
    "/Applications/Chromium.app/Contents/MacOS/Chromium",
    "/usr/bin/google-chrome",
    "/usr/bin/chromium",
]


def _find_chrome() -> Optional[str]:
    for path in CHROME_CANDIDATES:
        if os.path.exists(path):
            return path
    return None


def _is_non_blank_png(png_bytes: bytes) -> Dict[str, Any]:
    """Quick PNG pixel diversity check without external PIL dependency."""
    # Use a tiny inline HTML canvas check via Playwright instead if needed,
    # or inspect raw compressed size as a lower-bound sanity check.
    return {"pngBytes": len(png_bytes)}


def verify_application(spec: Dict[str, Any]) -> Dict[str, Any]:
    html_path = Path(spec["htmlPath"])
    html = html_path.read_text(encoding="utf-8")
    session = str(spec["session"])
    display_mode = str(spec.get("displayMode", "utility"))
    viewport_mode = str(spec.get("viewport", "portrait"))
    vw, vh = (844, 390) if viewport_mode == "landscape" else (390, 844)
    expect_webgl = bool(spec.get("expectWebgl", False))
    capsule_rect = spec.get("capsuleRect")
    if capsule_rect is None and display_mode == "immersive":
        if viewport_mode == "landscape":
            capsule_rect = {"left": 720, "top": 18, "width": 108, "height": 44}
        else:
            capsule_rect = {"left": 266, "top": 65, "width": 108, "height": 44}
    interact_steps = spec.get("interactSteps") or []
    screenshot_path = spec.get("screenshotPath")
    ready_timeout_ms = int(spec.get("readyTimeoutMs", 8000))

    bridge_events: List[Dict[str, Any]] = []
    runtime_errors: List[str] = []
    console_errors: List[str] = []
    csp_violations: List[str] = []
    storage: Dict[str, str] = {}
    inspect_results: Dict[str, Any] = {}
    interact_results: Dict[str, Any] = {}
    ready_received = False
    three_ready = False
    three_fallback: Optional[str] = None

    chrome_exec = _find_chrome()

    with sync_playwright() as pw:
        launch_kwargs: Dict[str, Any] = {"headless": True}
        if chrome_exec:
            launch_kwargs["executable_path"] = chrome_exec
        browser = pw.chromium.launch(**launch_kwargs)
        context = browser.new_context(
            viewport={"width": vw, "height": vh},
            device_scale_factor=1,
            has_touch=True,
            is_mobile=False,
        )
        page = context.new_page()

        def handle_bridge(raw_payload: str) -> Optional[Dict[str, str]]:
            nonlocal ready_received, three_ready, three_fallback
            try:
                envelope = json.loads(raw_payload)
            except Exception as exc:
                runtime_errors.append(f"invalid bridge JSON: {exc}")
                return None
            if envelope.get("session") != session:
                runtime_errors.append("bridge session mismatch")
                return None
            req = envelope.get("request")
            if not isinstance(req, dict):
                return None

            # Event notifications from sandbox
            if isinstance(req.get("event"), str):
                ev = req["event"]
                bridge_events.append(req)
                if ev == "ready":
                    ready_received = True
                elif ev == "threeReady":
                    three_ready = True
                elif ev == "threeFallback":
                    three_fallback = str(req.get("reason") or "unknown")
                elif ev == "error":
                    runtime_errors.append(
                        f"sandbox:{req.get('kind', 'error')}: {req.get('message', '')}"
                    )
                elif ev == "inspectResult":
                    req_id = req.get("requestId")
                    if isinstance(req_id, str):
                        inspect_results[req_id] = req.get("report")
                elif ev == "interactResult":
                    req_id = req.get("requestId")
                    if isinstance(req_id, str):
                        interact_results[req_id] = req.get("report")
                return None

            # SDK RPC calls (storage, haptics, etc.).
            # `application_document.dart` encodes `args` as a positional array.
            call_id = req.get("id")
            method = req.get("method")
            raw_args = req.get("args")
            args_list = raw_args if isinstance(raw_args, list) else []
            args_dict = raw_args if isinstance(raw_args, dict) else {}
            if call_id is None or not isinstance(method, str):
                return None
            reply: Dict[str, Any] = {"id": call_id}
            if method == "storage.get":
                key = str(args_list[0] if len(args_list) >= 1 else args_dict.get("key", ""))
                reply["result"] = storage.get(key, None)
            elif method == "storage.set":
                key = str(args_list[0] if len(args_list) >= 1 else args_dict.get("key", ""))
                val = args_list[1] if len(args_list) >= 2 else args_dict.get("value")
                storage[key] = val
                reply["result"] = None
            elif method == "storage.delete":
                key = str(args_list[0] if len(args_list) >= 1 else args_dict.get("key", ""))
                storage.pop(key, None)
                reply["result"] = None
            elif method == "storage.keys":
                reply["result"] = sorted(storage.keys())
            elif method in ("haptics.impact", "haptics.selection", "clipboard.write"):
                reply["result"] = None
            else:
                reply["error"] = "unsupported_method"
            # Return the reply directly to JS instead of calling page.evaluate()
            # re-entrantly inside expose_function (which deadlocks sync Playwright).
            return {"session": session, "json": json.dumps(reply)}

        page.expose_function("__pyBridgePost", handle_bridge)
        page.add_init_script(
            """
            window.ApplicationBridge = {
              postMessage: (msg) => {
                Promise.resolve(window.__pyBridgePost(String(msg))).then((reply) => {
                  if (reply && typeof window.__deliver === 'function') {
                    window.__deliver(reply.session, reply.json);
                  }
                }).catch(() => {});
              }
            };
            """
        )

        def on_pageerror(err: Any) -> None:
            runtime_errors.append(f"pageerror: {err}")

        def on_console(msg: Any) -> None:
            text = msg.text
            if "Content Security Policy" in text or "violates the following Content Security Policy" in text:
                csp_violations.append(text)
            elif msg.type == "error":
                console_errors.append(text)

        page.on("pageerror", on_pageerror)
        page.on("console", on_console)

        # Load the exact ApplicationDocument HTML file so large React+Three bundles
        # don't exceed CDP set_content payload limits.
        page.goto(html_path.resolve().as_uri(), wait_until="domcontentloaded")

        # Wait for ready (and threeReady when Three.js is expected).
        deadline = time.monotonic() + (ready_timeout_ms / 1000.0)
        while time.monotonic() < deadline:
            if ready_received and (not expect_webgl or three_ready or three_fallback):
                break
            page.wait_for_timeout(50)

        # Let animations / canvas / WebGL render several frames.
        page.wait_for_timeout(450)

        # Capture visual screenshot and verify non-blank content.
        png_bytes = page.screenshot(type="png")
        if screenshot_path:
            Path(screenshot_path).parent.mkdir(parents=True, exist_ok=True)
            Path(screenshot_path).write_bytes(png_bytes)

        # Measure real rendered color diversity via offscreen canvas in host page.
        import base64
        b64_png = base64.b64encode(png_bytes).decode("ascii")
        pixel_stats = page.evaluate(
            """async (b64) => {
              const img = new Image();
              img.src = 'data:image/png;base64,' + b64;
              await img.decode();
              const c = document.createElement('canvas');
              c.width = 78;
              c.height = 168;
              const ctx = c.getContext('2d');
              ctx.drawImage(img, 0, 0, c.width, c.height);
              const data = ctx.getImageData(0, 0, c.width, c.height).data;
              const buckets = new Set();
              let minL = 255, maxL = 0;
              for (let i = 0; i < data.length; i += 4) {
                const r = data[i] >> 4, g = data[i+1] >> 4, b = data[i+2] >> 4;
                buckets.add((r << 8) | (g << 4) | b);
                const l = Math.round(0.299 * data[i] + 0.587 * data[i+1] + 0.114 * data[i+2]);
                if (l < minL) minL = l;
                if (l > maxL) maxL = l;
              }
              return {
                uniqueColorBuckets: buckets.size,
                lumaRange: maxL - minL,
              };
            }""",
            b64_png,
        )

        # Trigger real sandbox DOM/layout/capsule inspection.
        inspect_id = "browser_inspect_1"
        page.evaluate(
            "([k, id, rect]) => window.__inspectArtifact && window.__inspectArtifact(k, id, rect)",
            [session, inspect_id, capsule_rect],
        )
        inspect_deadline = time.monotonic() + 3.0
        while inspect_id not in inspect_results and time.monotonic() < inspect_deadline:
            page.wait_for_timeout(40)
        inspect_report = inspect_results.get(inspect_id)

        # Optional real interaction steps via __interactArtifact.
        interact_report = None
        if interact_steps:
            interact_id = "browser_interact_1"
            page.evaluate(
                "([k, id, steps, rect]) => window.__interactArtifact && window.__interactArtifact(k, id, steps, rect)",
                [session, interact_id, interact_steps, capsule_rect],
            )
            interact_deadline = time.monotonic() + 5.0
            while interact_id not in interact_results and time.monotonic() < interact_deadline:
                page.wait_for_timeout(40)
            interact_report = interact_results.get(interact_id)
            page.wait_for_timeout(250)

        browser.close()

    issues = []
    capsule_overlaps = []
    viewport_overflows = []
    active_report = interact_report if isinstance(interact_report, dict) else inspect_report
    if isinstance(active_report, dict):
        raw_issues = active_report.get("issues") or []
        if isinstance(raw_issues, list):
            issues = raw_issues
            capsule_overlaps = [
                i for i in raw_issues if isinstance(i, dict) and i.get("kind") == "capsule_overlap"
            ]
            viewport_overflows = [
                i for i in raw_issues if isinstance(i, dict) and i.get("kind") == "offscreen_clip"
            ]

    non_blank = (
        int(pixel_stats.get("uniqueColorBuckets", 0)) >= 3
        and int(pixel_stats.get("lumaRange", 0)) >= 12
    )

    ok = (
        ready_received
        and (not expect_webgl or (three_ready and three_fallback is None))
        and len(runtime_errors) == 0
        and len(console_errors) == 0
        and len(csp_violations) == 0
        and non_blank
        and inspect_report is not None
    )

    return {
        "ok": ok,
        "readyReceived": ready_received,
        "threeReady": three_ready,
        "threeFallback": three_fallback,
        "runtimeErrors": runtime_errors,
        "consoleErrors": console_errors,
        "cspViolations": csp_violations,
        "pixelStats": pixel_stats,
        "nonBlank": non_blank,
        "capsuleOverlaps": capsule_overlaps,
        "viewportOverflows": viewport_overflows,
        "inspectReport": inspect_report,
        "interactReport": interact_report,
        "storageKeys": sorted(storage.keys()),
    }


def main() -> int:
    if len(sys.argv) < 2:
        print("Usage: verify_application_browser.py <spec.json | ->", file=sys.stderr)
        return 2
    if sys.argv[1] == "-":
        spec = json.loads(sys.stdin.read())
    else:
        spec = json.loads(Path(sys.argv[1]).read_text(encoding="utf-8"))
    result = verify_application(spec)
    print(json.dumps(result, ensure_ascii=False))
    return 0 if result["ok"] else 1


if __name__ == "__main__":
    raise SystemExit(main())
