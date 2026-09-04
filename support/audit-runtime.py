#!/usr/bin/env python3
"""Prove that the probe's Mach-O dependency closure exists as ordinary files."""
import argparse
import hashlib
import json
from pathlib import Path, PurePosixPath
import struct
import subprocess

PROJECT = Path(__file__).resolve().parents[1]
DYLD = "/usr/lib/dyld"
SYSTEM = "/usr/lib/libSystem.B.dylib"
PROBE = "/usr/libexec/abi-probe"
DYLIB_COMMANDS = {0xC, 0x80000018, 0x8000001F, 0x80000023, 0x20}


def read_image(path):
    if not path.is_file() or path.is_symlink() or path.resolve() != path:
        raise ValueError(f"not an ordinary file: {path}")
    data = path.read_bytes()
    if len(data) < 32:
        raise ValueError(f"truncated Mach-O: {path}")
    magic, cpu, subtype, kind, count, size, flags, _ = struct.unpack_from("<8I", data)
    if magic != 0xFEEDFACF or cpu != 0x100000C or subtype != 0:
        raise ValueError(f"expected thin ARM64 (not arm64e) Mach-O: {path}")
    if flags & 0x80000000:
        raise ValueError(f"image is marked as part of a shared cache: {path}")
    if size > len(data) - 32:
        raise ValueError(f"load commands exceed file: {path}")
    offset = 32
    dependencies, loaders, identities = [], [], []
    for _ in range(count):
        if offset + 8 > 32 + size:
            raise ValueError(f"truncated load command: {path}")
        cmd, cmdsize = struct.unpack_from("<II", data, offset)
        if cmdsize < 8 or cmdsize % 8 or offset + cmdsize > 32 + size:
            raise ValueError(f"invalid load command bounds: {path}")
        if cmd in DYLIB_COMMANDS | {0xD, 0xE}:
            minimum = 24 if cmd in DYLIB_COMMANDS | {0xD} else 12
            if cmdsize < minimum:
                raise ValueError(f"truncated dependency command: {path}")
            start = struct.unpack_from("<I", data, offset + 8)[0]
            if not minimum <= start < cmdsize:
                raise ValueError(f"invalid dependency string offset: {path}")
            end = data.find(b"\0", offset + start, offset + cmdsize)
            if end < 0:
                raise ValueError(f"unterminated dependency: {path}")
            name = data[offset + start:end].decode()
            destination = loaders if cmd == 0xE else identities if cmd == 0xD else dependencies
            destination.append(name)
        offset += cmdsize
    if offset != 32 + size:
        raise ValueError(f"load command count/size mismatch: {path}")
    undefined = subprocess.run(["xcrun", "nm", "-m", "-u", str(path)],
                               check=True, capture_output=True, text=True).stdout
    if "dynamically looked up" in undefined or "flat namespace" in undefined:
        raise ValueError(f"unresolved dynamic-lookup import: {path}")
    if kind == 7 and undefined.strip():
        raise ValueError(f"dyld must have no undefined imports: {path}")
    return {"kind": kind, "dependencies": dependencies, "loaders": loaders,
            "identities": identities, "sha256": hashlib.sha256(data).hexdigest()}


def audit(root, probe, executables=None):
    entries = {name: root / name.lstrip('/') for name in executables} if executables else {PROBE: probe}
    for path in root.rglob("*"):
        if path.name.startswith("dyld_shared_cache") or path.suffix == ".tbd":
            raise ValueError(f"cache or link-only stub in runtime root: {path}")
    records = {}
    pending = [DYLD, *entries]
    while pending:
        name = pending.pop()
        if name in records:
            continue
        if not name.startswith("/") or str(PurePosixPath(name)) != name or ".." in PurePosixPath(name).parts:
            raise ValueError(f"dependency requires path search outside the RAM disk: {name}")
        path = entries.get(name, root / name.lstrip("/"))
        image = read_image(path)
        if name in entries:
            if image["kind"] != 2 or image["loaders"] != [DYLD] or image["dependencies"] != [SYSTEM]:
                raise ValueError(f"{name} must load /usr/lib/dyld and depend only on libSystem")
        elif name == DYLD:
            if image["kind"] != 7 or image["dependencies"] or image["loaders"]:
                raise ValueError("dyld must be a self-contained MH_DYLINKER")
        elif image["kind"] != 6 or image["identities"] != [name] or image["loaders"]:
            raise ValueError(f"invalid ordinary dylib/install name: {name}")
        records[name] = image
        pending.extend(image["dependencies"])
    staged_dylibs = {"/" + str(p.relative_to(root)) for p in root.rglob("*.dylib")}
    required_dylibs = set(records) - {DYLD, *entries}
    if staged_dylibs != required_dylibs:
        raise ValueError(f"unreferenced dylibs in root: {sorted(staged_dylibs - required_dylibs)}")
    if any("dispatch" in name for name in records):
        raise ValueError("userspace libdispatch is outside the initial runtime profile")
    return records


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--root", type=Path, default=PROJECT / "build/runtime-root")
    parser.add_argument("--probe", type=Path, default=PROJECT / "build/userland/abi-probe")
    parser.add_argument("--executable", action="append", help="guest executable path; replaces the ABI probe entry")
    parser.add_argument("--report", type=Path, default=PROJECT / "build/runtime-audit.json")
    args = parser.parse_args()
    try:
        records = audit(args.root.resolve(), args.probe.absolute(), args.executable)
        args.report.parent.mkdir(parents=True, exist_ok=True)
        args.report.write_text(json.dumps({"root": str(args.root.resolve()), "images": records}, indent=2) + "\n")
        print(f"Runtime file closure PASS: {len(records)} ARM64 files; static dyld; no shared cache or host paths")
    except (ValueError, OSError, subprocess.CalledProcessError) as error:
        parser.exit(1, f"runtime audit failed: {error}\n")


if __name__ == "__main__":
    main()
