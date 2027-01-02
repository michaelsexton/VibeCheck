"""Checks that the ONNX models give the same results on this computer as the original models did where they were converted.

    python scripts/check-onnx.py build/onnx

Needs only numpy and onnxruntime. build/onnx comes from `scripts/get-models.sh --onnx`.
"""
import os, platform, sys, time
from pathlib import Path

import numpy as np
import onnxruntime

SOUNDS = ["noise", "chords and a beat", "silence"]
# The app listens to this many excerpts of each song.
EXCERPTS = {"CLAP": 8, "MAEST": 3}


def check(folder, name):
    """Returns the lines of a table, and whether everything agreed."""
    session = onnxruntime.InferenceSession(str(folder / f"{name}.onnx"), providers=["CPUExecutionProvider"])
    reference = np.load(folder / f"{name}.npz")
    lines, good, times = [], True, []
    for sound, audio, expected in zip(SOUNDS, reference["audio"], reference["expected"], strict=True):
        for _ in range(3):
            start = time.perf_counter()
            result = session.run(None, {"audio": audio[None]})[0][0]
            times.append(time.perf_counter() - start)
        # A comparison with a result that isn't a number is never true, so that fails too.
        if name == "CLAP":
            value = float(result @ expected / np.linalg.norm(result) / np.linalg.norm(expected))
            agrees, text = value >= 0.9999, f"similarity {value:.6f}, needs 0.9999"
        else:
            value = float(np.abs(result - expected).max())
            agrees, text = value <= 0.001, f"largest difference {value:.6f}, allows 0.001"
        good = good and agrees
        lines.append(f"| {name} | {sound} | {text} | {'same' if agrees else '**DIFFERENT**'} |")
    seconds = float(np.median(times))
    lines.append(f"| {name} | speed | {seconds:.2f} s an excerpt, {seconds * EXCERPTS[name]:.1f} s a song | |")
    return lines, good


def main(folder):
    lines = [f"### Models on {platform.system()} {platform.release()}, {platform.machine()}, {os.cpu_count()} cores", "",
             "| Model | Sound | Compared with the original | Result |", "|---|---|---|---|"]
    good = True
    for name in EXCERPTS:
        more, agreed = check(folder, name)
        lines += more
        good = good and agreed
    text = "\n".join(lines) + "\n"
    print(text)
    # On GitHub this is the page that the run shows first.
    if summary := os.environ.get("GITHUB_STEP_SUMMARY"):
        with open(summary, "a", encoding="utf-8") as file:
            file.write(text)
    return 0 if good else 1


sys.exit(main(Path(sys.argv[1])))
