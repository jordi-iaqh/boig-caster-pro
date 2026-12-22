"""Verify the files from --qa-studio QA_DUAL=1. Use testsrc2 with red/blue top corners."""
from pathlib import Path
import json, subprocess, sys, array

def read(*args):
    return subprocess.check_output(args,timeout=45)

def verify(home, lang):
    log=(home/'log').read_text()
    assert 'END rc=0' in log and 'PROFILE 1' in log and 'UI-DUAL' in log, log[-650:]
    assert ('Use framing Crop' if lang=='en' else 'Usar encuadre Recorte') in log
    assert ('Both · 16:9 + 9:16 15 minutes' if lang=='en' else 'Ambas · 16:9 + 9:16 15 minutos') in log
    paths=sorted((home/'Movies').rglob('*.mp4'))
    assert len(paths)==3,paths
    counts=[]
    for f in paths:
        vertical='_9x16' in f.parent.name
        pgm='_PGM' in f.parent.name
        v,a=sorted(json.loads(read('ffprobe','-v','error','-show_streams','-of','json',f))['streams'],key=lambda x:x['codec_type'], reverse=True)
        assert v['codec_name']=='h264' and a['codec_name']=='aac' and a['channels']==2
        assert v['profile']==('Baseline' if pgm else 'Main')
        assert (v['width'],v['height'])==((1080,1920) if vertical else (1920,1080))
        assert float(v['duration'])>=7.8 and abs(float(v['duration'])-float(a['duration']))<.2
        if not pgm: counts.append(int(v['nb_frames']))
        target=6 if pgm else 3 if vertical else 5
        assert abs(int(v['bit_rate'])/1e6/target-1)<.22
        read('ffmpeg','-v','error','-xerror','-i',f,'-f','null','-')
        audio=array.array('h',read('ffmpeg','-v','error','-ss','1','-i',f,'-t','1','-ac','1','-f','s16le','-'))
        assert max(audio)>30
        frame=read('ffmpeg','-v','error','-ss','1','-i',f,'-frames:v','1','-vf','scale=100:100','-pix_fmt','rgb24','-f','rawvideo','-')
        for x in (10,90):
            px=frame[(100*4+x)*3:(100*4+x)*3+3]
            channel=2 if (lang=='en' if vertical else x==90) else 0
            assert px[channel]>190 and px[2-channel]<60,(f,px)
        print(lang,f.parent.name,v['profile'],v['width'],v['height'],v['nb_frames'],v['bit_rate'],a['duration'],f.stat().st_size)
    assert len(counts)==2 and abs(counts[0]-counts[1])<=1,counts

if __name__=='__main__':
    for l in ('es','en'):verify(Path(sys.argv[1])/l/'isolated-qa',l)
