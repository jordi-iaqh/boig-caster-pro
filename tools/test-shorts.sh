#!/bin/zsh
set -eu
umask 077
exe="${1:A}/Contents/MacOS/MesaRealizacion"
LC_ALL=C grep -aFq -- '--qa-studio' "$exe"
root=$(mktemp -d /private/tmp/bc-shorts.XXXXXXXX)
echo "$root"
ffmpeg -nostdin -v error -f lavfi -i 'testsrc2=size=1920x1080:rate=30000/1001' -f lavfi -i 'sine=frequency=440:sample_rate=48000' -t 10 -c:v libx264 -preset ultrafast -pix_fmt yuv420p -c:a aac -ac 2 "$root/signal.mp4"
for lang in es en;do
 h="$root/$lang/isolated-qa"
 mkdir -p "$h/Movies";touch "$h/QA_ONLY";cp "$root/signal.mp4" "$h/"
 export BC_MCP_SOCKET="${h#/private}/mcp.sock"
 HOME="$h" CFFIXED_USER_HOME="$h" QA_HEIGHT=1080 QA_PORT=0 QA_SECONDS=8 QA_SPLIT_SECONDS=2 QA_ISO=1 QA_JOINT=1 QA_MARKERS=1 QA_HIGHLIGHTS=1 QA_SHORTS=1 "$exe" --qa-studio -BCProInterfaceLanguage "$lang" > "$h/log" 2>&1 &
 pid=$!
 for i in {1..300};do
  grep -q '^SHORTS ready' "$h/log" && break
  kill -0 "$pid" 2>/dev/null || { tail -7 "$h/log";exit 1; }
  sleep .2
 done
 grep -q '^SHORTS ready' "$h/log" || exit 1
 python3 - "$h" "${1:A}/Contents/Helpers/BoigCasterMCP" "$lang" <<'PY'
import os,subprocess as sp,sys,json,time,pathlib
home=pathlib.Path(sys.argv[1])
p=sp.Popen((['node','tools/shorts-relay-qa.mjs'] if sys.argv[3]=='en' else [])+[sys.argv[2]],stdin=sp.PIPE,stdout=sp.PIPE,text=True)
def rpc(method,**params):
 print(json.dumps(dict(jsonrpc="2.0",id=1,method=method,params=params)),file=p.stdin,flush=True)
 return json.loads(p.stdout.readline())['result']
def call(name,args={},fail=False):
 r=rpc("tools/call",name="shorts_"+name,arguments=args)
 assert r['isError']==fail,r
 return r['content'][0]['text']
try:
 rpc('initialize',protocolVersion='2025-06-18')
 assert {'shorts_guia','shorts_clip','shorts_exportar'} <= {t['name'] for t in rpc('tools/list')['tools']}
 assert 'boig-caster-shorts' in call('guia')
 clip=json.loads(call('clip'))
 assert clip['status']=='shared' and len(clip['captions'])==2 and '/tmp' not in str(clip)
 plan=dict(id=clip['id'],estilo='iaqh' if sys.argv[3]=='es' else 'neutro',segmentos=[dict(inicio=1.5,fin=2.5,texto='Dos'),dict(inicio=0,fin=1,texto='Uno')])
 call('exportar',dict(plan,id='invalid'),True)
 call('exportar',dict(plan,segmentos=[dict(inicio=0,fin=4,texto='bad')]),True)
 call('exportar',dict(plan,segmentos=[None]),True)
 assert json.loads(call('exportar',plan))['status']=='rendering'
 call('exportar',plan,True)
 for _ in range(120):
  r=json.loads(call('clip'))
  if r['status']!='rendering':break
  time.sleep(.2)
 assert r['status']=='ready',r
 call('exportar',plan,True)
 files=list((home/'Movies').rglob('Short-*.mp4'))
 assert len(files)==1 and files[0].name==r['file']
 tracks=json.loads(sp.check_output(['ffprobe','-v','error','-show_streams','-of','json',files[0]]))['streams']
 v=next(x for x in tracks if x['codec_type']=='video')
 a=next(x for x in tracks if x['codec_type']=='audio')
 print(sys.argv[3],r['file'],v['width'],v['height'],v['nb_frames'],a['duration'])
 assert (v['width'],v['height'])==(1080,1920) and abs(float(v['duration'])-2)<.04 and abs(float(a['duration'])-2)<.04
 sp.run(['ffmpeg','-v','error','-xerror','-i',files[0],'-f','null','-'],check=True)
finally:
 p.stdin.close();p.wait();(home/'done').touch()
PY
 wait "$pid" || { tail -8 "$h/log";exit 1; }
 grep '^END' "$h/log"
done
