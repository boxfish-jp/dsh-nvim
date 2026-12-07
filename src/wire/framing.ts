import { ERROR_CODES } from './protocol.ts';

export type FrameValue = {
  readonly status: 'value';
  readonly value: unknown;
};

export type FrameError = {
  readonly status: 'error';
  readonly code: number;
  readonly message: string;
  readonly raw: string;
};

export type FrameResult = FrameValue | FrameError;

export type DecodeOutcome = { readonly status: 'empty' } | FrameValue | FrameError;

export type Framer = {
  readonly push: (chunk: string) => readonly FrameResult[];
  readonly flush: () => readonly FrameResult[];
};

export const encode_line = (value: unknown): string => `${JSON.stringify(value)}\n`;

export const decode_line = (line: string): DecodeOutcome => {
  const body = line.endsWith('\r') ? line.slice(0, -1) : line;
  if (body.trim() === '') return { status: 'empty' };
  try {
    return { status: 'value', value: JSON.parse(body) };
  } catch {
    return { status: 'error', code: ERROR_CODES.parse_error, message: 'invalid JSON line', raw: line };
  }
};

export const create_framer = (): Framer => {
  let buffer = '';
  const collect = (line: string, out: FrameResult[]): void => {
    const decoded = decode_line(line);
    if (decoded.status !== 'empty') out.push(decoded);
  };
  const push = (chunk: string): readonly FrameResult[] => {
    buffer += chunk;
    const parts = buffer.split('\n');
    buffer = parts.pop() ?? '';
    const out: FrameResult[] = [];
    for (const part of parts) collect(part, out);
    return out;
  };
  const flush = (): readonly FrameResult[] => {
    if (buffer.trim() === '') {
      buffer = '';
      return [];
    }
    const rest = buffer;
    buffer = '';
    const decoded = decode_line(rest);
    return decoded.status === 'empty' ? [] : [decoded];
  };
  return { push, flush };
};
