import type { Firestore } from 'firebase-admin/firestore';

import { CLAIMS_PER_HOUR } from './economy';

// Request shape caps, checked before any replay.
export const MAX_LOG = 4000;
export const MAX_BYTES = 256 * 1024;
export const MAX_LEVEL_TICKS = 30000;
export const LEVEL_ID = /^[a-z0-9-]{1,16}$/;

/**
 * Counts one claim attempt in its own small transaction (users/{uid}.limits.claims {hour, n}).
 * Returns false once the hour's attempts are used up. Runs before replay, so fakes use attempts too.
 */
export async function takeClaim(db: Firestore, uid: string, now: Date): Promise<boolean> {
  const ref = db.doc(`users/${uid}`);
  const hour = Math.floor(now.getTime() / 3600000);
  return db.runTransaction(async (tx) => {
    const c = (await tx.get(ref)).get('limits.claims');
    const n: number = c?.hour === hour ? c.n : 0;
    if (n >= CLAIMS_PER_HOUR) return false;
    tx.set(ref, { limits: { claims: { hour, n: n + 1 } } }, { merge: true });
    return true;
  });
}
