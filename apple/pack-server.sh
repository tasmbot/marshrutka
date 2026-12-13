#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
build="$PWD/apple/.build/release-tools"
python="$build/venv/bin/python"
[[ -x "$python" ]] || { echo "See docs/apple/RELEASE.md (build dependencies)"; exit 1; }
scratch=$(mktemp -d "$build/pyinstaller.XXXXXX")
"$python" -m PyInstaller --onefile --console --noupx --target-arch arm64 \
    --name MarshrutkaAPI --paths "$PWD" --specpath "$scratch" --workpath "$scratch/work" \
    --log-level WARN --distpath "$scratch/dist" --exclude-module tkinter \
    --exclude-module setuptools --exclude-module pytest --exclude-module httpx \
    --collect-submodules opentelemetry --copy-metadata opentelemetry-api --exclude-module holidays --exclude-module IPython \
    apple/Tools/desktop_api.py
codesign --verify --strict "$scratch/dist/MarshrutkaAPI"
cp "$scratch/dist/MarshrutkaAPI" "$build/MarshrutkaAPI"
echo "Backend: $build/MarshrutkaAPI"
