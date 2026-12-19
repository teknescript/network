import assert from 'node:assert/strict';
import { readdirSync, readFileSync } from 'node:fs';
import { join } from 'node:path';
import test from 'node:test';
import { gunzipSync } from 'node:zlib';
import { contentVersion, getLevel } from '../src/content';
import { rulesVersion, verifyLevel } from '../src/verify';

const goldens = join(__dirname, '..', '..', '..', 'packages', 'network_content', 'goldens');
type Run = { levelId: string; seed: number; endTick: number; log: object[]; verdict: unknown };
const runs: Run[] = readdirSync(goldens)
  .sort()
  .flatMap((f) => JSON.parse(gunzipSync(readFileSync(join(goldens, f))).toString()).runs);

test('goldens match the stored verdicts', () => {
  assert.ok(runs.length >= 5);
  for (const r of runs) assert.deepEqual(verifyLevel(getLevel(r.levelId), r.log, r.endTick), r.verdict, r.levelId);
});

test('versions and content', () => {
  assert.equal(typeof rulesVersion(), 'number');
  assert.equal(contentVersion, 1);
  assert.equal(getLevel('nope'), undefined);
});

test('an extra free PlaceNode is refused', () => {
  const r = runs[0];
  const extra = { type: 'place', tick: 99, id: 'x-1', nodeType: 'service', at: [10, 10], free: true };
  const log = [...r.log, extra];
  assert.deepEqual(verifyLevel(getLevel(r.levelId), log, r.endTick), { error: 'free-box' });
});

test('garbage gets a mapped code and never throws', () => {
  const l = getLevel(runs[0].levelId);
  const codes = ['bad-json', 'bad-log', 'board', 'free-box', 'order', 'end-tick', 'replay'];
  for (const [log, end] of [['{', 5], [{}, 5], [[{ x: 1 }], 5], [[], 5], [runs[0].log, -1], [null, 0]] as [unknown, number][]) {
    const v = verifyLevel(l, log, end);
    assert.ok('error' in v && codes.includes(v.error), JSON.stringify(v));
  }
  assert.ok('error' in verifyLevel(undefined, [], 1));
});
