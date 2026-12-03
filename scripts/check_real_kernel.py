"""Compare actual JPL DE430 data with CSPICE and exercise portable consumers.

The pinned, 9 KiB real kernel is downloaded from Skyfield's test corpus. It is
not the synthetic fixture and is never replaced by a self-generated fallback.
Python/CSPICE are test dependencies, not MoonBit runtime dependencies.
"""
from pathlib import Path
import argparse, hashlib, json, os, shutil, subprocess, tempfile, urllib.request
import numpy as np
import spiceypy as spice
from jplephem.spk import SPK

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


def expected_cases(path):
    spice.kclear();spice.furnsh(str(path))
    rows=[]
    try:
        with SPK.open(str(path)) as kernel:
            start=max(s.start_second for s in kernel.segments)
            stop=min(s.end_second for s in kernel.segments)
            assert start<stop
            times=sorted(set([start,stop,start+1e-5,stop-1e-5]+np.linspace(start,stop,15).tolist()))
            targets=sorted(set(s.target for s in kernel.segments))
            for target in targets:
                for observer in [0,399,301,10]:
                    for t in times:
                        state,_=spice.spkgeo(target,t,'J2000',observer)
                        rows.append({'query':{'target':target,'observer':observer,'tdb':t},'state':state.tolist()})
            # Raw segment comparisons cover every target at its own full endpoints.
            handle=spice.dafopr(str(path))
            try:
                for index,s in enumerate(kernel.segments):
                    descriptor=spice.dafps(2,6,[s.start_second,s.end_second],
                        [s.target,s.center,s.frame,s.data_type,s.start_i,s.end_i])[:5]
                    for t in [s.start_second,(s.start_second+s.end_second)/2,s.end_second]:
                        _,state,_=spice.spkpvn(handle,descriptor,t)
                        p,v=s.compute_and_differentiate(2451545.,t/86400.)
                        # Two-part Julian dates avoid a large-date subtraction.
                        python=np.concatenate((p,v/86400.))
                        assert np.allclose(state,python,rtol=3e-14,atol=2e-6)
                        rows.append({'query':{'segment':index,'tdb':t},'state':state.tolist()})
            finally:spice.dafcls(handle)
        return rows
    finally:spice.kclear()


def check_file(path,rows,logs):
    request=logs/'request.json';output=logs/'result.json'
    request.write_text(json.dumps({'queries':[r['query'] for r in rows]}),encoding='utf-8')
    command=['node','scripts/query.mjs',str(path),str(request),str(output)]
    p=subprocess.run(command,cwd=ROOT,capture_output=True,text=True,encoding='utf-8',timeout=180)
    (logs/'file-cli.log').write_text(p.stdout+p.stderr,encoding='utf-8')
    assert p.returncode==0,(p.returncode,p.stdout,p.stderr)
    report=json.loads(output.read_text());assert report['ok']
    assert len(report['results'])==len(rows)
    pos_error=vel_error=0.
    for ref,actual in zip(rows,report['results'],strict=True):
        assert actual['ok'],(ref['query'],actual)
        got=actual['position_km']+actual['velocity_km_s']
        for i,(a,b) in enumerate(zip(got,ref['state'],strict=True)):
            tolerance=(1e-6+2e-15*abs(b)) if i<3 else (2e-12+2e-14*abs(b))
            assert abs(a-b)<=tolerance,(ref['query'],i,a,b,tolerance)
            if i<3:pos_error=max(pos_error,abs(a-b))
            else:vel_error=max(vel_error,abs(a-b))
    return pos_error,vel_error


