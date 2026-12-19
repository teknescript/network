import { FieldValue, type Firestore } from 'firebase-admin/firestore';

import { DAILY_EARN_CAP } from './economy';

export type Grant = { key: string; type: string; amount: number; sourceId: string };
export type WalletCode = 'daily-cap' | 'funds';

const fail = (code: WalletCode) => Object.assign(new Error(code), { code });

/** UTC calendar day, YYYY-MM-DD. Server time only; the phone clock never counts. */
export const utcDay = (now: Date): string => now.toISOString().slice(0, 10);

/**
 * Applies grants in ONE transaction. A grant whose ledger doc `users/{uid}/ledger/{key}`
 * exists is skipped, so a retry or a second concurrent call pays once.
 * Refuses the whole call (throws, writes nothing) with code 'daily-cap' when the
 * earned total for the UTC day would pass DAILY_EARN_CAP (only with cap.earned),
 * or 'funds' when the balance would go below 0.
 * `proofLevel` sets proof.levels[id] = max(old, stars) in the same transaction.
 */
export async function apply(
  db: Firestore,
  uid: string,
  grants: Grant[],
  opts: { now: Date; cap?: { earned: true }; proofLevel?: { id: string; stars: number } },
): Promise<{ paid: number; balance: number }> {
  const userRef = db.doc(`users/${uid}`);
  const day = utcDay(opts.now);
  return db.runTransaction(async (tx) => {
    const keys = [...new Set(grants.map((g) => g.key))];
    const [user, ...done] = await Promise.all([
      tx.get(userRef),
      ...keys.map((k) => tx.get(userRef.collection('ledger').doc(k))),
    ]);
    const taken = new Set(keys.filter((_, i) => done[i].exists));
    const wallet = user.get('wallet') ?? {};
    let cycles: number = wallet.cycles ?? 0;
    let earned: number = wallet.earnedDay === day ? (wallet.earnedToday ?? 0) : 0;
    let paid = 0;
    const fresh: Grant[] = [];
    for (const g of grants) {
      if (taken.has(g.key)) continue;
      taken.add(g.key);
      if (g.amount > 0) {
        paid += g.amount;
        earned += g.amount;
        if (opts.cap?.earned && earned > DAILY_EARN_CAP) throw fail('daily-cap');
      }
      cycles += g.amount;
      if (cycles < 0) throw fail('funds');
      fresh.push(g);
    }
    for (const g of fresh) {
      tx.create(userRef.collection('ledger').doc(g.key), {
        type: g.type,
        amount: g.amount,
        sourceId: g.sourceId,
        createdAt: FieldValue.serverTimestamp(),
      });
    }
    const p = opts.proofLevel;
    const old: number = p ? (user.get('proof.levels') ?? {})[p.id] ?? 0 : 0;
    tx.set(
      userRef,
      {
        wallet: { cycles, earnedToday: earned, earnedDay: day, updatedAt: FieldValue.serverTimestamp() },
        ...(p && { proof: { levels: { [p.id]: Math.max(old, p.stars) } } }),
      },
      { merge: true },
    );
    return { paid, balance: cycles };
  });
}

export async function getWallet(db: Firestore, uid: string): Promise<{ cycles: number }> {
  const snap = await db.doc(`users/${uid}`).get();
  return { cycles: snap.get('wallet.cycles') ?? 0 };
}

/** Debit `amount` (positive) once per client-made `id`. Throws 'funds' if short. */
export function spend(
  db: Firestore,
  uid: string,
  s: { id: string; amount: number; type: string },
  now: Date,
) {
  if (!Number.isSafeInteger(s.amount) || s.amount <= 0 || !/^[A-Za-z0-9_-]{1,64}$/.test(s.id)) {
    throw new Error('bad spend');
  }
  return apply(db, uid, [{ key: `spend:${s.id}`, type: s.type, amount: -s.amount, sourceId: s.id }], { now });
}
