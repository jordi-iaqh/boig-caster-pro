#!/bin/zsh
set -eu
umask 077
exe="${1:A}/Contents/MacOS/MesaRealizacion"
LC_ALL=C grep -aFq -- '--qa-studio' "$exe"
root=$(mktemp -d /private/tmp/boig-plans.XXXXXXXX)
trap 'rm -rf "$root"' EXIT
ffmpeg -v error -f lavfi -i 'testsrc2=size=1920x1080:rate=30000/1001' -f lavfi -i sine=frequency=440:sample_rate=48000 -t 18 -af volume=0.05 -c:v libx264 -preset ultrafast -pix_fmt yuv420p -c:a aac -ac 2 "$root/signal.mp4"
for lang in es en; do
 h="$root/$lang/isolated-qa"
 mkdir -p "$h/Movies"
 touch "$h/QA_ONLY"
 cp "$root/signal.mp4" "$h/"
 HOME="$h" CFFIXED_USER_HOME="$h" QA_SECONDS=3 QA_HEIGHT=1080 QA_PLANS=1 QA_PORT=0 "$exe" --qa-studio -BCProInterfaceLanguage "$lang" >"$h/log" 2>&1 || { tail -16 "$h/log";exit 1; }
 grep '^FILE PLAN' "$h/log"
 python3 - "$h/Movies" <<'PY'
from pathlib import Path
import sys,subprocess,json
files=sorted(f for f in Path(sys.argv[1]).rglob('*') if f.suffix in ('.mp4','.mov'))
assert len(files)==5,files
for n,f in enumerate(files):
 streams=json.loads(subprocess.check_output(['ffprobe','-v','error','-of','json','-show_streams',f]))['streams']
 v,a=sorted(streams,key=lambda s:s['codec_type'],reverse=True)
 print(v['codec_name'],v['profile'],v['bit_rate'],v['duration'],a['codec_name'])
 assert float(v['duration'])>2
 if n<4:
  assert v['codec_name']=='h264' and v['profile']==('Main' if n<3 else 'High') and a['codec_name']=='aac'
  assert abs(float(v['bit_rate'])/([3,4,6,10][n]*1e6)-1)<.3
 else:
  assert v['codec_name']=='prores' and v['profile']=='LT' and a['codec_name']=='pcm_s24le'
 subprocess.run(['ffmpeg','-v','error','-xerror','-i',f,'-f','null','-'],check=True)
PY
done
