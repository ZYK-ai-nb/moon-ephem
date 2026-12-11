"""External numerical check of two-part SPK motion and segment integrals.

Uses only Python's standard library and the MoonBit toolchain. This independent
synthetic case complements, and does not replace, the CSPICE and DE430 runs.
"""
from decimal import Decimal as D, localcontext
from pathlib import Path
import json
import re
import shutil
import struct
import subprocess
import tempfile

ROOT = Path(__file__).resolve().parents[1]
ORIGIN = 4294967296
RADIUS = 32
DEGREES = (0, 1, 2, 7, 16, 31, 64, 127, 256)
SAMPLES = ((-32, 0.0), (-32, 1e-9), (-13, -2.5e-11), (0, 0.0),
           (0, 1e-9), (15, 0.125), (32, -1e-9), (32, 0.0))


def fixture():
    """Construct one legal DAF summary block, outside the implementation."""
    raw = bytearray(3072)
    raw[:8] = b"DAF/SPK "
    raw[88:96] = b"LTL-IEEE"
    ftp = b"FTPSTR:\r:\n:\r\n:\r\x00:\x81:\x10\xce:ENDFTP"
    raw[699:699+len(ftp)] = ftp
    raw[16:76] = b"Independent polynomial test".ljust(60)
    raw[2048:3072] = b" " * 1024
    struct.pack_into("<ii", raw, 8, 2, 6)
    arrays = []
    for kind in (2, 3):
        for degree in DEGREES:
            i = len(arrays)
            channels = 3 if kind == 2 else 6
            # Store binary64 once. The oracle converts the stored values
            # exactly to Decimal rather than taking their display strings.
            series = [[((k * 37 + axis * 17 + 83) % 127 - 63)
                       / ((k + 1) * (axis + 3)) for k in range(degree + 1)]
                      for axis in range(channels)]
            arrays.append((kind, series))
            record = [ORIGIN, RADIUS] + [v for coefficients in series for v in coefficients]
            words = record + [ORIGIN - RADIUS, 2 * RADIUS, len(record), 1]
            first = len(raw) // 8 + 1
            raw.extend(struct.pack(f"<{len(words)}d", *words))
            struct.pack_into("<dd6i", raw, 1048 + 40 * i, ORIGIN - RADIUS,
                             ORIGIN + RADIUS, 1000 + i, 0, 1, kind, first, len(raw) // 8)
            label = f"degree {degree} type {kind}".encode("ascii")
            raw[2048 + 40 * i:2048 + 40 * (i + 1)] = label.ljust(40)
    struct.pack_into("<iii", raw, 76, 2, 2, len(raw) // 8 + 1)
    struct.pack_into("<ddd", raw, 1024, 0, 0, len(arrays))
    return bytes(raw), arrays


def basis(x):
    """Forward Chebyshev basis, differentiated twice in normalized time."""
    a, b = (D(1), D(0), D(0)), (x, D(1), D(0))
    table = [a, b]
    for _ in range(2, max(DEGREES) + 1):
        a, b = b, (2*x*b[0] - a[0],
                   2*x*b[1] + 2*b[0] - a[1],
                   2*x*b[2] + 4*b[1] - a[2])
        table.append(b)
    return table


def reference(arrays):
    bases = [basis((D(coarse) + D.from_float(fine)) / RADIUS) for coarse, fine in SAMPLES]
    for kind, channels in arrays:
        series = [[D.from_float(c) for c in row] for row in channels]
        for table in bases:
            for quantity in range(3):
                # Type 3 keeps a separate series for each velocity component.
                separate = kind == 3 and quantity > 0
                order = quantity - int(separate)
                for axis in range(3):
                    row = series[axis + 3 * int(separate)]
                    yield sum(c * table[k][order] for k, c in enumerate(row)) / (RADIUS ** order)
        # Average over the complete record from the analytical basis moments.
        for row in series[:3]:
            yield sum(row[k] / (1 - k*k) for k in range(0, len(row), 2))


def consumer(kernel, count):
    literal = "".join(f"\\x{x:02x}" for x in kernel)
    literal = '" +\n    b"'.join(literal[i:i+4096] for i in range(0, len(literal), 4096))
    times = ", ".join(f"({coarse}.0, {fine:.17e})" for coarse, fine in SAMPLES)
    return r'''
///|
fn emit(v : @ephem.SplitVec3) -> Unit {
  for p in [v.x_parts, v.y_parts, v.z_parts] {
    println("\{p.high} \{p.low}")
  }
}

///|
fn main raise {
  let k = @ephem.Kernel::parse(b"@BLOB@")
  for index in 0..<@COUNT@ {
    for (dt, fine) in [@TIMES@] {
      let epoch = @ephem.TdbInstant::seconds(4294967296.0 + dt, residual=fine)
      let m = k.precise_segment_motion(index, epoch)
      emit(m.position)
      emit(m.velocity)
      emit(m.acceleration)
    }
    let left = @ephem.TdbInstant::seconds(4294967264.0)
    let right = @ephem.TdbInstant::seconds(4294967328.0)
    let mean = k.segment_arc(index, left, right).mean_position
    for value in [mean.x, mean.y, mean.z] {
      println("\{value} 0")
    }
  }
}
'''.replace("@BLOB@", literal).replace("@COUNT@", str(count)).replace("@TIMES@", times)


def run(backend, workspace, expected):
    result = subprocess.run(["moon", "run", "consumer", "--target", backend,
                             "--deny-warn", "--quiet"], cwd=workspace, text=True,
                            encoding="utf-8", capture_output=True, timeout=180)
    if result.returncode:
        raise RuntimeError(result.stderr[-1800:])
    lines = result.stdout.splitlines()
    width = len(SAMPLES) * 9 + 3
    peak = [D(0), D(0)]
    for i, (line, want) in enumerate(zip(lines, expected, strict=True)):
        hi, lo = map(float, line.split())
        actual = D.from_float(hi) + D.from_float(lo)
        mean = i % width >= width - 3
        tolerance = D("2e-14") if mean else D("1e-21")
        scaled_error = abs(actual - want) / max(1, abs(want))
        if not actual.is_finite() or scaled_error > tolerance:
            raise RuntimeError(f"{backend} segment {i//width} scalar {i%width}: {actual} vs {want}")
        peak[mean] = max(peak[mean], scaled_error)
    return {"backend": backend, "scalar_count": len(lines),
            "max_scaled_split_error": float(peak[0]), "max_scaled_mean_error": float(peak[1])}


def main():
    work = ROOT / "work"
    work.mkdir(exist_ok=True)
    kernel, arrays = fixture()
    with localcontext() as ctx, tempfile.TemporaryDirectory(dir=work, prefix="precision-") as temp:
        ctx.prec = 100
        expected = list(reference(arrays))
        ws = Path(temp)
        ignored = shutil.ignore_patterns(".git", "work", "deliverables", "_build", ".mooncakes", "__pycache__")
        shutil.copytree(ROOT, ws/"library", ignore=ignored)
        app = ws/"consumer"
        app.mkdir()
        version = re.search(r'^version\s*=\s*"([^"]+)"', (ROOT/"moon.mod").read_text(), re.M).group(1)
        (ws/"moon.work").write_text('members = ["library","consumer"]\n')
        (app/"moon.mod").write_text('name = "test/precision"\n'
                                   f'import {{ "ZYK-ai-nb/moon-ephem@{version}" }}\n')
        (app/"moon.pkg").write_text('import { "ZYK-ai-nb/moon-ephem" @ephem }\npkgtype(kind: "executable")\n')
        (app/"main.mbt").write_text(consumer(kernel, len(arrays)), encoding="utf-8")
        results = [run(backend, ws, expected) for backend in ("wasm", "wasm-gc", "js")]
    report = {"algorithm": "100-digit Decimal forward basis", "degrees": DEGREES,
              "segments": len(arrays), "epochs_per_segment": len(SAMPLES), "results": results}
    output = work/"validation"/"precision.json"
    output.parent.mkdir(parents=True, exist_ok=True)
    output.write_text(json.dumps(report, indent=2) + "\n", encoding="utf-8")
    print(json.dumps(report))


if __name__ == "__main__":
    main()
