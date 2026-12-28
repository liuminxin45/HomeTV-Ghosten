"""Bounded, opt-in Anynab client. No device credentials or redirects."""
import http.client
import json
import re
import threading
import time
from urllib.parse import urlencode, urlsplit

VERSION = "2026-12-20"


class Cooling:
    """Failure circuit per provider and operation. An empty success resets it."""
    def __init__(self, now=time.monotonic):
        self.now = now
        self.lock = threading.Lock()
        self.failures = self.until = 0
        self.probing = False

    def enter(self):
        with self.lock:
            if self.until > self.now() or self.probing:
                return False
            self.probing = bool(self.until)
            return True

    def finish(self, ok, minimum=0):
        with self.lock:
            self.probing = False
            if ok:
                self.failures = self.until = 0
                return
            self.failures += 1
            if minimum or self.failures >= 3:
                delay = (60, 300, 900)[min(2, max(0, self.failures - 3))]
                self.until = self.now() + max(minimum, delay)


def combine(*groups):
    seen = set()
    out = []
    for group in groups:
        for url, pwd in group:
            if url not in seen:
                seen.add(url)
                out.append((url, pwd))
    return out


class Anynab:
    def __init__(self, root):
        self.path = root / "anynab311.json"
        self.health = Cooling()

    def config(self):
        if self.path.is_symlink() or not self.path.is_file() or self.path.stat().st_size > 4096:
            return
        cfg = json.loads(self.path.read_bytes())
        if cfg.get("enabled") is not True:
            return
        uri = urlsplit(cfg["endpoint"])
        if (uri.scheme != "https" or not uri.hostname or uri.port not in (None,443)
                or uri.username is not None or uri.query or uri.fragment or uri.path.rstrip("/") != "/anynab"
                or not re.fullmatch(r"[A-Za-z0-9.-]+",uri.hostname)):
            return
        return uri.hostname, cfg.get("token",""), cfg.get("allowSave") is True

    def lookup(self, row, cancel, saving=False):
        try:
            cfg = self.config()
        except (ValueError, OSError, KeyError, TypeError, AttributeError):
            return []
        if not cfg or saving and not cfg[2] or cancel.is_set() or not self.health.enter():
            return []
        from trial_pc import log as trial
        started = time.monotonic()
        host, token, _ = cfg
        deadline = time.monotonic() + 3.0
        wait = 0

        def get(path):
            nonlocal wait
            left = deadline - time.monotonic()
            if cancel.is_set() or left <= 0:
                raise TimeoutError
            client = http.client.HTTPSConnection(host, timeout=min(left, 1.5))
            try:
                headers = {"API-Version": VERSION, "Accept":"application/json"}
                if token:
                    headers["Authorization"] = "Bearer " + token
                client.request("GET", "/anynab/" + path, headers=headers)
                with client.getresponse() as response:
                    if response.status != 200:
                        value = response.getheader("Retry-After", "")
                        if response.status == 429:
                            wait = int(value) if re.fullmatch(r"[0-9]{1,8}",value) else 900
                        if response.status in (400,401,403):
                            wait = 3600
                        raise ValueError
                    data = response.read(524289)
                    if len(data) > 524288 or cancel.is_set() or time.monotonic() > deadline:
                        raise ValueError
                    return json.loads(data)
            finally:
                client.close()
        try:
            result = self.search(row, get)
        except Exception:
            trial.record("rescue","anynab","cancel" if cancel.is_set() else "error",started=started)
            self.health.finish(cancel.is_set(), wait)
            return []
        trial.record("rescue","anynab","ok" if result else "skip",started=started,metrics={"candidates":len(result)})
        self.health.finish(True)
        return [] if cancel.is_set() else result

    @staticmethod
    def search(row, get):
        from pansou import parse, ranked
        caps = get("manifest")
        kind = "tv" if row["season"] else "movie"
        fields = caps["searches"].get(kind, [])
        if (VERSION not in caps["apiVersions"] or "cloudshare" not in caps["protocols"]
                or not any(p["id"] == "quark" for p in caps["shares"]["providers"])
                or not {"q","title"}.intersection(fields)):
            return []
        params = dict(kind=kind, protocol="cloudshare")
        for k,v in (("q",row["title"]),("title",row["title"]),("year",row["year"]),
                    ("season",row["season"]),("episode",row["episode"]),("provider","quark")):
            if v and k in fields:
                params[k] = v
        seen = set()
        hints = []
        for _ in range(2):
            page = get("releases?" + urlencode(params))
            for item in page["items"][:80]:
                if not isinstance(item,dict) or item.get("protocol") != "cloudshare" or item.get("kind") != kind:
                    continue
                rid, share = item.get("id"), item.get("share")
                if (type(rid) is not str or not 0 < len(rid) <= 512 or rid in seen or item.get("requiresAction")
                        or not isinstance(share,dict) or share.get("provider") != "quark"
                        or share.get("shareKind") not in ("file","folder")):
                    continue
                subject = item.get("subject") or {}
                if any(row[f] and f in subject and subject[f] != row[f] for f in ("year","season","episode")):
                    continue
                seen.add(rid)
                hints.append(dict(url=share.get("url"),password=share.get("passcode"),note=item.get("title")))
            cursor = (page.get("pagination") or {}).get("nextCursor")
            if type(cursor) is not str or not 0 < len(cursor) <= 512 or cursor == params.get("cursor"):
                break
            params["cursor"] = cursor
        normalized = json.dumps({"merged_by_type":{"quark":hints}}).encode()
        return ranked(parse(normalized, row["title"]), row)
