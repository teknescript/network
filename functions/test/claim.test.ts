import { initializeApp } from 'firebase-admin/app';
import { getFirestore } from 'firebase-admin/firestore';
import assert from 'node:assert/strict';
import { readdirSync, readFileSync } from 'node:fs';
import { join } from 'node:path';
import test, { beforeEach } from 'node:test';
import { gunzipSync } from 'node:zlib';

import { claimLevel } from '../src/claim';
import { contentVersion, getLevel } from '../src/content';
import { CLAIMS_PER_HOUR, DAILY_EARN_CAP } from '../src/economy';
import { rulesVersion } from '../src/verify';
import { getWallet, utcDay } from '../src/wallet';

const db = (initializeApp({ projectId: 'demo-network' }), getFirestore());
const goldens = join(__dirname, '..', '..', '..', 'packages', 'network_content', 'goldens');
type Run = { levelId: string; seed: number; endTick: number; log: Record<string, unknown>[]; verdict: { stars: number } };
const runs: Run[] = readdirSync(goldens)
  .sort()
  .flatMap((f) => JSON.parse(gunzipSync(readFileSync(join(goldens, f))).toString()).runs);
const three = runs.find((r) => r.verdict.stars === 3)!;
const two = runs.find((r) => r.verdict.stars === 2)!;
const now = new Date('2026-03-01T12:00:00Z');
const U = 'u1';

const data = (r: Run, over: object = {}) => ({
  mode: 'level',
  levelId: r.levelId,
  seed: r.seed,
  endTick: r.endTick,
  rulesVersion: rulesVersion(),
  contentVersion,
  log: r.log,
  ...over,
});
const claim = (d: unknown, uid = U, at = now) => claimLevel(db, uid, d, at);
const refused = (code: string, reason?: string) => (e: unknown) => {
  const x = e as { code?: string; reason?: string };
  return x.code === code && x.reason === reason;
};
const cycles = async () => (await getWallet(db, U)).cycles;
const ledger = async () => (await db.collection(`users/${U}/ledger`).get()).size;

const warn = console.warn;
beforeEach(async () => {
  console.warn = warn;
  await fetch(
    `http://${process.env.FIRESTORE_EMULATOR_HOST}/emulator/v1/projects/demo-network/databases/(default)/documents`,
    { method: 'DELETE' },
  );
});

test('a won run pays 3 + 3 for three stars, once', async () => {
  assert.ok(three && two);
  const a = await claim(data(three));
  assert.deepEqual([a.paid, a.balance, 'stars' in a && a.stars], [6, 6, 3]);
  const b = await claim(data(three));
  assert.deepEqual([b.paid, b.balance], [0, 6]);
  assert.equal((await db.doc(`users/${U}`).get()).get(`proof.levels.${three.levelId}`), 3);
  assert.equal((await claim(data(two), 'u2')).paid, 3);
});

test('the slowest golden, timed end to end', async () => {
  const r = runs.reduce((a, b) => (b.endTick > a.endTick ? b : a));
  const t = Date.now();
  const v = await claim(data(r));
  console.log(`claim ${r.levelId} endTick ${r.endTick}: ${Date.now() - t} ms`);
  assert.ok(v.paid >= 3);
});

test('two concurrent identical claims pay once', async () => {
  const rs = await Promise.all([claim(data(three)), claim(data(three))]);
  assert.equal(rs[0].paid + rs[1].paid, 6);
  assert.equal(await cycles(), 6);
  assert.equal(await ledger(), 2);
});

test('a tampered log pays 0, and the warning has no log contents', async () => {
  const lines: string[] = [];
  console.warn = (s: string) => lines.push(s);
  const extra = { type: 'place', tick: 99, id: 'x-1', nodeType: 'service', at: [10, 10], free: true };
  await assert.rejects(claim(data(three, { log: [...three.log, extra] })), refused('permission-denied', 'replay'));
  assert.deepEqual(JSON.parse(lines[0]), { event: 'replay-mismatch', uid: U, levelId: three.levelId, reason: 'free-box' });
  assert.equal(await cycles(), 0);
  assert.equal(await ledger(), 0);
});

test('a truncated run is still running and pays 0', async () => {
  const r = await claim(data(three, { endTick: 100 }));
  assert.deepEqual([r.paid, r.verdict.status], [0, 'running']);
  assert.equal(await ledger(), 0);
});

