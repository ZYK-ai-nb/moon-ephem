"""Run the real file API as an external consumer using only the Python standard library."""
from decimal import Decimal
from pathlib import Path
import argparse
import json
import math
import os
import subprocess
import tempfile

ROOT = Path(__file__).resolve().parents[1]
GOOD = {"target": 399, "observer": 0, "tdb": 0}
GRID = dict(GOOD, op="grid", count=2, step=10)
MARK = "__raw_number__"


def raw_query(row, token):
    # Avoid turning 399.0000000000000001 into 399 before the request is sent.
    body = json.dumps(row)
    assert body.count(json.dumps(MARK)) == 1
    return body.replace(json.dumps(MARK), token)


def document(rows):
    return '{"queries":[' + ','.join(x if isinstance(x, str) else json.dumps(x) for x in rows) + ']}'


def state_matches(row, expected):
    assert row["ok"] is True and len(row["position_km"]) == len(row["velocity_km_s"]) == 3, row
    got = row["position_km"] + row["velocity_km_s"]
    for value, reference in zip(got, expected, strict=True):
        assert math.isfinite(value) and math.isclose(value, reference, rel_tol=2e-12, abs_tol=1e-10), row


def check(root, work):
    fixture = root / "testdata"
    cases = json.loads((fixture / "oracle.json").read_bytes())["cases"]
    refs = {r["tdb"]: r["state"] for r in cases if r.get("target") == 399 and r.get("observer") == 0}
    kernel = work / "input kernel.bsp"
    kernel.write_bytes((fixture / "synthetic-le.bsp").read_bytes())
    source, target = work / "client request.json", work / "result.json"
    summary = {"invocations": 0}
    previous = b"previous result must survive file errors"

    def invoke(*args, code):
        command = ["node", str(root / "scripts/query.mjs"), *map(str, args)]
        proc = subprocess.run(command, cwd=work, capture_output=True, timeout=180)
        summary["invocations"] += 1
        assert proc.returncode == code, (args, proc.returncode, proc.stderr[:400], proc.stdout[:220])
        assert not list(work.glob(".ephem-*.tmp")), "temporary output leaked"
        return proc

    def submit(payload, code, *, stdout=False, file=kernel):
        data = payload.encode("utf-8")
        source.write_bytes(data)
        target.write_bytes(previous)
        proc = invoke(file, source, *([] if stdout else [target]), code=code)
        assert source.read_bytes() == data
        if stdout:
            assert target.read_bytes() == previous
            result = proc.stdout
        else:
            assert not proc.stdout
            result = target.read_bytes()
        assert result and result != previous, proc.stderr[:400]
        return json.loads(result)

    def ordered(rows, code=1):
        report = submit(document(rows), code)
        assert report["ok"] is True and len(report["results"]) == len(rows), report.get("kind")
        return report["results"]

    # Read two byte orders from outside the repository, with spaces in paths.
    good_text = document([GOOD])
    state_matches(ordered([GOOD], 0)[0], refs[0])
    big = submit(good_text, 0, file=fixture / "synthetic-be.bsp", stdout=True)
    state_matches(big["results"][0], refs[0])
    assert len(big["segments"]) == 39
    for args in [(), (kernel,), (kernel, source, target, "extra")]:
        assert b"Usage:" in invoke(*args, code=2).stderr
    for item in (source, kernel):
        before = item.read_bytes()
        alias = work / ("alias-" + item.name)
        os.link(item, alias)
        for path in [item, alias]:
            proc = invoke(kernel, source, path, code=1)
            assert b"input file" in proc.stderr and not proc.stdout
            assert item.read_bytes() == alias.read_bytes() == before
    target.write_bytes(previous)
    for bad in [b'{"queries":[],"note":"\xff"}', b" " * (4 * 1024**2 + 1)]:
        source.write_bytes(bad)
        proc = invoke(kernel, source, target, code=1)
        assert proc.stderr and not proc.stdout and target.read_bytes() == previous
        assert source.read_bytes() == bad
    source.write_text(good_text, encoding="utf-8")
    for bad_path in [work / "missing.bsp", work]:
        proc = invoke(bad_path, source, target, code=1)
        assert proc.stderr and not proc.stdout and target.read_bytes() == previous
    assert invoke(kernel, source, work, code=1).stderr
    broken = work / "short.bsp"
    broken.write_bytes(kernel.read_bytes()[:500])
    report = submit(good_text, 1, file=broken)
    assert report["kind"] == "Malformed" and not report["ok"] and "results" not in report

    # A syntactically invalid document does not yield any partial successes.
    documents = [
        ('{"queries":[],"queries":[]}', "InvalidRequest"),
        (r'{"queries":[{"ta\u0072get":10,"target":399,"observer":0,"tdb":0}]}', "InvalidRequest"),
        (good_text + " {}", "InvalidRequest"),
        (good_text[:-1], "InvalidRequest"),
        (good_text + "\x00", "InvalidRequest"),
        ('{"queries":[],"target":10}', "Malformed"),
        ('{"queries":{}}', "Malformed"),
        ('[]', "Malformed"),
        (document([GOOD] * 4097), "LimitExceeded"),
    ]
    for payload, kind in documents:
        rejection = submit(payload, 1, stdout=True)
        assert rejection["ok"] is False and rejection["kind"] == kind and "results" not in rejection, rejection
    accepted = ordered([GOOD] * 4096, 0)
    state_matches(accepted[0], refs[0])
    state_matches(accepted[-1], refs[0])
    summary["rejected_documents"] = len(documents)

    # An independent decimal oracle separates exact integers from rounded
    # binary64 lookalikes, including signed boundaries and tiny nonzero IDs.
    tokens = ["0", "-0", "1.0", "100e-2", "3.99E+2", "0.00399e5", "-2147483648",
              "2147483647.0", "21474836470000000000e-10", "-21474836480e-1", "1e-400",
              "-1e-400", "0.99999999999999999", "1.0000000000000001", "399.0000000000000001",
              "-2147483648.0000001", "2147483647.0000001", "2147483648", "-2147483649", "1e80"]
    tokens += [f"{v}.{'0' * places}1" for v in [-1, 0, 1, 399] for places in (16, 64, 511)]
    rows, valid = [], []
    for token in tokens:
        exact = Decimal(token)
        allowed = -2147483648 <= exact <= 2147483647 and exact == exact.to_integral_value()
        observer = int(exact) if allowed else min(2147483647, max(-2147483648, int(float(token))))
        rows.append(raw_query(dict(GOOD, target=MARK, observer=observer), token))
        valid.append(allowed)
    for token, allowed, row in zip(tokens, valid, ordered(rows), strict=True):
        if allowed:
            state_matches(row, [0] * 6)
        else:
            assert row.get("kind") == "Malformed" and row["ok"] is False, (token, row)
    summary["decimal_tokens"] = len(tokens)
    summary["valid_integers"] = sum(valid)

    # Check the exact ID length boundary using the same spelling as a time
    # and a motion residual. The latter two are real-valued parameters.
    limit = "0." + "0" * 4094
    longer = limit + "0"
    short_id, long_id, zero_time, zero_residual, tiny_time, tiny_residual = ordered([
        raw_query(dict(GOOD, observer=MARK), limit),
        raw_query(dict(GOOD, observer=MARK), longer),
        raw_query(dict(GOOD, tdb=MARK), longer),
        raw_query(dict(GOOD, op="motion", residual=MARK), "-" + longer + "E-42"),
        raw_query(dict(GOOD, tdb=MARK), longer + "1"),
        raw_query(dict(GOOD, op="motion", residual=MARK), longer + "1"),
    ])
    for row in (short_id, zero_time, zero_residual):
        state_matches(row, refs[0])
    assert long_id["kind"] == tiny_residual["kind"] == "Malformed"
    assert tiny_time["kind"] == "InvalidTime"
    summary["zero_boundary_cases"] = 6

    bad_rows = [
        dict(GOOD, segment=0), dict(GOOD, op="motion", segment=0),
        {"segment": 0, "tdb": 0, "frame": 1}, dict(GOOD, op="record", segment=0),
        dict(GOOD, op="sightline", segment=0), dict(GOOD, op="plan"),
        dict(GOOD, op="unknown"), dict(GOOD, op=0), dict(GOOD, residual=1),
        dict(GOOD, target=True), dict(GOOD, frame="1"), dict(GRID, count=0), dict(GRID, step=0),
        {"target": 399, "tdb": 0}, [], None,
        raw_query({"tdb": 0, "segment": MARK}, "1e-400"),
        raw_query(dict(GOOD, observer=MARK), "-1e-400"),
        raw_query(dict(GOOD, frame=MARK), "1.0000000000000001"),
        raw_query(dict(GRID, count=MARK), "1.99999999999999999"),
        raw_query(dict(GRID, step=MARK), "1e-400"),
        raw_query(dict(GOOD, op="motion", residual=MARK), "1e-400"),
        raw_query({"op": "pair", "first": MARK, "second": 10, "observer": 0, "tdb": 0},
                  "399.0000000000000001"),
    ]
    conditions = [(row, "Malformed") for row in bad_rows]
    conditions.extend([
        (raw_query(dict(GOOD, tdb=MARK), "-1e-400"), "InvalidTime"),
        (dict(GRID, tdb=1e20, step=1), "InvalidTime"),
        (dict(GRID, count=65537), "LimitExceeded"),
        ({"segment": 0, "tdb": 31}, "OutOfRange"),
        (dict(GOOD, target=700), "Unsupported"),
        (dict(GOOD, target=800), "FrameMismatch"),
        (dict(GOOD, target=901), "CenterCycle"),
        (dict(GOOD, target=901, observer=902), "CenterCycle"),
        (dict(GOOD, target=902, observer=901), "CenterCycle"),
    ])
    output = ordered([item for bad, _ in conditions for item in (bad, GOOD)])
    for i, (bad, kind) in enumerate(conditions):
        failure, recovery = output[2*i:2*i+2]
        assert failure["ok"] is False and failure.get("kind") == kind, (bad, failure)
        state_matches(recovery, refs[0])
    summary["rejections_followed_by_valid_states"] = len(conditions)

    # Positive controls for every numeric operation. Compare the line of
    # sight to the CSPICE state instead of using a second MoonEphem route.
    event = dict(op="events", target=399, observer=0, start_tdb=-1, end_tdb=1,
                 condition="plane", normal=[1, 0, 0], level=refs[0][0], step=1, tolerance=1e-6)
    motion, sight, pair, arc, record, crossing = ordered([
        dict(GOOD, op="motion"), dict(GOOD, op="sightline"),
        dict(op="pair", first=399, second=10, observer=0, tdb=0),
        dict(op="arc", segment=0, start_tdb=-5, end_tdb=5),
        dict(op="record", segment=0, tdb=0), event,
    ], 0)
    state_matches(motion, refs[0])
    distance = math.hypot(*refs[0][:3])
    radial = sum(a*b for a, b in zip(refs[0][:3], refs[0][3:], strict=True)) / distance
    assert math.isclose(sight["range_km"], distance, rel_tol=1e-12)
    assert math.isclose(sight["range_rate_km_s"], radial, rel_tol=1e-12)
    second = next(r["state"][:3] for r in cases
                  if r.get("target") == 10 and r.get("observer") == 0 and r["tdb"] == 0)
    cosine = sum(a*b for a, b in zip(refs[0][:3], second, strict=True)) / (distance * math.hypot(*second))
    assert math.isclose(pair["separation_rad"], math.acos(cosine), abs_tol=1e-12)
    assert record["record"] == 1 and record["degree"] == 3 and record["radius_seconds"] == 10
    assert arc["first_record"] == arc["last_record"] == 1
    for delta, integral in zip(arc["endpoint_displacement_km"], arc["integrated_velocity_km"], strict=True):
        assert math.isclose(delta, integral, abs_tol=1e-12)
    assert not crossing["gaps"] and len(crossing["brackets"]) == 1
    bracket = crossing["brackets"][0]
    assert bracket["left_tdb"] <= 1e-6 and bracket["right_tdb"] >= -1e-6
    assert 0 <= bracket["right_tdb"] - bracket["left_tdb"] <= 1e-6
    faults = ordered([dict(event, normal=[1, 0]), dict(event, condition="range"),
                      dict(event, tolerance=0), dict(event, step=0), GOOD])
    assert all(r.get("kind") == "Malformed" for r in faults[:-1]), faults
    state_matches(faults[-1], refs[0])

    # Inspect the actual route, endpoints and per-epoch holes in a descending grid.
    plan = {"op": "plan", "target": 499, "observer": 0, "start_tdb": -40, "end_tdb": 40}
    spans, grid, after = ordered([plan, dict(GRID, tdb=40, step=-10, count=9), GOOD])
    spans = spans["spans"]
    assert [part.get("target_segments") for part in spans] == [None, [3], [4], [3], None]
    assert spans[0]["gap"]["kind"] == spans[-1]["gap"]["kind"] == "Disconnected"
    assert [(part["window"]["start_closed"], part["window"]["end_closed"]) for part in spans] == [
        (True, False), (True, False), (True, True), (False, True), (False, True)]
    assert not grid["ok"] and grid["succeeded"] == 7
    for row, epoch in zip(grid["samples"], range(40, -41, -10), strict=True):
        assert row["tdb"] == epoch
        if abs(epoch) > 30:
            assert row["result"]["kind"] == "NoSegment"
        elif epoch in refs:
            state_matches(row["result"], refs[epoch])
        else:
            assert row["result"]["ok"]
    state_matches(after, refs[0])

    # An early rejection with no samples must not reserve all output slots.
    invalid = raw_query(dict(GRID, target=MARK, count=65536), "399.0000000000000001")
    failed, fallback, retry = ordered([invalid, GRID, GOOD])
    assert failed.get("kind") == "Malformed" and fallback["ok"], (failed, fallback)
    assert fallback["succeeded"] == 2
    state_matches(fallback["samples"][1]["result"], refs[10])
    state_matches(retry, refs[0])
    summary["grid_budget_recovery"] = True
    return summary


def main():
    if not __debug__:
        raise SystemExit("Run without -O. This check requires Python assertions.")
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--root", type=Path, default=ROOT)
    parser.add_argument("--out", type=Path)
    args = parser.parse_args()
    root = args.root.resolve()
    logs = (args.out or root / "work/validation/request").resolve()
    logs.mkdir(parents=True, exist_ok=True)
    with tempfile.TemporaryDirectory(prefix="consumer-", dir=logs) as temp:
        summary = check(root, Path(temp))
    result = json.dumps(summary, sort_keys=True)
    (logs / "summary.json").write_text(result + "\n", encoding="utf-8")
    print("External request checks passed", result)


if __name__ == "__main__":
    main()
