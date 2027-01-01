#!/usr/bin/env python3
"""Validate the real merged APK manifest and backup resource XML, not source XML."""
import argparse
import pathlib
import re
import subprocess
import xml.etree.ElementTree as ET


def require(condition, message):
    if not condition:
        raise SystemExit(message)


def run(*args):
    return subprocess.check_output(args, text=True)


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--aapt2", required=True)
    parser.add_argument("--apkanalyzer", required=True)
    parser.add_argument("--apk", required=True)
    parser.add_argument("--package", required=True)
    parser.add_argument("--output", required=True)
    parser.add_argument("--local-pairing", action="store_true")
    parser.add_argument("--shared-test", action="store_true")
    args = parser.parse_args()
    apk, aapt2, analyzer = args.apk, args.aapt2, args.apkanalyzer
    package = args.package
    require(package in ("br.com.miauapps.miau_couple", "br.com.miauapps.miau_couple.teste",
                        "br.com.miauapps.miau_couple.teste.shared"),
            "Unexpected requested package")
    require(args.shared_test == (package == "br.com.miauapps.miau_couple.teste.shared") and
            (not args.shared_test or args.local_pairing), "Shared test package/profile mismatch")
    out = pathlib.Path(args.output)
    out.mkdir(parents=True, exist_ok=True)
    manifest = run(analyzer, "manifest", "print", apk)
    (out / "manifest.xml").write_text(manifest, encoding="utf-8")
    root = ET.fromstring(manifest)
    app = root.find("application")
    ns = "{http://schemas.android.com/apk/res/android}"
    require(root.get("package") == package, "APK package mismatch")
    require(app is not None, "Missing application in packaged manifest")
    require(app.get(ns + "allowBackup") == "false", "APK does not explicitly disable backup")
    require(app.get(ns + "usesCleartextTraffic") == "false", "APK allows cleartext")
    require(app.get(ns + "debuggable", "false") == "false", "APK is debuggable")
    require(app.get(ns + "networkSecurityConfig") is None,
            "Unexpected network security override")
    for component in app:
        if component.tag not in ("activity", "activity-alias", "service", "receiver", "provider"):
            continue
        name = component.get(ns + "name", "")
        require(name != "com.journeyapps.barcodescanner.CaptureActivity",
                "Unused external scanner activity is present")
        exported = component.get(ns + "exported")
        if exported == "true":
            fcm_receiver = (
                package == "br.com.miauapps.miau_couple"
                and component.tag == "receiver"
                and name == "com.google.firebase.iid.FirebaseInstanceIdReceiver"
                and component.get(ns + "permission") == "com.google.android.c2dm.permission.SEND"
            )
            require(
                fcm_receiver or (component.tag == "activity" and name in
                    (".MainActivity", "br.com.miauapps.miau_couple.MainActivity")),
                f"Unexpected exported component: {name}",
            )
        else:
            require(exported == "false" or component.find("intent-filter") is None,
                    f"Component with unresolved export policy: {name}")
    if args.local_pairing:
        for feature in root.findall("uses-feature"):
            name = feature.get(ns + "name", "")
            if name.startswith("android.hardware.camera"):
                require(feature.get(ns + "required") == "false",
                        "Camera hardware must remain optional")


    required = {"android.permission.USE_BIOMETRIC"}
    if args.local_pairing:
        required |= {"android.permission.INTERNET", "android.permission.ACCESS_NETWORK_STATE",
                     "android.permission.CAMERA"}
    services = [node for node in app.findall("service")
                if node.get(ns + "name", "").endswith(".BackgroundService")]
    sync = args.shared_test or package == "br.com.miauapps.miau_couple"
    require(not sync or args.local_pairing, "Missing pairing checks")
    require(len(services) == int(sync), "Unexpected background service profile")
    if sync:
        alarms = [r for r in app.findall("receiver") if r.get(ns + "name", "").endswith(".EventReminders")]
        require(len(alarms) == 1 and alarms[0].get(ns + "exported") == "false",
                "Expected one non-exported calendar reminder receiver")
        required |= {"android.permission.RECEIVE_BOOT_COMPLETED", "android.permission.POST_NOTIFICATIONS", "android.permission.READ_CALENDAR",
                     "android.permission.WRITE_CALENDAR", "android.permission.REQUEST_INSTALL_PACKAGES"}
        if package == "br.com.miauapps.miau_couple":
            required |= {"android.permission.WAKE_LOCK", "com.google.android.c2dm.permission.RECEIVE"}
        service = services[0]
        require(service.get(ns + "exported") == "false" and
                service.get(ns + "permission") == "android.permission.BIND_JOB_SERVICE" and
                service.get(ns + "foregroundServiceType") is None,
                "Invalid transport service")
        providers = [node for node in app.findall("provider")
                     if node.get(ns + "name", "").endswith(".UpdateApkProvider")]
        require(len(providers) == 1, "Missing or duplicate UpdateApkProvider")
        provider = providers[0]
        require(provider.get(ns + "exported") == "false" and
                provider.get(ns + "grantUriPermissions") == "true" and
                provider.get(ns + "authorities") == f"{package}.updater",
                "Invalid UpdateApkProvider policy")
    permissions = {node.get(ns + "name", "") for node in root
                   if node.tag in ("uses-permission", "uses-permission-sdk-23")}
    # AndroidX may emit an application-ID-scoped, signature-only receiver
    # permission. Accept it only with its matching protected declaration.
    receiver = package + ".DYNAMIC_RECEIVER_NOT_EXPORTED_PERMISSION"
    if receiver in permissions:
        declarations = [node for node in root.findall("permission")
                        if node.get(ns + "name") == receiver]
        require(len(declarations) == 1 and declarations[0].get(ns + "protectionLevel") in
                ("signature", "0x2", "2"), "Receiver permission is not signature-only")
        permissions.remove(receiver)
    require(permissions == required,
            "Unexpected/missing APK permissions: " + repr(sorted(permissions ^ required)))
    (out / "permissoes.txt").write_text(run(aapt2, "dump", "permissions", apk), encoding="utf-8")

    resources = run(aapt2, "dump", "resources", apk)
    entries = {}
    current = None
    for line in resources.splitlines():
        header = re.match(r"^\s*resource\s+(0x[0-9a-fA-F]+)\s+(\S+)", line)
        if header:
            resource_id = int(header.group(1), 16)
            current = {"name": header.group(2), "paths": set(), "non_file": False}
            entries[resource_id] = current
            continue
        if current is None:
            continue
        file = re.search(r"\(file\)\s+([^\s]+)", line)
        if file:
            current["paths"].add(file.group(1))
        elif re.match(r"^\s*\([^)]*\)\s+\S", line):
            current["non_file"] = True

    def resource_paths(attribute, expected_name):
        ref = app.get(ns + attribute, "")
        symbolic = {f"@xml/{expected_name}", f"@{package}:xml/{expected_name}"}
        if args.shared_test:
            # Binary resources can retain the namespace even with the isolated
            # application ID; the package root and unique resource stay exact.
            symbolic.add(f"@br.com.miauapps.miau_couple:xml/{expected_name}")
        if ref in symbolic:
            matches = [value for value in entries.values()
                       if value["name"] == f"xml/{expected_name}"]
        else:
            numeric = re.fullmatch(r"@(?:ref/)?(0x[0-9a-fA-F]+|[0-9]+)", ref)
            require(numeric is not None, f"Unresolved {attribute}: {ref}")
            raw = numeric.group(1)
            value = entries.get(int(raw, 16 if raw.startswith("0x") else 10))
            matches = [value] if value is not None and value["name"].startswith("xml/") else []
        require(len(matches) == 1 and matches[0]["paths"] and not matches[0]["non_file"],
                f"Unresolved or non-file {attribute} XML")
        return sorted(matches[0]["paths"])

    def read_rule(path, filename):
        xml = run(analyzer, "resources", "xml", "--file", "/" + path.lstrip("/"), apk)
        (out / filename).write_text(xml, encoding="utf-8")
        return ET.fromstring(xml)

    ordinary = {"root", "file", "database", "sharedpref", "external"}
    device = ordinary | {"device_root", "device_file", "device_database", "device_sharedpref"}

    def check_exclusions(node, domains):
        require(node is not None, "Missing backup exclusion group")
        require(all(child.tag == "exclude" for child in node), "Unexpected backup include or rule")
        complete = {child.get("domain") for child in node if child.get("path") == "."}
        require(domains <= complete, "APK backup exclusion domains are incomplete")

    for i, path in enumerate(resource_paths("fullBackupContent", "no_full_backup")):
        rule = read_rule(path, f"backup-legacy-{i}.xml")
        require(rule.tag == "full-backup-content", "Wrong legacy backup rule")
        check_exclusions(rule, ordinary)
    for i, path in enumerate(resource_paths("dataExtractionRules", "no_data_extraction")):
        rule = read_rule(path, f"backup-extraction-{i}.xml")
        require(rule.tag == "data-extraction-rules", "Wrong data extraction rule")
        require({child.tag for child in rule} == {"cloud-backup", "device-transfer"},
                "Unexpected or missing data extraction group")
        for tag in ("cloud-backup", "device-transfer"):
            require(len(rule.findall(tag)) == 1, f"Duplicate or missing {tag}")
            check_exclusions(rule.find(tag), device)
    (out / "privacy-checks.txt").write_text(
        "Packaged permissions, allowBackup=false, cleartext=false, debug=false; "
        "legacy/cloud/device exclusions verified.\n", encoding="utf-8")


if __name__ == "__main__":
    main()
