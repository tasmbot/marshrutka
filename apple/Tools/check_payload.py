"""Verify the ZIP contains only the release allowlist and no checkout user path."""

import sys
from pathlib import Path

from PyInstaller.archive.readers import CArchiveReader

root = Path(sys.argv[1]) / "Contents"
expected = {
    "Helpers/MarshrutkaAPI",
    "Info.plist",
    "MacOS/MarshrutkaDesktop",
    "Resources/Data-LICENSE.txt",
    "Resources/Marshrutka.icns",
    "Resources/Moscow.json",
    "Resources/ThirdParty.txt",
    "_CodeSignature/CodeResources",
}
actual = {str(entry.relative_to(root)) for entry in root.rglob("*") if entry.is_file()}
if actual != expected:
    raise ValueError(f"Unexpected package contents: {actual ^ expected}")
home = (str(Path.home()) + "/").encode()


def check(name: str, data: bytes | None) -> None:
    if data and (home in data or b"connections.json" in data):
        raise ValueError(f"Private input in {name}")


for item in expected:
    check(item, (root / item).read_bytes())
runtime = CArchiveReader(str(root / "Helpers/MarshrutkaAPI"))
for name in runtime.toc:
    check(name, runtime.extract(name))
code = runtime.open_embedded_archive("PYZ.pyz")
for name in code.toc:
    check(name, code.extract(name, raw=True))
    if name.startswith("marshrutka") and name not in {
        "marshrutka",
        "marshrutka.core",
        "marshrutka.providers",
    }:
        raise ValueError(f"Unexpected backend module {name}")
print("Verified package contents and frozen backend allowlist")
