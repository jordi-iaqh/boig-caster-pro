#!/bin/zsh
# Local ES/EN QA. Creates only synthetic media in a unique temporary directory.
set -eu
cd "${0:A:h}/.."
R=$(mktemp -d /private/tmp/boig-highlights.XXXXXX)
echo "QA: $R"
(
set -eu
cd "$R";mkdir -p session/{Test_PGM,Test_ISO02_Cam_9x16}
cd session
for n in 1 2;do
 col=red; [[ $n == 2 ]] && col=blue
 ffmpeg -loglevel error -f lavfi -i "color=c=${col}:size=1920x1080:rate=30" -f lavfi -i "sine=frequency=1000:sample_rate=48000" -t 6 -c:v libx264 -preset ultrafast -c:a aac "Test_PGM/000$n.mp4"
 ffmpeg -loglevel error -f lavfi -i "color=c=${col}:size=1080x1920:rate=30" -f lavfi -i "sine=frequency=1000:sample_rate=48000" -t 6 -c:v libx264 -preset ultrafast -c:a aac "Test_ISO02_Cam_9x16/000$n.mov"
done
python3 - <<'PY'
import json
files=[dict(file=f'{lane}/000{i+1}.{ext}',start=offset+6*i,duration=6,frames=180,width=w,height=h,audioSamples=288000) for lane,ext,offset,w,h in [('Test_PGM','mp4',0,1920,1080),('Test_ISO02_Cam_9x16','mov',2,1080,1920)] for i in [0,1]]
json.dump(dict(schema=2,files=files,markers=[{'label':'Short','note':'Test','end':9,'back':30},{'label':'Short','end':11,'back':0}]),open('report.json','w'))
PY
)
(
set -eu
mkdir -p "$R/longtest/isolated-qa" "$R/longtest/out" "$R/longtest/Long_PGM"
cd "$R/longtest"
for n in 1 2;do
 ffmpeg -y -loglevel error -f lavfi -i "testsrc2=size=480x270:rate=30000/1001" -f lavfi -i "sine=frequency=1000:sample_rate=48000" -vf scale=1920:1080 -t 50.05 -c:v h264_videotoolbox -b:v 6M -c:a aac "Long_PGM/000$n.mp4"
done
python3 - <<'PY'
import json
files=[dict(file=f'Long_PGM/000{i+1}.mp4',start=50.05*i,duration=50.05,frames=1500,width=1920,height=1080,audioSamples=2402400) for i in [0,1]]
json.dump(dict(schema=1,files=files,markers=[{'label':'Short','end':95,'back':90}]),open('report.json','w'))
PY
)
set -eu
a="$R/ClipQA.app/Contents"
mkdir -p "$a/MacOS" "$a/Resources"
cp i18n/ProEnglish.json "$a/Resources/"
clang -DBC_CLIP_TEST -target arm64-apple-macos13.0 -fobjc-arc -O2 -Wno-deprecated-declarations tools/HighlightsQA.m src/BCLanguage.m -framework Cocoa -framework AVFoundation -framework Vision -framework MediaToolbox -framework AVKit -framework QuartzCore -framework CoreMedia -framework UniformTypeIdentifiers -o "$a/MacOS/QA"
for lang in es en;do
 h="$R/$lang/isolated-qa";mkdir -p "$h" "$R/$lang/out"
 HOME="$h" CFFIXED_USER_HOME="$h" "$a/MacOS/QA" "$R/session/report.json" "$R/$lang/out" -BCProInterfaceLanguage "$lang" > "$R/$lang/log" 2>&1 || { tail -12 "$R/$lang/log";exit 1; }
 tail -6 "$R/$lang/log"
done
cd "$R/longtest"
HOME="$PWD/isolated-qa" CFFIXED_USER_HOME="$PWD/isolated-qa" "$a/MacOS/QA" "$PWD/report.json" "$PWD/out" -BCProInterfaceLanguage es >log 2>&1 || { tail -12 log;exit 1; }
tail -5 log
cd "$R"
python3 - <<'PY'
from pathlib import Path
import subprocess as s, json,array
for lang in ['es','en']:
 out=Path(lang)/'out'
 assert len(list(out.iterdir()))==3
 for f in out.glob('*.mp4'):
  if f.stat().st_size<10:continue
  info=json.loads(s.check_output(['ffprobe','-v','error','-show_streams','-of','json',f]))
  v=next(x for x in info['streams'] if x['codec_type']=='video')
  a=next(x for x in info['streams'] if x['codec_type']=='audio')
  frames=s.check_output(['ffmpeg','-v','error','-i',f,'-vf','scale=1:1,format=rgb24','-an','-f','rawvideo','-'])
  colors=''.join('r' if frames[i]>frames[i+2] else 'b' for i in range(0,len(frames),3))
  pcm=array.array('h',s.check_output(['ffmpeg','-v','error','-i',f,'-ac','1','-vn','-f','s16le','-']))
  print(f,v['width'],v['height'],v['nb_frames'],colors.count('r'),colors.count('b'),a['duration'],len(pcm),min(max(map(abs,pcm[i:i+480])) for i in range(69600,74400,480)))
  assert colors=='r'*45+'b'*75 and int(v['nb_frames'])==120
  assert abs(float(a['duration'])-4)<.001 and abs(float(v['duration'])-4)<.001
  assert min(max(map(abs,pcm[i:i+480])) for i in range(69600,74400,480))>2000
  assert (v['width'],v['height'])==((1920,1080) if '001-001' in f.name else (1080,1920))
PY
python3 - <<'PY'
import json,subprocess
f='longtest/out/Clip-001-001.mp4'
streams=json.loads(subprocess.check_output(['ffprobe','-v','error','-show_streams','-of','json',f]))['streams']
video=next(s for s in streams if s['codec_type']=='video')
audio=next(s for s in streams if s['codec_type']=='audio')
assert abs(float(video['duration'])-90)<1001/30000 and abs(float(audio['duration'])-90)<0.001
assert video['avg_frame_rate']=='30000/1001'
PY
