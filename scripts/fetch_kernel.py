"""Fetch the pinned real example kernel using only Python's standard library."""
from pathlib import Path
import hashlib, json, urllib.request
ROOT=Path(__file__).resolve().parents[1]


def fetch():
    source=json.loads((ROOT/'testdata/real-excerpt-source.json').read_text())
    directory=ROOT/'work/kernels';directory.mkdir(parents=True,exist_ok=True)
    path=directory/Path(source['path']).name
    if not path.exists() or hashlib.sha256(path.read_bytes()).hexdigest()!=source['sha256']:
        data=urllib.request.urlopen(source['url'],timeout=60).read()
        assert hashlib.sha256(data).hexdigest()==source['sha256'],'download hash mismatch'
        path.write_bytes(data)
    return path,source


if __name__=='__main__':
    path,source=fetch()
    print(path)
    print('SHA256 verified:',source['sha256'])
