// Node owns the files. The MoonBit request package owns decoding and evaluation.
import { openSync, closeSync, fstatSync, readFileSync, statSync, renameSync, unlinkSync, writeFileSync } from 'node:fs';
import {randomUUID} from 'node:crypto';
import {spawnSync} from 'node:child_process';
import {createRequire} from 'node:module';
import {fileURLToPath} from 'node:url';
import {dirname, resolve} from 'node:path';

const root = resolve(dirname(fileURLToPath(import.meta.url)), '..');
const [kernel, request, output] = process.argv.slice(2);
if (!kernel || !request || output === '' || process.argv.length > 5) {
  console.error('Usage: node scripts/query.mjs kernel.bsp request.json [result.json]');
  process.exit(2);
}

function readInput(path, limit, destination) {
  if (!statSync(path).isFile()) throw new Error('Expected a regular input file');
  const fd = openSync(path, 'r');
  try {
    const info = fstatSync(fd, {bigint:true});
    if (!info.isFile() || info.size > BigInt(limit)) throw new Error('Expected a regular file within the input limit');
    if (destination && destination.dev === info.dev && destination.ino === info.ino) {
      throw new Error('Output refers to an input file');
    }
    const data = readFileSync(fd);
    const after = fstatSync(fd, {bigint:true});
    if (BigInt(data.length) !== info.size || info.size !== after.size || info.mtimeNs !== after.mtimeNs) {
      throw new Error('Input changed while reading');
    }
    return data;
  } finally {
    closeSync(fd);
  }
}

function saveReport(path, text) {
  const temporary = resolve(dirname(path), '.ephem-' + randomUUID() + '.tmp');
  const fd = openSync(temporary, 'wx', 0o600);
  let committed = false;
  try {
    try { writeFileSync(fd, text); } finally { closeSync(fd); }
    renameSync(temporary, path);
    committed = true;
  } finally {
    if (!committed) unlinkSync(temporary);
  }
}

try {
  const dest = output && statSync(output, {bigint:true, throwIfNoEntry:false});
  if (dest && !dest.isFile()) throw new Error('Expected regular output file');
  const body = new TextDecoder('utf-8', {fatal:true}).decode(readInput(request, 4 * 1024 ** 2, dest));
  const bytes = readInput(kernel, 256 * 1024 ** 2, dest);
  const build = spawnSync('moon', ['build', 'app', '--target', 'js', '--release', '--deny-warn',
    '--target-dir', 'work/cli-build'], {cwd:root, encoding:'utf8'});
  if (build.error) throw build.error;
  if (build.status !== 0) throw new Error(build.stderr || build.stdout || 'build failed');
  const {run} = createRequire(import.meta.url)(resolve(root, 'work/cli-build/js/release/build/app/app.js'));
  const text = run(bytes, body) + '\n';
  const report = JSON.parse(text);
  if (output) saveReport(output, text);
  else process.stdout.write(text);
  if (!report.ok || report.results.some(r => !r.ok)) process.exitCode = 1;
} catch (e) {
  console.error(e.message || String(e));
  process.exitCode = 1;
}
