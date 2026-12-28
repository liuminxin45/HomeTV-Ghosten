"""PC-only Flutter rendering and visual regression. No Android device selection."""

from __future__ import annotations

import json
import os
from pathlib import Path
import re
import shutil
import subprocess

ROOT = Path(__file__).resolve().parents[1]
SCENES = frozenset(
    "home sidebar library library-films cloud focus menu details continue "
    "panel-2 panel-3 panel-4 panel-5 video-featured video-grid video-accounts short-drama short-chapters youtube-accounts youtube-platform settings search waiting failure pause "
    "large-text episodes jump subtitles queue voice voice-thinking voice-answering voice-denied interrupted voice-choice typography disconnect "
    "explore-focus explore-before explore-saved explore-synopsis explore-credits "
    "explore-mine explore-categories explore-ensemble explore-reading".split()
)
SUITE = [
    "test/living_lab_test.dart",
    "test/video_39_test.dart",
    "test/youtube_39_test.dart",
    "test/living_ui_test.dart",
    "test/living_player_ui_test.dart",
    "test/cinema_player_test.dart",
    "test/preview_playback_browser.dart",
    "test/explore_34_test.dart",
]


def compare(current, baseline, scenes=SCENES):
    from PIL import Image, ImageChops

    def read(folder, scene):
        with Image.open(folder / (scene + ".png"), formats=["PNG"]) as image:
            if image.size != (1920, 1080):
                raise ValueError("unexpected-render-size")
            return image.convert("RGB")

    metrics = {}
    for scene in sorted(scenes):
        image = read(current, scene)
        if not any(hi - lo > 48 for lo, hi in image.getextrema()):
            raise ValueError("blank-frame")
        if not baseline:
            metrics[scene] = {"status": "uncompared"}
            continue
        diff = ImageChops.difference(image, read(baseline, scene))
        red, green, blue = diff.split()
        maximum = ImageChops.lighter(ImageChops.lighter(red, green), blue)
        # Keep all pixel counts, including antialias noise. Never accept
        # a new reference automatically after a changed scene.
        histogram = maximum.histogram()
        dirty = sum(histogram[9:])
        changed = dirty > 1920 * 1080 * 0.001
        if changed:
            diff.save(current / (scene + ".diff.png"))
        metrics[scene] = dict(
            status="changed" if changed else "match", different=sum(histogram[1:]), above_8=dirty
        )
    return metrics


def run(folder, baseline=None, full=False):
    flutter = shutil.which("flutter")
    if not flutter:
        raise RuntimeError("Flutter SDK unavailable")
    # Only our fixture boundary renders images. Never ask attached devices
    # to run integration tests, access accounts, or provide a screenshot.
    command = [
        flutter,
        "test",
        "--no-pub",
        "--flavor",
        "living",
        "-r",
        "expanded",
        "--dart-define=LIVE_CATALOG=true",
        "--dart-define=EXPORT_TV=true",
        "--dart-define=TV_PREVIEW_DIR=" + folder.resolve().as_posix(),
    ]
    env = dict(os.environ, FLUTTER_SUPPRESS_ANALYTICS="true")
    report = {}
    # The discovery preview already defines a fixed reference day. Flutter's
    # runtime FLUTTER_TEST variable alone does not populate Dart const values.
    # Scope the define to that fixture, preserving every other suite's behavior.
    explore = "test/explore_34_test.dart"
    runs = [
        ("fixtures", command + [file for file in SUITE if file != explore]),
        ("fixtures", command + ["--dart-define=FLUTTER_TEST=true", explore]),
    ]
    if full:
        runs.append(("full", command[:8]))
    for title, cmd in runs:
        process = subprocess.run(
            cmd, cwd=ROOT, timeout=1200, stdout=subprocess.PIPE, stderr=subprocess.STDOUT, env=env
        )
        match = re.search(rb"\+(\d+): All tests passed!", process.stdout)
        if process.returncode or not match:
            raise RuntimeError("flutter-" + title + "-failed")
        report[title] = report.get(title, 0) + int(match[1])
    report["scenes"] = compare(folder, baseline)
    report["changed"] = sum(item["status"] == "changed" for item in report["scenes"].values())
    (folder / "preview.json").write_text(json.dumps(report, indent=2), encoding="utf8")
    return report
