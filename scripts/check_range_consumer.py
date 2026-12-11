"""Run a downstream MoonBit consumer against a sparse view of JPL DE421.

The Python verifier has the real file. The compiled host callback receives only
the independently selected byte ranges, with no stand-in data for gaps. No file
or network code is linked into the MoonBit library or the consumer.
"""
from argparse import ArgumentParser
from fractions import Fraction
from hashlib import sha256
import json
from pathlib import Path
import re
import shutil
import struct
import subprocess
import tempfile

from jplephem.spk import SPK
import spiceypy as spice

ROOT = Path(__file__).resolve().parents[1]
KERNEL_SHA = "a20a7139da04cbc462454634918e9a9ca69127044e2cc9d4f9c16e238d2deedc"
BLOCK = 127


def route(body, epoch):
    """Have CSPICE choose each descriptor. Stop at the SSB in this kernel."""
    edges = {}
    while body:
        assert body not in edges, "cycle in independent descriptor chain"
        _, descriptor, *_ = spice.spksfs(body, epoch, 128)
        target, center, frame, kind, _, _, first, last = spice.spkuds(descriptor)
        assert target == body and frame == 1 and kind == 2
        edges[body] = (first, last)
        body = center
    return edges


def oracle(path, raw):
    metadata = {(0, 1024)}
    records = set()
    cases = []
    with SPK.open(str(path)) as kernel:
        # This pinned kernel has one complete summary block, followed by names.
        # Get endpoints and segment words independently from jplephem.
        assert kernel.daf.fward == kernel.daf.bward == 3
        assert kernel.daf.endian == "<" and len(kernel.segments) == 15
        metadata.add((2048, 1024))
        metadata.add((3072, 40 * len(kernel.segments)))
        for segment in kernel.segments:
            metadata.add(((segment.end_i - 4) * 8, 32))
        start = max(s.start_second for s in kernel.segments)
        end = min(s.end_second for s in kernel.segments)
    epochs = [start, start + 345599, start + 345600, -1.0, 0.0, 1.0,
              345600.0, 478612800.0, end]
    spice.kclear()
    try:
        spice.furnsh(str(path.resolve()))
        for target, observer in [(301, 399), (399, 301), (399, 0), (499, 10),
                                 (10, 399), (301, 301)]:
            for t in epochs:
                ref, _ = spice.spkgeo(target, t, "J2000", observer)
                cases.append((target, observer, t, ref.tolist()))
                left, right = route(target, t), route(observer, t)
                # Common ancestor edges cancel. Retain both sides below it.
                for body in left.keys() ^ right.keys():
                    first, last = (left | right)[body]
                    initial, interval, words, count = struct.unpack_from(
                        "<4d", raw, (last - 4) * 8)
                    assert words.is_integer() and count.is_integer()
                    index = (Fraction(t) - Fraction(initial)) // Fraction(interval)
                    if index == count:
                        index -= 1
                    assert 0 <= index < count
                    records.add(((first - 1 + index * int(words)) * 8, int(words) * 8))
    finally:
        spice.kclear()
    return metadata, records, cases


def contiguous(spans):
    """Represent only the union of the allowed byte spans in the test host."""
    merged = []
    for start, length in sorted(spans):
        end = start + length
        if merged and merged[-1][1] == start:
            merged[-1] = (merged[-1][0], end)
        else:
            assert not merged or merged[-1][1] < start
            merged.append((start, end))
    return merged


def number(value):
    text = repr(float(value))
    if "e" in text and "." not in text.split("e")[0]:
        text = text.replace("e", ".0e")
    return text


