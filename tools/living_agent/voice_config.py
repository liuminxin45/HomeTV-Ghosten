"""PC-only voice selection. One DPAPI credential per provider, never sent to TV."""

from __future__ import annotations

import argparse
import ctypes as c
from dataclasses import dataclass, field
import getpass
import json
import math
import os
import re
import sys
import time
from tempfile import NamedTemporaryFile
from pathlib import Path

from pairing import DEFAULT_ROOT, encode

DEFAULT = "qwen"
BEIJING_PUBLIC = "dashscope-beijing"
MODELS = {"qwen": "qwen3.8-omni-flash-realtime", "doubao": "1.2.6.1"}


@dataclass(frozen=True)
class Credential:
    provider: str
    api_key: str = field(repr=False)
    workspace: str = field(default="", repr=False)


class Blob(c.Structure):
    _fields_ = [("size", c.c_uint32), ("data", c.c_void_p)]


def _dpapi(data, protect):
    buffer = c.create_string_buffer(data)
    source = Blob(len(data), c.addressof(buffer))
    target = Blob()
    crypt = c.windll.crypt32
    func = crypt.CryptProtectData if protect else crypt.CryptUnprotectData
    if not func(c.byref(source), None, None, None, None, 1, c.byref(target)):
        raise OSError("credential-unavailable")
    try:
        return c.string_at(target.data, target.size)
    finally:
        c.windll.kernel32.LocalFree(c.c_void_p(target.data))


def _atomic(path, data):
    path.parent.mkdir(parents=True, exist_ok=True)
    with NamedTemporaryFile(dir=path.parent, delete=False) as temp:
        temp.write(data)
    try:
        # A concurrent capabilities read may briefly deny rename on Windows.
        # Keep the old credentials intact until the atomic replacement succeeds.
        for delay in (0.02, 0.05, 0.1, 0.2, None):
            try:
                os.replace(temp.name, path)
                break
            except PermissionError as exc:
                if delay is None or getattr(exc, "winerror", None) not in (5, 32):
                    raise
                time.sleep(delay)
    finally:
        Path(temp.name).unlink(missing_ok=True)


def _file(root, provider):
    if provider not in MODELS:
        raise ValueError("invalid-provider")
    return root / (provider + ".dpapi")


def workspace_id(value):
    # Accept only a single DNS label. Never take a URL or custom host from a client.
    if not isinstance(value, str) or not re.fullmatch(
        r"[a-zA-Z0-9](?:[a-zA-Z0-9-]{0,61}[a-zA-Z0-9])?", value
    ):
        raise ValueError("invalid-workspace")
    return value.lower()


def write_key(value, root=DEFAULT_ROOT, *, provider, workspace=""):
    path = _file(root, provider)
    if not re.fullmatch(r"[\x21-\x7e]{16,512}", value):
        raise ValueError("invalid-key")
    # Keep the existing Doubao file readable without any credential migration.
    data = (
        encode(dict(key=value, workspace=workspace_id(workspace)))
        if provider == "qwen"
        else value.encode()
    )
    _atomic(path, _dpapi(data, True))


def key(root, provider):
    data = _dpapi(_file(root, provider).read_bytes(), False).decode()
    if provider == "doubao":
        return Credential(provider, data)
    obj = json.loads(data)
    return Credential(provider, obj["key"], workspace_id(obj["workspace"]))


def _validate(provider, amount):
    if provider not in MODELS:
        raise ValueError("invalid-provider")
    amount = float(amount)
    if not math.isfinite(amount) or amount < 0:
        raise ValueError("bad-limit")
    return dict(provider=provider, budget_yuan=amount)


def preferences(root):
    path = root / "voice.json"
    cfg = json.loads(path.read_bytes()) if path.is_file() else {}
    # Pre-2.7.6 auto/asr settings are retired, not consent to select Doubao.
    return _validate(cfg.get("provider", DEFAULT), cfg.get("budget_yuan", 30))


def configure(root, *, provider=None, budget=None):
    current = preferences(root)
    cfg = _validate(
        current["provider"] if provider is None else provider,
        current["budget_yuan"] if budget is None else budget,
    )
    _atomic(root / "voice.json", encode(cfg))
    return cfg


def capabilities(root):
    try:
        provider = preferences(root)["provider"]
        ready = _file(root, provider).is_file()
    except (OSError, ValueError, TypeError, AttributeError):
        return dict(voiceConfigured=False, voice275=False)
    return dict(voiceProvider=provider, voiceConfigured=ready, voice275=ready)


def main(root=DEFAULT_ROOT):
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument(
        "--set-key", choices=MODELS, help="Store a credential, without selecting it"
    )
    parser.add_argument(
        "--provider", choices=MODELS, help="Select provider for subsequent sessions"
    )
    parser.add_argument("--budget", type=float)
    options = parser.parse_args()
    if options.set_key:
        if not sys.stdin.isatty():
            parser.error("use an interactive local terminal for hidden input")
        workspace = (
            input("Beijing Workspace ID or dashscope-beijing: ").strip()
            if options.set_key == "qwen"
            else ""
        )
        value = getpass.getpass("Voice API key: ").strip()
        write_key(value, root, provider=options.set_key, workspace=workspace)
    if options.provider or options.budget is not None:
        cfg = configure(root, provider=options.provider, budget=options.budget)
    else:
        cfg = preferences(root)
    from voice_budget import summary

    report = dict(
        **cfg,
        model=MODELS[cfg["provider"]],
        configured=_file(root, cfg["provider"]).is_file(),
        keys={p: _file(root, p).is_file() for p in MODELS},
        usage=summary(root, cfg["budget_yuan"]),
    )
    print(json.dumps(report, indent=2))


if __name__ == "__main__":
    try:
        main()
    except (OSError, ValueError, KeyError, TypeError, AttributeError):
        sys.exit("Voice configuration unavailable. Check local settings or credential.")
