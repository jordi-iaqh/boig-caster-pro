from pathlib import Path
import sys,numpy as np,subprocess as sp,re
h=Path(sys.argv[1])
log=(h/'log').read_text()
dirs=sorted({x.parent for x in (h/"Movies").rglob("*.mp4")})
assert len(dirs)==4
for d in dirs:
 tag='rec_pgm' if 'PGM' in d.name else 'ISO2' if 'ISO02' in d.name else 'ISO1_9x16' if '9x16' in d.name else 'ISO1'
 ids=[];lens=[]
 for p in sorted(d.glob('*.mp4')):
  raw=sp.check_output(['ffmpeg','-nostdin','-v','error','-xerror','-i',p,'-an','-vf','crop=320:16:0:0,format=gray','-fps_mode','passthrough','-f','rawvideo','-'])
  bits=np.frombuffer(raw,'u1').reshape(-1,16,20,16)[:,4:12,:,4:12].mean((1,3))>128
  nums=(bits @ (1<<np.arange(20))) ^ 0xA5000
  ids.extend(nums.tolist());lens.append(len(nums))
 counts=list(map(int,re.findall(r"mp4 muxer: '"+tag+r"'\] Video samples in file: (\d+)",log)))
 offered=int(re.search("Output '"+tag+r"': Total frames output: (\d+)",log)[1])
 stop=re.search("mp4 output: '"+tag+r"'\] Video packets beyond stop: (\d+); last included vs stop: (-?\d+) us; first excluded vs stop: (-?\d+) us",log)
 print(tag,ids[:3],ids[-3:],lens,counts,offered,stop.groups() if stop else None, flush=True)
 assert len(lens)==3 and lens[:2]==[60,60]
 assert ids==list(range(len(ids))) and lens==counts
 assert offered-len(ids)==(int(stop[1]) if stop else 0)
 if stop: assert int(stop[2])<0<=int(stop[3]) and abs(int(stop[3])-int(stop[2])-33367)<=1