def downstream_source(raw, metadata, records, cases):
    meta_bytes = sum(length for _, length in metadata)
    data_bytes = sum(length for _, length in records)
    lines = [
        '///|', 'test "sparse external DE421 ranges versus CSPICE" {',
        '  let spans : Array[(Int, Bytes)] = [',
    ]
    for start, end in contiguous(metadata | records):
        blob = ''.join(f'\\x{b:02x}' for b in raw[start:end])
        lines.append(f'    ({start}, b"{blob}"),')
    lines += [
        '  ]',
        '  let mut transferred = 0L',
        '  let mut calls = 0L',
        '  let read = fn(off : Int, n : Int) -> Bytes raise @ephem.EphemError {',
        f'    if n <= 0 || off / {BLOCK} != (off + n - 1) / {BLOCK} {{',
        '      raise @ephem.Malformed(off, "callback crossed a transport block")',
        '    }',
        '    for (base, bytes) in spans {',
        '      if off >= base && off - base <= bytes.length() - n {',
        '        transferred += n.to_int64()',
        '        calls += 1L',
        '        let rel = off - base',
        '        return bytes[rel:rel+n].to_owned()',
        '      }',
        '    }',
        '    raise @ephem.Malformed(off, "read outside independently selected spans")',
        '  }',
        f'  let reader = @ephem.RangeKernel::open({len(raw)}, read,',
        f'    policy={{ block_bytes: {BLOCK}, cache_bytes: {data_bytes}, max_entries: {len(records)} }})',
        f'  assert_eq(transferred, {meta_bytes}L)',
        '  let cases : Array[(Int, Int, Double, Array[Double])] = [',
    ]
    for target, observer, t, ref in cases:
        nums = ', '.join(number(x) for x in ref)
        lines.append(f'    ({target}, {observer}, {number(t)}, [{nums}]),')
    lines += [
        '  ]',
        '  let queries : Array[@ephem.RangeQuery] = []',
        '  for (target, observer, tdb, _) in cases {',
        '    queries.push(@ephem.Relative(target, observer, tdb, 1))',
        '  }',
        '  let states = reader.states(queries)',
        '  assert_eq(states.length(), cases.length())',
        '  for i, state in states {',
        '    let (target, observer, tdb, expected) = cases[i]',
        '    let p = state.position',
        '    let v = state.velocity',
        '    for j, actual in [p.x,p.y,p.z,v.x,v.y,v.z] {',
        '      let tol = if j < 3 { 1.0e-6 + 2.0e-15 * expected[j].abs() }',
        '        else { 2.0e-12 + 2.0e-14 * expected[j].abs() }',
        '      assert_true((actual - expected[j]).abs() <= tol)',
        '    }',
        '    assert_eq(reader.state(target, observer, tdb), state)',
        '  }',
        '  let stats = reader.stats()',
        f'  assert_eq(stats.cached_records, {len(records)})',
        f'  assert_eq(stats.record_bytes, {data_bytes}L)',
        f'  assert_eq(transferred, {meta_bytes + data_bytes}L)',
        '  assert_eq(stats.accepted_bytes, transferred)',
        '  assert_eq(stats.requested_bytes, transferred)',
        '  assert_eq(stats.reads, calls)',
        '  assert_eq(stats.failed_reads, 0L)',
        '  assert_true(stats.cache_hits > 0L)',
        '}',
    ]
    return '\n'.join(lines) + '\n'


def main():
    if not __debug__:
        raise SystemExit("Run without -O. Verification requires assertions.")
    cli = ArgumentParser()
    cli.add_argument('--kernel', type=Path)
    cli.add_argument('--native', action='store_true')
    args = cli.parse_args()
    if args.kernel is None:
        from fetch_de421 import fetch
        path = fetch()
    else:
        path = args.kernel
    raw = path.read_bytes()
    if sha256(raw).hexdigest() != KERNEL_SHA:
        raise SystemExit("Unexpected DE421 digest, refusing unpinned input.")
    metadata, records, cases = oracle(path, raw)
    source = downstream_source(raw, metadata, records, cases)
    work = ROOT / "work"
    logs = work / "validation" / "range-consumer"
    logs.mkdir(parents=True, exist_ok=True)
    workspace = Path(tempfile.mkdtemp(prefix='range-consumer-', dir=work))
    # Only the MoonBit library is compiled. The full DE421 file stays outside.
    library = workspace / 'library'
    library.mkdir()
    for pattern in ('*.mbt', 'moon.mod', 'moon.pkg'):
        for item in ROOT.glob(pattern):
            if not item.name.endswith('test.mbt'):
                shutil.copyfile(item, library / item.name)
    shutil.copytree(ROOT / 'testdata', library / 'testdata')
    version = re.search(r'^version\s*=\s*"([^"]+)"', (library / "moon.mod").read_text(encoding="utf-8"), re.M)
    consumer = workspace / 'consumer'
    consumer.mkdir()
    (workspace / 'moon.work').write_text('members = ["library","consumer"]\n', encoding='utf-8')
    (consumer / 'moon.mod').write_text(
        f'name = "test/range-consumer"\nimport {{ "ZYK-ai-nb/moon-ephem@{version[1]}" }}\n', encoding='utf-8')
    (consumer / 'moon.pkg').write_text(
        'import { "ZYK-ai-nb/moon-ephem" @ephem } for "test"\n', encoding='utf-8')
    (consumer / 'ranges_test.mbt').write_text(source, encoding='utf-8')
    backends = ['wasm', 'wasm-gc', 'js'] + (['native'] if args.native else [])
    for backend in backends:
        command = ['moon', 'test', 'consumer', '--target', backend, '--deny-warn']
        result = subprocess.run(command, cwd=workspace, capture_output=True, timeout=240)
        (logs / f'{backend}.log').write_bytes(result.stdout + result.stderr)
        if result.returncode:
            raise SystemExit((result.stdout + result.stderr).decode('utf-8', errors='replace')[:2300])
        print(backend, result.stdout.decode('utf-8').strip())
    summary = dict(kernel_sha256=KERNEL_SHA, file_bytes=len(raw), queries=len(cases),
                   metadata_bytes=sum(n for _, n in metadata), distinct_records=len(records),
                   record_bytes=sum(n for _, n in records), block_bytes=BLOCK,
                   additional_bytes_for_cached_replay=0, backends=backends,
                   position_tolerance_km='1e-6 + 2e-15 * abs(reference)',
                   velocity_tolerance_km_s='2e-12 + 2e-14 * abs(reference)',
                   scope='SPICE geometric J2000, test host spans generated from the full file in Python')
    (logs / 'summary.json').write_text(json.dumps(summary, indent=2) + '\n', encoding='utf-8')
    print(json.dumps(summary))


if __name__ == '__main__':
    main()
