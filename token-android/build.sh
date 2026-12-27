#!/bin/bash
# Builds the signed APK without Gradle. Usage: SDK=/path/to/android-sdk KEY=/path/key.p12 KEYPASS=... ./build.sh out.apk
# The key is NOT in this repository (it is public). Without the same key an update cannot be installed over the old app.
set -e
cd "$(dirname "$0")"; T=$SDK/build-tools/35.0.0; P=$SDK/platforms/android-34/android.jar; W=$(mktemp -d); trap 'rm -rf "$W"' EXIT
$T/aapt2 compile --dir res -o "$W/res.zip"
$T/aapt2 link -I "$P" --manifest AndroidManifest.xml -o "$W/a.apk" "$W/res.zip"
javac -nowarn --release 8 -Xlint:-options -cp "$P" -d "$W/c" src/pk/gujjardairies/token/*.java
$T/d8 --release --min-api 23 --lib "$P" --output "$W" $(find "$W/c" -name '*.class')
(cd "$W" && zip -q a.apk classes.dex)
$T/zipalign -f 4 "$W/a.apk" "$W/b.apk"
KEYPASS="$KEYPASS" $T/apksigner sign --ks "$KEY" --ks-type PKCS12 --ks-pass env:KEYPASS --out "$1" "$W/b.apk"
$T/apksigner verify --print-certs "$1" | head -2
