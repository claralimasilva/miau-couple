#!/usr/bin/env python3
"""Capture/verify the pinned formatter's tracked source tree without updating refs."""
import argparse
import hashlib
import json
import os
import pathlib
import subprocess
import tempfile


def run(*args, env=None):
    return subprocess.check_output(args, env=env)


def names(*args):
    return [p.decode("utf-8") for p in run("git", *args, "-z").split(b"\0") if p]


def formatting_paths():
    if run("git", "diff", "--cached", "--name-only", "-z"):
        raise SystemExit("Unexpected staged source changes")
    changed = names("diff", "--name-only")
    for path in changed:
        if not path.startswith(("lib/", "test/")) or not path.endswith(".dart"):
            raise SystemExit(f"Non-formatter tracked change: {path}")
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
        run("git", "add", "--", "lib", "test", env=env)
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
    mode.add_argument("--capture", type=pathlib.Path)
    mode.add_argument("--verify", type=pathlib.Path)
    args = parser.parse_args()
    if args.capture:
        out = args.capture
        out.mkdir(parents=True, exist_ok=True)
        evidence = snapshot()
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
