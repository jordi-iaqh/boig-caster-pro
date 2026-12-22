from pathlib import Path
import json,re
a=Path(__file__).resolve().parent.parent
en=json.loads((a/'i18n/ProEnglish.json').read_text())
keys=set()
for f in [*(a/'src').glob('*.m'),a/'src'/'ClipCaptions.inc',a/'src'/'Shorts.inc',a/'src'/'ClipProject.inc',a/'src'/'ClipAudio.inc',a/'src'/'Creator.inc',a/'src'/'Chapters.inc',a/'src'/'Transcript.inc']:
 for x in re.findall(r'BCTr\((@"(?:[^"\\]|\\.)*")\)',f.read_text()):
  keys.add(json.loads(x[1:]))
fmt=lambda s:re.findall(r'%(?:[\d.\-+]*)(?:ll|l|z|h)?(?:@|[diufgsxcX]|%)',s)
bad=[k for k in sorted(keys | set(en)) if not en.get(k) or fmt(k)!=fmt(en[k]) or k.count('%')!=en[k].count('%')]
if bad:raise SystemExit('Revisar traducciones: '+str(bad))
print(len(keys),'claves directas y',len(en),'entradas del catálogo verificadas')
