#!/bin/zsh
set -eu
umask 077
exe="${1:A}/Contents/MacOS/MesaRealizacion"
LC_ALL=C grep -aFq -- '--qa-studio' "$exe"
root=$(mktemp -d /private/tmp/boig-audio.XXXXXXXX)
echo "$root"
ffmpeg -v error -f lavfi -i color=size=640x360:rate=30 -t 4 -c:v libx264 "$root/mute.mp4"
for lang in es en; do
 h="$root/$lang/isolated-qa"
 mkdir -p "$h/Exports";touch "$h/QA_ONLY"
 cp "$root/mute.mp4" "$h/"
 if [[ $lang == es ]];then
 say -v Mónica -o "$h/test.aiff" 'Esta es una prueba de sonido para redes sociales.'
 else
 say -v Samantha -o "$h/test.aiff" 'This is a sound check for social media.'
 fi
 makeAudio(){
 ffmpeg -v error -i "$h/mute.mp4" "${@:2}" -t 4 -c:v copy -c:a aac -b:a 192k "$h/$1.mp4"
 }
 makeAudio quiet -f lavfi -i sine=frequency=1000:sample_rate=48000 -af volume=-10dB
 makeAudio loud -f lavfi -i sine=frequency=500:sample_rate=44100 -af volume=6 -ac 2
 makeAudio silent -f lavfi -i anullsrc=r=48000:cl=stereo
 makeAudio peaks -f lavfi -i 'aevalsrc=sin(2*PI*440*t)*if(between(t\,2\,2.01)\,0.91\,0.05):s=48000'
 makeAudio voice -i "$h/test.aiff" -af 'loudnorm=I=-25:TP=-4:LRA=10,apad' -ar 48000 -ac 2
 (cd "$h" && shasum -a 256 *.mp4 > originals)
 HOME="$h" CFFIXED_USER_HOME="$h" QA_AUDIO=1 "$exe" --qa-studio -BCProInterfaceLanguage "$lang" > "$h/log" 2>&1 || { echo "error $?";tail -c 950 "$h/log";exit 1; }
 (cd "$h" && shasum -a 256 -c originals)
 grep 'AUDIO ' "$h/log"
 python3 - "$h" <<'PY'
import sys,subprocess,re,pathlib,json
h=pathlib.Path(sys.argv[1])
def measure(file):
 log=subprocess.check_output(['ffmpeg','-nostats','-i',str(file),'-af','ebur128=peak=true','-f','null','-'],stderr=subprocess.STDOUT,text=True)
 return tuple(float(re.findall(pattern,log)[-1]) for pattern in [r'I:\s+([-\d.inf]+) LUFS',r'Peak:\s+([-\d.inf]+) dBFS'])
for i,name in enumerate(['quiet','quiet','quiet','loud','silent','peaks','voice'],1):
 out=next((h/'Exports').glob('*-%03d.mp4'%i))
 src=h/(name+'.mp4')
 before=measure(src)
 level,peak=measure(out)
 print(i,name,before,level,peak,flush=True)
 meta=json.loads(subprocess.check_output(['ffprobe','-v','error','-show_streams','-of','json',str(out)]))['streams']
 assert len(meta)==2 and all(abs(float(s['duration'])-(3 if i==3 else 4))<.05 for s in meta)
 assert peak<=-1
 if i==1: assert abs(before[0]-level)<.3
 elif name=='silent': assert peak==float('-inf')
 elif name=='peaks': assert level>before[0] and peak<=-1
 else: assert abs(level+16)<1.0
PY
done
