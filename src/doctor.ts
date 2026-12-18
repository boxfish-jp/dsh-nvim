import { resolve } from 'node:path';
import manifest from '../package.json' with { type: 'json' };

export type Check = {
  readonly name: string;
  readonly ok: boolean;
  readonly detail: string;
};

type ParsedVersion = {
  readonly major: number;
  readonly minor: number;
  readonly patch: number;
};

const parse_version = (value: string): ParsedVersion | undefined => {
  const found = /^v?(\d+)(?:\.(\d+))?(?:\.(\d+))?/u.exec(value.trim());
  if (found === null) return undefined;
  return { major: Number(found[1]), minor: Number(found[2] ?? 0), patch: Number(found[3] ?? 0) };
};

const compare_versions = (left: ParsedVersion, right: ParsedVersion): number =>
  left.major - right.major || left.minor - right.minor || left.patch - right.patch;

const satisfies_clause = (version: ParsedVersion, clause: string): boolean => {
  const trimmed = clause.trim();
  if (trimmed === '') return true;
  const operator = /^(\^|~|>=|<=|>|<|=)?/u.exec(trimmed)?.[1] ?? '';
  const base = parse_version(trimmed.slice(operator.length));
  if (base === undefined) return false;
  const order = compare_versions(version, base);
  switch (operator) {
    case '^':
      return order >= 0 && version.major === base.major;
    case '~':
      return order >= 0 && version.major === base.major && version.minor === base.minor;
    case '>=':
      return order >= 0;
    case '>':
      return order > 0;
    case '<=':
      return order <= 0;
    case '<':
      return order < 0;
    default:
      return order === 0;
  }
};

export const node_satisfies = (version: string, engines: unknown): boolean => {
  if (typeof engines !== 'string' || engines.trim() === '') return true;
  const parsed = parse_version(version);
  if (parsed === undefined) return false;
  return engines.split('||').some((clause) => satisfies_clause(parsed, clause));
};

export const node_check = (version: string, engines: unknown): Check => {
  const required = typeof engines === 'string' && engines.trim() !== '' ? engines : '>=0.0.0';
  return node_satisfies(version, engines)
    ? { name: 'node', ok: true, detail: version }
    : { name: 'node', ok: false, detail: `${version} does not satisfy ${required}` };
};

export const pin_check = (value: unknown): Check =>
  typeof value === 'string' && value !== ''
    ? { name: 'dsh-pin', ok: true, detail: value }
    : { name: 'dsh-pin', ok: false, detail: 'package.json dshVersion is missing' };

export const surface_check = async (load: () => Promise<unknown>): Promise<Check> => {
  try {
    await load();
    return { name: 'surface', ok: true, detail: '@deepseek-ai/dsh-session' };
  } catch {
    return { name: 'surface', ok: false, detail: 'cannot import @deepseek-ai/dsh-session' };
  }
};

export const exit_code_for = (checks: readonly Check[]): number =>
  checks.some((check) => !check.ok) ? 1 : 0;

export const render_checks = (checks: readonly Check[]): string =>
  `${JSON.stringify(checks)}\n`;

export const collect_checks = async (): Promise<readonly Check[]> => {
  return [
    node_check(process.version, manifest['engines']?.['node']),
    pin_check(manifest['dshVersion']),
    await surface_check(() => import('@deepseek-ai/dsh-session')),
  ];
};

const report = async (): Promise<void> => {
  const checks = await collect_checks();
  process.stdout.write(render_checks(checks));
  if (exit_code_for(checks) !== 0) process.exitCode = 1;
};

if (process.argv[1] !== undefined && import.meta.url === `file://${resolve(process.argv[1])}`) await report();
