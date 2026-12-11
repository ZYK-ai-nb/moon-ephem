// Read one file by requested ranges only. The exported adapter is browser-safe.
import {open, readFile, stat} from 'node:fs/promises';
import {openEphemeris} from './wasm-kernel.mjs';

// Accept only integer spellings here. JavaScript would otherwise convert a
// non-integer ID such as 399.0000000000000001 into an existing target.
function id(token) {
  if (!/^-?(0|[1-9][0-9]*)$/.test(token)) throw new Error('Expected decimal integer ID');
  const n = Number(token);
  if (n < -2147483648 || n > 2147483647) throw new Error('Expected Int32 ID');
  return n;
}

function epoch(token) {
  const n = Number(token);
  if (!/^-?(0|[1-9][0-9]*)(\.[0-9]+)?([eE][+-]?[0-9]+)?$/.test(token)
      || !Number.isFinite(n) || (n === 0 && /[1-9]/.test(token.split(/[eE]/,1)[0]))) {
    throw new Error('Expected representable TDB seconds');
  }
  return n;
}

const [path = 'work/kernels/de421.bsp', ...args] = process.argv.slice(2);
if (![0,3,4].includes(args.length)) {
  console.error('Usage: node scripts/wasm-demo.mjs [kernel.bsp [target observer tdb [frame]]]');
  process.exit(2);
}
try {
  const query = args.length ? {
    target:id(args[0]), observer:id(args[1]), tdb:epoch(args[2]), frame:id(args[3] ?? '1')
  } : null;
  console.log(JSON.stringify(await execute(path, query), null, 2));
} catch (error) {
  console.error(error.message);
  process.exitCode = 1;
}

async function execute(path, query) {
  if (!(await stat(path)).isFile()) throw new Error('Expected a regular kernel file');
  const wasm = await readFile(new URL('../_build/wasm/release/build/bridge/bridge.wasm', import.meta.url));
  const file = await open(path, 'r');
  try {
    const before = await file.stat({bigint:true});
    if (!before.isFile()) throw new Error('Expected a regular kernel file');
    const size = Number(before.size);
    const spk = await openEphemeris(wasm, size, async (offset, length) => {
      const block = new Uint8Array(length);
      let used = 0;
      while (used < length) {
        const {bytesRead} = await file.read(block, used, length - used, offset + used);
        if (bytesRead === 0) throw new Error('Truncated kernel');
        used += bytesRead;
      }
      return block;
    });
    const directory = spk.stats();
    let result;
    if (query) {
      const {target,observer,tdb,frame} = query;
      const state = await spk.state(target,observer,tdb,frame);
      result = {size, query, directory, state, total:spk.stats()};
    } else {
      const tdb = 478612800;
      const moonFromEarth = await spk.state(301, 399, tdb);
      const first = spk.stats();
      const sunFromEarth = await spk.state(10, 399, tdb);
      result = {size, tdb, directory, moonFromEarth, first, sunFromEarth, total:spk.stats()};
    }
    const after = await file.stat({bigint:true});
    if (before.size !== after.size || before.mtimeNs !== after.mtimeNs) {
      throw new Error('Kernel changed while reading');
    }
    return result;
  } finally {
    await file.close();
  }
}
