// Copies the dart2js verifier and the bundled levels next to the compiled TS.
import { cpSync, existsSync, mkdirSync, readdirSync } from 'node:fs';

const sim = new URL('../../build/sim.js', import.meta.url);
const levels = new URL('../../packages/network_content/levels/', import.meta.url);
const lib = new URL('../lib/', import.meta.url);

if (!existsSync(sim)) {
  console.error('build/sim.js is missing: run tool/build_sim_js.sh first');
  process.exit(1);
}
mkdirSync(new URL('levels/', lib), { recursive: true });
cpSync(sim, new URL('sim.js', lib));
for (const f of readdirSync(levels).filter((f) => /^(region_\d+|manifest)\.json$/.test(f)))
  cpSync(new URL(f, levels), new URL('levels/' + f, lib));
