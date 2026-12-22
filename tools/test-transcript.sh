#!/bin/zsh
set -eu
umask 077
exe="${1:A}/Contents/MacOS/MesaRealizacion"
LC_ALL=C grep -aFq -- '--qa-studio' "$exe"
root=$(mktemp -d /private/tmp/boig-transcript.XXXXXXXX)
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
 mkdir -p "$h/Test_PGM" "$h/Exports"
 for n in 0001 0002;do
   delay=300
   [[ "$n" = 0002 ]] && delay=43500
   ffmpeg -nostdin -v error -f lavfi -i 'color=c=0x304060:size=640x360:rate=30' -i "$h/voice.aiff" -af "adelay=${delay}:all=1,apad" -ar 48000 -t 48 -c:v libx264 -preset ultrafast -pix_fmt yuv420p -c:a aac -ac 2 "$h/Test_PGM/$n.mp4"
 done
 echo '{"markers":[],"files":[{"file":"Test_PGM/0001.mp4","start":0,"duration":48,"width":640,"height":360,"frames":1440},{"file":"Test_PGM/0002.mp4","start":48,"duration":48,"width":640,"height":360,"frames":1440}]}' > "$h/report.json"
 shasum "$h"/Test_PGM/*.mp4 > "$h/originals"
 HOME="$h" CFFIXED_USER_HOME="$h" QA_TRANSCRIPT=1 "$exe" --qa-studio -BCProInterfaceLanguage "$lang" > "$h/log" 2>&1 || { echo "error $?";tail -10 "$h/log";exit 1; }
 shasum -c "$h/originals"
 python3 - "$h" "$lang" <<'PY'
from pathlib import Path
import sys,json,subprocess,re
h=Path(sys.argv[1])
s=(h/'Full.srt').read_text()
print(s[:350])
assert ('probando' if sys.argv[2]=='es' else 'testing') in s.lower()
assert 'thank you' not in s.lower() and 'gracias' not in s.lower()
assert not re.search(r'00:00:[1-5]\d,\d{3} -->',s)
for f in ['Full.srt','Full.txt']:
 assert ('Edited text' if sys.argv[2]=='en' else 'Texto corregido') in (h/f).read_text()
assert re.search(r'00:01:3\d,\d{3} -->',s)
sizes=[]
for f in (h/'Exports').glob('*.mp4'):
 streams=json.loads(subprocess.check_output(['ffprobe','-v','error','-show_streams','-of','json',f]))['streams']
 v=next(x for x in streams if x['codec_type']=='video')
 a=next(x for x in streams if x['codec_type']=='audio')
 assert abs(float(v['duration'])-float(a['duration']))<.1
 sizes.append((v['width'],v['height']))
 pixels=subprocess.check_output(['ffmpeg','-v','error','-ss','1','-i',f,'-vf','scale=320:180,format=rgb24','-vframes','1','-f','rawvideo','-'])
 assert len(pixels)==320*180*3
 assert all(abs(a-b)<10 for a,b in zip(pixels[:3],(48,64,96))),pixels[:3]
 assert sum(min(pixels[i:i+3])>200 for i in range(0,len(pixels),3))>4
 subprocess.run(['ffmpeg','-v','error','-xerror','-i',f,'-f','null','-'],check=True)
print(sizes)
assert sorted(sizes)==[(640,360),(1080,1920)]
PY
done
