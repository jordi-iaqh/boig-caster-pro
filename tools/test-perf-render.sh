#!/bin/zsh
# Optional first argument: previous, unmodified source directory.
set -eu
umask 077
base="${1:-}"
if [[ -n "$base" ]];then base="${base:A}";fi
cd "${0:A:h}/.."
tmp=$(mktemp -d /private/tmp/bc-render.XXXXXXXX)
echo "$tmp"
ffmpeg -v error -f lavfi -i 'color=s=3840x2160:r=10:d=8' -c:v libx264 -preset ultrafast "$tmp/input.mp4"
function measureCaptionRender {
 local h="$tmp/$1"
 mkdir -p "$h"
 clang -I"$2" -DBC_CLIP_TEST -target arm64-apple-macos13.0 -fobjc-arc -O2 -Wno-deprecated-declarations tools/PerfRender.m src/BCLanguage.m -framework Cocoa -framework AVFoundation -framework AVKit -framework Vision -framework MediaToolbox -framework QuartzCore -framework CoreMedia -framework UniformTypeIdentifiers -o "$h/check"
 for n in 80 8;do
  HOME="$h" CFFIXED_USER_HOME="$h" /usr/bin/time -l "$h/check" "$tmp/input.mp4" "$h/$n.mp4" "$n" 2>"$h/log$n"
  echo "$1 distinct=$n"
  grep -E 'peak memory|real ' "$h/log$n"
  ffmpeg -v error -i "$h/$n.mp4" -vf 'crop=3400:660:200:1200,scale=340:66,format=gray' -f rawvideo "$h/$n.raw"
 done
}
if [[ -n "$base" ]];then measureCaptionRender before "$base";fi
measureCaptionRender after src
python3 - "$tmp" <<'PY'
from pathlib import Path
import sys
root=Path(sys.argv[1])
for n in [80,8]:
    name=str(n)+'.raw'
    output=(root/'after'/name).read_bytes()
    assert len(output)==80*22440 and all(max(output[i:i+22440])>160 for i in range(0,len(output),22440))
    if (root/'before').exists():
        source=(root/'before'/name).read_bytes()
        assert len(source)==len(output)
        diff=sum(abs(a-b) for a,b in zip(output,source))/len(output)
        print(n,'mean abs difference',diff)
        assert diff<1
PY
