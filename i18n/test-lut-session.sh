#!/bin/zsh
# Ejecutar con el paquete local de Pro y, opcionalmente, la versión anterior.
# Verifica la identidad y el estado de las LUT integradas y de una LUT propia.
set -euo pipefail
app=${1:?Indica la ruta de Boig Caster Pro.app}
previous=${2:-$app}
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
for pair in es-en en-es en-en es-es; do
  first=${pair%-*}
  second=${pair#*-}
  profile="$tmp/$pair"
  mkdir -p "$profile/Movies"
  writer="$app"
  if [[ "$first" != "$second" ]]; then writer="$previous"; fi
  for op in save load; do
    bundle="$writer"
    lang="$first"
    if [[ "$op" == load ]]; then bundle="$app"; lang="$second"; fi
    HOME="$profile" CFFIXED_USER_HOME="$profile" "$bundle/Contents/MacOS/MesaRealizacion" --selftest-lut "$op" "$profile/session.json" -BCProInterfaceLanguage "$lang" >"$profile/$op" 2>&1
  done
  grep -Fq 'Cámara de prueba' "$profile/load"
  grep -Fxq 'SELFTEST OK' "$profile/load"
  echo "OK LUT $pair"
done
