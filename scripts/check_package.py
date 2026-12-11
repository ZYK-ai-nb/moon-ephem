"""Build a local archive, check its manifest and exercise a clean extraction."""
from hashlib import sha256
from pathlib import Path
from zipfile import ZipFile
import json
import subprocess
import sys
import tempfile

ROOT = Path(__file__).resolve().parents[1]


def main():
    if not __debug__ or not (ROOT / ".git").exists():
        raise SystemExit("Use a Git checkout and normal Python assertions.")
    tracked = subprocess.check_output(["git","ls-files","-z"], cwd=ROOT).decode().split("\0")
    expected = {s for s in tracked if s and not s.startswith(".")}
    required = {"LICENSE","LICENSE-jplephem","README.mbt.md","moon.mod",
                "scripts/wasm-kernel.mjs","testdata/synthetic-le.bsp","request/query.mbt",
                "bridge/bridge.mbt","docs/provenance.md"}
    if not required <= expected:
        raise RuntimeError(f"Incomplete source tree: {required - expected}")
    work = ROOT / "work"
    work.mkdir(exist_ok=True)
    stage = Path(tempfile.mkdtemp(prefix="module-",dir=work))
    subprocess.run(["moon","package","--frozen","--target-dir",str(stage / "out")],cwd=ROOT,check=True)
    archive, = (stage / "out/publish").glob("*.zip")
    library = stage / "extracted"
    with ZipFile(archive) as z:
        members = z.namelist()
        if set(members) != expected or len(members) != len(expected):
            raise RuntimeError(f"Wrong package: missing {expected-set(members)}, extra {set(members)-expected}")
        for name in members:
            if z.read(name) != (ROOT / name).read_bytes():
                raise RuntimeError(f"Content mismatch: {name}")
        z.extractall(library)
    for script in ("check_readme.py","check_cli.py","check_request.py"):
        subprocess.run([sys.executable,"scripts/"+script],cwd=library,check=True)
    subprocess.run(["moon","build","bridge","--target","wasm","--release","--deny-warn"],
                   cwd=library,check=True)
    smoke = """import {readFile} from 'node:fs/promises';
import {openEphemeris} from './scripts/wasm-kernel.mjs';
const data=await readFile('testdata/synthetic-be.bsp');
const wasm=await readFile('_build/wasm/release/build/bridge/bridge.wasm');
const spk=await openEphemeris(wasm,data.byteLength,(o,n)=>data.subarray(o,o+n));
const state=await spk.state(399,0,0);
if (!(Math.abs(state.position_km[0]-122.32)<1e-10)) throw Error('big-endian package mismatch');
"""
    subprocess.run(["node","--input-type=module","-e",smoke],cwd=library,check=True)
    report = dict(archive=str(archive),sha256=sha256(archive.read_bytes()).hexdigest(),
                  file_count=len(members),files=sorted(members))
    logs = work / "validation"
    logs.mkdir(exist_ok=True)
    (logs/"package.json").write_text(json.dumps(report,indent=2,ensure_ascii=False)+"\n",encoding="utf-8")
    print(f"Verified {len(members)} files and clean consumers. SHA256 {report['sha256']}")


if __name__ == "__main__":
    main()
