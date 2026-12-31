#!/usr/bin/env python3
"""Strict SDK floor verification for the isolated shared Couple test APK."""
import argparse
import pathlib
import xml.etree.ElementTree as ET

PACKAGE = "br.com.miauapps.miau_couple.teste.shared"
ANDROID = "{http://schemas.android.com/apk/res/android}"
MAX_MANIFEST_BYTES = 1024 * 1024


def verify_manifest(data, report=print):
    if len(data) > MAX_MANIFEST_BYTES:
        raise ValueError("Packaged manifest exceeds the inspection limit")
    try:
        root = ET.fromstring(data)
    except ET.ParseError as exc:
        raise ValueError("Cannot parse packaged manifest XML") from exc
    if root.tag != "manifest" or root.get("package") != PACKAGE:
        raise ValueError("Packaged manifest is not the isolated shared test app")
    sdk = [node for node in root.iter() if node.tag.split("}")[-1] == "uses-sdk"]
    if len(sdk) != 1 or sdk[0].tag != "uses-sdk" or sdk[0] not in list(root):
        raise ValueError("Expected exactly one direct, unambiguous uses-sdk element")
    sdk = sdk[0]
    values = []
    for name in ("minSdkVersion", "targetSdkVersion"):
        candidates = [key for key in sdk.attrib if key.split("}")[-1] == name]
        if candidates != [ANDROID + name]:
            raise ValueError(f"Missing or ambiguous packaged {name}")
        values.append(sdk.attrib[ANDROID + name])
    # repr makes even unexpected values safe to diagnose on a single CI line.
    report(f"Packaged minSdkVersion={values[0]!r}, targetSdkVersion={values[1]!r}")
    if values != ["30", "36"]:
        raise ValueError("Expected exact integer SDK versions: min 30, target 36")
    return tuple(values)


def self_test():
    prefix = (
        '<manifest xmlns:android="http://schemas.android.com/apk/res/android" '
        f'package="{PACKAGE}">'
    )
    valid = '<uses-sdk android:minSdkVersion="30" android:targetSdkVersion="36"/>'
    wrap = lambda content: (prefix + content + "</manifest>").encode()
    assert verify_manifest(wrap(valid), lambda _: None) == ("30", "36")
    invalid = [
        wrap(valid.replace('"30"', '"29"')),
        wrap(valid.replace('"30"', '"31"')),
        wrap(valid.replace('"36"', '"35"')),
        wrap(valid.replace('"30"', '"030"')),
        wrap(valid.replace('"30"', '"30.0"')),
        wrap(valid.replace(' android:minSdkVersion="30"', "")),
        wrap(valid.replace(' android:targetSdkVersion="36"', "")),
        wrap(""),
        wrap(valid + valid),
        wrap("<application>" + valid + "</application>"),
        wrap(valid + "<application>" + valid + "</application>"),
        wrap(valid.replace("android:minSdkVersion", "minSdkVersion")),
        wrap(valid.replace(' android:minSdkVersion="30"', ' android:minSdkVersion="30" minSdkVersion="30"')),
        wrap(valid.replace(' android:minSdkVersion="30"', ' android:minSdkVersion="30" android:minSdkVersion="30"')),
        wrap(valid).replace(PACKAGE.encode(), b"br.com.miauapps.miau_couple.teste"),
        b"<manifest",
    ]
    for index, fixture in enumerate(invalid):
        try:
            verify_manifest(fixture, lambda _: None)
        except ValueError:
            continue
        raise AssertionError(f"Accepted invalid SDK manifest fixture {index}")
    print(f"SDK manifest fixtures: 1 accepted, {len(invalid)} rejected")


def main():
    parser = argparse.ArgumentParser()
    mode = parser.add_mutually_exclusive_group(required=True)
    mode.add_argument("--manifest", type=pathlib.Path)
    mode.add_argument("--self-test", action="store_true")
    args = parser.parse_args()
    if args.self_test:
        self_test()
    else:
        try:
            with args.manifest.open("rb") as source:
                verify_manifest(source.read(MAX_MANIFEST_BYTES + 1))
        except (OSError, ValueError) as exc:
            raise SystemExit(str(exc)) from exc


if __name__ == "__main__":
    main()
