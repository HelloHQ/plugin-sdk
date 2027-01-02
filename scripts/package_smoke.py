#!/usr/bin/env python3
# SPDX-License-Identifier: Apache-2.0
"""Build a package exactly as a release would, then use it from a clean folder.

  package_smoke.py rust|js|python|go|cli [--out DIR] [--wasm PLUGIN.wasm] [--archive FILE]

For each package: build it, check what is in it (the licence and README are
there, nothing that should stay in the repo is), install it into a new folder
outside this checkout and run something real against it. Publishes nothing.

  rust    cargo package; builds examples/hello-world against the .crate
          (and makes the component when wasm-tools is on PATH)
  js      npm pack; type-checks and imports both entry points
  python  uv build; a sidecar answers the host protocol, from the wheel and
          again from the sdist
  go      a file:// module proxy holding the files the tag would publish;
          `go get`, run it, then a wasip1 build
  cli     the release archive; --version, and with --wasm a real plugin run

Stdlib only.
"""

from __future__ import annotations

import argparse
import json
import os
import platform
import re
import shutil
import subprocess
import sys
import tarfile
import tempfile
import tomllib
import zipfile
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
FORBIDDEN = re.compile(
    r"(^|/)(\.env[^/]*|\.npmrc|\.pypirc|\.git|\.github|node_modules|target|__pycache__|scripts)(/|$)|\.pem$|\.key$"
)


def run(*cmd: str, cwd: Path, env: dict | None = None, stdin: str | None = None) -> str:
    print("+", " ".join(cmd), flush=True)
    exe = shutil.which(cmd[0], path=(env or os.environ).get("PATH")) or cmd[0]
    r = subprocess.run(
        [exe, *cmd[1:]], cwd=cwd, env=env, input=stdin,
        text=True, stdout=subprocess.PIPE, stderr=subprocess.STDOUT,
    )
    if r.returncode != 0:
        print(r.stdout)
        raise SystemExit(f"failed ({r.returncode}): {' '.join(cmd)}")
    return r.stdout


def check_contents(names: list[str], required: list[str]) -> None:
    bad = [n for n in names if FORBIDDEN.search(n)]
    missing = [r for r in required if r not in names]
    if bad or missing:
        raise SystemExit(f"package contents: unexpected {bad}, missing {missing}")
    print(f"contents ok: {len(names)} files")


def tar_names(path: Path) -> list[str]:
    """Member files, without the single top directory every format uses."""
    with tarfile.open(path) as t:
        return [m.name.split("/", 1)[1] for m in t.getmembers() if m.isfile()]


def smoke_rust(out: Path, work: Path, _: argparse.Namespace) -> None:
    sdk = ROOT / "sdks" / "rust"
    version = tomllib.loads((sdk / "Cargo.toml").read_text())["package"]["version"]
    env = {**os.environ, "CARGO_TARGET_DIR": str(out / "rust-target")}
    run("cargo", "package", "--allow-dirty", cwd=sdk, env=env)
    crate = out / "rust-target" / "package" / f"hellohq-plugin-sdk-{version}.crate"
    check_contents(
        tar_names(crate),
        ["Cargo.toml", "LICENSE", "README.md", "src/lib.rs", "wit/hellohq-plugin.wit"],
    )
    with tarfile.open(crate) as t:
        t.extractall(work, filter="data")
    plugin = work / "hello-world"
    shutil.copytree(ROOT / "examples" / "hello-world", plugin, ignore=shutil.ignore_patterns("target", "*.wasm"))
    manifest = plugin / "Cargo.toml"
    text = manifest.read_text()
    old = 'hellohq-plugin-sdk = { path = "../../sdks/rust" }'
    if old not in text:
        raise SystemExit("hello-world no longer uses the in-repo SDK path")
    manifest.write_text(text.replace(old, f'hellohq-plugin-sdk = {{ path = "../hellohq-plugin-sdk-{version}" }}'))
    target = "wasm32-unknown-unknown"
    run("cargo", "build", "--locked", "--release", "--target", target, cwd=plugin, env=env)
    core = out / "rust-target" / target / "release" / "hello_world.wasm"
    if shutil.which("wasm-tools"):
        component = out / "hello-world.wasm"
        run("wasm-tools", "component", "new", str(core), "-o", str(component), cwd=plugin)
        run("wasm-tools", "validate", str(component), cwd=plugin)
        wit = run("wasm-tools", "component", "wit", str(component), cwd=plugin)
        if "export hellohq:plugin/guest@" not in wit or "wasi:" in wit:
            raise SystemExit(f"unexpected component world:\n{wit}")
        print(f"component: {component}")
    else:
        print("wasm-tools not on PATH: stopped at the core module")


