#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
bin=apple/.build/test-tools/venv/bin
"$bin/ruff" check apple/Tools marshrutka
"$bin/ruff" format --check --line-length 100 apple/Tools marshrutka
"$bin/python" -m pytest -q apple/Tools/test_desktop_api.py
swift test --package-path apple
