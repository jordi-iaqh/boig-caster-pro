#!/bin/zsh
# Isolated diagnostic build only. Never patch the production VideoToolbox module.
set -eu
umask 077
cd "${0:A:h}/.."
export F=$(mktemp -d /private/tmp/pro-frame-stop.XXXXXXXX)
echo "QA: $F"
cp ../vendor/src/obs-studio-33.0.3-sources/plugins/mac-videotoolbox/encoder.c "$F/"
patch -s -d "$F" -p1 < sequence-vt.patch
patch -s -d "$F" -p1 < tools/qa-frame-id.patch
sed -e 's|^ROOT=.*|ROOT="$PWD"|' -e 's|"$MUX_BUILD/encoder.c" -o|"$F/encoder.c" -o|' build.sh >"$F/qa.sh"
grep -Fq '"$F/encoder.c" -o' "$F/qa.sh"
BC_APP_OUT="$F/Test.app" BC_CFLAGS="-DBC_STRESS_TEST=1" zsh "$F/qa.sh" >"$F/build.log" 2>&1
ffmpeg -v error -nostdin -f lavfi -i 'testsrc2=size=1920x1080:rate=30000/1001' -f lavfi -i 'aevalsrc=0.3*sin(2*PI*431*t)+0.18*sin(2*PI*(820*t+67*t*t)):s=48000' -t 9 -c:v libx264 -preset ultrafast -pix_fmt yuv420p -c:a aac -ac 2 "$F/signal.mp4"
for lang in es en; do
 h="$F/$lang/isolated-qa"
 mkdir -p "$h/Movies"
 touch "$h/QA_ONLY"
 cp "$F/signal.mp4" "$h/"
 HOME="$h" CFFIXED_USER_HOME="$h" QA_HEIGHT=1080 QA_PORT=0 QA_SECONDS=5 QA_SPLIT_SECONDS=2 QA_ISO=1 QA_JOINT=1 "$F/Test.app/Contents/MacOS/MesaRealizacion" --qa-studio -BCProInterfaceLanguage "$lang" >"$h/log" 2>&1
 python3 tools/check-frame-stop.py "$h"
done
