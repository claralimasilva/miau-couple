#!/usr/bin/env python3
"""Synthetic test for strict pub lock normalization and formatted-tree evidence."""
import hashlib
import json
import os
import pathlib
import re
import runpy
import subprocess
import sys
import tempfile
import unittest

SCRIPT = pathlib.Path(__file__).with_name("shared-test-source-evidence.py")
POLICY = runpy.run_path(str(SCRIPT))
BEFORE = (SCRIPT.parent.parent / "pubspec.lock").read_bytes()
BLOCK = POLICY["HOSTED_BLOCK"]
validate_lock = POLICY["validate_lock"]


class SourceEvidenceTest(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory()
        self.addCleanup(self.temp.cleanup)
        self.root = pathlib.Path(self.temp.name)
        self.cache = self.root / "cache"
        self.hashes = self.cache / "hosted-hashes" / "pub.dev"
        self.hashes.mkdir(parents=True)
        self.checksums = {}

        def add_hash(match):
            name, version = [value.decode("ascii") for value in match.groups()]
            checksum = hashlib.sha256(name.encode()).hexdigest()
            self.checksums[name] = (version, checksum)
            (self.hashes / f"{name}-{version}.sha256").write_text(checksum + "\n")
            # Test both quoted and bare hashes. Preserve already locked hashes.
            line = f'      sha256: "{checksum}"\n'.encode()
            block = match.group()
            if b"      sha256: " in block:
                existing = POLICY["HASH_LINE"].search(block)
                checksum = (existing.group(1) or existing.group(2)).decode()
                self.checksums[name] = (version, checksum)
                (self.hashes / f"{name}-{version}.sha256").write_text(checksum + "\n")
                return block
            return block.replace(b'      url: "https://pub.dev"\n',
                                 line + b'      url: "https://pub.dev"\n')

        self.after = BLOCK.sub(add_hash, BEFORE)
        self.assertTrue(self.checksums)
        self.env = {**os.environ, "PUB_CACHE": str(self.cache)}
        self.repo = self.root / "repository"
        self.repo.mkdir()

    def git(self, *args):
        return subprocess.check_output(["git", "-C", str(self.repo), *args])

    def command(self, mode):
        return subprocess.run([sys.executable, str(SCRIPT), mode, "evidence"],
                              cwd=self.repo, env=self.env, capture_output=True)

    def init_repo(self):
        self.git("init", "-q")
        self.git("config", "user.name", "Synthetic QA")
        self.git("config", "user.email", "qa@example.invalid")
        for parent in ("lib", "test"):
            (self.repo / parent).mkdir()
            (self.repo / parent / "fixture.dart").write_text("void main() {}\n")
        (self.repo / "README.md").write_text("synthetic\n")
        (self.repo / "pubspec.lock").write_bytes(BEFORE)
        self.git("add", ".")
        self.git("commit", "-qm", "fixture")
        (self.repo / "pubspec.lock").write_bytes(self.after)

    def test_exact_checksum_additions(self):
        expected = self.after.count(b"      sha256: ") - BEFORE.count(b"      sha256: ")
        self.assertEqual(validate_lock(BEFORE, self.after, self.cache), expected)

    def test_bare_hash(self):
        bare = re.sub(rb'(?m)^      sha256: "([0-9a-f]{64})"\n',
                      rb'      sha256: \1' + b'\n', self.after, count=1)
        self.assertGreater(validate_lock(BEFORE, bare, self.cache), 0)

    def test_missing_and_wrong_checksum(self):
        _, (version, sha) = next(iter(self.checksums.items()))
        line = f'      sha256: "{sha}"\n'.encode()
        for rejected in (self.after.replace(line, b"", 1),
                         self.after.replace(sha.encode(), b"0" * 64, 1),
                         self.after.replace(sha.encode(), b"not-a-hash", 1),
                         self.after.replace(line, line + line, 1)):
            with self.subTest(version=version, rejected=rejected[:50]):
                with self.assertRaises(SystemExit):
                    validate_lock(BEFORE, rejected, self.cache)

    def test_missing_cache_checksum(self):
        name, (version, _) = next(iter(self.checksums.items()))
        (self.hashes / f"{name}-{version}.sha256").unlink()
        with self.assertRaises(SystemExit):
            validate_lock(BEFORE, self.after, self.cache)

    def test_preserve_prior_checksum(self):
        name, (version, sha) = next(iter(self.checksums.items()))
        baseline_with_hash = self.after
        new_sha = "0" * 64
        (self.hashes / f"{name}-{version}.sha256").write_text(new_sha)
        with self.assertRaises(SystemExit):
            validate_lock(baseline_with_hash,
                          self.after.replace(sha.encode(), new_sha.encode(), 1), self.cache)
        with self.assertRaises(SystemExit):
            validate_lock(baseline_with_hash,
                          self.after.replace(f'      sha256: "{sha}"\n'.encode(), b"", 1),
                          self.cache)

    def test_reject_version_url_sdk_and_unexpected_bytes(self):
        _, (version, _) = next(iter(self.checksums.items()))
        for rejected in (
            self.after.replace(f'version: "{version}"'.encode(), b'version: "99.0.0"', 1),
            self.after.replace(b"https://pub.dev", b"https://example.invalid", 1),
            self.after.replace(b"  dart:", b"  fake-dart:", 1),
            self.after + b"# unexpected\n",
        ):
            with self.assertRaises(SystemExit):
                validate_lock(BEFORE, rejected, self.cache)

    def test_capture_and_verify_exact_tree(self):
        self.init_repo()
        result = self.command("--pre-format")
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual((self.repo / "evidence/pubspec.lock.before").read_bytes(), BEFORE)
        self.assertEqual((self.repo / "evidence/pubspec.lock.after").read_bytes(), self.after)
        (self.repo / "lib/fixture.dart").write_text("void main() {\n}\n")
        result = self.command("--capture")
        self.assertEqual(result.returncode, 0, result.stderr)
        evidence = json.loads((self.repo / "evidence/source-manifest.json").read_text())
        self.assertEqual(evidence["dependency_lock_sha256"],
                         hashlib.sha256(self.after).hexdigest())
        self.assertEqual(self.git("show", evidence["formatted_tree"] + ":pubspec.lock"),
                         self.after)
        self.assertEqual(self.command("--verify").returncode, 0)
        self.assertEqual(self.git("diff", "--cached", "--name-only"), b"")
        (self.repo / "lib/fixture.dart").write_text("void main() { print(0); }\n")
        self.assertNotEqual(self.command("--verify").returncode, 0)

    def test_reject_non_formatter_changes_and_diagnose(self):
        self.init_repo()
        (self.repo / "README.md").write_text("unexpected\n")
        self.assertNotEqual(self.command("--pre-format").returncode, 0)
        self.assertIn(b"README.md", (self.repo / "evidence/after-pub-status.txt").read_bytes())
        self.git("restore", "README.md")
        (self.repo / "lib/fixture.dart").write_text("unexpected before formatter\n")
        self.assertNotEqual(self.command("--pre-format").returncode, 0)
        self.git("restore", "lib/fixture.dart")
        (self.repo / "lib/extra.dart").write_text("unexpected untracked\n")
        self.assertNotEqual(self.command("--pre-format").returncode, 0)


if __name__ == "__main__":
    unittest.main()
