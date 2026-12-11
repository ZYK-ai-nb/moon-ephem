"""Extract only the hash-pinned JPL DE421 from a data wheel. No wheel code runs."""
from hashlib import sha256
from io import BytesIO
from pathlib import Path
import urllib.request
import zipfile

ROOT = Path(__file__).resolve().parents[1]
NAME = "skyfield_data-7.0.0-py2.py3-none-any.whl"
WHEEL = "4279f999f7f8c5ef5d8bf1b714f301a0844ae5df3a3f0d23610b20d8789073f5"
KERNEL = "a20a7139da04cbc462454634918e9a9ca69127044e2cc9d4f9c16e238d2deedc"
SIZE = 16788480
LOCATION = "packages/bb/46/e815e37cfb1f1108d80e45ee100c8a6d9f1d5999ccf1cf14dab7be6858dc/" + NAME
MEMBER = "skyfield_data/data/de421.bsp"


def wheel(path: Path) -> bytes:
    if path.is_file() and path.stat().st_size < 20_000_000:
        data = path.read_bytes()
        if sha256(data).hexdigest() == WHEEL:
            return data
    errors = []
    for host in ("https://files.pythonhosted.org/", "https://pypi.tuna.tsinghua.edu.cn/"):
        try:
            with urllib.request.urlopen(host + LOCATION, timeout=45) as response:
                data = response.read(20_000_000)
            if sha256(data).hexdigest() != WHEEL:
                raise ValueError("wheel SHA-256 mismatch")
            path.write_bytes(data)
            return data
        except (OSError, ValueError) as error:
            errors.append(f"{host} {error}")
    raise RuntimeError("DE421 unavailable. " + " / ".join(errors))


def fetch() -> Path:
    folder = ROOT / "work/kernels"
    folder.mkdir(exist_ok=True, parents=True)
    path = folder / "de421.bsp"
    if path.is_file() and path.stat().st_size == SIZE and sha256(path.read_bytes()).hexdigest() == KERNEL:
        return path
    with zipfile.ZipFile(BytesIO(wheel(folder / NAME))) as archive:
        data = archive.read(MEMBER)
    if len(data) != SIZE or sha256(data).hexdigest() != KERNEL:
        raise ValueError("DE421 length or SHA-256 mismatch")
    path.write_bytes(data)
    return path


if __name__ == "__main__":
    print(fetch(), SIZE, KERNEL)
