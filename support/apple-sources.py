#!/usr/bin/env python3
"""Verify the selected Apple release and local port ancestry without fetching."""
import argparse
import hashlib
import json
from pathlib import Path
import re
import subprocess

PROJECT = Path(__file__).resolve().parents[1]


def load_lock(path):
    lock = json.loads(path.read_text())
    if not re.fullmatch(
        r"https://github.com/apple-oss-distributions/distribution-macOS/blob/[0-9a-f]{40}/release.json",
        lock["manifest"],
    ):
        raise ValueError("release manifest URL must identify an immutable commit")
    data = (path.parent / lock["manifest_file"]).read_bytes()
    if hashlib.sha256(data).hexdigest() != lock["manifest_sha256"]:
        raise ValueError("Apple release manifest checksum mismatch")
    release = json.loads(data)
    if release["release"] != lock["release"]:
        raise ValueError("selected release differs from Apple's manifest")
    published = {p["project"]: p["tag"] for p in release["projects"]}
    selected = lock["projects"] + lock["deferred_projects"]
    if len({p["project"] for p in selected}) != len(selected):
        raise ValueError("duplicate selected project")
    for entry in selected:
        if published.get(entry["project"]) != entry["tag"]:
            raise ValueError(f"{entry['project']}: tag differs from {lock['release']}")
    return lock


def git(directory, *args):
    return subprocess.run(["git", "-C", str(directory), *args], check=True,
                          text=True, capture_output=True).stdout.strip()


def check_sources(lock, root):
    records = []
    for entry in lock["projects"] + lock["build_support"] + lock["external_projects"] + lock.get("historical_projects", []):
        name, base = entry["project"], entry["commit"]
        directory = root / name
        # An absent submodule must not accidentally resolve to the parent repo.
        if Path(git(directory, "rev-parse", "--show-toplevel")).resolve() != directory.resolve():
            raise ValueError(f"{name}: source repository is missing")
        head = git(directory, "rev-parse", "HEAD")
        if "tag" in entry:
            tag = entry["tag"]
            if git(directory, "rev-parse", f"refs/tags/{tag}^{{commit}}") != base:
                raise ValueError(f"{name}: tag does not resolve to the locked commit")
            if git(directory, "merge-base", base, head) != base:
                raise ValueError(f"{name}: checkout is not based on {tag}")
            nearest = git(directory, "describe", "--tags", "--abbrev=0", "--match", f"{name}-*", head)
            if nearest != tag:
                raise ValueError(f"{name}: checkout selects {nearest}, expected {tag}")
        elif head != base:
            raise ValueError(f"{name}: checkout differs from the locked external commit")
        records.append({**entry, "head": head,
                        "dirty": bool(git(directory, "status", "--porcelain", "--untracked-files=normal"))})
    return records


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--lock", type=Path, default=PROJECT / "support/apple-sources.json")
    parser.add_argument("--root", type=Path, default=PROJECT)
    parser.add_argument("--versions", action="store_true", help="print build versions from the verified manifest")
    parser.add_argument("--json", action="store_true", help="print checked source revisions and dirty status")
    args = parser.parse_args()
    try:
        lock = load_lock(args.lock)
        if args.versions:
            versions = {p["project"]: p["tag"].removeprefix(p["project"] + "-") for p in lock["projects"]}
            print(lock["release"].removeprefix("macOS "), versions["xnu"], versions["dyld"], versions["libpthread"])
            return
        records = check_sources(lock, args.root.resolve())
        if args.json:
            print(json.dumps({"release": lock["release"], "manifest": lock["manifest"],
                              "manifest_sha256": lock["manifest_sha256"], "sources": records}, indent=2))
        else:
            print(f"{lock['release']}: {len(records)} source repositories match the lock (local port commits allowed)")
            for record in records:
                if record["dirty"]:
                    print(f"  {record['project']}: local uncommitted changes")
    except (ValueError, OSError, KeyError, subprocess.CalledProcessError) as error:
        parser.exit(1, f"source lock failed: {error}\n")


if __name__ == "__main__":
    main()
