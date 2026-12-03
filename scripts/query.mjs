// Files and process setup only; the parser and evaluator are compiled MoonBit.
import {readFileSync, writeFileSync, statSync} from 'node:fs';
import {spawnSync} from 'node:child_process';
import {createRequire} from 'node:module';
import {fileURLToPath} from 'node:url';
import {dirname, resolve} from 'node:path';
const root = resolve(dirname(fileURLToPath(import.meta.url)), '..');
const [kernel, request, output] = process.argv.slice(2);
if (!kernel || !request || process.argv.length > 5) {
  console.error('Usage: node scripts/query.mjs kernel.bsp request.json [result.json]');
  process.exit(2);
}
try {
  if (statSync(kernel).size > 268435456) throw new Error('kernel exceeds default 256 MiB limit');
  const build = spawnSync('moon', ['build', 'app', '--target', 'js', '--release', '--deny-warn', '--target-dir', 'work/cli-build'], {cwd:root, encoding:'utf8'});
  if (build.error) throw build.error;
  if (build.status !== 0) throw new Error(build.stderr || build.stdout || 'build failed');
  const {run} = createRequire(import.meta.url)(resolve(root, 'work/cli-build/js/release/build/app/app.js'));
  const report = JSON.parse(run(readFileSync(kernel), readFileSync(request, 'utf8')));
  const text = JSON.stringify(report, null, 2) + '\n';
  if (output) writeFileSync(output, text); else process.stdout.write(text);
  if (!report.ok || report.results.some(r => !r.ok)) process.exitCode = 1;
} catch (e) {
  console.error(e.message || String(e)); process.exitCode = 1;
}
