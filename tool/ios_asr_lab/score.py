#!/usr/bin/env python3
"""Score engine trials recorded as JSON Lines. See README.md for definitions."""

import argparse
from collections import defaultdict
import json
import math
from pathlib import Path
import re
import unicodedata

DIGITS = str.maketrans("零〇一二两三四五六七八九", "001223456789")
UNITS = {"十": 10, "百": 100, "千": 1000}
NUMBER = re.compile("[零〇一二两三四五六七八九十百千]+")
LATENCIES = ("setupMs", "firstMs", "finishMs")


def arabic(match):
    """Convert spoken digit strings and ordinary Chinese cardinals below 10,000."""
    value = match.group().translate(DIGITS)
    if value.isdecimal():
        return value  # Preserve leading zeros in codes.
    total = 0
    digits = ""
    for char in value:
        if char in UNITS:
            total += int(digits or "1") * UNITS[char]
            digits = ""
        else:
            digits += char
    return str(total + int(digits or "0"))


def normalize(text):
    """Apply identical width, case, punctuation, whitespace and number rules."""
    text = unicodedata.normalize("NFKC", text).casefold()
    # Spoken whole hours may be written either as 9点 or 9:00.
    text = re.sub(r"(?<!\d)([01]?\d|2[0-3]):00(?!\d)", lambda m: f"{int(m[1])}点", text)
    text = "".join(c for c in text if not c.isspace()
                   and unicodedata.category(c)[0] not in {"P", "C"})
    return NUMBER.sub(arabic, text)


def distance(a, b):
    """Levenshtein edit count in Unicode code points with unit costs."""
    previous = list(range(len(b) + 1))
    for i, left in enumerate(a, 1):
        row = [i]
        for j, right in enumerate(b, 1):
            row.append(min(previous[j] + 1, row[-1] + 1, previous[j-1] + (left != right)))
        previous = row
    return previous[-1]


def ratio(count, total):
    return round(count / total, 6) if total else None


def latency(rows, key):
    """Nearest-rank percentiles over measured, nonempty successful trials."""
    values = sorted(row[key] for row in rows if row.get(key) is not None and row[key] >= 0)
    return {
        "n": len(values),
        "p50": values[math.ceil(0.50 * len(values)) - 1] if values else None,
        "p95": values[math.ceil(0.95 * len(values)) - 1] if values else None,
    }


def summarize(refs, trials):
    """Report coverage, accuracy, once-per-item repeatability and latency."""
    successful = []
    errors = empty = exact = edits = characters = usable_edits = usable_chars = 0
    by_id = defaultdict(list)
    seen = set()
    rounds = set()
    for row in trials:
        sample, run = row["id"], row["round"]
        if (sample, run) in seen:
            raise ValueError(f"Duplicate trial for {row['engine']}, {sample}, round {run}")
        seen.add((sample, run))
        rounds.add(run)
        reference = refs[sample]
        text = normalize(row["text"] or "")
        if row.get("error"):
            errors += 1
            text = ""  # A failed attempt cannot deliver even a partial hypothesis.
        elif not text:
            empty += 1
        else:
            successful.append(row)
            by_id[sample].append(text)
        n = distance(reference, text)
        if text:
            exact += n == 0
            usable_edits += n
            usable_chars += len(reference)
        edits += n
        characters += len(reference)

    count = len(trials)
    pairs = [items for items in by_id.values() if len(items) >= 2]
    mismatch = sum(items[0] != items[1] for items in pairs)
    first = trials[0]
    return {
        "attempts": count,
        "rounds": len(rounds),
        "missingTrials": len(refs) * len(rounds) - count,
        "errors": errors,
        "errorRate": ratio(errors, count),
        "empty": empty,
        "emptyRate": ratio(empty, count),
        "completedRate": ratio(count - errors, count),
        "success": len(successful),
        "successRate": ratio(len(successful), count),
        "failureRate": ratio(errors + empty, count),
        "exact": exact,
        "exactRate": ratio(exact, count),
        "edits": edits,
        "referenceChars": characters,
        "cer": ratio(edits, characters),
        "cerSuccessful": ratio(usable_edits, usable_chars),
        "repeatPairs": len(pairs),
        "mismatchedPairs": mismatch,
        "mismatchRate": ratio(mismatch, len(pairs)),
        "firstAttempt": {key: first.get(key) for key in ("id", "round", *LATENCIES, "error")},
        "latency": {key: latency(successful, key) for key in LATENCIES},
    }


def score(manifest, lines):
    """Reject malformed, duplicated and out-of-manifest trial data."""
    refs = {item["id"]: normalize(item["reference"]) for item in manifest}
    if not refs or len(refs) != len(manifest) or not all(refs.values()):
        raise ValueError("Expected unique sample IDs and nonempty normalized references")
    grouped = defaultdict(list)
    for index, line in enumerate(lines, 1):
        if not line.strip():
            continue
        row = json.loads(line)
        if row["id"] not in refs:
            raise ValueError(f"Unknown sample on line {index}")
        if not isinstance(row["engine"], str) or not row["engine"].strip():
            raise ValueError(f"Missing engine on line {index}")
        if row["text"] is not None and not isinstance(row["text"], str):
            raise ValueError(f"Expected transcript string on line {index}")
        for key in LATENCIES:
            value = row.get(key)
            if value is not None and (type(value) not in (int, float) or not math.isfinite(value)):
                raise ValueError(f"Invalid {key} on line {index}")
        grouped[row["engine"]].append(row)
    if not grouped:
        raise ValueError("No trials")
    return {engine: summarize(refs, rows) for engine, rows in grouped.items()}


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("manifest", type=Path)
    parser.add_argument("results", type=Path, help="One trial per line, in run order")
    args = parser.parse_args()
    try:
        manifest = json.loads(args.manifest.read_text(encoding="utf-8"))
        with args.results.open(encoding="utf-8") as stream:
            report = score(manifest, stream)
    except (ValueError, KeyError, TypeError, OSError) as error:
        parser.error(str(error))
    print(json.dumps(report, ensure_ascii=False, indent=2))


if __name__ == "__main__":
    main()
