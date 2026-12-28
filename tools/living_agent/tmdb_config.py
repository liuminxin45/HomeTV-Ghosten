"""Read-only TMDB credentials for the PC agent. Never send them to paired clients."""

import os
from pathlib import Path
import re

_TOKEN = re.compile(r"[A-Za-z0-9._~-]{1,4096}")


def read_token(root=None):
    """An explicit process override, including an empty value, takes precedence."""
    value = os.environ.get("TMDB_READ_TOKEN")
    if value is None and root is not None:
        try:
            path = Path(root) / "tmdb.dpapi"
            if not path.is_file() or path.is_symlink() or path.stat().st_size > 16384:
                return ""
            from voice_config import _dpapi

            value = _dpapi(path.read_bytes(), False).decode("ascii")
        except (AttributeError, ImportError, OSError, ValueError):
            return ""
    value = (value or "").strip()
    return value if _TOKEN.fullmatch(value) else ""


def configure(root, token):
    """Check a stable public title before atomically replacing an existing credential."""
    import hmac
    import threading
    import time
    from film_sources import Remote
    from voice_config import _atomic, _dpapi

    value = token.strip()
    if not _TOKEN.fullmatch(value) or value.count(".") != 2:
        raise ValueError("invalid-read-token")
    remote = Remote(threading.Event(), time.monotonic() + 8)
    remote.token = value
    probe = remote.get("tmdb", "movie/157336", append_to_response="external_ids")
    if (
        probe.get("id") != 157336
        or probe.get("external_ids", {}).get("imdb_id") != "tt0816692"
    ):
        raise ValueError("tmdb-unconfirmed")
    raw = value.encode("ascii")
    encrypted = _dpapi(raw, True)
    if not hmac.compare_digest(raw, _dpapi(encrypted, False)):
        raise OSError("credential-unavailable")
    _atomic(Path(root) / "tmdb.dpapi", encrypted)


if __name__ == "__main__":
    from getpass import getpass
    import sys
    from pairing import DEFAULT_ROOT

    if not sys.stdin.isatty():
        raise SystemExit("Interactive terminal required")
    try:
        configure(DEFAULT_ROOT, getpass("TMDB API Read Access Token: "))
    except Exception:
        raise SystemExit("TMDB credential could not be verified or saved") from None
    print("TMDB read access verified and saved for this Windows user.")
