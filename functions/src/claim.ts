import type { Firestore } from 'firebase-admin/firestore';
import { createHash } from 'node:crypto';

import { contentVersion, getLevel } from './content';
import { FIRST_CLEAR, SECOND_CHANCE, THREE_STARS } from './economy';
import { LEVEL_ID, MAX_BYTES, MAX_LEVEL_TICKS, MAX_LOG, takeClaim } from './limits';
import { rulesVersion, verifyLevel } from './verify';
import { apply, getWallet, type Grant } from './wallet';

/** A refusal the callable turns into an HttpsError. `reason` is a short code, never replay text. */
export class ClaimError extends Error {
  constructor(
    readonly code: string,
    readonly reason?: string,
  ) {
    super(reason ?? code);
  }
}

type Claim = { levelId: string; seed: number; endTick: number; log: object[] };
const bad = () => new ClaimError('invalid-argument');
const int = (v: unknown): v is number => Number.isSafeInteger(v);
// Own-prototype check: a body like {"__proto__": {...}} would otherwise hide its fields from the size check.
const plain = (v: unknown): v is Record<string, unknown> =>
  typeof v === 'object' && v !== null && Object.getPrototypeOf(v) === Object.prototype;

/** Shape check only. Anything that passes still has to survive the replay. */
function parse(data: unknown): Claim {
  if (!plain(data)) throw bad();
  if (typeof data.mode !== 'string') throw bad();
  if (data.mode !== 'level') throw new ClaimError('unimplemented');
  const { levelId, seed, endTick, log } = data;
  if (typeof levelId !== 'string' || !LEVEL_ID.test(levelId)) throw bad();
  if (!int(seed) || !int(endTick) || !int(data.rulesVersion) || !int(data.contentVersion)) throw bad();
  if (endTick < 1 || endTick > MAX_LEVEL_TICKS) throw bad();
  if (!Array.isArray(log) || log.length > MAX_LOG || !log.every(plain)) throw bad();
  if (Buffer.byteLength(JSON.stringify(data)) > MAX_BYTES) throw bad();
  if (data.rulesVersion !== rulesVersion() || data.contentVersion !== contentVersion) {
    throw new ClaimError('failed-precondition', 'version');
  }
  return { levelId, seed, endTick, log };
}

export async function claimLevel(db: Firestore, uid: string, data: unknown, now: Date) {
  const { levelId, seed, endTick, log } = parse(data);
  const level = getLevel(levelId) as { seed: number } | undefined;
  if (!level) throw new ClaimError('not-found');
  if (level.seed !== seed) throw bad();
  if (!(await takeClaim(db, uid, now))) throw new ClaimError('resource-exhausted', 'rate');

  const verdict = verifyLevel(level, log, endTick);
  if ('error' in verdict) {
    console.warn(JSON.stringify({ event: 'replay-mismatch', uid, levelId, reason: verdict.error }));
    throw new ClaimError('permission-denied', 'replay');
  }
  if (verdict.status !== 'won') return { paid: 0, balance: (await getWallet(db, uid)).cycles, verdict };

  const g = (key: string, type: string, amount: number): Grant => ({ key, type, amount, sourceId: levelId });
  const grants = [g(`level:${levelId}:1`, 'first-clear', FIRST_CLEAR)];
  if (verdict.stars === 3) grants.push(g(`level:${levelId}:3`, 'three-stars', THREE_STARS));
  // Earns first: apply checks the balance after each grant, so this claim's own pay can fund the spend.
  if (log.some((c) => (c as { type?: unknown }).type === 'second')) {
    const h = createHash('sha256').update(JSON.stringify(log)).digest('hex');
    grants.push(g(`second:${levelId}:${seed}:${endTick}:${h}`, 'second-chance', -SECOND_CHANCE));
  }
  try {
    const { paid, balance } = await apply(db, uid, grants, {
      now,
      cap: { earned: true },
      proofLevel: { id: levelId, stars: verdict.stars },
    });
    return { paid, balance, verdict, stars: verdict.stars };
  } catch (e) {
    const code = (e as { code?: string }).code;
    if (code === 'daily-cap') throw new ClaimError('resource-exhausted', 'daily-cap');
    if (code === 'funds') throw new ClaimError('failed-precondition', 'funds');
    throw e;
  }
}
