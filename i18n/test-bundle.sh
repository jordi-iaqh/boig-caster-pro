#!/bin/zsh
set -eu
app=${1:?Ruta al paquete local de desarrollo}
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
codesign --verify --deep --strict "$app"
cmp "${0:A:h}/ProEnglish.json" "$app/Contents/Resources/ProEnglish.json"
LC_ALL=C grep -aq -- '--selftest-language' "$app/Contents/MacOS/MesaRealizacion" || exit 1
for language in es en; do
  plutil -lint "$app/Contents/Resources/$language.lproj/InfoPlist.strings"
  HOME="$tmp" CFFIXED_USER_HOME="$tmp" "$app/Contents/MacOS/MesaRealizacion" --selftest-language "$language" -BCProInterfaceLanguage "$language"
done