JS_CONSUMER = """\
import { HQHost, PROTOCOL_VERSION } from "@hellohq/plugin-sdk";
import { definePlugin, hq } from "@hellohq/plugin-sdk/component";

export const host: typeof HQHost = HQHost;
export const version: string = PROTOCOL_VERSION;
export const guest = definePlugin({
  run(input: Uint8Array) {
    hq.log.info("run");
    return input;
  },
  metadata: () => ({ id: "com.example.smoke", version: "0.0.1" }),
});
"""


def smoke_js(out: Path, work: Path, _: argparse.Namespace) -> None:
    sdk = ROOT / "sdks" / "js"
    if not (sdk / "node_modules").is_dir():
        run("npm", "ci", "--no-audit", "--no-fund", cwd=sdk)
    shutil.rmtree(sdk / "dist", ignore_errors=True)  # prepack must rebuild it
    run("npm", "pack", "--pack-destination", str(out), cwd=sdk)
    version = json.loads((sdk / "package.json").read_text())["version"]
    tgz = out / f"hellohq-plugin-sdk-{version}.tgz"
    check_contents(
        tar_names(tgz),
        ["package.json", "LICENSE", "README.md", "dist/index.js", "dist/index.d.ts",
         "dist/component.js", "dist/component.d.ts", "wit/hellohq-plugin.wit"],
    )
    ts = json.loads((sdk / "node_modules" / "typescript" / "package.json").read_text())["version"]
    (work / "package.json").write_text('{"name":"smoke","private":true,"type":"module"}')
    run("npm", "install", "--no-audit", "--no-fund", str(tgz), f"typescript@{ts}", cwd=work)
    (work / "smoke.ts").write_text(JS_CONSUMER)
    run("npx", "--no-install", "tsc", "--noEmit", "--strict", "--target", "es2022",
        "--module", "nodenext", "--moduleResolution", "nodenext", "smoke.ts", cwd=work)
    (work / "smoke.mjs").write_text(
        'import * as sdk from "@hellohq/plugin-sdk";\n'
        'if (!sdk.HQHost || !sdk.PROTOCOL_VERSION) throw new Error("missing exports");\n'
    )
    run("node", "smoke.mjs", cwd=work)


PY_PLUGIN = """\
from hellohq_plugin_sdk import serve

def dispatch(function, args):
    return {"value": args[0] * 2}

serve(dispatch)
"""


def smoke_python(out: Path, work: Path, _: argparse.Namespace) -> None:
    sdk = ROOT / "sdks" / "python"
    dist = out / "python"
    shutil.rmtree(dist, ignore_errors=True)
    run("uv", "build", "--sdist", "--wheel", "--out-dir", str(dist), str(sdk), cwd=work)
    wheel, sdist = next(dist.glob("*.whl")), next(dist.glob("*.tar.gz"))
    with zipfile.ZipFile(wheel) as z:
        names = z.namelist()
    info = next(n.split("/")[0] for n in names if ".dist-info/" in n)
    check_contents(names, ["hellohq_plugin_sdk/__init__.py", f"{info}/METADATA", f"{info}/licenses/LICENSE"])
    check_contents(tar_names(sdist), ["LICENSE", "README.md", "CHANGELOG.md", "pyproject.toml"])
    (work / "plugin.py").write_text(PY_PLUGIN)
    env = {k: v for k, v in os.environ.items() if k not in ("PYTHONPATH", "VIRTUAL_ENV")}
    lines = '{"id": 1, "function": "double", "args": [21]}\n{"type": "shutdown"}\n'
    for package in (wheel, sdist):
        venv = work / f"venv-{package.suffix[1:]}"
        run("uv", "venv", "--quiet", str(venv), cwd=work, env=env)
        python = venv / ("Scripts/python.exe" if os.name == "nt" else "bin/python")
        run("uv", "pip", "install", "--quiet", "--python", str(python), str(package), cwd=work, env=env)
        reply = run(str(python), "plugin.py", cwd=work, env=env, stdin=lines)
        if '"ready"' not in reply or "42" not in reply:
            raise SystemExit(f"the sidecar did not answer: {reply}")


GO_CONSUMER = """\
package main

import (
\t"fmt"

\thellohq "github.com/HelloHQ/plugin-sdk/sdks/go"
\t"github.com/HelloHQ/plugin-sdk/sdks/go/component"
)

func main() { fmt.Println(hellohq.ProtocolVersion, component.ProtocolVersion) }
"""


