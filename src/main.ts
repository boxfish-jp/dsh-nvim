import { resolve } from 'node:path';
import { create_framer, encode_line, type FrameResult } from './wire/framing.ts';
import { parse_message } from './wire/protocol.ts';
import { handle_message, type ServerContext } from './wire/server.ts';
import manifest from '../package.json' with { type: 'json' };

export type LineWriter = (line: string) => void;

export type Loop = {
  readonly on_data: (chunk: string) => void;
  readonly on_end: () => void;
};

export const create_loop = (write: LineWriter, ctx: ServerContext, log: LineWriter): Loop => {
  const framer = create_framer();
  const receive = (frames: readonly FrameResult[]): void => {
    for (const frame of frames) {
      if (frame.status === 'empty') continue;
      if (frame.status === 'error') {
        log('discarding unparsable line');
        continue;
      }
      const parsed = parse_message(frame.value);
      if (!parsed.ok) {
        log(`discarding invalid envelope ${String(parsed.error.code)}`);
        continue;
      }
      const reply = handle_message(parsed.message, ctx);
      if (reply !== undefined) write(encode_line(reply));
    }
  };
  return {
    on_data: (chunk: string): void => {
      receive(framer.push(chunk));
    },
    on_end: (): void => {
      receive(framer.flush());
    },
  };
};

const start = (): void => {
  const versions = {
    bridge: String(manifest['version'] ?? '0.0.0'),
    dsh: String(manifest['dshVersion'] ?? 'unknown'),
  };
  const loop = create_loop(
    (line) => process.stdout.write(line),
    { ...versions, on_shutdown: () => process.exit(0) },
    (line) => process.stderr.write(`${line}\n`),
  );
  process.stdin.setEncoding('utf8');
  process.stdin.on('data', (chunk) => loop.on_data(String(chunk)));
  process.stdin.on('end', () => {
    loop.on_end();
    process.exit(0);
  });
};

if (process.argv[1] !== undefined && import.meta.url === `file://${resolve(process.argv[1])}`) start();
