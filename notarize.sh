#!/bin/zsh
# Notariza una app firmada con Developer ID y le grapa el ticket, para que se abra sin «Abrir igualmente».
# Uso: zsh notarize.sh "<App.app>" [zip_de_salida]
# Necesita una sola vez el perfil del llavero «boig-notary» (lo crea Jordi, la contraseña no pasa por Claude):
#   xcrun notarytool store-credentials boig-notary --apple-id <correo> --team-id <TEAMID>
#   (pide una contraseña de app creada en account.apple.com › Inicio de sesión y seguridad › Contraseñas de apps)
set -euo pipefail
APP="$1"; OUTZIP="${2:-}"
PROFILE="${BC_NOTARY_PROFILE:-boig-notary}"
SIG=$(codesign -dv --verbose=2 "$APP" 2>&1 || true)
[[ "$SIG" == *"Authority=Developer ID Application"* ]] || { echo "ERROR: $APP no está firmada con Developer ID"; exit 1; }
TMP=$(mktemp -d)
ditto -c -k --sequesterRsrc --keepParent "$APP" "$TMP/envio.zip"
echo "Enviando a Apple: $(basename "$APP")…"
xcrun notarytool submit "$TMP/envio.zip" --keychain-profile "$PROFILE" --wait --output-format json > "$TMP/r.json" || true
cat "$TMP/r.json"; echo
if ! grep -q '"status" *: *"Accepted"' "$TMP/r.json"; then
  SUB=$(sed -nE 's/.*"id" *: *"([^"]+)".*/\1/p' "$TMP/r.json" | head -1)
  [[ -n "$SUB" ]] && xcrun notarytool log "$SUB" --keychain-profile "$PROFILE" || true
  echo "ERROR: Apple no aceptó la notarización"; exit 1
fi
xcrun stapler staple "$APP"
xcrun stapler validate "$APP"
spctl -a -vvv -t exec "$APP"
if [[ -n "$OUTZIP" ]]; then rm -f "$OUTZIP"; ditto -c -k --sequesterRsrc --keepParent "$APP" "$OUTZIP"; echo "ZIP: $OUTZIP"; fi
rm -rf "$TMP"
echo "OK notarizada: $APP"
