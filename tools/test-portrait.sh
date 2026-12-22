#!/bin/zsh
# Pass the isolated test app, built with BC_CFLAGS=-DBC_STRESS_TEST.
set -eu
umask 077
exe="${1:A}/Contents/MacOS/MesaRealizacion"
LC_ALL=C grep -aFq -- '--qa-studio' "$exe"
root=$(mktemp -d /private/tmp/boig-portrait.XXXXXXXX)
trap 'rm -rf "$root"' EXIT
ffmpeg -v error -f lavfi -i 'testsrc2=size=1920x1080:rate=30000/1001' -f lavfi -i sine=frequency=440:sample_rate=48000 -t 10 -vf 'drawbox=x=0:y=0:w=700:h=220:c=red:t=fill,drawbox=x=1220:y=0:w=700:h=220:c=blue:t=fill' -af volume=0.1 -c:v libx264 -preset ultrafast -pix_fmt yuv420p -c:a aac -ac 2 "$root/signal.mp4"
for lang in es en; do
  h="$root/$lang/isolated-qa"
  mkdir -p "$h/Movies"
  touch "$h/QA_ONLY"
  cp "$root/signal.mp4" "$h/"
  x=0; zoom=1
  if [[ "$lang" == en ]]; then x=1; zoom=1.2; fi
  HOME="$h" CFFIXED_USER_HOME="$h" QA_SECONDS=8 QA_HEIGHT=1080 QA_ISO=1 QA_DUAL=1 QA_X=$x QA_Z=$zoom QA_DIAG=0 QA_PORT=0 "$exe" --qa-studio -BCProInterfaceLanguage "$lang" >"$h/log" 2>&1 || { tail -16 "$h/log"; exit 1; }
  grep -E '^FRAMING|^Zoom |^UI-DUAL|^QA 8|^END rc|skipped frames' "$h/log"
done
python3 "${0:A:h}/qa_portrait.py" "$root"
