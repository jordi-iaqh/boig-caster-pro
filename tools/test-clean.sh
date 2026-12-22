#!/bin/zsh
set -eu
umask 077
exe="${1:A}/Contents/MacOS/MesaRealizacion"
LC_ALL=C grep -aFq -- '--qa-studio' "$exe"
root=$(mktemp -d /private/tmp/boig-clean.XXXXXXXX)
echo "$root"
model="$HOME/Library/Application Support/Boig Caster Pro/IA/whisper.bin"
[[ -r "$model" ]] || model="$HOME/Library/Application Support/JBDictado/models/whisper.bin"
test -r "$model"
for lang in es en;do
 h="$root/$lang/isolated-qa"
 mkdir -p "$h/Movies" "$h/Library/Application Support/Boig Caster Pro/IA";touch "$h/QA_ONLY"
 ln -s "$model" "$h/Library/Application Support/Boig Caster Pro/IA/whisper.bin"
 if [[ $lang = es ]];then
 say -v Monica -o "$h/voice.aiff" 'Hoy estamos aquí, eh, [[slnc 1600]] para grabar un vídeo de prueba.'
 else
 say -v Samantha -o "$h/voice.aiff" 'Today we are here, um, [[slnc 1600]] to record a test video.'
 fi
 mkdir -p "$h/Test_PGM" "$h/Exports"
 ffmpeg -nostdin -v error -f lavfi -i 'color=c=0x304060:size=640x360:rate=30' -i "$h/voice.aiff" -af apad -ar 48000 -t 5 -c:v libx264 -preset ultrafast -pix_fmt yuv420p -c:a aac -ac 2 "$h/Test_PGM/0001.mp4"
 echo '{"markers":[],"files":[{"file":"Test_PGM/0001.mp4","start":0,"duration":5,"width":640,"height":360,"frames":150}]}' > "$h/report.json"
 shasum "$h"/Test_PGM/*.mp4 > "$h/originals"
 HOME="$h" CFFIXED_USER_HOME="$h" QA_TRANSCRIPT=1 QA_CLEAN=1 "$exe" --qa-studio -BCProInterfaceLanguage "$lang" > "$h/log" 2>&1 || { echo "error $?";tail -30 "$h/log";exit 1; }
 shasum -c "$h/originals"
 grep MASK "$h/log"
 python3 - "$h" "$lang" <<'PY'
from pathlib import Path
import sys,json,subprocess,re
h=Path(sys.argv[1])
sizes=[]
log=(h/'log').read_text()
assert all('MASK '+str(n) in log for n in range(4))
def measure(f):
 import array
 data=array.array('h',subprocess.check_output(['ffmpeg','-v','error','-i',f,'-ar','16000','-ac','1','-f','s16le','-']))
 loud=[max(map(abs,data[i:i+160]))>130 for i in range(0,len(data),160)]
 return len(data)/16000,sum(loud)*.01,max(map(len,''.join('x' if x else '-' for x in loud).split('x')))*.01
source=measure(h/'Test_PGM'/'0001.mp4')
print('Source',source)
assert source[2]>1.2
for f in (h/'Exports').glob('*.mp4'):
 streams=json.loads(subprocess.check_output(['ffprobe','-v','error','-show_streams','-of','json',f]))['streams']
 v=next(x for x in streams if x['codec_type']=='video')
 a=next(x for x in streams if x['codec_type']=='audio')
 assert abs(float(v['duration'])-float(a['duration']))<.1
 result=measure(f)
 print('Result',result)
 assert result[2]<.55 and .20<source[1]-result[1]<.55 and source[0]-result[0]>1.4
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
