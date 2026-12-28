"""Fail-closed TV access. No connect/wake, input manager, volume writes or UI launches."""

from __future__ import annotations

import contextlib
import contextvars
import dataclasses
import hashlib
import re
import secrets
import subprocess
import time

if __package__:
    from . import trial_log as trial
else:
    import trial_log as trial

APP = "local.ghosten.living"
LAB = "local.ghosten.lab"
IDLE = 120_000
MIN_FREE_KB = 448 * 1024
_current = contextvars.ContextVar("tv_lease", default=None)


class Blocked(RuntimeError):
    """A fixed reason, safe to include in the local job status."""


def adb(device, *args, timeout=12, binary=False):
    try:
        data = subprocess.check_output(
            ["adb", "-s", device, *args],
            timeout=timeout,
            stderr=subprocess.DEVNULL,
            creationflags=getattr(subprocess, "CREATE_NO_WINDOW", 0),
        )
        return data if binary else data.decode("utf8", errors="replace").replace("\r", "").strip()
    except (OSError, subprocess.SubprocessError):
        raise Blocked("transport") from None


# Only request coarse activity information. Never retain other app identities,
# programmes, free-form audio history, microphone data or a main-screen image.
READ = r"""
set -e
getprop ro.serialno
getprop ro.build.version.sdk
pm has-feature android.software.activities_on_secondary_displays || true
cmd overlay lookup android android:bool/config_perDisplayFocusEnabled || echo unknown
head -1 /proc/stat
grep MemAvailable /proc/meminfo
dumpsys power | grep -E 'mWakefulness=|lastUserActivityTime='
dumpsys window | grep mCurrentFocus | sed -E 's#u[0-9]+ (local\.ghosten\.living/com\.ghosten\.player\.LivingActivity).*#\1#; /local\.ghosten\.living\/com\.ghosten\.player\.LivingActivity/!s#=.*#=other#'
dumpsys audio | sed -n -E '
  /Audio Focus stack entries/,/^$/ { /Audio Focus stack entries/p; /source:|pack:|client:/s/.*/FOCUS_HELD/p; }
  /PlaybackActivityMonitor dump/,/Events log:.*player/ { /PlaybackActivityMonitor dump|^  players:/p; /state[:=][ ]*started/s/.*/PLAYING/p; }
  /RecordActivityMonitor dump/,/Events log: recording/ { /RecordActivityMonitor dump|^riid .*active\?/p; /source client=HOTWORD,.*uid:1000 /s/.*/OEM_HOTWORD/p; }
'
dumpsys media_session | grep -E 'Sessions Stack|state=PlaybackState' | cut -d, -f1
cmd media_session volume --stream 3 --get
head -1 /proc/stat
"""


@dataclasses.dataclass(frozen=True)
class State:
    identity: str = dataclasses.field(repr=False)
    sdk: int
    secondary: bool
    separate_focus: bool
    awake: str
    living: bool
    quiet: bool
    zero: bool
    idle_ms: int
    activity: int
    free_kb: int
    cpu: int

    def require(self, *, foreground=False, previous=None):
        if self.sdk < 34:
            raise Blocked("unsupported-firmware")
        if not self.zero:
            raise Blocked("volume-not-zero")
        if not self.quiet:
            raise Blocked("media-active")
        if self.idle_ms < IDLE:
            raise Blocked("recent-input")
        if self.awake == "Awake":
            if not self.living:
                raise Blocked("other-app")
        elif foreground or self.awake not in ("Asleep", "Dozing"):
            raise Blocked("screen-state")
        if previous and any(
            getattr(self, name) != getattr(previous, name)
            for name in ("identity", "activity", "living", "awake")
        ):
            raise Blocked("takeover")
        if self.free_kb < MIN_FREE_KB or self.cpu > 85:
            raise Blocked("device-load")

    def public(self):
        view = {k: v for k, v in dataclasses.asdict(self).items() if k not in ("identity", "activity")}
        try:
            self.require()
            view["gate"] = "idle"
        except Blocked as e:
            view["gate"] = str(e)
        return view


