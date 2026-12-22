#!/bin/zsh
# Pass a local BC_STRESS_TEST bundle, language, block length and duration.
set -eu
umask 077
exe="${1:A}/Contents/MacOS/MesaRealizacion"
LC_ALL=C grep -aFq -- '--qa-studio' "$exe"
root=$(mktemp -d /private/tmp/pro-joint.XXXXXXXX)
h="$root/isolated-qa"
echo "$h"
mkdir -p "$h/Movies"
touch "$h/QA_ONLY"
ffmpeg -nostdin -v error -f lavfi -i 'testsrc2=size=1920x1080:rate=30000/1001' -f lavfi -i 'aevalsrc=0.3*sin(2*PI*431*t)+0.18*sin(2*PI*(820*t+67*t*t))+0.15*random(0):s=48000' -t "${QA_SOURCE_SECONDS:-19}" -c:v libx264 -preset ultrafast -pix_fmt yuv420p -c:a aac -ac 2 "$h/signal.mp4"
# Optional fifth argument is an external SSD mount point, not a session folder.
target="$h/Movies"
flags=()
if [[ -n "${5:-}" ]]; then
    [[ "$5" == /Volumes/* && -d "$5" && "$5" == "${5:A}" ]] || exit 2
    [[ "$(diskutil info -plist "$5" | plutil -extract MountPoint raw -)" == "$5" ]] || exit 2
    target=$(mktemp -d "$5/BC-QA-XXXXXXXX")
    touch "$target/QA_ONLY"
    echo "$target"
    export QA_DISK_FOLDER="$target" QA_FIVE=1
    flags=(--five)
fi
HOME="$h" CFFIXED_USER_HOME="$h" QA_HEIGHT=1080 QA_PORT=0 QA_ISO=1 QA_JOINT=1 QA_SECONDS="$4" QA_SPLIT_SECONDS="$3" "$exe" --qa-studio -BCProInterfaceLanguage "$2" >"$h/log" 2>&1 || { tail -20 "$h/log"; exit 1; }
python3 "${0:A:h}/check-joint.py" "$target" "$3" "${flags[@]}"
