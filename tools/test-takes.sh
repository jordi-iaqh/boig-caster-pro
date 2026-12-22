#!/bin/zsh
set -eu
umask 077
exe="${1:A}/Contents/MacOS/MesaRealizacion"
LC_ALL=C grep -aFq -- '--qa-studio' "$exe"
root=$(mktemp -d /private/tmp/boig-takes.XXXXXXXX)
echo "$root"
model="$HOME/Library/Application Support/Boig Caster Pro/IA/whisper.bin"
[[ -r "$model" ]] || model="$HOME/Library/Application Support/JBDictado/models/whisper.bin"
test -r "$model"
for lang in es en;do
 h="$root/$lang/isolated-qa"
 mkdir -p "$h/Movies" "$h/Library/Application Support/Boig Caster Pro/IA";touch "$h/QA_ONLY"
 ln -s "$model" "$h/Library/Application Support/Boig Caster Pro/IA/whisper.bin"
 if [[ $lang = es ]];then
 say -v Monica -o "$h/voice.aiff" 'Hoy te voy a enseñar cómo grabar. Otra vez. [[slnc 350]] Hoy te voy a enseñar cómo grabar un vídeo con sonido profesional.'
 else
 say -v Samantha -o "$h/voice.aiff" 'Today I will show you how to record. Start over. [[slnc 350]] Today I will show you how to record a video with professional sound.'
 fi
 mkdir -p "$h/Test_PGM" "$h/Exports"
 ffmpeg -nostdin -v error -f lavfi -i 'color=c=0x304060:size=640x360:rate=30' -i "$h/voice.aiff" -af apad -ar 48000 -t 13 -c:v libx264 -preset ultrafast -pix_fmt yuv420p -c:a aac -ac 2 "$h/Test_PGM/0001.mp4"
 echo '{"markers":[],"files":[{"file":"Test_PGM/0001.mp4","start":0,"duration":13,"width":640,"height":360,"frames":390}]}' > "$h/report.json"
 shasum "$h"/Test_PGM/*.mp4 > "$h/originals"
 HOME="$h" CFFIXED_USER_HOME="$h" QA_TRANSCRIPT=1 QA_TAKES=1 QA_CLEAN=1 "$exe" --qa-studio -BCProInterfaceLanguage "$lang" > "$h/log" 2>&1 || { echo "error $?";tail -30 "$h/log";exit 1; }
 shasum -c "$h/originals"
 grep "^EDIT " "$h/log"
 python3 - "$h" "$lang" <<'PY'
from pathlib import Path
import sys,json,subprocess,re
h=Path(sys.argv[1])
sizes=[]
log=(h/'log').read_text()
match=re.search(r'^EDIT ([0-9.]+) (.+)',log,re.M)
expected=float(match.group(1))
words=match.group(2).lower()
assert words.count('today' if sys.argv[2]=='en' else 'hoy')==1
assert 'otra vez' not in words and 'start over' not in words and 'prof' in words
assert 2<expected<9
for f in (h/'Exports').glob('*.mp4'):
 streams=json.loads(subprocess.check_output(['ffprobe','-v','error','-show_streams','-of','json',f]))['streams']
 v=next(x for x in streams if x['codec_type']=='video')
 a=next(x for x in streams if x['codec_type']=='audio')
 assert abs(float(v['duration'])-float(a['duration']))<.1
 assert abs(float(v['duration'])-expected)<.08
 sizes.append((v['width'],v['height']))
 pixels=subprocess.check_output(['ffmpeg','-v','error','-ss','0.5','-i',f,'-vf','scale=320:180,format=rgb24','-vframes','1','-f','rawvideo','-'])
 assert len(pixels)==320*180*3
 assert all(abs(a-b)<10 for a,b in zip(pixels[:3],(48,64,96))),pixels[:3]
 assert sum(min(pixels[i:i+3])>200 for i in range(0,len(pixels),3))>4
 subprocess.run(['ffmpeg','-v','error','-xerror','-i',f,'-f','null','-'],check=True)
print(sizes)
assert sorted(sizes)==[(640,360),(1080,1920)]
PY
done
