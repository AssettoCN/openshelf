#!/usr/bin/env python3
"""Build the standard OpenShelf companion ZIP using the packaged inventory."""

import argparse
import configparser
import hashlib
import io
from pathlib import Path
import re
import stat
import zipfile


ROOT = Path(__file__).resolve().parents[1]
APP = Path("apps/lua/openshelf")
APP_PREFIX = APP.as_posix()
INVENTORY = "companion-files.txt"
REQUIRED = {
    "LICENSE", "README.md", INVENTORY, "defaults.json", "icon.png", "manifest.ini", "openshelf.lua",
    "lib/icons.lua",
}
LIB_NAME = re.compile(r"[a-z_][a-z0-9_]*\.lua")
ENTRY_NAME = re.compile(
    re.escape(APP_PREFIX) + r"/(?:lib/[a-z_][a-z0-9_]*\.lua|[A-Za-z0-9][A-Za-z0-9_.-]*)"
)
CORE_VERSION = r"(?:0|[1-9][0-9]*)"
IDENTIFIERS = r"[0-9A-Za-z-]+(?:\.[0-9A-Za-z-]+)*"
VERSION = re.compile(
    rf"{CORE_VERSION}\.{CORE_VERSION}\.{CORE_VERSION}(?:-({IDENTIFIERS}))?(?:\+{IDENTIFIERS})?"
)


def read_version(app: Path) -> str:
    manifest = configparser.ConfigParser(interpolation=None)
    manifest.read_string((app / "manifest.ini").read_text(encoding="utf-8"))
    version = manifest["ABOUT"]["VERSION"].strip()
    match = VERSION.fullmatch(version)
    if not match or any(
        item.isdigit() and len(item) > 1 and item.startswith("0")
        for item in (match[1] or "").split(".")
    ):
        raise ValueError(f"invalid companion SemVer: {version!r}")
    return version


def read_inventory(app: Path) -> list[str]:
    names = [line for line in (app / INVENTORY).read_text(encoding="utf-8").splitlines() if line]
    if any(not ENTRY_NAME.fullmatch(name) for name in names):
        raise ValueError("inventory contains an unsafe path")
    if len(names) != len({name.casefold() for name in names}):
        raise ValueError("inventory contains a duplicate path")
    library = app / "lib"
    if library.is_symlink() or not library.is_dir():
        raise ValueError("lib must be a regular directory")
    lua_files = list(library.glob("*.lua"))
    if any(not LIB_NAME.fullmatch(file.name) for file in lua_files):
        raise ValueError("lib contains an invalid Lua module filename")
    library_files = {f"lib/{file.name}" for file in lua_files}
    expected = {f"{APP_PREFIX}/{name}" for name in REQUIRED | library_files}
    if set(names) != expected:
        missing = sorted(expected - set(names))
        unexpected = sorted(set(names) - expected)
        raise ValueError(f"inventory differs from companion runtime files (missing={missing}, unexpected={unexpected})")
    return sorted(names)


def archive_bytes(app: Path, names: list[str]) -> bytes:
    buffer = io.BytesIO()
    with zipfile.ZipFile(buffer, "w") as archive:
        for name in names:
            source = ROOT / name
            if source.is_symlink() or not source.is_file() or not source.resolve().is_relative_to(app.resolve()):
                raise ValueError(f"inventory entry must be a regular companion file: {name}")
            entry = zipfile.ZipInfo(name, date_time=(1980, 1, 1, 0, 0, 0))
            entry.create_system = 3
            entry.external_attr = (stat.S_IFREG | 0o644) << 16
            archive.writestr(entry, source.read_bytes(), compress_type=zipfile.ZIP_STORED)
    with zipfile.ZipFile(buffer) as archive:
        if archive.namelist() != names or archive.testzip() is not None:
            raise ValueError("companion ZIP failed inventory or integrity verification")
    return buffer.getvalue()


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--output-dir", type=Path, default=ROOT / "dist")
    args = parser.parse_args()
    app = ROOT / APP
    try:
        version = read_version(app)
        if (app / "LICENSE").read_bytes() != (ROOT / "LICENSE").read_bytes():
            raise ValueError("companion LICENSE differs from the repository LICENSE")
        names = read_inventory(app)
        data = archive_bytes(app, names)
        args.output_dir.mkdir(parents=True, exist_ok=True)
        destination = args.output_dir / f"openshelf-{version}.zip"
        destination.write_bytes(data)
    except (OSError, ValueError, KeyError, configparser.Error, zipfile.BadZipFile) as error:
        parser.exit(1, f"Build failed: {error}\n")
    print(f"{destination} ({len(names)} files, {len(data)} bytes)")
    print(f"SHA-256 {hashlib.sha256(data).hexdigest()}")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
