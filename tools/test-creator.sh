#!/bin/zsh
set -eu
umask 077
exe="${1:A}/Contents/MacOS/MesaRealizacion"
LC_ALL=C grep -aFq -- '--qa-studio' "$exe"
root=$(mktemp -d /private/tmp/boig-creator.XXXXXXXX)
echo "$root"
ffmpeg -v error -f lavfi -i 'color=size=320x180:rate=10,drawbox=c=red:t=fill:enable=gte(t\,40)' -f lavfi -i sine=frequency=440:sample_rate=48000 -af volume=-10dB -c:a aac -t 60 -c:v libx264 -preset ultrafast "$root/input.mp4"
for lang in es en;do
 h="$root/$lang/isolated-qa"
 mkdir -p "$h/Test_PGM";touch "$h/QA_ONLY";cp "$root/input.mp4" "$h/Test_PGM/0001.mp4"
 a='El micrófono';b='La entrevista';other=en
 if [[ "$lang" == en ]];then a='The microphone';b='The interview';other=es;fi
 echo '{"files":[{"file":"Test_PGM/0001.mp4","start":5,"duration":60,"frames":600,"width":320,"height":180}],"markers":[{"type":"chapter","start":25,"end":25,"back":0,"note":"'"$a"'"},{"type":"chapter","start":45,"end":45,"back":0,"note":"'"$b"'"}]}' > "$h/report.json"
 HOME="$h" CFFIXED_USER_HOME="$h" QA_CREATOR=1 QA_CHAPTERS=1 "$exe" --qa-studio -BCProInterfaceLanguage "$lang" >"$h/write.log" 2>&1 || { echo "error $?";cat "$h/write.log";exit 1; }
 cmp "$root/input.mp4" "$h/Test_PGM/0001.mp4"
 test "$(grep -c '^MAIN_AUDIO measure' "$h/write.log")" = 1
 test "$(grep -c '^MAIN_AUDIO reuse' "$h/write.log")" = 1
 grep PACKAGE "$h/write.log"
 python3 - "$h" "$lang" <<'PY'
import pathlib,sys,json,subprocess,re
h=pathlib.Path(sys.argv[1])
d=h/('Contenido' if sys.argv[2]=='es' else 'Content')
assert not list(h.glob('.boig-*'))
srt=(d/'YouTube/Video.srt').read_text()
assert srt==(h/(d.name+'-1')/'YouTube/Video.srt').read_text()
txt=(d/'TXT/Transcript.txt').read_text()
print(srt,(d/'YouTube/Chapters.txt').read_text())
assert srt.count('-->')==5 and '00:00:26,240 --> 00:00:36,240' in srt and '00:00:46,240' in srt
assert '00:00:26.240' in txt and txt.count('[')==5
assert '00:26 '+('La entrevista' if sys.argv[2]=='es' else 'The interview') in (d/'YouTube/Chapters.txt').read_text()
for f,t,w in [('YouTube/Video.mp4',46.24,320),('Podcast/Podcast.m4a',46.24,0),('Shorts/Clip-001.mp4',2,1080)]:
 path=str(d/f)
 streams=json.loads(subprocess.check_output(['ffprobe','-v','error','-show_streams','-of','json',path]))['streams']
 print(f,[(s['codec_type'],s['duration']) for s in streams])
 assert len(streams)==(2 if w else 1) and all(abs(float(s['duration'])-t)<.11 for s in streams)
 assert not w or any(s.get('width')==w and s.get('height')==(1920 if w==1080 else 180) for s in streams)
 audio=subprocess.check_output(['ffmpeg','-nostats','-i',path,'-vn','-af','ebur128','-f','null','-'],stderr=subprocess.STDOUT,text=True)
 level=float(re.findall(r'I:\s+([-\d.inf]+) LUFS',audio)[-1]);print(level)
 assert abs(level+16)<.6
for i in range(1,4):
 assert (d/('JPEG/%d.jpg'%i)).read_bytes()[:2]==b'\xff\xd8'
for pos in [26,26.5]:
 pixel=subprocess.check_output(['ffmpeg','-v','error','-ss',str(pos),'-i',str(d/'YouTube/Video.mp4'),'-vf','crop=8:8:10:10','-frames:v','1','-pix_fmt','rgb24','-f','rawvideo','-'])
 assert (pixel[0]>170)==(pos>26.24)
PY
done
