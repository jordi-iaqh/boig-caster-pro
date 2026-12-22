#!/bin/zsh
set -eu
umask 077
exe="${1:A}/Contents/MacOS/MesaRealizacion"
LC_ALL=C grep -aFq -- '--qa-studio' "$exe"
root=$(mktemp -d /private/tmp/boig-moments.XXXXXXXX)
echo "$root"
model="$HOME/Library/Application Support/Boig Caster Pro/IA/whisper.bin"
[[ -r "$model" ]] || model="$HOME/Library/Application Support/JBDictado/models/whisper.bin"
test -r "$model"
for lang in es en;do
 h="$root/$lang/isolated-qa"
 mkdir -p "$h/Movies" "$h/Library/Application Support/Boig Caster Pro/IA";touch "$h/QA_ONLY"
 ln -s "$model" "$h/Library/Application Support/Boig Caster Pro/IA/whisper.bin"
 if [[ $lang = es ]];then
 say -v Monica -o "$h/voice.aiff" '¿Cuál es el error más común al grabar una entrevista? El problema es que muchas personas se olvidan de comprobar el sonido. Mi consejo es grabar diez segundos y escuchar el resultado con auriculares antes de empezar.'
 else
 say -v Samantha -o "$h/voice.aiff" 'What is the most common mistake when recording an interview? The problem is that many people forget to check the sound. My advice is to record ten seconds and listen to the result with headphones before you start.'
 fi
 mkdir -p "$h/Test_PGM" "$h/Exports"
 ffmpeg -nostdin -v error -f lavfi -i 'color=c=0x304060:size=640x360:rate=30' -i "$h/voice.aiff" -af apad -ar 48000 -t 21 -c:v libx264 -preset ultrafast -pix_fmt yuv420p -c:a aac -ac 2 "$h/Test_PGM/0001.mp4"
 echo '{"markers":[],"files":[{"file":"Test_PGM/0001.mp4","start":0,"duration":21,"width":640,"height":360,"frames":630}]}' > "$h/report.json"
 shasum "$h"/Test_PGM/*.mp4 > "$h/originals"
 HOME="$h" CFFIXED_USER_HOME="$h" QA_TRANSCRIPT=1 QA_MOMENTS=1 "$exe" --qa-studio -BCProInterfaceLanguage "$lang" > "$h/log" 2>&1 || { echo "error $?";tail -30 "$h/log";exit 1; }
 shasum -c "$h/originals"
 grep "^PICK " "$h/log"
 python3 - "$h" "$lang" <<'PY'
from pathlib import Path
import sys,json,subprocess,re
h=Path(sys.argv[1])
sizes=[]
log=(h/'log').read_text()
expected=float(re.search(r'^PICK [0-9.]+ ([0-9.]+)',log,re.M).group(1))
assert 8<=expected<=21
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
