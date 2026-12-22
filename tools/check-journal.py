"""Check a QA_MARKERS=1 run against the recording files, independently of AVFoundation."""
from pathlib import Path
import sys,json,subprocess
root=Path(sys.argv[1])
lang=sys.argv[2]
reports=sorted(root.rglob('*-REC.html'))
assert len(reports)==int(sys.argv[3]),reports
media={p for p in root.rglob('*') if p.suffix in ('.mp4','.wav','.mov') and not p.name.startswith('.')}
seen=set()
for report in reports:
    html=report.read_text()
    assert ('Informe de grabación' if lang=='es' else 'Recording report') in html
    data=json.loads(report.with_suffix('.json').read_text())
    print(report.name,len(data['files']),data['issues'])
    silent=[f['file'] for f in data['files'] if 'ISO02_QA title' in f['file']]
    assert data['issues']==silent,data['issues']
    for f in data['files']:
        assert len(f['audioTracks'])==1
        track=f['audioTracks'][0]
        if f['file'] in silent:
            assert track['state']=='silent' and track['activity']==0
            assert f['warnings']==[('Pista silenciosa' if lang=='es' else 'Silent track')]
            assert f['warnings'][0] in html
        else:
            assert not f['warnings'] and track['state']=='signal' and track['activity']>0
    assert data['bytes']==sum((report.parent/f['file']).stat().st_size for f in data['files'])
    for f in data['files']:
        path=report.parent/f['file']
        assert path not in seen
        seen.add(path)
        tracks=json.loads(subprocess.check_output(['ffprobe','-v','error','-show_streams','-of','json',path]))['streams']
        for track in tracks:
            if track['codec_type']=='video':
                assert int(track['nb_frames'])==f['frames'],f
                assert abs(float(track['duration'])-f['duration'])<0.001,f
            if track['codec_type']=='audio':assert abs(float(track['duration'])-f['audioSeconds'])<0.025,f
    marks=data['markers']
    if len(sys.argv)>4 and sys.argv[4]=='empty':
        assert not marks
        continue
    assert len(marks)==9
    assert 'Jordi &lt;test&gt; &amp; señal' in html and 'Jordi <test>' not in html
    assert marks==json.loads((report.parent/(report.stem+'-markers.json')).read_text())['markers']
    assert [x['type'] for x in marks[:6]]==['good','mistake','retake','short','chapter','note']
    assert marks[0]['label']==('Buena toma' if lang=='es' else 'Good take')
    assert [x['back'] for x in marks[6:]]==[15,30,60]
    for m in marks:
        assert abs(m['start']-max(0,m['end']-m['back']))<1e-6 and m['ranges']
        for f in data['files']:
            a=f['start'];b=a+f['duration']
            clips=[r for r in m['ranges'] if r['file']==f['file']]
            if a<=m['start']<b or (m['start']<a<m['end']):
                assert len(clips)==1
                assert abs(clips[0]['in']-max(0,m['start']-a))<1e-6
                assert abs(clips[0]['out']-min(b-a,m['end']-a))<1e-6
            else:assert not clips
    print('marker files', [len(m['ranges']) for m in marks])
assert media==seen,(media-seen,seen-media)
print('OK',lang,len(seen))

merged=list(root.rglob('*-SESSION.html'))
assert len(merged)==int(len(reports)>1)
if merged:
    report=merged[0]
    data=json.loads(report.with_suffix('.json').read_text())
    assert ('Informe consolidado de Programa y MultiCorder' if lang=='es' else 'Combined Program and MultiCorder report') in report.read_text()
    assert data['markers']==json.loads((report.parent/(report.stem+'-markers.json')).read_text())['markers']
    assert len(data['sessions'])==2 and data['sessions'][0]['offset']==0
    assert {report.parent/f['file'] for f in data['files']}==media
    assert data['bytes']==sum(f.stat().st_size for f in media)
    assert abs(data['duration']-max(f['start']+f['duration'] for f in data['files']))<1e-6
    assert len(data['markers'])==9 and len({m['id'] for m in data['markers']})==9
    for part in data['sessions']:
        d=json.loads((report.parent/(part['name']+'.json')).read_text())
        for m,combined in zip(d['markers'],data['markers']):
            assert m['id']==combined['id']
            assert abs(m['end']+part['offset']-combined['end'])<1e-6
            for r in m['ranges']:
                copy=next(c for c in combined['ranges'] if c['file']==r['file'])
                for k in ('in','out'):assert abs(copy[k]-r[k])<1e-6
    print('SESSION OK',lang,data['sessions'][1]['offset'])
