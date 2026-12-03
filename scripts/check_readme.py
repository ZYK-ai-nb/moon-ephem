"""Compile the unchanged README API example in an isolated consumer."""
from pathlib import Path
import re,shutil,subprocess,tempfile
ROOT=Path(__file__).resolve().parents[1]


def main():
    workspace=Path(tempfile.mkdtemp(prefix='readme-consumer-',dir=ROOT/'work'))
    shutil.copytree(ROOT,workspace/'library',ignore=shutil.ignore_patterns('work','deliverables','.git','_build','.mooncakes','__pycache__'))
    consumer=workspace/'consumer';consumer.mkdir()
    (workspace/'moon.work').write_text('members = ["library", "consumer"]\n')
    version=re.search(r'^version\s*=\s*"([^"]+)"',(ROOT/'moon.mod').read_text(),re.M).group(1)
    (consumer/'moon.mod').write_text(f'name = "test/moonephem-readme"\nimport {{ "ZYK-ai-nb/moon-ephem@{version}" }}\n')
    (consumer/'moon.pkg').write_text('import { "ZYK-ai-nb/moon-ephem" @ephem } for "test"\n')
    blocks=re.findall(r'```mbt nocheck\s*(.*?)```',(ROOT/'README.mbt.md').read_text(encoding='utf-8'),re.S)
    assert len(blocks)==1
    blob=''.join('\\x%02x'%b for b in (ROOT/'testdata/synthetic-le.bsp').read_bytes())
    code=blocks[0]+'\n///|\ntest "README function is callable" {\n  let state = geometric_state_from_spk(b"'+blob+'")\n  assert_true((state.position.x - 122.32).abs() < 1.0e-10)\n}\n'
    (consumer/'readme_test.mbt').write_text(code,encoding='utf-8',newline='\n')
    logs=ROOT/'work/validation/readme';logs.mkdir(parents=True,exist_ok=True)
    for backend in ['wasm','wasm-gc','js']:
        p=subprocess.run(['moon','test','consumer','--target',backend,'--deny-warn'],cwd=workspace,capture_output=True,text=True,encoding='utf-8',timeout=120)
        (logs/f'{backend}.log').write_text(p.stdout+p.stderr,encoding='utf-8')
        assert p.returncode==0,(backend,p.stdout[-1000:],p.stderr[-1000:])
        print('README consumer',backend,p.stdout.strip())


if __name__=='__main__':main()
