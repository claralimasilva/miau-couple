#!/usr/bin/env python3
"""Capture/verify the pinned formatter's tracked source tree and dependency checksums without updating refs."""
import argparse
import hashlib
import json
import os
import pathlib
import re
import subprocess
import tempfile


def run(*args, env=None):
    return subprocess.check_output(args, env=env)


def names(*args):
    return [p.decode("utf-8") for p in run("git", *args, "-z").split(b"\0") if p]


# This application lock was generated without pub.dev content hashes. Pub
# may supply them while resolving the *same* package versions. Every other
# byte, including SDK constraints, is immutable during this QA run.
LOCK = "pubspec.lock"
HOSTED_BLOCK = re.compile(
    rb"(?m)^  ([a-z][a-z0-9_]*):\n"
    rb"    dependency: (?:transitive|\"direct main\"|\"direct dev\")\n"
    rb"    description:\n"
    rb"      name: \1\n"
    rb"(?:(?:      sha256: [^\n]+\n)?      url: \"https://pub.dev\"\n)"
    rb"(?:      sha256: [^\n]+\n)?"
    rb"    source: hosted\n"
    rb"    version: \"([0-9]+\.[0-9]+\.[0-9]+)\"\n"
)
HASH_LINE = re.compile(rb"(?m)^      sha256: (?:\"([0-9a-f]{64})\"|([0-9a-f]{64}))\n")


def hosted_blocks(data):
    blocks = {}
    for match in HOSTED_BLOCK.finditer(data):
        name, version = (value.decode("ascii") for value in match.groups())
        if name in blocks:
            raise SystemExit(f"Duplicate hosted lock package: {name}")
        block = match.group()
        hashes = list(HASH_LINE.finditer(block))
        if len(hashes) > 1 or block.count(b"      sha256: ") != len(hashes):
            raise SystemExit(f"Malformed hosted lock checksum: {name}")
        sha = (hashes[0].group(1) or hashes[0].group(2)).decode("ascii") if hashes else None
        blocks[name] = (version, block, sha)
    if len(blocks) != data.count(b"    source: hosted\n"):
        raise SystemExit("Unexpected hosted lock record syntax")
    return blocks


def validate_lock(before, after, cache):
    old = hosted_blocks(before)
    new = hosted_blocks(after)
    if old.keys() != new.keys() or not old:
        raise SystemExit("Hosted lock package set changed")
    # Strip only newly supplied, validated checksum lines from matching records.
    # This leaves every other byte unchanged, including pre-existing checksums.
    restored = after
    added = 0
    for name, (version, block, sha) in new.items():
        old_version, old_block, old_sha = old[name]
        if version != old_version:
            raise SystemExit(f"Hosted lock package version changed: {name}")
        if old_sha is not None and block != old_block:
            raise SystemExit(f"Existing hosted lock record changed: {name}")
        if sha is None:
            raise SystemExit(f"Missing hosted lock checksum: {name}")
        hash_file = cache / "hosted-hashes" / "pub.dev" / f"{name}-{version}.sha256"
        if not hash_file.is_file() or hash_file.is_symlink():
            raise SystemExit(f"Missing pub cache checksum: {name}")
        if hash_file.read_text(encoding="ascii").strip() != sha:
            raise SystemExit(f"Pub cache checksum mismatch: {name}")
        if old_sha is None:
            restored = restored.replace(block, HASH_LINE.sub(b"", block), 1)
            added += 1
    if restored != before:
        raise SystemExit("Non-checksum lock bytes changed")
    return added


def lock_evidence():
    file = pathlib.Path(LOCK)
    if file.is_symlink() or not file.is_file() or file.stat().st_size > 128 * 1024:
        raise SystemExit("Missing, oversized or non-regular dependency lock")
    before = run("git", "show", f"HEAD:{LOCK}")
    after = file.read_bytes()
    cache = pathlib.Path(os.environ["PUB_CACHE"])
    return before, after, validate_lock(before, after, cache)


