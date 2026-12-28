"""Exercise only the two public test videos used by the DUMP receiver and Dart test."""
import argparse
from datetime import datetime, timedelta, timezone
import hashlib
import json
import os
from pathlib import Path
import ssl
import time
import urllib.request
from urllib.error import HTTPError


SAMPLES = ("https://www.w3schools.com/html/mov_bbb.mp4", "https://media.w3.org/2010/05/sintel/trailer.mp4")


def sample_id(url, night=False):
    prefix = "living30-qa-night-only" if night else "living29-qa-no-user-content-55"
    return hashlib.sha256((prefix + url).encode()).hexdigest()


def local_time():
    return datetime.now(timezone(timedelta(hours=8))).isoformat(timespec="seconds")


def measure(clean=False, night=False):
    from ipaddress import IPv4Address
    cfg = json.loads((Path(os.environ["LOCALAPPDATA"]) / "GhostenTV/living-agent-v1/cache-profile.json").read_bytes())
    address = IPv4Address(cfg["host"])
    if not address.is_private or address.is_loopback:
        raise ValueError("Expected a local NAS endpoint")
    context = ssl.create_default_context(cadata=cfg["pem"])

    class RejectRedirect(urllib.request.HTTPRedirectHandler):
        def redirect_request(self, *args):
            raise ValueError("unexpected redirect")

    client = urllib.request.build_opener(
        urllib.request.ProxyHandler({}), RejectRedirect(), urllib.request.HTTPSHandler(context=context)
    )

    def call(path, body=None, method=None, chunk=None, auth=True):
        headers = {"Content-Type": "application/json"}
        if auth:
            headers["Authorization"] = "Bearer " + cfg["token"]
        if chunk:
            headers["Range"] = chunk
        req = urllib.request.Request(
            "https://%s:%d/v1/%s" % (address, cfg["port"], path),
            data=json.dumps(body).encode() if body else None, headers=headers, method=method,
        )
        with client.open(req, timeout=12) as reply:
            if chunk:
                if reply.status != 206 or len(reply.read(65537)) != 65536:
                    raise ValueError("bad media range")
                return reply.headers["Content-Range"]
            return json.load(reply)

    try:
        call("jobs", auth=False)
    except HTTPError as exc:
        if exc.code not in (401, 403):
            raise
    else:
        raise ValueError("unauthenticated job list")
    report = {"authenticated": call("health")["ok"], "fixtures": []}
    samples = SAMPLES[:1] if night else SAMPLES
    for n, url in enumerate(samples):
        key = sample_id(url, night)
        if clean:
            call("jobs/" + key, method="DELETE")
            continue
        row = call("jobs", {"id": key, "url": url, "night": night})
        if night:
            report.update(queued_at=local_time(), night=row["night"], initial=row["state"])
            if not row["night"]:
                raise RuntimeError("Night task was not scheduled at night")
        deadline = time.monotonic() + (720 if night else 90)
        while time.monotonic() < deadline:
            if row["state"] in ("ready", "failed"):
                break
            time.sleep(5 if night else 1)
            row = call("jobs/" + key)
        if night:
            report.update(checked_at=local_time(), final=row["state"])
        if row["state"] != "ready":
            raise RuntimeError("Fixture not ready: " + str(row.get("error", "unknown")))
        times = []
        for i in range(5):
            start = time.monotonic()
            tail = i % 2
            chunk = "bytes=-65536" if tail else "bytes=0-65535"
            seen = call("media/" + key, chunk=chunk)
            times.append(round((time.monotonic() - start) * 1000, 1))
            size = row["total"]
            first = size - 65536 if tail else 0
            if seen != "bytes %d-%d/%d" % (first, first + 65535, size):
                raise ValueError("wrong offset")
        report["fixtures"].append(dict(fixture=n, size=size, head_tail_ms=times))
    if clean:
        keys = {sample_id(url, night) for url in samples}
        report["clean"] = not any(row["id"] in keys for row in call("jobs")["jobs"])
    return report


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--clean", action="store_true", help="Remove only the selected diagnostic fixtures")
    parser.add_argument("--night", action="store_true", help="Use a separate small fixture within 12 min of 01:00 China time")
    args = parser.parse_args()
    print(json.dumps(measure(args.clean, args.night), indent=2))
