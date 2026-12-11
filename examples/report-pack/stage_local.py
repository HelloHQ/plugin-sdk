#!/usr/bin/env python3
# SPDX-License-Identifier: Apache-2.0
"""Stage a built Report Pack for HelloHQ developer mode on loopback."""

import argparse
import hashlib
import json
from pathlib import Path

from bundle import HERE

ARTIFACTS = (
    ("plugin.py", "wasm_url", "content_hash_sha256"),
    ("ui.zip", "ui_bundle_url", "ui_bundle_hash_sha256"),
    ("icon.svg", "sidebar_icon", "sidebar_icon_hash_sha256"),
)


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("output", type=Path)
    parser.add_argument("--port", type=int, default=8765)
    args = parser.parse_args()
    if not 1 <= args.port <= 65535:
        parser.error("--port must be between 1 and 65535")
    if args.output.resolve() == HERE:
        parser.error("choose an output directory outside the example")

    manifest = json.loads((HERE / "manifest.json").read_text(encoding="utf-8"))
    manifest["version"] += "-dev"
    for filename, _, _ in ARTIFACTS:
        if not (HERE / filename).is_file():
            parser.error(f"run build.sh first to produce {filename}")

    args.output.mkdir(parents=True, exist_ok=True)
    for filename, url_key, hash_key in ARTIFACTS:
        data = (HERE / filename).read_bytes()
        (args.output / filename).write_bytes(data)
        manifest[url_key] = f"http://127.0.0.1:{args.port}/{filename}"
        manifest[hash_key] = hashlib.sha256(data).hexdigest()

    (args.output / "manifest.json").write_text(
        json.dumps(manifest, ensure_ascii=False, indent=2) + "\n", encoding="utf-8"
    )


if __name__ == "__main__":
    main()
