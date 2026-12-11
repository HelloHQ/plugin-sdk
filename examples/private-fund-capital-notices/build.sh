#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")"
"${PYTHON:-python3}" bundle.py plugin.py
"${PYTHON:-python3}" -c 'from pathlib import Path; compile(Path("plugin.py").read_text(), "plugin.py", "exec")'
