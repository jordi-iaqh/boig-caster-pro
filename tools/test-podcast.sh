#!/bin/zsh
set -eu
umask 077
exe="${1:A}/Contents/MacOS/MesaRealizacion"
LC_ALL=C grep -aqF -- '--qa-studio' "$exe"
root=$(mktemp -d /private/tmp/boig-podcast.XXXXXX)
echo "$root"
ffmpeg -v error -f lavfi -i color=c=red:size=640x360:rate=30 -f lavfi -i sine=sample_rate=48000 -t 3 -c:v libx264 -preset ultrafast -c:a aac "$root/signal.mp4"
for lang in es en;do
 h="$root/$lang/isolated-qa"
 mkdir -p "$h/Movies";touch "$h/QA_ONLY";cp "$root/signal.mp4" "$h/"
 HOME="$h" CFFIXED_USER_HOME="$h" QA_HEIGHT=1080 QA_PORT=0 QA_SECONDS=3 QA_PODCAST=1 "$exe" --qa-studio -BCProInterfaceLanguage "$lang" > "$h/log" 2>&1 || { tail -12 "$h/log";exit 1; }
 grep 'PODCAST OK' "$h/log"
done