def consumers(path,rows,logs,backends):
    work=ROOT/'work';work.mkdir(exist_ok=True)
    workspace=Path(tempfile.mkdtemp(prefix='real-consumer-',dir=work))
    library=workspace/'library'
    shutil.copytree(ROOT,library,ignore=shutil.ignore_patterns('work','deliverables','.git','_build','.mooncakes','__pycache__'))
    consumer=workspace/'consumer';consumer.mkdir()
    (workspace/'moon.work').write_text('members = ["library", "consumer"]\n',encoding='utf-8')
    (consumer/'moon.mod').write_text('name = "test/moonephem-real-consumer"\nimport { "ZYK-ai-nb/moon-ephem@0.1.0" }\n',encoding='utf-8')
    (consumer/'moon.pkg').write_text('import { "ZYK-ai-nb/moon-ephem" @ephem } for "test"\n',encoding='utf-8')
    blob=''.join('\\x%02x'%b for b in path.read_bytes())
    def literal(value):
        text=repr(float(value))
        if 'e' in text and '.' not in text.split('e')[0]:text=text.replace('e','.0e')
        return text
    lines=['///|','test "real DE430 geometric states without runtime file IO" {',
           '  let kernel = @ephem.Kernel::parse(b"'+blob+'")',
           '  let cases : Array[(Int, Int, Int, Double, Array[Double])] = [']
    for row in rows:
        q=row['query']
        values=', '.join(literal(value) for value in row['state'])
        lines.append(f'    ({q.get("segment",-1)}, {q.get("target",0)}, {q.get("observer",0)}, {literal(q["tdb"])}, [{values}]),')
    lines+=['  ]', '  for (segment, target, observer, tdb, expected) in cases {',
            '    let state = if segment >= 0 { kernel.segment_state(segment, tdb) } else { kernel.state(target, observer, tdb) }',
            '    let actual = [state.position.x, state.position.y, state.position.z, state.velocity.x, state.velocity.y, state.velocity.z]',
            '    for i in 0..<6 {',
            '      let tolerance = if i < 3 { 1.0e-6 + 2.0e-15 * expected[i].abs() } else { 2.0e-12 + 2.0e-14 * expected[i].abs() }',
            '      assert_true((actual[i] - expected[i]).abs() <= tolerance)',
            '    }', '  }', '}']
    (consumer/'real_test.mbt').write_text('\n'.join(lines)+'\n',encoding='utf-8',newline='\n')
    results=[]
    for backend in backends:
        command=['moon','test','consumer','--target',backend,'--deny-warn']
        p=subprocess.run(command,cwd=workspace,capture_output=True,text=True,encoding='utf-8',timeout=240)
        (logs/f'consumer-{backend}.log').write_text(p.stdout+p.stderr,encoding='utf-8')
        print('real-data consumer',backend,p.stdout.strip(),flush=True)
        assert p.returncode==0,(backend,p.stdout[-2500:],p.stderr[-2500:])
        results.append(backend)
    return results


def main():
    parser=argparse.ArgumentParser();parser.add_argument('--native',action='store_true');args=parser.parse_args()
    path,source=fetch()
    logs=ROOT/'work/validation/real-kernel';logs.mkdir(parents=True,exist_ok=True)
    # Skyfield's excerpt omits unused tail padding. CSPICE's fixed-record file
    # reader needs a full final disk record; append zeros only for the oracle.
    # Every header, descriptor and used data word remains byte-identical.
    original=path.read_bytes()
    oracle_path=logs/'cspice-padded.bsp'
    oracle_path.write_bytes(original+b'\0'*(-len(original)%1024))
    rows=expected_cases(oracle_path)
    pos,vel=check_file(path,rows,logs)
    print('Actual JPL kernel file states agree with CSPICE:',len(rows),'queries',flush=True)
    backends=consumers(path,rows,logs,['wasm','wasm-gc','js']+(['native'] if args.native else []))
    report={'source':source,'queries':len(rows),'max_position_error_km':pos,
            'max_velocity_error_km_s':vel,'real_data_consumers':backends,
            'position_tolerance':'1e-6 km + 2e-15 * abs(reference component)',
            'velocity_tolerance':'2e-12 km/s + 2e-14 * abs(reference component)',
            'spiceypy_version':spice.__version__,'scope':'geometric states, no aberration or frame rotation'}
    report['cspice_io_adapter']='zero padding added after last used word for CSPICE fixed-record IO; MoonEphem reads original unpadded bytes'
    (logs/'summary.json').write_text(json.dumps(report,indent=2)+'\n',encoding='utf-8',newline='\n')
    print(json.dumps(report,indent=2),flush=True)


if __name__=='__main__':main()
