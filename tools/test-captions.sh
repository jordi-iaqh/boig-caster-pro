#!/bin/zsh
set -eu
umask 077
exe="${1:A}/Contents/MacOS/MesaRealizacion"
LC_ALL=C grep -aFq -- '--qa-studio' "$exe"
root=$(mktemp -d /private/tmp/boig-captions.XXXXXXXX)
echo "$root"
model="$HOME/Library/Application Support/Boig Caster Pro/IA/whisper.bin"
[[ -r "$model" ]] || model="$HOME/Library/Application Support/JBDictado/models/whisper.bin"
test -r "$model"
for lang in es en;do
 h="$root/$lang/isolated-qa"
 mkdir -p "$h/Movies" "$h/Library/Application Support/Boig Caster Pro/IA";touch "$h/QA_ONLY"
 ln -s "$model" "$h/Library/Application Support/Boig Caster Pro/IA/whisper.bin"
 if [[ "$lang" == es ]];then
 say -v Monica -o "$h/voice.aiff" 'Hola, estamos probando los subtítulos de este vídeo.'
 else
 say -v Samantha -o "$h/voice.aiff" 'Hello, we are testing the captions for this video.'
 fi
 ffmpeg -nostdin -v error -f lavfi -i 'color=c=0x304060:size=1920x1080:rate=30000/1001' -stream_loop -1 -i "$h/voice.aiff" -ar 48000 -t 10 -c:v libx264 -preset ultrafast -pix_fmt yuv420p -c:a aac -ac 2 "$h/signal.mp4"
 HOME="$h" CFFIXED_USER_HOME="$h" QA_HEIGHT=1080 QA_PORT=0 QA_SECONDS=8 QA_SPLIT_SECONDS=2 QA_ISO=1 QA_JOINT=1 QA_MARKERS=1 QA_HIGHLIGHTS=1 QA_CAPTIONS=1 "$exe" --qa-studio -BCProInterfaceLanguage "$lang" > "$h/log" 2>&1 || { tail -12 "$h/log";exit 1; }
 grep -E '^CLIPS|^END' "$h/log"
 python3 - "$h/Exports" <<'PY'
from pathlib import Path
import subprocess as sp,json,sys
fs=sorted(Path(sys.argv[1]).glob('*.mp4'))
assert len(fs)==3
for i,f in enumerate(fs):
 streams=json.loads(sp.check_output(['ffprobe','-v','error','-show_streams','-of','json',f]))['streams']
 v=next(t for t in streams if t['codec_type']=='video')
 a=next(t for t in streams if t['codec_type']=='audio')
 assert (v['width'],v['height'])==((1080,1920) if i==2 else (1920,1080))
 assert int(v['nb_frames'])==90 and abs(float(a['duration'])-3)<.034
 frames=sp.check_output(['ffmpeg','-v','error','-i',f,'-vf','fps=5,scale=360:320,format=gray','-f','rawvideo','-'])
 n=360*320
 bright=[sum(x>160 for x in frames[j+int(n*.55):j+int(n*.77)]) for j in range(0,len(frames),n)]
 print(f.name,bright)
 assert max(bright[7:])>50 if i else max(bright[7:])<10
PY
done
