#!/usr/bin/env bash
set -euo pipefail
# Pure Java synthetic two-peer state/codec fixture; no network or Android data.
root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
mkdir -p "$work/classes"
src="$root/android/app/src/main/java/br/com/miauapps/miau_couple"
if command -v javac >/dev/null; then
  javac -encoding UTF-8 -d "$work/classes" "$src/SharedJournal.java" "$root/test/native/SharedJournalTest.java"
else
  java -m jdk.compiler/com.sun.tools.javac.Main -encoding UTF-8 -d "$work/classes" "$src/SharedJournal.java" "$root/test/native/SharedJournalTest.java"
fi
java -cp "$work/classes" br.com.miauapps.miau_couple.SharedJournalTest
