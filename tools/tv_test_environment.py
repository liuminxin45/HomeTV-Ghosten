"""PC-only TV test channel. Never publish to or discover the household update server."""
import argparse
import hashlib
import io
import json
import os
from pathlib import Path
import re
import sys
import urllib.error
import urllib.request
import zipfile

SOURCE = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(SOURCE))
sys.path.insert(0, str(SOURCE / "tools" / "living_agent"))

from companion import nas_feed, publish_nas, serve
import discovery
import tv_lab_device

ROOT = Path(os.environ["LOCALAPPDATA"]) / "GhostenTV" / "v3160-release"
PUBLIC = ROOT / "public"
STAGE = ROOT / "stage"
ADDRESS = ("127.0.0.1", 18768)
BASE = "http://%s:%d" % ADDRESS
BUILD = "3.16.0"
NUMBER = 94


def sha(data):
    return hashlib.sha256(data).hexdigest()


def catalog():
    snapshot = discovery.read_snapshot(PUBLIC)
    items = snapshot["items"]
    if not items or any(not re.fullmatch(r"(?:cn|maze|tmdb|suppl)\.[A-Za-z0-9_.-]+", row.get("id", ""))
                        or not discovery.photo(row.get("poster"))
                        or set(row).intersection({"episodes", "routes", "url", "cookie", "token", "path"})
                        for row in items):
        raise ValueError("Only the isolated public catalogue may be served")
    return discovery.encode(snapshot)


def validate():
    info = publish_nas.read_snapshot(STAGE / "lan-release.zip")[serve.ASSISTANT]
    state = json.loads((STAGE / "status.json").read_bytes())
    if (info["sha256"] != state["assistant"] or state["version"] != BUILD or state["code"] != NUMBER
            or state["catalog"] != sha((STAGE / "public.json").read_bytes())
            or state["lab"] != sha((STAGE / "lab.apk").read_bytes())):
        raise ValueError("Test release changed")
    return state


def deploy():
    data = catalog()
    living = serve.SDK / f"Ghosten-Living-{BUILD}-{NUMBER}.apk"
    metadata, content = serve.verify(living, serve.LIVING)
    if metadata["versionCode"] != NUMBER or metadata["versionName"] != BUILD:
        raise ValueError("Unexpected TV build")
    lab_digest = tv_lab_device.verify()
    lab = tv_lab_device.APK.read_bytes()
    if sha(lab) != lab_digest:
        raise ValueError("Changed Lab package")
    with zipfile.ZipFile(serve.APK) as assistant:
        if assistant.read("assets/living.apk") != content:
            raise ValueError("Incorrect embedded APK")
    STAGE.mkdir(parents=True, exist_ok=True)
    release = publish_nas.publish(STAGE)[serve.ASSISTANT]
    status = {"environment":"pc-test", "version":BUILD, "code":NUMBER, "living":sha(content),
              "lab":lab_digest, "assistant":release["sha256"], "catalog":sha(data),
              "count":len(json.loads(data)["items"])}
    for file, value in (("public.json", data), ("lab.apk", lab), ("status.json", discovery.encode(status))):
        tmp = STAGE / (file + ".tmp")
        tmp.write_bytes(value)
        tmp.replace(STAGE / file)
    return validate()


class TestHandler(nas_feed.Handler):
    def _serve(self):
        if self.headers.get("Host") not in (f"127.0.0.1:{ADDRESS[1]}", f"localhost:{ADDRESS[1]}"):
            return self.send_error(400)
        if self.requestline.split() != [self.command, self.path, self.request_version]:
            return self.send_error(404)
        name = {"/v1/explore":"public.json", "/status":"status.json", "/lab.apk":"lab.apk"}.get(self.path)
        if not name:
            return super()._serve()
        mime = "application/vnd.android.package-archive" if name == "lab.apk" else "application/json"
        with (STAGE / name).open("rb") as f:
            self.headers_for(200, os.fstat(f.fileno()).st_size, mime)
            if self.command == "GET":
                while data := f.read(131072):
                    self.wfile.write(data)
                    self.trial_bytes += len(data)


def check():
    expected = validate()
    client = urllib.request.build_opener(urllib.request.ProxyHandler({}), discovery.Direct())
    def fetch(path):
        with client.open(BASE + "/" + path, timeout=25) as response:
            return response.read()
    state = json.loads(fetch("status"))
    meta = json.loads(fetch("latest.json"))
    package = fetch("HomeTV.apk")
    if (state != expected or state["assistant"] != meta["sha256"] or sha(package) != state["assistant"]
            or sha(fetch("lab.apk")) != state["lab"] or sha(fetch("v1/explore")) != state["catalog"]):
        raise ValueError("HTTP readback mismatch")
    with zipfile.ZipFile(io.BytesIO(package)) as bundle:
        if sha(bundle.read("assets/living.apk")) != state["living"]:
            raise ValueError("HTTP embedded APK mismatch")
    for method, path, status in [("GET", "v1/voice", 404), ("GET", "v1/explore?private", 404),
                                 ("POST", "v1/rescue/start", 501)]:
        try:
            client.open(urllib.request.Request(BASE + "/" + path, method=method),timeout=3).close()
        except urllib.error.HTTPError as error:
            if error.code == status:
                continue
            raise
        raise ValueError("Non-test route accepted")
    return state


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("operation", choices=["deploy", "check", "serve"])
    command = parser.parse_args().operation
    if command == "serve":
        validate()
        with nas_feed.Server(ADDRESS, STAGE) as server:
            server.RequestHandlerClass = TestHandler
            server.serve_forever()
    else:
        print(json.dumps(deploy() if command == "deploy" else check()))