def smoke_go(out: Path, work: Path, _: argparse.Namespace) -> None:
    """Serves the tracked files of sdks/go the way a module proxy would."""
    sdk = ROOT / "sdks" / "go"
    module, version = "github.com/HelloHQ/plugin-sdk/sdks/go", "v0.0.1-smoke"
    escaped = re.sub("[A-Z]", lambda m: "!" + m.group().lower(), module)
    listed = run("git", "ls-files", "--cached", "--others", "--exclude-standard", ".", cwd=sdk)
    files = [f for f in listed.splitlines() if (sdk / f).is_file()]
    for needed in ("LICENSE", "README.md", "go.mod", "go.sum"):
        if needed not in files:
            raise SystemExit(f"the Go module has no {needed}")
    proxy = work / "proxy"
    at = proxy / escaped / "@v"
    at.mkdir(parents=True)
    (at / "list").write_text(version + "\n")
    (at / f"{version}.info").write_text(json.dumps({"Version": version, "Time": "2027-01-01T00:00:00Z"}))
    shutil.copy(sdk / "go.mod", at / f"{version}.mod")
    with zipfile.ZipFile(at / f"{version}.zip", "w", zipfile.ZIP_DEFLATED) as z:
        for f in files:
            z.write(sdk / f, f"{module}@{version}/{f}")
    app = work / "app"
    app.mkdir()
    env = {
        **os.environ,
        "GOFLAGS": "-modcacherw",
        "GOMODCACHE": str(work / "modcache"),
        "GOPROXY": f"{proxy.as_uri()},https://proxy.golang.org",
        "GONOSUMDB": module,
        "GOWORK": "off",
    }
    run("go", "mod", "init", "example.com/smoke", cwd=app, env=env)
    (app / "main.go").write_text(GO_CONSUMER)
    run("go", "get", f"{module}@{version}", cwd=app, env=env)
    run("go", "mod", "tidy", cwd=app, env=env)
    print(run("go", "run", ".", cwd=app, env=env).strip())
    # Only TinyGo can build the component package (CI's go-component-build does);
    # plain Go builds the core-module package for wasip1.
    core = app / "core"
    core.mkdir()
    (core / "main.go").write_text(
        f'package main\n\nimport hellohq "{module}"\n\nfunc main() {{ println(hellohq.ProtocolVersion) }}\n'
    )
    run("go", "build", "-o", "plugin.wasm", "./core", cwd=app, env={**env, "GOOS": "wasip1", "GOARCH": "wasm"})


def smoke_cli(out: Path, work: Path, args: argparse.Namespace) -> None:
    windows = platform.system() == "Windows"
    suffix = ".zip" if windows else ".tar.gz"
    if args.archive:
        archive = args.archive.resolve()
        artifact = archive.name.removesuffix(suffix)
    else:
        artifact = f"hqplugin-{platform.system().lower()}-{platform.machine().lower()}"
        run(sys.executable, str(ROOT / "scripts" / "package_cli.py"), "--artifact", artifact, "--out", str(out), cwd=ROOT)
        archive = out / (artifact + suffix)
    if windows:
        with zipfile.ZipFile(archive) as z:
            z.extractall(work)
    else:
        with tarfile.open(archive) as t:
            t.extractall(work, filter="data")
    exe = work / artifact / ("hqplugin.exe" if windows else "hqplugin")
    env = {k: v for k, v in os.environ.items() if not k.startswith("HQPLUGIN_")}
    version = run(str(exe), "--version", cwd=work, env=env).strip()
    pubspec = (ROOT / "cli" / "pubspec.yaml").read_text()
    want = re.search(r"^version: (\S+)$", pubspec, re.MULTILINE).group(1)
    if version != f"hqplugin {want}":
        raise SystemExit(f"--version says {version!r}, pubspec says {want}")
    print(version)
    if args.wasm:
        ui = run(str(exe), "test", "--wasm", str(args.wasm.resolve()),
                 "--grant", "read:portfolio_names", cwd=work, env=env)
        if "Declarative output" not in ui:
            raise SystemExit(f"the plugin did not render:\n{ui}")
        print("ran the plugin from the archive alone")


SMOKES = {"rust": smoke_rust, "js": smoke_js, "python": smoke_python, "go": smoke_go, "cli": smoke_cli}


def main() -> int:
    ap = argparse.ArgumentParser(description=__doc__.split("\n", 1)[0])
    ap.add_argument("package", choices=SMOKES)
    ap.add_argument("--out", type=Path, default=ROOT / "build" / "packages")
    ap.add_argument("--wasm", type=Path, help="cli: a plugin.wasm to run")
    ap.add_argument("--archive", type=Path, help="cli: test this archive instead of building one")
    args = ap.parse_args()
    out = args.out.resolve()
    out.mkdir(parents=True, exist_ok=True)
    with tempfile.TemporaryDirectory(prefix="hq-smoke-") as tmp:
        SMOKES[args.package](out, Path(tmp).resolve(), args)
    print(f"{args.package}: ok")
    return 0


if __name__ == "__main__":
    sys.exit(main())
