import { initializeApp } from 'firebase-admin/app';
import { getFirestore } from 'firebase-admin/firestore';
import { setGlobalOptions } from 'firebase-functions/v2';
import { HttpsError, onCall, type FunctionsErrorCode } from 'firebase-functions/v2/https';

import { ClaimError, claimLevel } from './claim';
import { getWallet as getWallet_ } from './wallet';

setGlobalOptions({ region: 'us-central1', maxInstances: 5 });
initializeApp();
const db = getFirestore();
// Off only in the emulator under a demo- project, so a stray env var can't open prod.
const enforceAppCheck = !(
  process.env.FUNCTIONS_EMULATOR === 'true' && (process.env.GCLOUD_PROJECT ?? '').startsWith('demo-')
);

const uidOf = (auth?: { uid?: string }) => {
  if (!auth?.uid) throw new HttpsError('unauthenticated', 'Sign in first.');
  return auth.uid;
};

// concurrency 1: replay blocks the event loop.
export const claimRun = onCall(
  { concurrency: 1, timeoutSeconds: 30, memory: '512MiB', enforceAppCheck },
  async (req) => {
    const uid = uidOf(req.auth);
    try {
      return await claimLevel(db, uid, req.data, new Date());
    } catch (e) {
      if (e instanceof ClaimError) throw new HttpsError(e.code as FunctionsErrorCode, e.message, { reason: e.reason });
      throw e;
    }
  },
);

export const getWallet = onCall({ enforceAppCheck }, (req) => getWallet_(db, uidOf(req.auth)));
