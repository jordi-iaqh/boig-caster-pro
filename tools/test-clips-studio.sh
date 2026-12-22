#!/bin/zsh
set -eu
umask 077
exe="${1:A}/Contents/MacOS/MesaRealizacion"
LC_ALL=C grep -aFq -- '--qa-studio' "$exe"
root=$(mktemp -d /private/tmp/boig-studio-clips.XXXXXXXX)
echo "$root"
ffmpeg -nostdin -v error -f lavfi -i 'testsrc2=size=1920x1080:rate=30000/1001' -f lavfi -i 'sine=frequency=440:sample_rate=48000' -t 10 -c:v libx264 -preset ultrafast -pix_fmt yuv420p -c:a aac -ac 2 "$root/signal.mp4"
for lang in es en;do
 h="$root/$lang/isolated-qa"
 mkdir -p "$h/Movies";touch "$h/QA_ONLY";cp "$root/signal.mp4" "$h/"
 HOME="$h" CFFIXED_USER_HOME="$h" QA_HEIGHT=1080 QA_PORT=0 QA_SECONDS=8 QA_SPLIT_SECONDS=2 QA_ISO=1 QA_JOINT=1 QA_MARKERS=1 QA_HIGHLIGHTS=1 "$exe" --qa-studio -BCProInterfaceLanguage "$lang" > "$h/log" 2>&1 || { tail -18 "$h/log";exit 1; }
 grep -E '^CLIPS|^END' "$h/log"
 python3 - "$h/Exports" <<'PY'
from pathlib import Path
import subprocess as sp,json,sys
def frame(f,filters):
 return sp.check_output(['ffmpeg','-loglevel','error','-ss','1','-i',f,'-frames:v','1','-vf',filters+',scale=54:96,format=gray','-f','rawvideo','-'])
def diff(a,b):
 assert len(a)==len(b)==54*96
 return sum(abs(x-y) for x,y in zip(a,b))/len(a)
files=sorted(Path(sys.argv[1]).glob('*.mp4'))
assert len(files)==3
for i,f in enumerate(files):
 streams=json.loads(sp.check_output(['ffprobe','-v','error','-show_streams','-of','json',f]))['streams']
 video=next(t for t in streams if t['codec_type']=='video')
 audio=next(t for t in streams if t['codec_type']=='audio')
 print(f.name,video['width'],video['height'],video['duration'],audio['duration'],video['nb_frames'])
 assert (video['width'],video['height'])==((1080,1920) if i else (1920,1080))
 assert abs(float(video['duration'])-3)<.034 and abs(float(audio['duration'])-3)<.034
left,right=[frame(f,'null') for f in files[1:]]
refs=[frame(files[0],f'crop=405:720:{x}:252:exact=1') for x in [0,1515]]
print('error left/right vs opposite',diff(left,refs[0]),diff(right,refs[1]),diff(left,refs[1]),diff(right,refs[0]))
assert diff(left,refs[0])<12 and diff(right,refs[1])<12 and diff(left,right)>15
PY
done
