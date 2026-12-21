#!/bin/zsh
# Copia el código fuente de Boig Caster Pro (y DJ Caster Boig, que sale del mismo programa)
# al repositorio público, hace un commit y lo marca con la versión del Info.plist.
# Hay que ejecutarlo en cada versión que se publique (lo exige la GPL: el código de cada versión vendida).
# Uso: zsh tools/publicar-codigo.sh            → prepara commit y etiqueta
#      zsh tools/publicar-codigo.sh --push     → además lo sube a GitHub
# Nunca copia: build/, binarios, licencias/ (servidor), relay/, claves ni perfiles de firma.
set -euo pipefail
APP="${0:A:h:h}"
REPO="${BC_REPO_DIR:-${APP:h:h}/codigo-publico}"
VER=$(/usr/libexec/PlistBuddy -c "Print :CFBundleShortVersionString" "$APP/resources/Info.plist")
mkdir -p "$REPO"
[[ -d "$REPO/.git" ]] || git -C "$REPO" init -q -b main

rsync -a --delete \
  --exclude '.git' --exclude 'README.md' --exclude 'LICENSE' --exclude 'COPYING' --exclude 'TERCEROS.md' \
  --exclude '.DS_Store' --exclude '*.p12' --exclude '*.cer' --exclude '*.key' --exclude '*.pem' \
  --exclude '*.mobileprovision' --exclude '.env*' --exclude 'resources/bin/' \
  --include 'i18n/***' --include 'src/***' --include 'helpers/***' --include 'camara/***' --include 'include/***' \
  --include 'stubs/***' --include 'tools/***' --include 'resources/***' \
  --include 'build.sh' --include 'make-dj-app.sh' --include 'notarize.sh' --include '*.patch' \
  --exclude '*' \
  "$APP/" "$REPO/"

# Comprobación de seguridad: nada que parezca un secreto.
if grep -rIlE "(sk_live|sk_test|rk_live|whsec_|BEGIN [A-Z ]*PRIVATE KEY|AKIA[0-9A-Z]{16}|ghp_[A-Za-z0-9]{20,})" "$REPO" --exclude-dir=.git --exclude=publicar-codigo.sh; then
  echo "ALTO: hay algo que parece un secreto en los archivos de arriba. No se publica."; exit 1
fi

cd "$REPO"
git add -A
if git diff --cached --quiet; then echo "Sin cambios desde la última publicación."; else
  git -c user.name="Jordi Boig" -c user.email="soporte@iahoraquehago.com" commit -q -m "Boig Caster Pro $VER"
fi
git tag -f "v$VER" >/dev/null
echo "Listo: código de la versión $VER en $REPO (etiqueta v$VER)."
if [[ "${1:-}" == "--push" ]]; then git push -q origin main && git push -q -f origin "v$VER" && echo "Subido a GitHub."; fi
