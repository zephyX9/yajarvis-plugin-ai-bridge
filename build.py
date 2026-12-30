#!/usr/bin/env python3
"""Сборка AI API Bridge: пересобирает plugin.json, упаковывает jarvis-plugin.zip и SHA256SUMS.

    python build.py                                       # универсальная сборка
    python build.py --hosts api.anthropic.com api.openai.com generativelanguage.googleapis.com openrouter.ai  # только перечисленные адреса (плюс домашняя сеть)

Аргументы передаются в gen_manifest.py.
"""
import hashlib
import pathlib
import subprocess
import sys
import zipfile

ROOT = pathlib.Path(__file__).resolve().parent
PLUGIN = ROOT / "plugin"
DIST = ROOT / "dist"
PACKAGE_FILES = ("plugin.json", "main.lua", "icon.svg")
ZIP_TIME = (2026, 1, 1, 0, 0, 0)


def pack() -> pathlib.Path:
    DIST.mkdir(exist_ok=True)
    archive = DIST / "jarvis-plugin.zip"
    with zipfile.ZipFile(archive, "w", zipfile.ZIP_DEFLATED) as zf:
        for name in PACKAGE_FILES:
            path = PLUGIN / name
            if not path.is_file():
                continue
            info = zipfile.ZipInfo(name, date_time=ZIP_TIME)
            info.compress_type = zipfile.ZIP_DEFLATED
            info.external_attr = 0o644 << 16
            zf.writestr(info, path.read_bytes())
    return archive


def main() -> int:
    subprocess.run([sys.executable, str(ROOT / "gen_manifest.py"), *sys.argv[1:]], check=True)
    archive = pack()
    digest = hashlib.sha256(archive.read_bytes()).hexdigest()
    (DIST / "SHA256SUMS").write_bytes(f"{digest}  {archive.name}\n".encode("utf-8"))
    print(f"Готово: {archive.relative_to(ROOT)} ({archive.stat().st_size} байт)")
    print(f"SHA256: {digest}")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
