"""Exercise the released scalar Wasm ABI and the lunar workflow against CSPICE."""
from pathlib import Path
import json
import math
import subprocess
import spiceypy as spice
from jplephem.spk import SPK
from fetch_de421 import fetch
from check_real_kernel import check_file

ROOT = Path(__file__).resolve().parents[1]
LOG = ROOT / "work/validation/observations"


def run(*args):
    proc = subprocess.run(args, cwd=ROOT, text=True, capture_output=True, timeout=240)
    if proc.returncode:
        raise RuntimeError(f"{args}: {proc.stdout[-500:]} {proc.stderr[-1500:]}")
    return proc.stdout


def state(target, observer, t):
    return spice.spkgeo(target, t, "J2000", observer)[0]


def cases(path):
    # Bracket the kernel edges and several exact polynomial transitions.
    result = []
    with SPK.open(path) as kernel:
        first = max(s.start_second for s in kernel.segments)
        last = min(s.end_second for s in kernel.segments)
        times = sorted({first, first + 1, last - 1, last, -1, 0, 1, 478612800,
                        *[first + (last-first)*k/13 for k in range(1,13)]})
        for target in sorted({s.target for s in kernel.segments}):
            for observer in (0, 301, 399, 10):
                for t in times:
                    q = dict(target=target, observer=observer, tdb=t)
                    result.append(dict(query=q, state=state(target, observer, t).tolist()))
        handle = spice.dafopr(str(path))
        try:
            for i, entry in enumerate(kernel.segments):
                desc = spice.dafps(2, 6, [entry.start_second, entry.end_second],
                                   [entry.target, entry.center, entry.frame, entry.data_type,
                                    entry.start_i, entry.end_i])[:5]
                init, length, coeff = entry._data
                # On a single-record segment the first break is the *end*.
                # spkpvn can extrapolate, whereas our descriptor API must not.
                edge = float(init + length * (1 if coeff.shape[-1] > 1 else 0.5))
                for t in [entry.start_second, edge-0.01, edge, edge+0.01, entry.end_second]:
                    _, raw, _ = spice.spkpvn(handle, desc, t)
                    result.append(dict(query=dict(segment=i, tdb=t), state=raw.tolist()))
        finally:
            spice.dafcls(handle)
    return result


def radial(t):
    x = state(301, 399, t)
    return float(spice.vdot(x[:3], x[3:]) / spice.vnorm(x[:3]))


def event_times():
    # Independent one-hour grid and CSPICE velocities. MoonEphem uses six
    # hours and also splits at its own exact polynomial boundaries.
    times = []
    for t in range(0, 31*86400, 3600):
        lo, hi = float(t), float(t+3600)
        left, right = radial(lo), radial(hi)
        if left * right >= 0:
            continue
        for _ in range(40):
            mid = (lo + hi) / 2
            if left * radial(mid) < 0:
                hi = mid
            else:
                lo = mid
        times.append(((lo+hi)/2, "increasing" if right > 0 else "decreasing"))
    return times


def monthly(path):
    data = json.loads(run("node", "scripts/query.mjs", str(path), "testdata/lunar-month.json"))
    assert data["ok"] and all(x["ok"] for x in data["results"])
    cat, comments, explain, motion, sight, pair, plan, grid, events = data["results"]
    assert cat["length_bytes"] == path.stat().st_size and len(cat["targets"]) == 15
    handle = spice.dafopr(str(path))
    try:
        n, lines, done = spice.dafec(handle, 1024, 1024)
        assert done and n == len(comments["lines"])
        assert [line["text"].rstrip() for line in comments["lines"]] == [s.rstrip() for s in lines[:n]]
    finally:
        spice.dafcls(handle)
    assert explain["ancestor"] == 3 and len(explain["target_leg"]) == len(explain["observer_leg"]) == 1
    assert explain["target_leg"][0]["target"] == 301 and explain["observer_leg"][0]["target"] == 399
    x, y = state(301,399,0), state(10,399,0)
    assert max(abs(a-b) for a, b in zip(explain["relative"]["position_km"], x[:3], strict=True)) < 1e-6
    assert math.isclose(sight["range_km"], spice.vnorm(x[:3]), abs_tol=1e-7, rel_tol=0)
    assert abs(sight["range_rate_km_s"]-radial(0)) < 1e-12
    assert abs(pair["separation_rad"]-spice.vsep(x[:3],y[:3])) < 1e-13
    accel = (state(301,399,1)[3:] - state(301,399,-1)[3:]) / 2
    assert max(abs(a-b) for a,b in zip(motion["acceleration_km_s2"],accel,strict=True)) < 1e-13
    assert all("gap" not in s for s in plan["spans"])
    assert grid["succeeded"] == 32
    for i, row in enumerate(grid["samples"]):
        expected = state(301,399,86400*i)
        assert row["tdb"] == 86400*i
        assert max(abs(a-b) for a,b in zip(row["result"]["position_km"],expected[:3],strict=True)) < 1e-6
    roots = event_times()
    assert len(roots) == 3 and not events["gaps"] and not events["boundary_changes"]
    for result,(epoch,sense) in zip(events["brackets"],roots,strict=True):
        assert result["sense"] == sense
        assert result["left_tdb"] <= epoch <= result["right_tdb"]
        assert result["right_tdb"]-result["left_tdb"] <= 0.001
    return dict(epochs_tdb=[t for t,_ in roots], intervals=events["brackets"],
                cspice_comment_lines=n, daily_samples=32, polynomial_pieces=events["pieces"])


def main():
    if not __debug__:
        raise SystemExit("Run without -O; comparisons require assertions.")
    path = fetch()
    LOG.mkdir(exist_ok=True, parents=True)
    spice.kclear()
    spice.furnsh(str(path))
    try:
        rows = cases(path)
        observations = monthly(path)
    finally:
        spice.kclear()
    errors = check_file(path, rows, LOG)
    outside = [dict(segment=r["query"]["segment"],tdb=r["query"]["tdb"]+0.01)
               for r in rows if "segment" in r["query"] and r["query"]["tdb"] == 1696852800]
    assert len(outside) == 15
    beyond = LOG/"past-end.json"
    beyond.write_text(json.dumps({"queries":outside}),encoding="utf-8")
    p = subprocess.run(["node","scripts/query.mjs",str(path),str(beyond)],cwd=ROOT,
                       capture_output=True,timeout=120)
    assert p.returncode == 1 and [v["kind"] for v in json.loads(p.stdout)["results"]] == ["OutOfRange"]*15
    reference = LOG/"de421-reference.json"
    reference.write_text(json.dumps(rows), encoding="utf-8")
    run("moon","build","bridge","--target","wasm","--release","--deny-warn")
    abi = json.loads(run("node","scripts/check_wasm.mjs",str(path),str(reference),str(beyond)))
    assert abi["rejectedPastEnd"] == len(outside)
    demo = json.loads(run("node","scripts/wasm-demo.mjs",str(path)))
    assert demo["size"] == path.stat().st_size
    assert demo["first"]["bytesRead"] == 3784 and demo["total"]["bytesRead"] == 4720
    summary = dict(file_bytes=path.stat().st_size,queries=len(rows),wasm=abi, rejected_past_end=len(outside),
                   max_cli_position_error_km=errors[0],max_cli_velocity_error_km_s=errors[1],
                   moon_bytes=demo["first"]["bytesRead"],two_queries_bytes=demo["total"]["bytesRead"],
                   lunar_month=observations)
    (LOG/"summary.json").write_text(json.dumps(summary,indent=2)+"\n",encoding="utf-8")
    print(json.dumps(summary))


if __name__ == "__main__":
    main()