test('a board-only losing run: server fail tick matches Dart and holds as endTick grows', async () => {
  // r1-03 on its bare board plus "run" at tick 1200 ends gameOver at tick 1834 (computed by the Dart sim).
  const g = runs.find((r) => r.levelId === 'r1-03')!;
  const log = [...g.log.slice(0, (getLevel('r1-03') as { board: unknown[] }).board.length), { type: 'run', tick: 1200 }];
  for (const endTick of [1834, 6000]) {
    const r = await claim(data(g, { log, endTick }), 'u' + endTick);
    assert.deepEqual([r.paid, r.verdict.status, r.verdict.tick], [0, 'gameOver', 1834]);
  }
});

test('version, level, seed and shape refusals', async () => {
  const bad = refused('invalid-argument');
  await assert.rejects(claim(data(three, { rulesVersion: rulesVersion() + 1 })), refused('failed-precondition', 'version'));
  await assert.rejects(claim(data(three, { contentVersion: contentVersion + 1 })), refused('failed-precondition', 'version'));
  await assert.rejects(claim(data(three, { levelId: 'zz-99' })), refused('not-found'));
  await assert.rejects(claim(data(three, { seed: three.seed + 1 })), bad);
  for (const levelId of ['../x', 'a/b', 'A', '', 'a'.repeat(17), 7]) await assert.rejects(claim(data(three, { levelId })), bad);
  await assert.rejects(claim(data(three, { log: Array(4001).fill({ type: 'run', tick: 0 }) })), bad);
  await assert.rejects(claim(data(three, { log: [{ type: 'run', tick: 0, pad: 'x'.repeat(256 * 1024) }] })), bad);
  for (const over of [{ log: [1] }, { log: {} }, { endTick: 0 }, { endTick: 30001 }, { endTick: 1.5 }, { seed: '1' }])
    await assert.rejects(claim(data(three, over)), bad);
  await assert.rejects(claim(null), bad);
  // A body hidden behind __proto__ must not dodge the size check.
  await assert.rejects(claim(Object.setPrototypeOf({}, data(three))), bad);
  await assert.rejects(claim(data(three, { log: [Object.create({ type: 'run', tick: 0 })] })), bad);
  await assert.rejects(claim(data(three, { mode: 'endless' })), refused('unimplemented'));
  assert.equal(await ledger(), 0);
});

test('31st claim in an hour is refused, fakes count, next hour resets', async () => {
  const fake = data(three, { endTick: 1 });
  for (let i = 0; i < CLAIMS_PER_HOUR; i++) await claim(fake);
  await assert.rejects(claim(data(three)), refused('resource-exhausted', 'rate'));
  assert.equal((await claim(data(three), U, new Date(now.getTime() + 3600000))).paid, 6);
});

test('daily cap refuses the whole claim and writes nothing', async () => {
  await db.doc(`users/${U}`).set({ wallet: { cycles: 10, earnedToday: DAILY_EARN_CAP - 2, earnedDay: utcDay(now) } });
  await assert.rejects(claim(data(three)), refused('resource-exhausted', 'daily-cap'));
  assert.equal(await cycles(), 10);
  assert.equal(await ledger(), 0);
  assert.equal((await db.doc(`users/${U}`).get()).get('proof'), undefined);
});

test('three stars after an earlier clear pays only the +3', async () => {
  await db.doc(`users/${U}/ledger/level:${three.levelId}:1`).set({ type: 'first-clear', amount: 3 });
  await db.doc(`users/${U}`).set({ wallet: { cycles: 3 } });
  const r = await claim(data(three));
  assert.deepEqual([r.paid, r.balance], [3, 6]);
});

test('Second Chance in the log costs 40, once; short funds refuse and write nothing', async () => {
  const log = [...three.log, { type: 'second', tick: three.endTick }];
  const d = data(three, { log });
  await assert.rejects(claim(d), refused('failed-precondition', 'funds'));
  assert.deepEqual([await cycles(), await ledger()], [0, 0]);
  await db.doc(`users/${U}`).set({ wallet: { cycles: 100 } });
  assert.deepEqual([(await claim(d)).paid, await cycles()], [6, 66]);
  assert.deepEqual([(await claim(d)).paid, await cycles()], [0, 66]);
});
