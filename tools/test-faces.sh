#!/bin/zsh
set -eu
umask 077
exe="${1:A}/Contents/MacOS/MesaRealizacion"
LC_ALL=C grep -aFq -- '--qa-studio' "$exe"
root=$(mktemp -d /private/tmp/boig-face.XXXXXXXX)
echo "$root"
src="${0:A:h}/../../../boigcaster-web/public/assets/v5/prog-pod-1.webp"
ffmpeg -v error -f lavfi -i 'color=c=0x00ff00:size=960x540:rate=30' -f lavfi -i 'sine=frequency=420:sample_rate=48000' -t 4 -c:v libx264 -pix_fmt yuv420p -c:a aac "$root/blank.mp4"
ffmpeg -v error -i "$root/blank.mp4" -i "$src" -filter_complex "[1:v]scale=720:404,crop=244:288:124:12[person];[0:v][person]overlay=x='100+120*t':y=118[out]" -map '[out]' -map 0:a -c:v libx264 -pix_fmt yuv420p -c:a copy "$root/input.mp4"
for lang in es en;do
 h="$root/$lang/isolated-qa"
 mkdir -p "$h/Test_PGM" "$h/Exports";touch "$h/QA_ONLY"
 cp "$root/input.mp4" "$h/Test_PGM/0001.mp4";cp "$root/blank.mp4" "$h/"
 HOME="$h" CFFIXED_USER_HOME="$h" QA_FACES=1 "$exe" --qa-studio -BCProInterfaceLanguage "$lang" > "$h/log" 2>&1 || { echo "error $?";tail -16 "$h/log";exit 1; }
 cmp "$root/input.mp4" "$h/Test_PGM/0001.mp4"
 grep -E 'FACE |PREVIEW|EMPTY' "$h/log"
 python3 - "$h" <<'PY'
import json,subprocess,sys,re
from pathlib import Path
h=Path(sys.argv[1])
f,=(h/'Exports').glob('*.mp4')
streams=json.loads(subprocess.check_output(['ffprobe','-v','error','-show_streams','-of','json',f]))['streams']
v=next(s for s in streams if s['codec_type']=='video')
a=next(s for s in streams if s['codec_type']=='audio')
assert (v['width'],v['height'],int(v['nb_frames']))==(1080,1920,120)
assert abs(float(a['duration'])-4)<.05
subprocess.run(['ffmpeg','-v','error','-xerror','-i',f,'-f','null','-'],check=True)
for i,scale,tx in re.findall(r'PREVIEW (\d+) (\S+) (\S+)',(h/'log').read_text()):
 pixels=subprocess.check_output(['ffmpeg','-v','error','-ss',i,'-i',f,'-vf','scale=270:480,format=rgb24','-frames:v','1','-f','rawvideo','-'])
 xs=[x for x in range(270) if pixels[3*(205*270+x)+1]-max(pixels[3*(205*270+x)],pixels[3*(205*270+x)+2])<100]
 mid=(min(xs)+max(xs)+1)*2
 preview=(222+120*int(i))*float(scale)+float(tx)
 print(i,mid,preview)
 assert abs(mid-540)<125 and abs(mid-preview)<20 and max(xs)-min(xs)>170
PY
done
