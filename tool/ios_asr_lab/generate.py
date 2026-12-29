#!/usr/bin/env python3
"""Create a local Mandarin ASR fixture using the installed macOS system voices."""

import argparse
import array
import json
import math
from pathlib import Path
import random
import subprocess
import sys
import tempfile
import wave

RATE = 16_000
FRAME = RATE // 50
# Requested zh_CN voice, condition, text. A tuple of clauses marks the pause.
CASES = [
    ("Tingting", "plain", ("请帮我整理今天的会议记录。",)),
    ("Reed", "date", ("提醒我十二月二十七号上午九点开会。",)),
    ("Sandy", "digits", ("请记下订单尾号零七三五。",)),
    ("Tingting", "properNoun", ("从上海虹桥站到杭州西湖怎么走？",)),
    ("Reed", "mixed", ("用 Python 读取这个 JSON 文件。",)),
    ("Sandy", "mixed", ("在 iPhone 上打开蓝牙设置。",)),
    ("Tingting", "pause600ms", ("发车之前，", "请提醒我带上雨伞。")),
    ("Reed", "plain", ("明天去公园跑步会不会下雨？",)),
    ("Sandy", "cleanPair", ("帮我查一下附近的地铁站。",)),
    ("Sandy", "whiteNoise10dB", ("帮我查一下附近的地铁站。",)),
]


def installed_voices():
    """Resolve localized display names, selecting Mandarin (China) only."""
    listing = subprocess.check_output(["say", "-v", "?"], text=True)
    voices = {}
    for line in listing.splitlines():
        if "zh_CN" in line:
            name = line.split("zh_CN", 1)[0].strip()
            voices[name.split()[0]] = name
    if not voices:
        raise SystemExit("Install a zh_CN voice in macOS before running this tool.")
    return voices


def synthesize(voice, line, path):
    """Resample one clause to 16 kHz mono, strip variable leading/trailing quiet."""
    aiff = path.with_suffix(".aiff")
    wav = path.with_suffix(".wav")
    subprocess.run(["say", "-v", voice, "-r", "180", "-o", aiff, line], check=True)
    subprocess.run(["afconvert", aiff, wav, "-f", "WAVE", "-d", "LEI16@16000",
                    "-c", "1"], check=True)
    with wave.open(str(wav)) as source:
        if source.getparams()[:3] != (1, 2, RATE):
            raise ValueError("Expected mono 16-bit PCM at 16 kHz")
        samples = array.array("h", source.readframes(source.getnframes()))
    if sys.byteorder != "little":
        samples.byteswap()
    active = [i for i, sample in enumerate(samples) if abs(sample) >= 64]
    if not active:
        raise ValueError(f"No audio from {voice}")
    return list(samples[active[0]:active[-1] + 1])


def make_clip(clauses):
    """Add 120 ms pre-roll, 200 ms post-roll and a 600 ms inter-clause gap."""
    clip = [0] * (6 * FRAME)
    for i, audio in enumerate(clauses):
        if i:
            clip += [0] * (30 * FRAME)
        clip += audio
    clip += [0] * (10 * FRAME + (-len(clip)) % FRAME)
    gain = 20_000 / max(map(abs, clip))
    return [round(sample * gain) for sample in clip]


def add_noise(clip):
    """Mix deterministic Gaussian noise for a 10 dB whole-clip SNR."""
    rng = random.Random(20261227)
    noise = [rng.gauss(0, 1) for _ in clip]
    gain = math.sqrt(sum(x*x for x in clip) / (10 * sum(x*x for x in noise)))
    return [min(32767, max(-32768, round(x + n*gain))) for x, n in zip(clip, noise)]


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("output", type=Path, help="Directory for manifest.json and ID.pcm files")
    output = parser.parse_args().output
    output.mkdir(parents=True, exist_ok=True)
    voices = installed_voices()
    fallback = list(voices.values())
    manifest = []
    cache = {}
    with tempfile.TemporaryDirectory(dir=output) as directory:
        for number, (requested, condition, clauses) in enumerate(CASES, 1):
            name = f"zh{number:02d}"
            voice = voices.get(requested, fallback[(number - 1) % len(fallback)])
            parts = []
            for clause in clauses:
                key = (voice, clause)
                if key not in cache:
                    cache[key] = synthesize(voice, clause, Path(directory) / str(len(cache)))
                parts.append(cache[key])
            clip = make_clip(parts)
            if condition == "whiteNoise10dB":
                clip = add_noise(clip)
            duration_ms = len(clip) * 1000 // RATE
            if not 2000 <= duration_ms <= 5000:
                raise ValueError(f"{name} duration {duration_ms} ms outside 2–5 s")
            pcm = array.array("h", clip)
            if sys.byteorder != "little":
                pcm.byteswap()
            (output / f"{name}.pcm").write_bytes(pcm.tobytes())
            manifest.append({"id": name, "reference": "".join(clauses),
                             "durationMs": duration_ms,
                             "condition": f"{voice.split()[0]}/{condition}"})
            print(name, duration_ms, manifest[-1]["condition"], flush=True)
    (output / "manifest.json").write_text(
        json.dumps(manifest, ensure_ascii=False, indent=2) + "\n", encoding="utf-8")


if __name__ == "__main__":
    main()
