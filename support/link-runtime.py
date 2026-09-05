#!/usr/bin/env python3
"""Link the probe's source runtime and verify its complete symbol closure.

Temporary TBDs describe real definitions in the source archives, breaking the
normal libSystem dependency cycles at build time. Repeated links retain only
the probe's API and the symbols required by the component initializers. Final
links use the resulting exact export sets; no host libraries or unresolved
dynamic-lookup symbols are accepted.
"""
from pathlib import Path
import argparse
import json
import re
import subprocess

parser = argparse.ArgumentParser(description=__doc__)
parser.add_argument('--profile', choices=['abi', 'console'], default='abi')
parser.add_argument('--consumer', action='append', type=Path, default=[],
                    help='additional combined executable object requiring runtime exports')
args = parser.parse_args()

project = Path(__file__).resolve().parent.parent
source_record = json.loads(subprocess.run(
    ["python3", str(project / "support/apple-sources.py"), "--json"],
    text=True, capture_output=True, check=True).stdout)
deployment = source_record["release"].removeprefix("macOS ")
build = project / "build"
work = build / ("console-runtime-link" if args.profile == "console" else "runtime-link")
work.mkdir(parents=True, exist_ok=True)

components = {
    "kernel": ["libsyscall-full-products/Release/libsystem_kernel.dylib",
               "libsyscall-full-products/Release/libsystem_kernel.a"],
    "platform": ["platform-process/libplatform.a"],
    "pthread": ["pthread-full-products/Release/libpthread.a"],
    "malloc": ["malloc-full-products/Release/libsystem_malloc.dylib"],
    "c": ["libc-full-products/Release/libc.a", "system-runtime/stdio_init.o"],
    "blocks": ["system-runtime/libblocks.a"],
    "dyld": ["libdyld-products/Release/libdyld.dylib"],
}
if args.profile == "console":
    console_objects = json.loads((build / "console/objects.json").read_text())["components"]
    components["info"] = [str(Path(p).relative_to(build)) for p in console_objects["info"]]
    components["c"] += [str(Path(p).relative_to(build)) for p in console_objects["extra"]]
    components["c"] += [str(Path(p).relative_to(build)) for p in console_objects["math"]]
    components["terminal"] = ["session/ncurses/lib/libncursesw.a"]
install = {name: "/usr/lib/system/libsystem_" + name + ".dylib" for name in components}
install["dyld"] = "/usr/lib/system/libdyld.dylib"
aliases = {name: {} for name in components}
for name, filename in (("platform", "libplatform/xcodeconfig/libplatform.aliases"),
                       ("platform", "Libc/xcodescripts/alias.list"),
                       ("c", "Libc/xcodescripts/alias.list"),
                       ("pthread", "libpthread/xcodescripts/pthread.aliases")):
    for line in (project / filename).read_text().splitlines():
        words = line.split("#", 1)[0].split()
        if words:
            original, alias = words
            aliases[name][alias] = original

def run(args):
    return subprocess.run([str(a) for a in args], text=True, capture_output=True, check=True).stdout

def symbols(paths, undefined=False):
    result = set()
    for path in paths:
        for line in run(["xcrun", "nm", "-m", "-g", path]).splitlines():
            if " external " not in line or "private external" in line:
                continue
            if ("(undefined)" in line) != undefined:
                continue
            match = re.search(r" external (?:\[[^\]]*\] )*(\S+)", line)
            if match:
                result.add(match[1])
    return result

definitions = {name: symbols([build / p for p in paths]) for name, paths in components.items()}
for name in components:
    aliases[name] = {alias: original for alias, original in aliases[name].items()
                     if original in definitions[name] and alias not in definitions[name]}
    definitions[name].update(aliases[name])
providers = {}
for name, names in definitions.items():
    for symbol in names:
        providers.setdefault(symbol, name)

def write_tbd(name, names):
    (work / (name + ".tbd")).write_text(
        "--- !tapi-tbd\ntbd-version: 4\ntargets: [ arm64-macos ]\n"
        + "install-name: " + json.dumps(install[name]) + "\n"
        + "current-version: 1\ncompatibility-version: 1\nexports:\n"
        + "  - targets: [ arm64-macos ]\n    symbols: " + json.dumps(sorted(names)) + "\n...\n")

