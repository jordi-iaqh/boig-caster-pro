#!/bin/zsh
# Builds with BC_STRESS_TEST only. Synthetic media, no changes to live settings.
set -eu
umask 077
exe="${1:A}/Contents/MacOS/MesaRealizacion"
LC_ALL=C grep -aFq -- '--qa-studio' "$exe"
R=$(mktemp -d /private/tmp/pro-sequence.XXXXXXXX)
trap 'rm -rf "$R"' EXIT
export QA_APPLE_DECODER="$R/decoder"
swiftc -suppress-warnings "${0:A:h}/sequence-audio.swift" -o "$QA_APPLE_DECODER"
ffmpeg -nostdin -v error -f lavfi -i 'testsrc2=size=1920x1080:rate=30000/1001' -f lavfi -i 'aevalsrc=0.3*sin(2*PI*431*t)+0.18*sin(2*PI*(820*t+67*t*t)):s=48000' -t 19 -c:v libx264 -preset ultrafast -pix_fmt yuv420p -c:a aac -ac 2 "$R/signal.mp4"
for spec in es-3-13 en-3-12 es-0-5 en-0-6 es-3-4 en-3-8;do
 lang=${spec%%-*}; n=${spec#*-};sec=${n%%-*}; dur=${n#*-}
 h="$R/$spec/isolated-qa"; mkdir -p "$h/Movies";touch "$h/QA_ONLY";cp "$R/signal.mp4" "$h/"
 HOME="$h" CFFIXED_USER_HOME="$h" QA_HEIGHT=1080 QA_PORT=0 QA_SECONDS=$dur QA_SPLIT_SECONDS=$sec "$exe" --qa-studio -BCProInterfaceLanguage "$lang" >"$h/log" 2>&1 || { tail -16 "$h/log";exit 1; }
 if grep -q 'Timed out draining' "$h/log";then exit 1;fi
 if ((sec>0 && dur>=12)); then test "$(find "$h/Movies" -name '*.mp4' |wc -l)" -ge 3; fi
 python3 "${0:A:h}/check-sequence.py" "$h/Movies"
done
