"""Compare a joint capture of the synthetic signal in test-sequence.sh. Requires NumPy."""
import sys, json, subprocess as sp
from pathlib import Path
import numpy as np
root=Path(sys.argv[1])
sec=int(sys.argv[2])
def read(f):
    return np.frombuffer(sp.check_output(['ffmpeg','-v','error','-xerror','-i',f,'-ac','1','-vn','-f','f32le','-']),'<f4')
tracks={}
five='--five' in sys.argv[3:]
files=[f for f in root.rglob('[0-9]*.*') if f.suffix in (('.mp4','.mov') if five else ('.mp4',))]
for d in sorted({f.parent for f in files}):
    fs=sorted(f for f in files if f.parent==d)
    frames=[]
    for f in fs:
        v=json.loads(sp.check_output(['ffprobe','-v','error','-select_streams','v','-show_streams','-of','json',f]))['streams'][0]
        frames.append(int(v['nb_frames']))
        pts=sp.check_output(['ffprobe','-v','error','-select_streams','v','-show_packets','-show_entries','packet=pts,flags','-of','csv=p=0',f]).decode().splitlines()
        assert len(pts)==frames[-1] and 'K' in pts[0]
        assert all(int(line.split(',')[0])==k*1001 for k,line in enumerate(pts))
        sp.check_call(['ffmpeg','-nostdin','-v','error','-xerror','-i',f,'-f','null','-'])
    print(d.name,frames,flush=True)
    tracks[d]=frames
    if 'PGM' in d.name: pg=[read(f) for f in fs]
w=[read(f) for f in sorted(root.rglob('[0-9]*.wav'))]
print('wav',list(map(len,w)),'aac',list(map(len,pg)))
def match(a,b):
    n=min(len(a),len(b))
    L=1<<(2*n).bit_length()
    c=np.fft.irfft(np.fft.rfft(a[:n],L)*np.conj(np.fft.rfft(b[:n],L)),L)
    lag=int(c.argmax());lag=lag if lag<L//2 else lag-L
    return lag, round(float(c.max()/max(np.linalg.norm(a[:n])*np.linalg.norm(b[:n]),1e-10)),5)
x=np.concatenate(w);y=np.concatenate(pg)
parts=[match(a[:96000],b[:96000]) for a,b in zip(w,pg)]
print('parts',parts)
for boundary in np.cumsum([len(a) for a in w[:-1]]):
    joint=slice(max(0,boundary-24000),boundary+24000)
    lag,corr=match(x[joint],y[joint])
    print('audio joint',boundary,lag,corr,flush=True)
    assert abs(lag)<=1 and corr>0.9
assert list(map(len,w))==list(map(len,pg))
assert all(abs(lag)<=1 and c>0.9 for lag,c in parts)
m=[match(x[i:i+48000],y[i:i+48000]) for i in range(24000,min(len(x),len(y))-48000,48000)]
print('global',len(m),'windows',min(m),max(m),'min correlation',min(c for lag,c in m),flush=True)
expected_tracks=5 if five else 3 if "--single-source" in sys.argv[3:] else 4
assert len(tracks)==expected_tracks and len(w)==len(pg) and len(pg)>=2
for frames in tracks.values():
    assert len(frames)==len(pg)
    assert list(np.cumsum(frames[:-1]))==[(k*sec*30000+1000)//1001 for k in range(1,len(pg))]
assert all(abs(lag)<=1 and c>0.9 for lag,c in m)

# Compare visual content across three renditions, not just timestamps.
def pixels(f,last=False):
  pos=['-sseof','-3'] if last else []
  data=sp.check_output(['ffmpeg','-nostdin','-v','error',*pos,'-i',f,'-t','3','-an','-vf','scale=128:72:flags=area,format=gray','-fps_mode','passthrough','-f','rawvideo','-'])
  x=np.frombuffer(data,np.uint8).reshape(-1,72,128)
  return (x[-40:] if last else x[:40]).astype('f')
dirs=[next(d for d in tracks if d.match(glob)) for glob in ['*_PGM','*_ISO01_QA','*_ISO01_QA_9x16']]
assert all(tracks[d]==tracks[dirs[0]] for d in dirs), 'unequal frame counts'
assert len(set(dirs))==3
if five:
    assert sum(f.suffix=='.mov' for f in files)==2*len(pg)
    assert all(v==tracks[dirs[0]] for v in tracks.values())
    for d in tracks:
        if d in dirs:continue
        parts=sorted(d.glob('[0-9]*.mov'))
        for first,second in zip(parts,parts[1:]):
            motion=np.abs(np.diff(np.concatenate((pixels(first,True),pixels(second))),axis=0)).mean(axis=(1,2))
            print(d.name,'motion at joint',motion[39],'min',motion.min())
            assert motion[39]>0, "no motion at ProRes boundary"
for n in range(1,len(list(dirs[0].glob('[0-9]*.mp4')))):
 p,c,v=[np.concatenate([pixels(d/('%04d.mp4'%n),True),pixels(d/('%04d.mp4'%(n+1)))]) for d in dirs]
 for label,z in zip(('program','wide','vertical'),(p,c,v)):
  delta=np.abs(np.diff(z,axis=0)).mean(axis=(1,2))
  print(label,'motion at joint',round(float(delta[39]),4),'min',round(float(delta.min()),4))
 for a,b in [(p,c),(c[:,:,44:84],v[:,:,4:124].reshape(len(v),72,40,3).mean(3))]:
  for sl in [slice(4,40),slice(40,len(a)-4)]:
   diffs=[np.abs(a[sl]-b[sl.start+k:sl.stop+k]).mean() for k in range(-3,4)]
   print(n,sl.start,int(np.argmin(diffs))-3,[round(float(t),3) for t in diffs])

   assert np.argmin(diffs)==3, 'misaligned picture'
