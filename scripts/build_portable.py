"""Package the compiled Wasm, adapter, fixtures and notices; run without an SDK."""
from pathlib import Path
from zipfile import ZipFile, ZIP_DEFLATED
import json
import os
import shutil
import subprocess
import tempfile

ROOT = Path(__file__).resolve().parents[1]
WORK = ROOT / "work"
BINARY = "wasm/release/build/bridge/bridge.wasm"
GUIDE = """# MoonEphem Wasm, offline

Extract all files and run with Node 22 or newer.

    node scripts/wasm-demo.mjs testdata/synthetic-le.bsp 399 0 0
    node scripts/check_protocol.mjs

The example uses synthetic data. Expect x = 122.32 km.
For a real SPK type 2/3 kernel use the file, target and observer IDs, TDB seconds
past J2000 and an optional frame ID (default 1). IDs use plain signed decimal
integers, times use decimal or scientific notation. No time or frame conversion.

    node scripts/wasm-demo.mjs de421.bsp 301 399 478612800

Real JPL data is not included. The host reads requested byte ranges. Keep the
file immutable for the duration of the query. The WebAssembly binary can also
be loaded directly with scripts/wasm-kernel.mjs.

Source: https://github.com/ZYK-ai-nb/moon-ephem
See LICENSE, LICENSE-jplephem, LICENSE-core and NOTICE-core.
"""


def main():
    if not __debug__:
        raise SystemExit("Use Python assertions.")
    moon = Path(shutil.which("moon") or "").resolve()
    node = shutil.which("node")
    if not moon.is_file() or not node:
        raise SystemExit("Building requires moon and node.")
    core = Path(os.environ.get("MOON_HOME", moon.parent.parent)) / "lib/core"
    WORK.mkdir(exist_ok=True)
    with tempfile.TemporaryDirectory(dir=WORK, prefix="portable-") as tmp:
        folder = Path(tmp)
        build = folder/"build"
        subprocess.run([str(moon), "build", "bridge", "--target", "wasm", "--release",
                        "--deny-warn", "--target-dir", str(build)], cwd=ROOT, check=True)
        archive = folder/"moon-ephem-wasm.zip"
        with ZipFile(archive, "w", compression=ZIP_DEFLATED) as z:
            z.write(build/BINARY, "_build/"+BINARY)
            z.writestr("README.md", GUIDE)
            for name in ["scripts/wasm-kernel.mjs", "scripts/wasm-demo.mjs", "scripts/check_protocol.mjs",
                         "testdata/synthetic-le.bsp", "testdata/synthetic-be.bsp", "LICENSE", "LICENSE-jplephem"]:
                z.write(ROOT/name, name)
            for name in ("LICENSE", "NOTICE"):
                z.write(core/name, name+"-core")
        home = folder/"offline copy"
        with ZipFile(archive) as z:
            z.extractall(home)
        env = {**os.environ, "PATH": "", "MOON_HOME": str(folder/"no-sdk")}
        subprocess.run([node, "scripts/check_protocol.mjs"], cwd=home, env=env, check=True, timeout=60)
        for order in ("le", "be"):
            entry = [node, str(home/"scripts/wasm-demo.mjs"), str(home/f"testdata/synthetic-{order}.bsp")]
            for args, reason in [
                (["399", "0", "0"], None), (["399", "0", "-0e-450", "1"], None),
                (["399.0000000000000001", "0", "0"], "integer ID"),
                (["4294967695", "0", "0"], "Int32"),
                (["399", "0", "1e-400"], "TDB"), (["399", "0", "0", "1.5"], "integer ID"),
                (["901", "902", "0"], "CenterCycle"), (["902", "901", "0"], "CenterCycle"),
            ]:
                proc = subprocess.run(entry+args, cwd=folder, env=env, capture_output=True, timeout=30)
                if reason:
                    assert proc.returncode == 1 and not proc.stdout and reason.encode() in proc.stderr, proc
                else:
                    assert proc.returncode == 0, proc.stderr
                    data = json.loads(proc.stdout)
                    assert abs(data["state"]["position_km"][0] - 122.32) < 1e-10
                    assert data["total"]["bytesRead"] < data["size"]
        archive.replace(WORK/archive.name)
        print("Verified offline Wasm: both byte orders, numeric arguments, cycles and recovery.")
        print(WORK/archive.name)


if __name__ == "__main__":
    main()
