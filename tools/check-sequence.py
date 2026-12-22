"""Check each MP4 as an independent file, then compare with a single AAC decode."""
from pathlib import Path
import array, json, math, os, subprocess as sp, sys

def run(*args,data=None):
    return sp.check_output(args,input=data)

def decode(args,data=None):
    return run('ffmpeg','-nostdin','-v','error','-xerror',*args,'-vn','-ac','2','-ar','48000','-f','f32le','-',data=data)

def check(root):
    parts=sorted(root.rglob('*.mp4'))
    assert parts
    joined=bytearray()
    pcm=bytearray()
    prev=None
    edges=[]
    for path in parts:
        streams=json.loads(run('ffprobe','-v','error','-show_streams','-of','json',path))['streams']
        v,a=streams[:2]
        assert v['codec_name']=='h264' and a['codec_name']=='aac'
        frames=json.loads(run('ffprobe','-v','error','-select_streams','v','-show_frames','-show_entries','frame=pts,key_frame','-of','json',path))['frames']
        packets=int(v['nb_frames'])
        assert len(frames)==packets and frames[0]['key_frame']==1,(path,len(frames),packets)
        step=frames[1]['pts']-frames[0]['pts'] if packets>1 else v['duration_ts']
        assert all(f['pts']==i*step for i,f in enumerate(frames))
        assert v['duration_ts']==step*packets,(v['duration_ts'],step*packets)
        raw=run('ffmpeg','-nostdin','-v','error','-i',path,'-vn','-c:a','copy','-f','adts','-')
        units=[]
        while raw:
            n=((raw[3]&3)<<11)+(raw[4]<<3)+(raw[5]>>5)
            assert 7<=n<=len(raw)
            units.append(raw[:n])
            raw=raw[n:]
        single=decode(['-i',path])
        print(path.name,packets,'frames',len(units),'AAC packets',len(single)//8,'samples',a['duration_ts'],flush=True)
        if os.getenv('QA_APPLE_DECODER'):
            apple=run(os.environ['QA_APPLE_DECODER'],path)
            assert len(apple)==len(single)
            if prev is not None:
                aa,bb=[array.array('f',data[:8192]) for data in (apple,single)]
                peak=max(abs(v-w) for v,w in zip(aa,bb))
                print('Apple vs FFmpeg initial AAC packet peak error',peak)
                assert peak<.001
        if prev is not None:
            assert units[0]==prev, 'missing AAC preroll'
            edges.append(len(pcm))
            units=units[1:]
        prev=units[-1]
        pcm.extend(single)
        joined.extend(b''.join(units))
        assert len(single)//8==a['duration_ts'], (len(single)//8,a['duration_ts'])
    ref=decode(['-f','aac','-i','-'],joined)[1024*8:]
    assert len(ref)==len(pcm),(len(ref),len(pcm))
    for edge in edges:
        section=slice(edge-8192,edge+8192)
        x,y=[array.array('f',p[section]) for p in (ref,pcm)]
        rms=math.sqrt(sum(t*t for t in x)/len(x))
        err=max(abs(i-j) for i,j in zip(x,y))
        print('join',edge//8,'RMS',round(rms,5),'peak error',err)
        assert rms>.001 and err<.001
    print('OK',root,len(parts),'files',len(ref)//8,'samples')

for arg in sys.argv[1:]:
    check(Path(arg))
