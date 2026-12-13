#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
py="${PYTHON:-/Library/Frameworks/Python.framework/Versions/3.12/bin/python3.12}"
"$py" -c 'import platform,sys; assert sys.version_info[:3]==(3,12,10) and platform.machine()=="arm64", "Use CPython 3.12.10 for arm64"'
for kind in build test; do
    case "$kind" in
      build) virtual=apple/.build/release-tools/venv ;;
      test) virtual=apple/.build/test-tools/venv ;;
    esac
    if [[ ! -x "$virtual/bin/python" ]]; then uv venv --python "$py" "$virtual"; fi
    uv pip sync --strict --python "$virtual/bin/python" "requirements-$kind.txt"
done
