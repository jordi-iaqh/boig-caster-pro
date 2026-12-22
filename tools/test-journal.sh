#!/bin/zsh
# Requires a BC_STRESS_TEST build, FFmpeg, ffprobe and Python 3.
set -eu
umask 077
exe="${1:A}/Contents/MacOS/MesaRealizacion"
LC_ALL=C grep -aFq -- '--qa-studio' "$exe"
root=$(mktemp -d /private/tmp/pro-journal.XXXXXXXX)
echo "$root"
ffmpeg -nostdin -v error -f lavfi -i 'testsrc2=size=1920x1080:rate=30000/1001' -f lavfi -i 'aevalsrc=0.3*sin(2*PI*431*t)+0.18*sin(2*PI*(820*t+67*t*t)):s=48000' -t 9 -c:v libx264 -preset ultrafast -pix_fmt yuv420p -c:a aac -ac 2 "$root/signal.mp4"
for entry in 'prueba es 7 2 1 1 1 1' 'test en 7 2 1 1 1 1' 'independent en 5 2 1 0 2 1' 'reverse es 6 2 1 0 2 1' 'solo es 6 0 0 0 1 1' 'empty en 2 0 0 0 1 0';do
 set -- ${=entry}
 h="$root/$1/isolated-qa"
 mkdir -p "$h/Movies"
 touch "$h/QA_ONLY"
 cp "$root/signal.mp4" "$h/"
 rev=0; if [[ "$1" == reverse ]];then rev=1;fi
 QA_REVERSE=$rev HOME="$h" CFFIXED_USER_HOME="$h" QA_HEIGHT=1080 QA_PORT=0 QA_SECONDS=$3 QA_SPLIT_SECONDS=$4 QA_ISO=$5 QA_JOINT=$6 QA_MARKERS=$8 "$exe" --qa-studio -BCProInterfaceLanguage "$2" >"$h/log" 2>&1 || { tail -20 "$h/log";exit 1; }
 python3 "${0:A:h}/check-journal.py" "$h/Movies" "$2" "$7" "$1"
done
