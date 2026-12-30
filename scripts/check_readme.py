"""Run the same examples against a local workspace or a fresh Mooncakes install."""
from pathlib import Path
import argparse
import json
import re
import shutil
import subprocess
import tempfile

ROOT = Path(__file__).resolve().parents[1]


def blocks(name, expected):
    doc = (ROOT / name).read_text(encoding="utf-8")
    found = re.findall(r"^```mbt(?: nocheck)?\s*\n(.*?)^```", doc, re.M | re.S)
    if len(found) != expected:
        raise RuntimeError(f"Missing or untested documentation snippets in {name}")
    return found


def check_registry(consumer, version, logs):
    subprocess.run(["moon", "update"], cwd=consumer, timeout=180, check=True)
    tree = subprocess.check_output(["moon", "tree", "--json"], cwd=consumer, timeout=180)
    (logs / "tree.json").write_bytes(tree)
    graph = json.loads(tree)
    modules = [m for m in graph["modules"] if m["name"] == "ZYK-ai-nb/moon-ephem"]
    if (graph["status"] != "success" or len(modules) != 1
            or modules[0]["version"] != version or modules[0].get("workspace_member")
            or modules[0]["source"]["kind"] != "registry"):
        raise RuntimeError(f"Expected Mooncakes version {version}, got {modules}")
    print(f"Resolved ZYK-ai-nb/moon-ephem@{version} from Mooncakes")


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--native", action="store_true")
    parser.add_argument("--registry", action="store_true",
                        help="use the published version in moon.mod without a local override")
    args = parser.parse_args()
    logs = ROOT / "work/validation" / ("registry" if args.registry else "readme")
    logs.mkdir(parents=True, exist_ok=True)
    with tempfile.TemporaryDirectory(prefix="doc-consumer-", dir=ROOT / "work") as tmp:
        workspace = Path(tmp)
        consumer = workspace / "consumer"
        consumer.mkdir()
        if not args.registry:
            ignore = shutil.ignore_patterns("work","deliverables",".git","_build",".mooncakes","__pycache__")
            shutil.copytree(ROOT, workspace / "library", ignore=ignore)
            (workspace / "moon.work").write_text('members = ["library","consumer"]\n')
        version = re.search(r'^version\s*=\s*"([^"]+)"', (ROOT/"moon.mod").read_text(), re.M)[1]
        (consumer / "moon.mod").write_text(
            f'name = "test/moonephem-docs"\nimport {{ "ZYK-ai-nb/moon-ephem@{version}" }}\n')
        (consumer / "moon.pkg").write_text(
            'import { "ZYK-ai-nb/moon-ephem" @ephem, "ZYK-ai-nb/moon-ephem/testdata" @fixture, '
            '"ZYK-ai-nb/moon-ephem/request" @request } for "test"\n')
        snippets = (blocks("README.mbt.md", 1) + blocks("docs/coverage.md", 1)
                    + blocks("docs/precision.md", 1) + blocks("docs/range-reader.md", 2)
                    + blocks("docs/observations.md", 1))
        snippets.append('''///|
test "documented scalar, integral and JSON interfaces" {
  let data = @fixture.little()
  let state = geometric_state_from_spk(data)
  assert_true((state.position.x - 122.32).abs() < 1.0e-10)
  let motion = sample_motion(data,10,0,0.0,0)
  assert_true((motion.position.x - 11.16).abs() < 1.0e-10)
  assert_true((local_x_mean(data) - 11.133333333333333).abs() < 1.0e-10)
  let input =
    #|{"queries":[{"op":"decompose","target":399,"observer":3,"tdb":0}]}
  let reply = @request.run(data,input)
  assert_true(reply.contains("target_leg"))
}''')
        (consumer / "guides_test.mbt").write_text("\n\n".join(snippets)+"\n", encoding="utf-8")
        if args.registry:
            check_registry(consumer, version, logs)
        for target in ["wasm","wasm-gc","js"] + (["native"] if args.native else []):
            # Always target the generated file inside its own module. Without a
            # moon.work, running in its parent would select the repository tests.
            cmd = ["moon", "test", "guides_test.mbt", "--target", target, "--deny-warn"]
            proc = subprocess.run(cmd,cwd=consumer,text=True,capture_output=True,timeout=180,encoding="utf-8")
            message = proc.stdout + proc.stderr
            (logs / f"{target}.log").write_text(message, encoding="utf-8")
            if proc.returncode:
                raise SystemExit(message[-2000:])
            if "Total tests: 5, passed: 5, failed: 0." not in message:
                raise SystemExit(f"Expected five consumer examples on {target}: {message[-600:]}")
            print("Documentation consumer", target, message.strip())


if __name__ == "__main__":
    main()
