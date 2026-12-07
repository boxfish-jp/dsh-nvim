import { resolve } from 'node:path';
import manifest from '../package.json' with { type: 'json' };

export type Check = {
  readonly name: string;
  readonly ok: boolean;
  readonly detail: string;
};

export const node_check = (version: string, required_major: number): Check => {
  const major = Number(version.split('.')[0]?.replace(/^v/u, '') ?? '0');
  return major >= required_major
    ? { name: 'node', ok: true, detail: version }
    : { name: 'node', ok: false, detail: `${version} needs major ${required_major}` };
};

export const pin_check = (value: unknown): Check =>
  typeof value === 'string' && value !== ''
    ? { name: 'dsh-pin', ok: true, detail: value }
    : { name: 'dsh-pin', ok: false, detail: 'package.json dshVersion is missing' };

export const surface_check = async (load: () => Promise<unknown>): Promise<Check> => {
  try {
    await load();
    return { name: 'surface', ok: true, detail: '@deepseek-ai/dsh-session/surface' };
  } catch {
    return { name: 'surface', ok: false, detail: 'cannot import @deepseek-ai/dsh-session/surface' };
  }
};

export const engines_major = (engines: unknown): number => {
  if (typeof engines !== 'string') return 0;
  const found = /[0-9]+/u.exec(engines);
  return found === null ? 0 : Number(found[0]);
};

export const exit_code_for = (checks: readonly Check[]): number =>
  checks.some((check) => !check.ok) ? 1 : 0;

export const render_checks = (checks: readonly Check[]): string =>
  `${JSON.stringify(checks)}\n`;

export const collect_checks = async (): Promise<readonly Check[]> => {
  const required = engines_major(manifest['engines']?.['node']) || 24;
  return [
    node_check(process.version, required),
    pin_check(manifest['dshVersion']),
    await surface_check(() => import('@deepseek-ai/dsh-session/surface')),
  ];
};

const report = async (): Promise<void> => {
  const checks = await collect_checks();
  process.stdout.write(render_checks(checks));
  if (exit_code_for(checks) !== 0) process.exitCode = 1;
};

if (process.argv[1] !== undefined && import.meta.url === `file://${resolve(process.argv[1])}`) await report();
