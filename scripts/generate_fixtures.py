"""Build independent SPK fixtures with CSPICE, not MoonEphem's own writer.

Development requirements: spiceypy 8.4.0, jplephem 2.24, numpy 2.5.5.
Generated paths are confined to testdata and the ignored work directory.
"""
from pathlib import Path
import argparse, hashlib, json, struct, tempfile
import numpy as np
import spiceypy as spice
from jplephem.spk import SPK

ROOT = Path(__file__).resolve().parents[1]


def make_kernel(path):
    handle = spice.spkopn(str(path), 'MoonEphem synthetic interoperability fixture', 1024)
    spice.dafac(handle, ['Producer: ZYK-ai-nb / MoonEphem',
                        'Synthetic polynomial trajectories for software tests only.',
                        'Generated through CSPICE using SpiceyPy; not a flight kernel.'])
    def cheb(body, center, kind, start=-30., end=30., n=3, degree=3, shift=0., frame='J2000'):
        components = 3 if kind == 2 else 6
        data = []
        for record in range(n):
            for axis in range(components):
                data += [shift + 10 * (axis + 1) + record,
                         0.7 * (axis + 1), -0.08 * (record + 1), 0.015][:degree + 1]
        writer = spice.spkw02 if kind == 2 else spice.spkw03
        writer(handle, body, center, frame, start, end,
               f'MoonEphem {body} type {kind}', (end - start) / n, n, degree,
               np.array(data, dtype=np.float64), start)
    cheb(10, 0, 2)
    cheb(3, 0, 3)
    cheb(399, 3, 2, shift=100.)
    cheb(499, 0, 2, shift=200.)
    cheb(499, 0, 2, -10., 10., 1, shift=300.)
    cheb(800, 0, 2, frame='ECLIPJ2000')
    cheb(801, 800, 2, shift=400.)
    cheb(901, 902, 2)
    cheb(902, 901, 2)
    cheb(700, 0, 2)
    epochs = np.array([-30., -15., 0., 15., 30.])
    states = np.array([[t, 2*t, 3*t, 1., 2., 3.] for t in epochs])
    spice.spkw09(handle, 700, 0, 'J2000', -30., 30., 'unsupported type 9 priority',
                 1, len(epochs), states, epochs)
    for body in range(2000, 2028):
        cheb(body, 0, 2, n=1, degree=0, shift=float(body))
    spice.spkcls(handle)


def big_endian(source):
    data = bytearray(source)
    assert data[88:96] == b'LTL-IEEE'
    nd, ni = struct.unpack_from('<ii', source, 8)
    assert (nd, ni) == (2, 6)
    first, last, free = struct.unpack_from('<iii', source, 76)
    data[88:96] = b'BIG-IEEE'
    for at in [8, 12, 76, 80, 84]:data[at:at+4] = source[at:at+4][::-1]
    record = first
    while record:
        offset = (record - 1) * 1024
        nxt, previous, count = struct.unpack_from('<ddd', source, offset)
        for at in range(offset, offset+24, 8):data[at:at+8] = source[at:at+8][::-1]
        for i in range(int(count)):
            at = offset + 24 + i*40
            for p in range(at, at+16, 8):data[p:p+8] = source[p:p+8][::-1]
            for p in range(at+16, at+40, 4):data[p:p+4] = source[p:p+4][::-1]
            start, stop = struct.unpack_from('<ii', source, at+32)
            for p in range((start-1)*8, stop*8, 8):data[p:p+8] = source[p:p+8][::-1]
        record = int(nxt)
    return bytes(data)


