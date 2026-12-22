#!/bin/zsh
# Uso opcional con la ruta de un paquete de pruebas ya compilado.
set -euo pipefail
umask 077
app=${1:-}
if [[ -n "$app" ]]; then app=${app:A}; fi
cd "${0:A:h:h}"
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
if [[ -z "$app" ]]; then
  app="$tmp/Boig Caster Pro.app"
  BC_CFLAGS=-DBC_PANEL_TEST BC_APP_OUT="$app" zsh build.sh
fi
exe="$app/Contents/MacOS/MesaRealizacion"
LC_ALL=C grep -aFq -- '--selftest-panels' "$exe"
zsh i18n/test-bundle.sh "$app"
for lang in en es; do
  profile="$tmp/$lang/isolated-ui"
  mkdir -p "$profile/Movies"
  log="$tmp/ui-$lang"
  HOME="$profile" CFFIXED_USER_HOME="$profile" "$exe" --selftest-panels -BCProInterfaceLanguage "$lang" >"$log" 2>&1
  grep -Fxq 'PANELS OK' "$log"
  labels=(Programa Grabación Aplicar)
  if [[ "$lang" == en ]]; then
    labels=(Program Recording Apply)
    if grep -Eq '^UI (Programa|Grabación|Aplicar|Botón)$' "$log"; then
      echo 'Revisar los controles en inglés' >&2
      exit 1
    fi
  fi
  for label in "${labels[@]}"; do grep -Fxq "UI $label" "$log"; done
  count=$(grep -c '^PANEL ' "$log")
  [[ $count -ge 58 ]]
  echo "$lang · $count comprobaciones correctas"
done