needed = {name: set() for name in components}
def require(names):
    changed = False
    missing = []
    for symbol in names:
        if symbol in ("___dso_handle", "__mh_dylib_header"):
            continue
        owner = providers.get(symbol)
        if owner is None:
            missing.append(symbol)
        elif symbol not in needed[owner]:
            needed[owner].add(symbol)
            changed = True
    if missing:
        raise RuntimeError("Missing source definitions: " + ", ".join(sorted(missing)))
    return changed

require(symbols([build / "userland/abi-probe.o", build / "system-runtime/init.o"], undefined=True))
consumer_imports = set()
for consumer in args.consumer:
    consumer_imports |= symbols([consumer], undefined=True) - symbols([consumer])
require(consumer_imports)
for name in components:
    write_tbd(name, definitions[name])

base = ["xcrun", "ld", "-arch", "arm64", "-dylib", "-platform_version", "macos", deployment, deployment,
        "-dead_strip", "-dead_strip_dylibs", "-no_implicit_dylibs", "-fixup_chains"]

def link(name):
    export_file = work / (name + ".exports")
    export_file.write_text("".join(s + "\n" for s in sorted(needed[name])))
    cmd = base + ["-install_name", install[name], "-o", work / (name + ".dylib"),
                  "-no_inits", "-exported_symbols_list", export_file, "-all_load"]
    for symbol in sorted(needed[name]):
        cmd += ["-u", symbol]
    for alias, original in aliases[name].items():
        if alias in needed[name]:
            cmd += ["-alias", original, alias]
    cmd += [build / p for p in components[name]]
    for other in components:
        if other != name:
            cmd += ["-upward_library", work / (other + ".tbd")]
    result = subprocess.run([str(a) for a in cmd], text=True, capture_output=True)
    (work / (name + ".log")).write_text(result.stdout + result.stderr)
    if result.returncode:
        raise RuntimeError(f"{name} link failed; see {work / (name + '.log')}")

for iteration in range(32):
    changed = False
    for name in components:
        link(name)
        changed |= require(symbols([work / (name + ".dylib")], undefined=True))
    if not changed:
        break
else:
    raise RuntimeError("Runtime dependency closure did not converge")

# Re-link against the actual retained exports, then prove no stub-only symbol
# was needed. This catches missing exports and prevents dangling dependencies.
for name in components:
    write_tbd(name, needed[name])
for name in components:
    link(name)
actual = set().union(*(symbols([work / (name + ".dylib")]) for name in components))
imports = set().union(*(symbols([work / (name + ".dylib")], undefined=True) for name in components))
if imports - actual:
    raise RuntimeError("Unresolved final runtime imports: " + repr(sorted(imports - actual)))

system = work / "libSystem.B.dylib"
cmd = base + ["-install_name", "/usr/lib/libSystem.B.dylib", "-o", system,
              build / "system-runtime/init.o"]
for name in components:
    cmd += ["-reexport_library", work / (name + ".dylib")]
run(cmd)

# Publish only complete artifacts after every link and closure check succeeded.
root = build / ("console-runtime-root" if args.profile == "console" else "runtime-root")
for name in components:
    destination = root / install[name].lstrip("/")
    destination.parent.mkdir(parents=True, exist_ok=True)
    destination.write_bytes((work / (name + ".dylib")).read_bytes())
(root / "usr/lib/libSystem.B.dylib").write_bytes(system.read_bytes())
dyld = root / "usr/lib/dyld"
dyld.write_bytes((build / "dyld-products/Release/dyld").read_bytes())
dyld.chmod(0o755)
(work / "exports.json").write_text(json.dumps({k: sorted(v) for k, v in needed.items()}, indent=2) + "\n")
(work / "sources.json").write_text(json.dumps(source_record, indent=2) + "\n")
print(f"Runtime linked with {len(actual)} exports after {iteration + 1} closure passes")