def formatting_paths(allow_formatting=True):
    if run("git", "diff", "--cached", "--name-only", "-z"):
        raise SystemExit("Unexpected staged source changes")
    if run("git", "diff", "--summary"):
        raise SystemExit("Unexpected tracked file mode, addition or removal")
    changed = names("diff", "--name-only")
    for path in changed:
        if path == LOCK:
            continue
        if not allow_formatting or not path.startswith(("lib/", "test/")) or not path.endswith(".dart"):
            raise SystemExit(f"Unexpected tracked source change: {path}")
    lock_evidence()
    for path in names("ls-files", "--others", "--exclude-standard"):
        if path.startswith(("lib/", "test/")):
            raise SystemExit(f"Unexpected untracked source: {path}")
    return changed


def source_manifest():
    root = pathlib.Path.cwd()
    result = {}
    for path in sorted(names("ls-files")):
        file = root / path
        if file.is_symlink():
            data = os.readlink(file).encode("utf-8")
            kind = "symlink"
        else:
            data = file.read_bytes()
            kind = "file"
        result[path] = {"sha256": hashlib.sha256(data).hexdigest(), "bytes": len(data), "kind": kind}
    return result


def formatted_tree():
    with tempfile.TemporaryDirectory() as work:
        env = {**os.environ, "GIT_INDEX_FILE": str(pathlib.Path(work) / "index")}
        run("git", "read-tree", "HEAD", env=env)
        run("git", "add", "--", "lib", "test", LOCK, env=env)
        return run("git", "write-tree", env=env).decode().strip()


def snapshot():
    formatting_paths()
    return {
        "commit": run("git", "rev-parse", "HEAD").decode().strip(),
        "formatted_tree": formatted_tree(),
        "tracked": source_manifest(),
        "dependency_lock_sha256": hashlib.sha256(pathlib.Path("pubspec.lock").read_bytes()).hexdigest(),
    }


def main():
    parser = argparse.ArgumentParser()
    mode = parser.add_mutually_exclusive_group(required=True)
    mode.add_argument("--pre-format", type=pathlib.Path)
    mode.add_argument("--capture", type=pathlib.Path)
    mode.add_argument("--verify", type=pathlib.Path)
    args = parser.parse_args()
    if args.pre_format:
        out = args.pre_format
        out.mkdir(parents=True, exist_ok=True)
        # Names and statuses only for unexpected paths: do not publish arbitrary
        # generated file contents. Validated public dependency metadata is safe.
        status = run("git", "status", "--short", "--untracked-files=no")
        (out / "after-pub-status.txt").write_bytes(status)
        print("Tracked status after pub get:", status.decode("utf-8", errors="replace"))
        formatting_paths(allow_formatting=False)
        before, after, added = lock_evidence()
        (out / "pubspec.lock.before").write_bytes(before)
        (out / "pubspec.lock.after").write_bytes(after)
        (out / "pub-get-lock.patch").write_bytes(run("git", "diff", "--binary", "--", LOCK))
        print(f"Verified {added} newly supplied pub.dev checksums; versions unchanged")
    elif args.capture:
        out = args.capture
        out.mkdir(parents=True, exist_ok=True)
        evidence = snapshot()
        if (out / "pubspec.lock.after").read_bytes() != pathlib.Path(LOCK).read_bytes():
            raise SystemExit("Dependency lock changed after pre-format validation")
        (out / "source-manifest.json").write_text(json.dumps(evidence, indent=2, sort_keys=True) + "\n")
        (out / "dart-format.patch").write_bytes(run("git", "diff", "--binary", "--", "lib", "test"))
        (out / "pubspec.lock").write_bytes(pathlib.Path("pubspec.lock").read_bytes())
        print("Formatted source tree:", evidence["formatted_tree"])
    else:
        before = json.loads((args.verify / "source-manifest.json").read_text())
        if snapshot() != before:
            raise SystemExit("Tracked formatted source changed after capture")
        print("Verified exact captured formatted source tree:", before["formatted_tree"])


if __name__ == "__main__":
    main()