def _oracle(path):
    spice.kclear(); spice.furnsh(str(path))
    cases = []
    pairs = [(10, 0, 1), (399, 3, 1), (399, 0, 1), (10, 399, 1),
             (0, 10, 1), (499, 3, 1), (801, 800, 1), (800, 0, 17), (2000, 0, 1), (2027, 0, 1)]
    times = [-30., -29.5, -10., -9.5, 0., 9.5, 10., 29.5, 30.]
    for target, observer, frame in pairs:
        for tdb in times:
            values, _ = spice.spkgeo(target, tdb, spice.frmnam(frame), observer)
            cases.append({'target':target,'observer':observer,'frame':frame,
                          'tdb':tdb,'state':values.tolist()})
    # Cross-check raw segment polynomial values with the mature Python reader too.
    handle = spice.dafopr(str(path))
    try:
        with SPK.open(str(path)) as kernel:
            for index, segment in enumerate(kernel.segments):
                if segment.data_type not in (2,3):continue
                for tdb in [-30., 0., 30.] if index != 4 else [-10., 0., 10.]:
                    descriptor=spice.dafps(2,6,[segment.start_second,segment.end_second],
                        [segment.target,segment.center,segment.frame,segment.data_type,segment.start_i,segment.end_i])
                    _,state,_=spice.spkpvn(handle,descriptor[:5],tdb)
                    if segment._data[2].shape[0] > 1:
                        p, v = segment.compute_and_differentiate(2451545., tdb / 86400.)
                        python_state = np.concatenate((p, v / 86400.)) if segment.data_type == 2 else p
                        assert np.allclose(state,python_state,rtol=2e-12,atol=1e-10)
                    cases.append({'segment':index,'tdb':tdb,'state':state.tolist()})
    finally:
        spice.dafcls(handle)
    spice.kclear()
    return cases


def oracle(path):
    try:return _oracle(path)
    finally:spice.kclear()


def main():
    parser=argparse.ArgumentParser();parser.add_argument('--check',action='store_true');args=parser.parse_args()
    work=ROOT/'work';work.mkdir(exist_ok=True)
    with tempfile.TemporaryDirectory(prefix='fixture-',dir=work) as name:
        little=Path(name)/'synthetic-le.bsp';make_kernel(little)
        big=Path(name)/'synthetic-be.bsp';big.write_bytes(big_endian(little.read_bytes()))
        cases=oracle(little);cases_big=oracle(big)
        assert len(cases)==len(cases_big)
        for a,b in zip(cases,cases_big,strict=True):
            assert np.allclose(a['state'],b['state'],rtol=2e-12,atol=1e-10)
        info={'generator':'CSPICE via SpiceyPy 8.4.0 + jplephem 2.24',
              'producer':'ZYK-ai-nb / MoonEphem','cases':cases,
              'files':{p.name:hashlib.sha256(p.read_bytes()).hexdigest() for p in [little,big]}}
        if args.check:
            saved=json.loads((ROOT/'testdata/oracle.json').read_text())
            assert info['files']==saved['files'],'binary fixture generation changed'
            assert len(saved['cases'])==len(cases)
            for a,b in zip(saved['cases'],cases,strict=True):
                assert {k:v for k,v in a.items() if k!='state'}=={k:v for k,v in b.items() if k!='state'}
                assert np.allclose(a['state'],b['state'],rtol=2e-12,atol=1e-10)
            for p in [little,big]:assert p.read_bytes()==(ROOT/'testdata'/p.name).read_bytes()
        else:
            for p in [little,big]:(ROOT/'testdata'/p.name).write_bytes(p.read_bytes())
            (ROOT/'testdata/oracle.json').write_text(json.dumps(info,indent=2)+'\n',encoding='utf-8',newline='\n')
            source='// Generated by scripts/generate_fixtures.py; synthetic CSPICE kernels, not core source.\n'
            for function,p in [('little',little),('big',big)]:
                literal=''.join('\\x%02x'%b for b in p.read_bytes())
                source+='\n///|\npub fn '+function+'() -> Bytes {\n  b"'+literal+'"\n}\n'
            # Preserve compiler-independent data and avoid runtime filesystem imports.
            (ROOT/'testdata/data.mbt').write_text(source,encoding='utf-8',newline='\n')
            rows=[]
            for case in cases:
                fields=[case.get('segment',-1),case.get('target',0),case.get('observer',0),case.get('frame',1),case['tdb']]
                rows.append('    ('+', '.join(repr(v) for v in fields)+', ['+', '.join(repr(v) for v in case['state'])+']),')
            source='// Generated CSPICE oracle; values are km and km/s. Not core implementation.\n///|\npub fn samples() -> Array[(Int, Int, Int, Int, Double, Array[Double])] {\n  [\n'+'\n'.join(rows)+'\n  ]\n}\n'
            (ROOT/'testdata/samples.mbt').write_text(source,encoding='utf-8',newline='\n')
        print(f'Independent fixtures verified: {len(cases)} CSPICE/jplephem states per byte order; {len(little.read_bytes())} bytes/kernel')


if __name__=='__main__':main()
