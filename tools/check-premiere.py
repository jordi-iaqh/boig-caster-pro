"""Compare Boig XMEML with the adjacent recording report, including split clips."""
from pathlib import Path
import sys,xml.etree.ElementTree as ET,json,urllib.parse
for path in map(Path,sys.argv[1:]):
    session=json.loads(path.read_text())
    media={f['file']:f for f in session['files']}
    xml=ET.parse(path.with_name(path.stem+'-Premiere.xml')).getroot()
    paths={x.get('id'):Path(urllib.parse.unquote(urllib.parse.urlparse(x.findtext('pathurl')).path)).resolve() for x in xml.findall('.//file') if x.find('pathurl') is not None}
    assert set(paths.values())=={path.parent/key for key in media}
    assert len(xml.findall('sequence'))==len({f['height']>f['width'] for f in media.values() if f['frames']})
    for seq in xml.findall('sequence'):
        fps=int(seq.findtext('rate/timebase'))*(1000/1001 if seq.findtext('rate/ntsc')=='TRUE' else 1)
        assert len(seq.findall('marker'))==len(session['markers'])
        for mark,m in zip(seq.findall('marker'),session['markers']):
            assert abs(int(mark.findtext('in'))/fps-m['start'])<=0.51/fps
            assert m['note'] in mark.findtext('comment')
        for track in seq.findall('media/*/track'):
            last=None
            for c in track.findall('clipitem'):
                name=c.findtext('name')
                assert paths[c.find('file').get('id')]==path.parent/name
                f=media[name]
                start,end=int(c.findtext('start')),int(c.findtext('end'))
                assert abs(start-f['start']*fps)<=0.51 and end>start
                if last is not None:assert last==start
                last=end
        print(seq.findtext('name'),len(paths),'files OK')
