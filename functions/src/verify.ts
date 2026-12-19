import { readFileSync } from 'node:fs';
import { join } from 'node:path';
import vm from 'node:vm';

export type Verdict = { status: string; score: number; failed: number; tick: number; stars: number };
export type VerifyResult = Verdict | { error: Reason };
export type Reason = 'bad-json' | 'bad-log' | 'board' | 'free-box' | 'order' | 'end-tick' | 'replay';

type Sim = { verifyLevel(level: string, log: string, endTick: number): string; rulesVersion: number };

let sim: Sim | undefined;
// Once per instance: the dart2js bundle sets globals on load.
function load(): Sim {
  if (!sim) {
    vm.runInThisContext(readFileSync(join(__dirname, '..', 'sim.js'), 'utf8'));
    sim = globalThis as unknown as Sim;
  }
  return sim;
}

export const rulesVersion = (): number => load().rulesVersion;

// Raw Dart errors never leave this file; only these short codes do.
function reason(raw: string): Reason {
  if (raw.includes('free box')) return 'free-box';
  if (raw.includes('board')) return 'board';
  if (raw.includes('out of order')) return 'order';
  if (raw.includes('endTick')) return 'end-tick';
  if (/null|type|FormatException/i.test(raw)) return 'bad-log';
  return 'replay';
}

export function verifyLevel(level: unknown, log: unknown, endTick: number): VerifyResult {
  try {
    if (typeof log === 'string') log = JSON.parse(log);
    if (!Array.isArray(log)) return { error: 'bad-log' };
    const out = JSON.parse(load().verifyLevel(JSON.stringify(level), JSON.stringify(log), endTick));
    return 'error' in out ? { error: reason(String(out.error)) } : out;
  } catch (e) {
    return { error: e instanceof SyntaxError ? 'bad-json' : 'replay' };
  }
}
