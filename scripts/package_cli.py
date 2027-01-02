#!/usr/bin/env python3
# SPDX-License-Identifier: Apache-2.0
"""Build the hqplugin release archive for this machine.

  package_cli.py --artifact hqplugin-macos-arm64 --out DIR

The archive holds one directory, named after the artifact:

  hqplugin[.exe]            `dart compile exe` of cli/bin/hqplugin.dart
  libwasmtime.* / wasmtime.dll   what `hqplugin test --wasm` loads
  LICENSE, LICENSE-wasmtime, THIRD-PARTY-LICENSES, README.md

It is a .tar.gz, or a .zip on Windows. The Wasmtime library must be in
third_party/wasmtime already (scripts/fetch-wasmtime-libs.sh checks its pinned
hash). Stdlib only; needs `dart` on PATH.
"""

from __future__ import annotations

import argparse
import json
import os
import platform
import shutil
import subprocess
import sys
import tarfile
import tempfile
import urllib.parse
import urllib.request
import zipfile
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
LIBS = {
    ("Darwin", "arm64"): ("macos-arm64", "libwasmtime.dylib"),
    ("Darwin", "x86_64"): ("macos-x64", "libwasmtime.dylib"),
    ("Linux", "x86_64"): ("linux-x64", "libwasmtime.so"),
    ("Linux", "aarch64"): ("linux-arm64", "libwasmtime.so"),
    ("Windows", "AMD64"): ("windows-x64", "wasmtime.dll"),
}


def third_party_licences(cli: Path) -> str:
    """The licence of every non-dev Dart package compiled into the binary."""
    deps = json.loads(
        subprocess.run(
            ["dart", "pub", "deps", "--json"],
            cwd=cli, check=True, capture_output=True, text=True,
            shell=os.name == "nt",
        ).stdout
    )
    packages = {p["name"]: p for p in deps["packages"]}
    queue, seen = [deps["root"]], set()
    while queue:
        package = packages[queue.pop()]
        if package["name"] not in seen:
            seen.add(package["name"])
            queue += package["directDependencies"]
    names = sorted(n for n in seen if packages[n]["source"] == "hosted")
    config_path = cli / ".dart_tool" / "package_config.json"
    config = json.loads(config_path.read_text(encoding="utf-8"))
    roots = {p["name"]: p["rootUri"] for p in config["packages"]}
    out = []
    for name in names:
        uri = urllib.parse.urljoin(config_path.as_uri(), roots[name])
        folder = Path(urllib.request.url2pathname(urllib.parse.urlparse(uri).path))
        text = (folder / "LICENSE").read_text(encoding="utf-8")
        out.append(f"==== {name} ====\n\n{text.strip()}\n")
    return "\n".join(out)


def build(artifact: str, out: Path) -> Path:
    key = (platform.system(), platform.machine())
    if key not in LIBS:
        raise SystemExit(f"no hqplugin build for {key}")
    platdir, libname = LIBS[key]
    native = ROOT / "third_party" / "wasmtime" / platdir
    for needed in (libname, "LICENSE"):
        if not (native / needed).is_file():
            raise SystemExit(f"{native / needed} is missing; run scripts/fetch-wasmtime-libs.sh")
    windows = key[0] == "Windows"
    cli = ROOT / "cli"
    out.mkdir(parents=True, exist_ok=True)
    with tempfile.TemporaryDirectory() as tmp:
        stage = Path(tmp) / artifact
        stage.mkdir()
        exe = stage / ("hqplugin.exe" if windows else "hqplugin")
        subprocess.run(
            ["dart", "compile", "exe", "bin/hqplugin.dart", "-o", str(exe)],
            cwd=cli, check=True, shell=windows,
        )
        shutil.copy(native / libname, stage / libname)
        shutil.copy(native / "LICENSE", stage / "LICENSE-wasmtime")
        shutil.copy(ROOT / "LICENSE", stage / "LICENSE")
        shutil.copy(cli / "README.md", stage / "README.md")
        (stage / "THIRD-PARTY-LICENSES").write_text(third_party_licences(cli), encoding="utf-8")
        files = sorted(stage.iterdir())
        if windows:
            archive = out / f"{artifact}.zip"
            with zipfile.ZipFile(archive, "w", zipfile.ZIP_DEFLATED) as z:
                for f in files:
                    z.write(f, f"{artifact}/{f.name}")
        else:
            archive = out / f"{artifact}.tar.gz"
            with tarfile.open(archive, "w:gz") as t:
                for f in files:
                    t.add(f, f"{artifact}/{f.name}")
    return archive


def main() -> int:
    ap = argparse.ArgumentParser(description=__doc__.split("\n", 1)[0])
    ap.add_argument("--artifact", required=True)
    ap.add_argument("--out", required=True, type=Path)
    args = ap.parse_args()
    print(build(args.artifact, args.out.resolve()))
    return 0


if __name__ == "__main__":
    sys.exit(main())
