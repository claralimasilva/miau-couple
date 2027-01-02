#!/usr/bin/env bash
set -euo pipefail
# Synthetic local JVM fixtures only. Never access AndroidKeyStore or user data.
root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
mkdir -p "$work/classes"
for peer in A B; do
  keytool -genkeypair -alias fixture -keyalg EC -groupname secp256r1 \
    -sigalg SHA256withECDSA -dname "CN=Miau Synthetic $peer" -validity 1 \
    -storetype PKCS12 -keystore "$work/$peer.p12" -storepass fixture-only \
    -keypass fixture-only -noprompt >/dev/null
done
src="$root/android/app/src/main/java/br/com/miauapps/miau_couple"
if command -v javac >/dev/null; then
  javac -encoding UTF-8 -d "$work/classes" "$src/EventTimes.java" "$root/test/native/EventTimesTest.java" "$src/LanState.java" "$src/LanTls.java" "$src/LanPairing.java" "$src/PairTunnel.java" \
    "$src/SharedJournal.java" "$src/AutoSnapshot.java" "$src/SharedReconnect.java" "$src/SharedExchange.java" "$src/SharedPairPersistence.java" "$src/SharedBridge.java" \
    "$root/test/native/LanContractTest.java" "$root/test/native/SharedJournalTest.java" "$root/test/native/SharedExchangeTest.java" "$root/test/native/SharedPairPersistenceTest.java" "$root/test/native/SharedBridgeTest.java" "$root/test/native/SharedLocalModelTest.java" "$root/test/native/SharedAutomaticTest.java" "$root/test/native/SharedReconnectTest.java" "$root/test/native/SharedQuestionCatalogTest.java" "$src/BackgroundEnvelope.java" "$src/BackgroundMailbox.java" "$src/BackgroundBatch.java" "$root/test/native/BackgroundTransportTest.java" "$root/test/native/BackgroundMailboxLifetimeTest.java" "$root/test/native/SharedCapacityTest.java" "$src/InternetRelay.java" "$src/BackgroundOutbox.java" "$src/BackgroundWire.java" "$src/BackgroundImport.java" "$root/test/native/BackgroundWireTest.java" "$src/PushBindRetry.java" "$root/test/native/PushBindRetryTest.java"
else
  java -m jdk.compiler/com.sun.tools.javac.Main -encoding UTF-8 -d "$work/classes" \
    "$src/EventTimes.java" "$root/test/native/EventTimesTest.java" "$src/LanState.java" "$src/LanTls.java" "$src/LanPairing.java" "$src/PairTunnel.java" \
    "$src/SharedJournal.java" "$src/AutoSnapshot.java" "$src/SharedReconnect.java" "$src/SharedExchange.java" "$src/SharedPairPersistence.java" "$src/SharedBridge.java" \
    "$root/test/native/LanContractTest.java" "$root/test/native/SharedJournalTest.java" "$root/test/native/SharedExchangeTest.java" "$root/test/native/SharedPairPersistenceTest.java" "$root/test/native/SharedBridgeTest.java" "$root/test/native/SharedLocalModelTest.java" "$root/test/native/SharedAutomaticTest.java" "$root/test/native/SharedReconnectTest.java" "$root/test/native/SharedQuestionCatalogTest.java" "$src/BackgroundEnvelope.java" "$src/BackgroundMailbox.java" "$src/BackgroundBatch.java" "$root/test/native/BackgroundTransportTest.java" "$root/test/native/BackgroundMailboxLifetimeTest.java" "$root/test/native/SharedCapacityTest.java" "$src/InternetRelay.java" "$src/BackgroundOutbox.java" "$src/BackgroundWire.java" "$src/BackgroundImport.java" "$root/test/native/BackgroundWireTest.java" "$src/PushBindRetry.java" "$root/test/native/PushBindRetryTest.java"
fi
java -cp "$work/classes" br.com.miauapps.miau_couple.SharedPairPersistenceTest
java -cp "$work/classes" br.com.miauapps.miau_couple.LanContractTest "$work/A.p12" "$work/B.p12"
java -cp "$work/classes" br.com.miauapps.miau_couple.SharedJournalTest
java -cp "$work/classes" br.com.miauapps.miau_couple.EventTimesTest
java -cp "$work/classes" br.com.miauapps.miau_couple.SharedExchangeTest "$work/A.p12" "$work/B.p12"
java -cp "$work/classes" br.com.miauapps.miau_couple.SharedBridgeTest
java -cp "$work/classes" br.com.miauapps.miau_couple.SharedLocalModelTest
java -cp "$work/classes" br.com.miauapps.miau_couple.SharedAutomaticTest
java -cp "$work/classes" br.com.miauapps.miau_couple.SharedReconnectTest "$work/A.p12" "$work/B.p12"
java -cp "$work/classes" br.com.miauapps.miau_couple.SharedQuestionCatalogTest
java -cp "$work/classes" br.com.miauapps.miau_couple.BackgroundTransportTest "$work/A.p12" "$work/B.p12"
java -cp "$work/classes" br.com.miauapps.miau_couple.BackgroundMailboxLifetimeTest "$work/A.p12" "$work/B.p12"
java -cp "$work/classes" br.com.miauapps.miau_couple.SharedCapacityTest "$work/A.p12" "$work/B.p12"
java -cp "$work/classes" br.com.miauapps.miau_couple.BackgroundWireTest "$work/A.p12" "$work/B.p12"
java -cp "$work/classes" br.com.miauapps.miau_couple.PushBindRetryTest
