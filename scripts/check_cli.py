"""Exercise the actual Node/file boundary, error kinds and exit status."""
from pathlib import Path
import json, subprocess
ROOT=Path(__file__).resolve().parents[1]


def main():
    logs=ROOT/'work/validation/cli';logs.mkdir(parents=True,exist_ok=True)
    request={'queries':[{'target':399,'observer':0,'tdb':0},
        {'target':700,'observer':0,'tdb':0},
        {'target':800,'observer':0,'tdb':0},
        {'target':901,'observer':0,'tdb':0},
        {'target':123456,'observer':0,'tdb':0},
        {'segment':0,'tdb':31},
        {'target':3.5,'observer':0,'tdb':0},
        {'target':399,'observer':0,'tdb':0}]}
    source=logs/'request.json';source.write_text(json.dumps(request),encoding='utf-8')
    output=logs/'result.json'
    p=subprocess.run(['node','scripts/query.mjs','testdata/synthetic-le.bsp',str(source),str(output)],cwd=ROOT,capture_output=True,text=True,timeout=120)
    assert p.returncode==1,(p.stdout,p.stderr)
    result=json.loads(output.read_text());assert result['ok']
    items=result['results'];assert items[0]['ok'] and items[-1]==items[0]
    assert [r.get('kind') for r in items[1:-1]]==['Unsupported','FrameMismatch','CenterCycle','NoSegment','OutOfRange','Malformed']
    # stdout-only and malformed initial kernel cases remain machine-readable.
    good=logs/'good.json';good.write_text(json.dumps({'queries':request['queries'][:1]}))
    p=subprocess.run(['node','scripts/query.mjs','testdata/synthetic-be.bsp',str(good)],cwd=ROOT,capture_output=True,text=True,timeout=120)
    assert p.returncode==0 and json.loads(p.stdout)['results'][0]['ok']
    bad=logs/'bad.bsp';bad.write_bytes(b'DAF/SPK ')
    p=subprocess.run(['node','scripts/query.mjs',str(bad),str(good)],cwd=ROOT,capture_output=True,text=True,timeout=120)
    assert p.returncode==1 and json.loads(p.stdout)['kind']=='Malformed'
    p=subprocess.run(['node','scripts/query.mjs'],cwd=ROOT,capture_output=True,text=True)
    assert p.returncode==2
    print('Real CLI verified: ordered mixed-query errors, unaffected success, big endian, stdout, invalid file and usage exit codes.')


if __name__=='__main__':main()
