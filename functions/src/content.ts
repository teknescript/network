import { readFileSync } from 'node:fs';
import { join } from 'node:path';

const dir = join(__dirname, '..', 'levels');
const read = (f: string) => JSON.parse(readFileSync(join(dir, f), 'utf8'));

const manifest = read('manifest.json') as { contentVersion: number; regions: { region: number; levels: string[] }[] };
const byId = new Map<string, unknown>();
for (const r of manifest.regions) {
  const ids = new Set(r.levels);
  for (const l of read(`region_${r.region}.json`).levels) if (ids.has(l.id)) byId.set(l.id, l);
}

export const contentVersion: number = manifest.contentVersion;

/** The level for a manifest id, else undefined. */
export const getLevel = (id: string): unknown => byId.get(id);
