import { assertFails, assertSucceeds, initializeTestEnvironment } from '@firebase/rules-unit-testing';
import { deleteDoc, doc, getDoc, setDoc, setLogLevel, updateDoc } from 'firebase/firestore';
import { readFileSync } from 'node:fs';
import { join } from 'node:path';
import test from 'node:test';

const rules = readFileSync(join(__dirname, '..', '..', '..', 'firestore.rules'), 'utf8');

setLogLevel('silent');

test('firestore rules', async () => {
  const env = await initializeTestEnvironment({ projectId: 'demo-network', firestore: { rules } });
  try {
    await env.withSecurityRulesDisabled(async (ctx) => {
      const db = ctx.firestore();
      await setDoc(doc(db, 'users/alice'), { wallet: { cycles: 5 }, profile: {} });
      await setDoc(doc(db, 'users/alice/ledger/level:r1-01:1'), { amount: 3 });
      await setDoc(doc(db, 'boards/endless/periods/p1/scores/alice'), { score: 1 });
    });
    const alice = env.authenticatedContext('alice').firestore();
    const bob = env.authenticatedContext('bob').firestore();

    await assertSucceeds(getDoc(doc(alice, 'users/alice')));
    await assertFails(getDoc(doc(bob, 'users/alice')));
    await assertFails(getDoc(doc(env.unauthenticatedContext().firestore(), 'users/alice')));

    await assertSucceeds(updateDoc(doc(alice, 'users/alice'), { 'progress.level': 2, 'device.platform': 'ios' }));
    await assertFails(updateDoc(doc(alice, 'users/alice'), { wallet: { cycles: 999 } }));
    await assertFails(setDoc(doc(bob, 'users/bob'), { proof: { levels: { 'r1-01': 3 } } }));
    await assertFails(setDoc(doc(bob, 'users/bob'), { limits: { claims: { n: 0 } } }));
    await assertFails(setDoc(doc(bob, 'users/bob'), { surprise: 1 }));

    await assertSucceeds(getDoc(doc(alice, 'users/alice/ledger/level:r1-01:1')));
    await assertFails(setDoc(doc(alice, 'users/alice/ledger/new'), { amount: 99 }));
    await assertFails(setDoc(doc(alice, 'users/alice/ledger/level:r1-01:1'), { amount: 99 }));

    await assertSucceeds(getDoc(doc(bob, 'boards/endless/periods/p1/scores/alice')));
    await assertFails(setDoc(doc(alice, 'boards/endless/periods/p1/scores/alice'), { score: 9999 }));

    await assertFails(deleteDoc(doc(alice, 'users/alice')));
    await assertFails(deleteDoc(doc(alice, 'users/alice/ledger/level:r1-01:1')));
  } finally {
    await env.cleanup();
  }
});
