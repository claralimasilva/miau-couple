#!/usr/bin/env python3
"""Fail closed before the isolated shared-test Android build."""
import argparse
import os

EXPECTED = {
    "GITHUB_ACTIONS": "true",
    "GITHUB_REPOSITORY": "claralimasilva/miau-couple",
    "GITHUB_REF": "refs/heads/retomada/android-mvp",
    "GITHUB_WORKFLOW": "Android MVP QA and isolated APK",
    "MIAU_COUPLE_OFFICIAL": "false",
    "MIAU_COUPLE_SHARED_TEST": "true",
}


def allowed(env):
    return all(env.get(key) == value for key, value in EXPECTED.items())


def self_test():
    assert allowed(EXPECTED)
    checks = 1
    for key in EXPECTED:
        assert not allowed({**EXPECTED, key: "unexpected"})
        assert not allowed({k: v for k, v in EXPECTED.items() if k != key})
        checks += 2
    assert not allowed({**EXPECTED, "GITHUB_REF": "refs/heads/main"})
    assert not allowed({**EXPECTED, "MIAU_COUPLE_OFFICIAL": "true"})
    assert not allowed({**EXPECTED, "MIAU_COUPLE_SHARED_TEST": "false"})
    print(f"Isolated shared-test environment policy: {checks + 3} synthetic checks passed.")


def main():
    parser = argparse.ArgumentParser()
    mode = parser.add_mutually_exclusive_group(required=True)
    mode.add_argument("--self-test", action="store_true")
    mode.add_argument("--verify-env", action="store_true")
    args = parser.parse_args()
    if args.self_test:
        self_test()
    elif not allowed(os.environ):
        raise SystemExit("Shared-test build environment refused")
    else:
        print("Verified isolated shared-test build environment.")


if __name__ == "__main__":
    main()
