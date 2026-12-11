// Read one file by requested ranges only. The exported adapter is browser-safe.
import {open, readFile} from 'node:fs/promises';
import {openEphemeris} from './wasm-kernel.mjs';

const path = process.argv[2] ?? 'work/kernels/de421.bsp';
const wasm = await readFile(new URL('../_build/wasm/release/build/bridge/bridge.wasm', import.meta.url));
const file = await open(path, 'r');
try {
  const {size} = await file.stat();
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
  const tdb = 478612800;
  const moonFromEarth = await spk.state(301, 399, tdb);
  const first = spk.stats();
  const sunFromEarth = await spk.state(10, 399, tdb);
  console.log(JSON.stringify({size, tdb, directory, moonFromEarth, first, sunFromEarth, total:spk.stats()}, null, 2));
} finally {
  await file.close();
}
