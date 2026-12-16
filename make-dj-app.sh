#!/bin/zsh
# Crea «DJ Caster Boig.app» (la app suelta de DJ) a partir de un «Boig Caster Pro.app» ya compilado.
# Es el mismo programa: la clave BCSoloDJ del Info.plist lo arranca solo con la cabina de DJ,
# con su propia licencia (DJ-…, servidor djcaster-licencias) y sus propias actualizaciones.
# Uso: zsh make-dj-app.sh "<ruta>/Boig Caster Pro.app" "<carpeta de salida>"
set -euo pipefail
ROOT="$(cd "$(dirname "$0")" && pwd)"
SRC="${1:?falta la ruta de Boig Caster Pro.app}"
DEST_DIR="${2:?falta la carpeta de salida}"
OUT="$DEST_DIR/DJ Caster Boig.app"
ICNS="$ROOT/../../djcaster-web/design/DJCasterBoig.icns"
[[ -d "$SRC" ]] || { echo "No existe $SRC"; exit 1; }
[[ -f "$ICNS" ]] || { echo "No encuentro el icono $ICNS"; exit 1; }
rm -rf "$OUT"
ditto "$SRC" "$OUT"
P="$OUT/Contents/Info.plist"
/usr/libexec/PlistBuddy -c "Set :CFBundleIdentifier com.iahoraquehago.djcaster" "$P"
/usr/libexec/PlistBuddy -c "Set :CFBundleName DJ Caster Boig" "$P"
/usr/libexec/PlistBuddy -c "Delete :CFBundleDisplayName" "$P" 2>/dev/null || true
/usr/libexec/PlistBuddy -c "Add :CFBundleDisplayName string DJ Caster Boig" "$P"
/usr/libexec/PlistBuddy -c "Set :CFBundleIconFile DJCasterBoig.icns" "$P"
/usr/libexec/PlistBuddy -c "Delete :BCSoloDJ" "$P" 2>/dev/null || true
/usr/libexec/PlistBuddy -c "Add :BCSoloDJ bool true" "$P"
cp "$ICNS" "$OUT/Contents/Resources/DJCasterBoig.icns"
# La cámara virtual «Boig Caster Pro» es solo del Pro: fuera la extensión y su perfil (son de com.iahoraquehago.mesa).
rm -rf "$OUT/Contents/Library/SystemExtensions" "$OUT/Contents/embedded.provisionprofile"; rmdir "$OUT/Contents/Library" 2>/dev/null || true
# Misma firma que build.sh (identidad local; con Hardened Runtime si es versión de venta).
ID=$(security find-identity -p codesigning 2>/dev/null | awk '/"Mesa de Realizacion \(local\)"/ {print $2; exit}')
ENT="$ROOT/resources/BoigCaster-venta.entitlements"
DEVID=$(security find-identity -v -p codesigning 2>/dev/null | awk -F'"' '/Developer ID Application:/ {print $2; exit}')
SIG=$(codesign -dv --verbose=2 "$SRC" 2>&1 || true)   # en una variable: con pipefail, «| grep -q» cortaba codesign y daba falso
if [[ -n "$DEVID" && "$SIG" == *"Authority=Developer ID Application"* ]]; then
  codesign --force --deep --timestamp -o runtime --entitlements "$ENT" -s "$DEVID" "$OUT"
elif [[ -n "$ID" ]]; then
  if [[ "$SIG" == *"(runtime)"* ]]; then
    codesign --force --deep -o runtime --entitlements "$ENT" -s "$ID" "$OUT"
  else
    codesign --force --deep -s "$ID" "$OUT"
  fi
else
  codesign --force --deep -s - "$OUT"
fi
codesign --verify --deep --strict "$OUT" && echo "OK: $OUT"
