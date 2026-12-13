"""Collect redistribution notices from the isolated release environment."""

import ssl
import sys
from importlib.metadata import distributions
from pathlib import Path

target = Path(sys.argv[1])
with target.open("w", encoding="utf-8") as out:
    print("Python", sys.version.split()[0], file=out)
    print((Path(sys.base_prefix) / "lib/python3.12/LICENSE.txt").read_text(), file=out)
    print(ssl.OPENSSL_VERSION, file=out)
    print("Copyright The OpenSSL Project Authors. Licensed under Apache License 2.0.", file=out)
    print("https://www.openssl.org/source/license.html (Apache license text below)", file=out)
    print("Runtime and build components, including the PyInstaller bootloader exception:", file=out)
    for dist in sorted(distributions(), key=lambda item: item.name.lower()):
        print("\n\n", dist.name, dist.version, file=out)
        for file in dist.files or []:
            if ".dist-info/" in str(file) and file.name.lower().startswith(
                ("license", "licence", "copying", "notice", "authors")
            ):
                print(file.locate().read_text(errors="replace"), file=out)