def parse(raw):
    def single(pattern):
        matches = re.findall(pattern, raw, flags=re.M)
        if len(matches) != 1:
            raise Blocked("incomplete-state")
        return matches[0]

    try:
        serial, api, secondary, focus = raw.splitlines()[:4]
        if not re.fullmatch(r"[A-Za-z0-9._-]{6,96}", serial) or serial.lower() == "unknown":
            raise Blocked("unknown-device")
        if secondary not in ("true", "false") or focus not in ("true", "false", "unknown"):
            raise Blocked("incomplete-capabilities")
        markers = (
            "Audio Focus stack entries",
            "PlaybackActivityMonitor dump",
            "players:",
            "RecordActivityMonitor dump",
            "Sessions Stack",
        )
        if not all(marker in raw for marker in markers):
            raise Blocked("incomplete-audio")
        start, end = [list(map(int, row.split()[:8])) for row in re.findall(r"^cpu +(.+)$", raw, re.M)]
        total = sum(end) - sum(start)
        idle = end[3] - start[3]
        if total <= 0 or not 0 <= idle <= total:
            raise Blocked("missing-load")
        activity, age = single(r"^\s*lastUserActivityTime=(\d+) \((\d+) ms ago\)")
        quiet = (
            "PLAYING" not in raw
            and "FOCUS_HELD" not in raw
            and raw.count("active? true") == raw.count("OEM_HOTWORD")
            and all(
                re.match(r"(?:NONE|STOPPED|ERROR)\(", s)
                for s in re.findall(r"state=PlaybackState \{state=([^\n]*)", raw)
            )
        )
        return State(
            hashlib.sha256(serial.encode()).hexdigest(),
            int(api),
            secondary == "true",
            focus == "true",
            single(r"mWakefulness=(\w+)"),
            single(r"mCurrentFocus=([^\n]+)").endswith(APP + "/com.ghosten.player.LivingActivity"),
            quiet,
            single(r"\bvolume is (\d+) in range") == "0",
            int(age),
            int(activity),
            int(single(r"MemAvailable:\s+(\d+) kB")),
            round(100 * (total - idle) / total),
        )
    except (IndexError, ValueError):
        raise Blocked("incomplete-state") from None


def inspect(device):
    return parse(adb(device, "shell", READ))


def checked(device, previous=None, *, foreground=False):
    state = inspect(device)
    state.require(foreground=foreground, previous=previous)
    return state


def lease(device):
    current = _current.get()
    if current is None or current.device != device:
        raise Blocked("no-hardware-lease")
    return current


class Hardware:
    """Short-lived DUMP receiver in an already focused Activity. No fallback."""

    def __init__(self, device):
        self.device = device
        self.token = secrets.token_hex(16)

    def command(self, op, value="0"):
        if op not in {"begin", "end", "ping", "effect", "sample", "keys"} or not re.fullmatch(
            r"-?\d{1,3}(?:,\d{1,2}){0,15}", str(value)
        ):
            raise ValueError("Invalid diagnostic command")
        return f"am broadcast -a {APP}.PROFILE -p {APP} --es lease {self.token} --es op {op} --es arg {value}"

    def invoke(self, op, value="0"):
        reply = adb(self.device, "shell", self.command(op, value))
        if not re.search(r"Broadcast completed: result=320\b", reply):
            raise Blocked("lease-rejected")

    def step(self, keys):
        if not re.fullmatch(r"4|23|(?:19|20|21|22)(?:,(?:19|20|21|22)){0,15}", keys):
            raise ValueError("Only navigation is supported")
        return (
            "ack=$(" + self.command("keys", keys) + ") || exit 1; "
            "echo \"$ack\" | grep -q 'result=320,' || exit 1; "
            'echo "$ack" | sed -n \'s/.*data="qa=\\([0-9]*\\)".*/qaTime=\\1/p\''
        )


@contextlib.contextmanager
def hardware(device, *, reserved=False, previous=None):
    if not reserved:
        raise Blocked("explicit-reservation-required")
    anchor = checked(device, previous, foreground=True)
    owner = Hardware(device)
    state = _current.set(owner)
    started = time.monotonic()
    trial.record("lab", "hardware", "start")
    try:
        owner.invoke("begin")
        yield owner
        checked(device, anchor, foreground=True)
    except BaseException:
        trial.record("lab", "hardware", "cancel", started=started)
        raise
    else:
        trial.record("lab", "hardware", "ok", started=started)
    finally:
        _current.reset(state)
        with contextlib.suppress(Blocked):
            owner.invoke("end")
