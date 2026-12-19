import { initializeApp } from 'firebase-admin/app';
import { getFirestore } from 'firebase-admin/firestore';
import assert from 'node:assert/strict';
import test, { beforeEach } from 'node:test';

import { DAILY_EARN_CAP } from '../src/economy';
import { apply, getWallet, spend, utcDay } from '../src/wallet';

const db = (initializeApp({ projectId: 'demo-network' }), getFirestore());
const now = new Date('2026-03-01T12:00:00Z');
const earn = (key: string, amount: number) => ({ key, type: 'earn', amount, sourceId: key });
const code = (c: string) => (e: unknown) => (e as { code?: string }).code === c;
const ledgerSize = async () => (await db.collection('users/u1/ledger').get()).size;

beforeEach(async () => {
  const url = `http://${process.env.FIRESTORE_EMULATOR_HOST}/emulator/v1/projects/demo-network/databases/(default)/documents`;
  await fetch(url, { method: 'DELETE' });
});

test('utcDay is YYYY-MM-DD in UTC', () => {
  assert.equal(utcDay(new Date('2026-03-01T23:59:59Z')), '2026-03-01');
});

test('new user has 0 cycles', async () => {
  assert.deepEqual(await getWallet(db, 'u1'), { cycles: 0 });
});

test('same key twice pays once', async () => {
  assert.deepEqual(await apply(db, 'u1', [earn('k', 3)], { now }), { paid: 3, balance: 3 });
  assert.deepEqual(await apply(db, 'u1', [earn('k', 3)], { now }), { paid: 0, balance: 3 });
  assert.equal(await ledgerSize(), 1);
});

test('two concurrent applies with the same key pay once', async () => {
  const rs = await Promise.all([apply(db, 'u1', [earn('k', 3)], { now }), apply(db, 'u1', [earn('k', 3)], { now })]);
  assert.equal(rs.reduce((n, r) => n + r.paid, 0), 3);
  assert.deepEqual(await getWallet(db, 'u1'), { cycles: 3 });
});

test('balance never goes below 0', async () => {
  await apply(db, 'u1', [earn('a', 5)], { now });
  await assert.rejects(spend(db, 'u1', { id: 's1', amount: 6, type: 'spend' }, now), code('funds'));
  assert.deepEqual(await getWallet(db, 'u1'), { cycles: 5 });
  assert.equal(await ledgerSize(), 1);
});

test('daily cap refuses the whole apply and writes nothing', async () => {
  const cap = { earned: true } as const;
  await apply(db, 'u1', [earn('a', DAILY_EARN_CAP - 2)], { now, cap });
  await assert.rejects(apply(db, 'u1', [earn('b', 1), earn('c', 3)], { now, cap }), code('daily-cap'));
  assert.deepEqual(await getWallet(db, 'u1'), { cycles: DAILY_EARN_CAP - 2 });
  assert.equal(await ledgerSize(), 1);
  assert.deepEqual(await apply(db, 'u1', [earn('b', 1), earn('c', 1)], { now, cap }), { paid: 2, balance: DAILY_EARN_CAP });
});

test('next UTC day resets earnedToday', async () => {
  const cap = { earned: true } as const;
  await apply(db, 'u1', [earn('a', DAILY_EARN_CAP)], { now, cap });
  const next = new Date('2026-03-02T00:00:01Z');
  await apply(db, 'u1', [earn('b', 3)], { now: next, cap });
  const w = (await db.doc('users/u1').get()).get('wallet');
  assert.equal(w.earnedToday, 3);
  assert.equal(w.earnedDay, '2026-03-02');
});

test('spend is idempotent by id', async () => {
  await apply(db, 'u1', [earn('a', 50)], { now });
  const s = { id: 'x', amount: 40, type: 'secondChance' };
  assert.equal((await spend(db, 'u1', s, now)).balance, 10);
  assert.equal((await spend(db, 'u1', s, now)).balance, 10);
});

test('proof level keeps max(old, stars)', async () => {
  const stars = async (n: number) =>
    apply(db, 'u1', [earn(`l${n}`, 1)], { now, proofLevel: { id: 'r1-01', stars: n } });
  const read = async () => (await db.doc('users/u1').get()).get('proof.levels');
  await stars(3);
  await stars(1);
  assert.deepEqual(await read(), { 'r1-01': 3 });
});
