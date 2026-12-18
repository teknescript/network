// Replays every golden in JS and compares to the Dart-made verdicts.
// Run: tool/build_parity_js.sh && node tool/parity.mjs
import { readFileSync, readdirSync } from 'node:fs';
import { gunzipSync } from 'node:zlib';
import vm from 'node:vm';

const root = new URL('../packages/network_content/', import.meta.url).pathname;
vm.runInThisContext(readFileSync(new URL('../build/parity.js', import.meta.url), 'utf8'));
const levels = {};
for (const f of readdirSync(root + 'levels').filter((f) => /^region_\d+\.json$/.test(f)))
  for (const l of JSON.parse(readFileSync(root + 'levels/' + f)).levels) levels[l.id] = l;
let n = 0, bad = 0;
const t0 = Date.now();
for (const f of readdirSync(root + 'goldens').sort()) {
  for (const r of JSON.parse(gunzipSync(readFileSync(root + 'goldens/' + f))).runs) {
    n++;
    let got;
    try {
      got = globalThis.replayGolden(JSON.stringify(levels[r.levelId]), JSON.stringify(r.log), r.endTick);
    } catch (e) {
      got = 'threw ' + e;
    }
    const want = JSON.stringify(r.verdict);
    if (got !== want) {
      bad++;
      console.error(`${r.levelId}: seed ${r.seed}\n  dart ${want}\n  js   ${got}`);
    }
  }
}
console.log(`parity ${n - bad}/${n} in ${((Date.now() - t0) / 1000).toFixed(1)}s`);
process.exit(bad ? 1 : 0);
