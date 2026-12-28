"""Build the pinned one-query, no-listener PanSou worker from a clean clone."""

import argparse
from pathlib import Path
import re
import shutil
import subprocess
import tempfile

REVISION = "221665fb2c9279f22af4684ea2d8c0c331eac1cc"
PLUGINS = (
    "quark4k",
    "pansearch",
    "quarktv",
    "quarksoo",
    "aipan",
    "yunsou",
    "quarkres",
    "hunhepan",
    "duoduo",
    "erxiaopan",
    "sousou",
)
ENTRY = r"""
func main() {
    out := os.Stdout
    os.Stdout = os.Stderr
    initApp()
    manager := plugin.NewPluginManager()
    manager.RegisterGlobalPluginsWithFilter(config.AppConfig.EnabledPlugins)
    config.UpdateDefaultConcurrency(len(manager.GetPlugins()))
    router := api.SetupRouter(service.NewSearchService(manager))
    request := httptest.NewRequest("POST", "/api/search", io.LimitReader(os.Stdin, 2048))
    request.Header.Set("Content-Type", "application/json")
    response := httptest.NewRecorder()
    router.ServeHTTP(response, request)
    if response.Code != 200 || response.Body.Len() > 4194304 { os.Exit(2) }
    out.Write(response.Body.Bytes())
}
"""


def build(source, output):
    if (
        subprocess.check_output(["git", "rev-parse", "HEAD"], cwd=source)
        .decode()
        .strip()
        != REVISION
    ):
        raise SystemExit("unexpected source revision")
    if subprocess.check_output(["git", "status", "--porcelain"], cwd=source):
        raise SystemExit("use a clean checkout")
    output.parent.mkdir(parents=True, exist_ok=True)
    with tempfile.TemporaryDirectory() as folder:
        path = Path(folder) / "src"
        shutil.copytree(source, path, ignore=shutil.ignore_patterns(".git"))
        main = path / "main.go"
        raw = main.read_text("utf-8")
        raw = re.sub(
            r'(?m)^\s*_ "pansou/plugin/(\S+)"\s*$',
            lambda m: m[0] if m[1] in PLUGINS else "",
            raw,
        )
        raw = raw.replace("func main() {", "func originalMain() {").replace(
            "service.StartTGReachabilityProbe()", ""
        )
        raw = raw.replace("import (", 'import (\n "io"\n "net/http/httptest"') + ENTRY
        main.write_text(raw, encoding="utf-8")
        subprocess.run(["go", "mod", "verify"], cwd=path, check=True)
        subprocess.run(
            [
                "go",
                "build",
                "-mod=readonly",
                "-trimpath",
                "-o",
                str(output.resolve()),
                ".",
            ],
            cwd=path,
            check=True,
        )
        shutil.copyfile(path / "LICENSE", output.with_suffix(".LICENSE"))


if __name__ == "__main__":
    args = argparse.ArgumentParser()
    args.add_argument("source", type=Path)
    args.add_argument("output", type=Path)
    build(**vars(args.parse_args()))
