# MoonEphem

MoonBit-native reading and evaluation of modern NASA SPICE DAF/SPK **type 2 and
type 3** kernels. A scoped port of the mature `jplephem` DAF reader and Clenshaw
polynomial evaluator, with explicit input limits and geometric center chaining.

The library takes immutable bytes and TDB seconds past J2000. It returns position
in kilometres and velocity in kilometres/second. Its production dependency is
only `moonbitlang/core`: no Python, NumPy, CSPICE, native FFI, filesystem or network
is needed by the parser or evaluator. File I/O in the optional CLI uses Node.js.

## Run the library

CI uses MoonBit `1.0.0-rc3+59b6157b9`. In the repository:

```sh
moon check --target all --deny-warn
moon test --target wasm --deny-warn
moon test --target wasm-gc --deny-warn
moon test --target js --deny-warn
moon run cmd/demo --target wasm
```

The demo uses explicitly synthetic CSPICE-produced data and prints 39 segments
and a composed state. Its data is a software fixture, not a planetary prediction.
The root package also targets Native. Use MSVC for Native builds on Windows.

```mbt nocheck
///|
fn geometric_state_from_spk(
  data : Bytes,
) -> @ephem.State raise @ephem.EphemError {
  let kernel = @ephem.Kernel::parse(data)
  // Earth (399) relative to solar-system barycentre (0), at J2000 TDB.
  // The file must actually cover that instant and contain the required segments.
  kernel.state(399, 0, 0.0)
}
```

In a consumer project run `moon add ZYK-ai-nb/moon-ephem@0.2.3` and put
`import { "ZYK-ai-nb/moon-ephem" @ephem }` in the package's `moon.pkg`.
For an offline workspace, place the source in `library` next to `consumer`.
Put `members = ["library","consumer"]` in their parent's `moon.work` and
`import { "ZYK-ai-nb/moon-ephem@0.2.3" }` in the application's `moon.mod`.

To verify the published package without a local workspace override, run
`python scripts/check_readme.py --registry` in the checkout. Add `--native`
when a C toolchain is available. Version 0.2.3 runs the five examples in the consumer module, separately from the 91 library tests. It retains the 0.2.1 evaluator.

Since 0.2.1 the parser accepts exact zero times and residuals even when their decimal
spelling exceeds the 4,096-character integer limit. It still rejects nonzero
values that round to zero. Send JSON as raw text to preserve this distinction.

## A real kernel and a real independent oracle

Use Node.js 22 or later and Python 3.12 or later for the checks below.
CI uses Python 3.13. The first run downloads the pinned test data.

```sh
python -m pip install -r scripts/dev-requirements.txt
python scripts/generate_fixtures.py --check
python scripts/check_real_kernel.py
```

These are development checks. The first corpus has 204 CSPICE-derived states for
each of two byte orders, plus jplephem comparisons where applicable. The second
downloads a pinned **real JPL DE430 excerpt** from Skyfield's test corpus, checks
its SHA-256 and compares 994 geometric states with CSPICE. It exercises both the
actual file CLI and isolated Wasm, Wasm-GC and JS consumers using the original
kernel bytes. `--native` adds a Native consumer where a compiler is installed.

The excerpt omits unused final padding. CSPICE's fixed-record file I/O needs zeros
appended for this check; no header, descriptor or used data word is changed. The
MoonBit reader and the portable consumers read the original unpadded file.
The checks fail if the external data cannot be fetched; no synthetic fallback is
substituted for real-data validation.

## Run a standalone WebAssembly module on DE421

```sh
python scripts/fetch_de421.py
moon build bridge --target wasm --release --deny-warn
node scripts/wasm-demo.mjs work/kernels/de421.bsp
```

The host receives byte offsets from the module. On this 16,788,480-byte file,
opening the directory and computing the Moon relative to Earth at 478612800 TDB
seconds requests a total of 3,784 bytes. This counts callback payloads, excluding
the separate kernel download. See the [host protocol](docs/wasm.md) and
[MoonBit range API](docs/range-reader.md). Use `python scripts/check_observations.py`
with the development dependencies to compare 1,275 states to CSPICE via both
this WebAssembly module and the complete-file CLI.

## File interface

With Node.js installed:

```sh
python scripts/fetch_kernel.py
node scripts/query.mjs work/kernels/de430-2015-03-02.bsp testdata/real-example-request.json work/real-state.json
```

The fetcher needs only Python's standard library, verifies the pinned hash and
does not evaluate the orbit. The real example requests Earth, Moon relative to
Earth and Mars barycentre states at a covered TDB epoch; CSPICE/NumPy are not
needed to run it. For the explicit synthetic fixture instead:

```sh
node scripts/query.mjs testdata/synthetic-le.bsp testdata/example-request.json work/result.json
```

For the default state operation each query supplies `target`, `observer`, `tdb` and optional numeric `frame`
(default 1, J2000). Alternatively `segment` chooses a raw segment by zero-based
index. The result includes metadata and ordered per-query results. A matching
frame is required along the used path; the library never performs frame rotation.

Exit 0 means every query succeeded; exit 1 means a query, input, file or build
failed; exit 2 means incorrect command usage. Errors do not silently select an
older, supported segment when the highest-priority covering segment is unsupported.
The portable `request` package accepts the same JSON on all library targets.
See [request fields](docs/requests.md), [coverage](docs/coverage.md),
[split times and integration](docs/precision.md) and [radial events](docs/observations.md).

## Supported contract

- Modern `DAF/SPK` headers, `LTL-IEEE` and `BIG-IEEE`, `ND=2`, `NI=6`.
- Linked summary/name records, word-address bounds, free pointers, FTP corruption
  marker and resource limits. Unused physical tail padding is optional; required
  words and referenced metadata must be present.
- Type 2: position polynomials and analytic Chebyshev derivatives. Type 3:
  separate position and encoded velocity polynomials. Constant polynomials work.
- Inclusive descriptor coverage, including the final record endpoint. No extrapolation.
- Last covering segment wins within one kernel. Target/observer paths are joined
  at their first shared center. Distinct entrances into the same cycle return
  `CenterCycle` in either direction. Edges above a unique join are unnecessary.
  Unavailable paths and chain limits are explicit errors.
- Immutable `Bytes` input; returned segment metadata arrays are independent.
  Record midpoint/radius and coefficients are checked when evaluated; parsing is
  not a promise that every unused coefficient has already been validated.

This is **not the whole SPICE toolkit or a complete Skyfield port**. It does not
implement other SPK types (including jplephem's type 9 support), legacy `NAIF/DAF`
formats, UTC-to-TDB conversion, leap-second tables, aberration/light-time, frame
transformations, CK/PCK, SPK writing, kernel-set priority across multiple files,
memory mapping, or mission navigation. Input time must already be in TDB seconds;
Unix timestamps and UTC strings cannot be used as interchangeable inputs.

Default limits are 256 MiB input, 4096 segments, 1,000,000 records per segment,
degree 256 and 128 center edges. Callers can pass validated `Limits`.
`Kernel::parse` retains all bytes. `RangeKernel` requests selected ranges of
an immutable, seekable source. Its cache limits apply to record payloads.
Numerical comparisons cover finite stated samples and do not certify every kernel
or physical model's scientific accuracy.

## Sources and licence

MIT; original jplephem attribution is retained in [LICENSE-jplephem](LICENSE-jplephem).
Port scope, numerical choices and validation adapters are detailed in
[provenance](docs/provenance.md). Existing MoonBit astronomy libraries and the
limited duplicate search are disclosed in [related work](docs/related-work.md).
The [December proposal](docs/申报书.md) distinguishes completed work from future work.
