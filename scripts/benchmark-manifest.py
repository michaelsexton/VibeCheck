"""Builds a key/BPM benchmark from the labelled Apple Loops installed with GarageBand.

Loops from the same family are layered into song-like mixes by `music-analyze --benchmark`.
Usage: python3 scripts/benchmark-manifest.py build/benchmark.json
"""
import sys
import struct,glob,json,re,collections
out=[];keys=collections.Counter()
for f in sorted(glob.glob('/Library/Audio/Apple Loops/**/*.caf',recursive=True)):
    d=open(f,'rb').read(); p=8; sr=frames=None; meta={}; raw=None
    while p+12<=len(d):
        t=d[p:p+4]; n=struct.unpack('>q',d[p+4:p+12])[0]
        if n<0: n=len(d)-p-12
        b=d[p+12:p+12+n]
        if t==b'desc': sr=struct.unpack('>d',b[:8])[0]
        if t==b'pakt': frames=struct.unpack('>q',b[8:16])[0]
        if t==b'uuid':
            s=[x.decode('utf8','ignore') for x in b[16:].split(b'\0') if x]
            if any('beat count' in x for x in s):
                s[0]=re.sub(r'^[^a-zA-Z]+','',s[0])
                for i in range(len(s)-1):
                    if s[i].strip() in('beat count','key signature','key type','category','subcategory','time signature'): meta[s[i].strip()]=s[i+1]
        p+=12+n
    if sr and frames and meta:
        bc=int(meta.get('beat count','0') or 0); dur=frames/sr
        out.append(dict(path=f,dur=dur,bpm=bc*60/dur if bc else None,**meta)); keys.update([meta.get('key type')])

# Group by pack, tempo and key, so layered loops belong together musically. Each pitched
# loop is used once, which keeps the tuning and held-out halves free of shared melodies.
groups=collections.defaultdict(list); drums=collections.defaultdict(list)
for o in out:
    if not o['bpm'] or o['dur']<3: continue
    pack=o['path'].split('/')[-2]; bpm=round(o['bpm'],1)
    if o.get('category')=='Drums': drums[bpm].append(o['path'])
    elif o.get('category')!='Percussion' and o.get('key type') in('minor','major'):
        groups[(pack,bpm,o['key signature']+' '+o['key type'])].append(o['path'])
mixes=[]
for (pack,bpm,key),paths in sorted(groups.items()):
    if not drums[bpm]: continue
    for i in range(0,len(paths)-1,3):
        layers=paths[i:i+3]
        if len(layers)<2: continue
        drum=drums[bpm][len(mixes)%len(drums[bpm])]
        mixes.append(dict(name=f'{pack}/{layers[0].split("/")[-1][:-4]}',bpm=bpm,key=key,paths=[drum]+layers))
json.dump(mixes,open(sys.argv[1],'w'),indent=1)
print(len(mixes),'mixes from',len(out),'loops')
