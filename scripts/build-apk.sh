#!/usr/bin/env bash
# Compila y firma el APK v1.9.1 sin Gradle: aapt2 + javac + d8 + zipalign + apksigner.
# © 2026 Héctor Valencia. La llave vive en keys/ (fuera del repo); nunca se imprime la contraseña.
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
TOOLS="${TOOLS:-$HOME/workspace/tools}"
JAVA_HOME="${JAVA_HOME:-$TOOLS/jdk-17.0.21.1+2}"
export JAVA_HOME PATH="$JAVA_HOME/bin:$PATH"
ANDROID_JAR="${ANDROID_JAR:-$TOOLS/android-35/android.jar}"
BUILD_TOOLS="${BUILD_TOOLS:-$TOOLS/android-15}"
KEYSTORE="${KEYSTORE:-$ROOT/keys/colonia.keystore}"
KEY_PASS_FILE="${KEY_PASS_FILE:-$ROOT/keys/pass.txt}"
OUT="${OUT:-$ROOT/el-presupuesto-de-tu-colonia.apk}"
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT

mkdir -p "$WORK/assets" "$WORK/classes" "$WORK/dex" "$WORK/compiled"
# Sitio PWA como assets (sin código Android, scripts, llaves ni material de difusión)
for item in index.html app descarga.html privacidad.html terminos.html legal.html eliminacion-datos.html \
            manifest.webmanifest sw.js version.json LICENSE AUTORIA.md README.md \
            icon-192.png icon-512.png; do
  cp -r "$ROOT/$item" "$WORK/assets/"
done

"$BUILD_TOOLS/aapt2" compile --dir "$ROOT/android/app/src/main/res" -o "$WORK/compiled/res.zip"
"$BUILD_TOOLS/aapt2" link \
  -I "$ANDROID_JAR" \
  --manifest "$ROOT/android/app/src/main/AndroidManifest.xml" \
  -A "$WORK/assets" \
  -o "$WORK/unsigned.apk" \
  "$WORK/compiled/res.zip"

javac -encoding UTF-8 -source 17 -target 17 -cp "$ANDROID_JAR" -d "$WORK/classes" \
  "$ROOT/android/app/src/main/java/com/hectorvalencia/elpresupuestodetucolonia/MainActivity.java"
"$BUILD_TOOLS/d8" --lib "$ANDROID_JAR" --min-api 24 --output "$WORK/dex" \
  $(find "$WORK/classes" -name '*.class')
cp "$WORK/unsigned.apk" "$WORK/with-dex.apk"
(cd "$WORK/dex" && zip -q "$WORK/with-dex.apk" classes.dex)

"$BUILD_TOOLS/zipalign" -p -f 4 "$WORK/with-dex.apk" "$WORK/aligned.apk"
# apksigner lee una contraseña por línea: tienda y llave (misma, archivo temporal)
head -n 1 "$KEY_PASS_FILE" > "$WORK/pass.txt"
head -n 1 "$KEY_PASS_FILE" >> "$WORK/pass.txt"
chmod 600 "$WORK/pass.txt"
"$BUILD_TOOLS/apksigner" sign \
  --ks "$KEYSTORE" --ks-key-alias colonia \
  --ks-pass "file:$WORK/pass.txt" --key-pass "file:$WORK/pass.txt" \
  --out "$OUT" "$WORK/aligned.apk"
"$BUILD_TOOLS/apksigner" verify --verbose --print-certs "$OUT"
"$BUILD_TOOLS/zipalign" -c -p 4 "$OUT"
"$BUILD_TOOLS/aapt" dump badging "$OUT" | head -5
sha256sum "$OUT"
ls -lh "$OUT"
