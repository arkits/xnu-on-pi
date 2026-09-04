#!/usr/bin/env python3
"""Negative checks for release mixing and incomplete/cache-backed runtime roots.

Run after building the runtime. Fixtures live in temporary directories; the
source checkouts and published runtime are never changed by these checks.
"""
import importlib.util
import json
from pathlib import Path
import shutil
import sys
import tempfile
import unittest

sys.dont_write_bytecode = True
PROJECT = Path(__file__).resolve().parents[1]


def load_module(filename):
    spec = importlib.util.spec_from_file_location(filename, PROJECT / "support" / (filename + ".py"))
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


sources = load_module("apple-sources")
runtime = load_module("audit-runtime")


class ReleaseChecks(unittest.TestCase):
    def test_mixed_release_tag(self):
        with tempfile.TemporaryDirectory() as directory:
            path = Path(directory) / "lock.json"
            lock = json.loads((PROJECT / "support/apple-sources.json").read_text())
            lock["manifest_file"] = str(PROJECT / "support/apple-release.json")
            next(p for p in lock["projects"] if p["project"] == "dyld")["tag"] = "dyld-1323.3"
            path.write_text(json.dumps(lock))
            with self.assertRaisesRegex(ValueError, "tag differs"):
                sources.load_lock(path)

    def test_altered_manifest(self):
        with tempfile.TemporaryDirectory() as directory:
            path = Path(directory)
            lock = json.loads((PROJECT / "support/apple-sources.json").read_text())
            (path / lock["manifest_file"]).write_text("{}")
            (path / "lock.json").write_text(json.dumps(lock))
            with self.assertRaisesRegex(ValueError, "checksum mismatch"):
                sources.load_lock(path / "lock.json")

    def test_newer_checkout_with_locked_ancestor(self):
        # A later release may contain the locked base; ancestry alone is not
        # sufficient. Build this history in a disposable repository.
        with tempfile.TemporaryDirectory() as temporary:
            root = Path(temporary).resolve()
            directory = root / "fixture"
            directory.mkdir()
            sources.git(directory, "init", "-q")
            commit = ["-c", "user.name=Runtime Fixture", "-c", "user.email=fixture@example.invalid",
                      "-c", "commit.gpgsign=false", "commit", "-q", "--allow-empty", "-m", "fixture"]
            sources.git(directory, *commit)
            sources.git(directory, "tag", "fixture-1")
            base = sources.git(directory, "rev-parse", "HEAD")
            sources.git(directory, *commit)
            sources.git(directory, "tag", "fixture-2")
            old = {"project": "fixture", "tag": "fixture-1", "commit": base}
            with self.assertRaisesRegex(ValueError, "checkout selects"):
                sources.check_sources({"projects": [old], "build_support": [], "external_projects": []}, root)


class FileClosureChecks(unittest.TestCase):
    def setUp(self):
        self.temporary = tempfile.TemporaryDirectory()
        self.addCleanup(self.temporary.cleanup)
        self.root = Path(self.temporary.name).resolve() / "root"
        shutil.copytree(PROJECT / "build/runtime-root", self.root)
        self.probe = PROJECT / "build/userland/abi-probe"

    def test_missing_transitive_library(self):
        (self.root / "usr/lib/system/libsystem_pthread.dylib").unlink()
        with self.assertRaisesRegex(ValueError, "not an ordinary file"):
            runtime.audit(self.root, self.probe)

    def test_shared_cache_in_staging_tree(self):
        (self.root / "dyld_shared_cache_arm64").write_bytes(b"cache fixture")
        with self.assertRaisesRegex(ValueError, "cache or link-only stub"):
            runtime.audit(self.root, self.probe)

    def test_library_symlink_to_host(self):
        path = self.root / "usr/lib/system/libsystem_c.dylib"
        path.unlink()
        path.symlink_to("/usr/lib/libSystem.B.dylib")
        with self.assertRaisesRegex(ValueError, "not an ordinary file"):
            runtime.audit(self.root, self.probe)

    def test_host_library_dependency(self):
        path = self.root / "usr/lib/libSystem.B.dylib"
        data = path.read_bytes()
        before = b"/usr/lib/system/libsystem_c.dylib"
        after = b"/opt/lib/system/libsystem_c.dylib"
        self.assertIn(before, data)
        path.write_bytes(data.replace(before, after))
        with self.assertRaisesRegex(ValueError, "not an ordinary file"):
            runtime.audit(self.root, self.probe)


if __name__ == "__main__":
    unittest.main()
