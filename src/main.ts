import { resolve } from 'node:path';
import { format_error } from './transport/redact.ts';
import { create_framer, encode_line, type FrameResult } from './wire/framing.ts';
import { parse_message, type WireMessage, type WireResponse } from './wire/protocol.ts';
import { handle_message, type ServerContext, type SessionHandlers } from './wire/server.ts';
import manifest from '../package.json' with { type: 'json' };

export type LineWriter = (line: string) => void;

export type FatalHook = (cause: unknown) => void;

export const log_failure = (log: LineWriter, label: string, value: unknown): void => {
  const detail = format_error(value);
  log(detail === '' ? label : `${label}: ${detail}`);
};

export type Loop = {
  readonly on_data: (chunk: string) => void;
  readonly on_end: () => void;
};

const is_shutdown_request = (message: WireMessage): boolean =>
  message.kind === 'request' && message.method === 'shutdown';

export const create_loop = (write: LineWriter, ctx: ServerContext, log: LineWriter, on_fatal: FatalHook, handlers?: SessionHandlers): Loop => {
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
      try {
        const reply = handle_message(parsed.message, ctx, handlers);
        if (reply === undefined) continue;
        if (reply instanceof Promise) {
          reply.then(
            (settled: WireResponse) => {
              try {
                write(encode_line(settled));
              } catch (cause) {
                on_fatal(cause);
              }
            },
            (cause: unknown) => log_failure(log, 'session reply failed', cause),
          );
        } else {
          write(encode_line(reply));
        }
        if (is_shutdown_request(parsed.message)) ctx.on_shutdown();
      } catch (cause) {
        log_failure(log, 'message handling failed', cause);
        on_fatal(cause);
        return;
      }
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

export type StdinLike = {
  readonly setEncoding: (encoding: string) => void;
  readonly on: (event: string, listener: (value?: unknown) => void) => void;
  readonly destroy: () => void;
};

export type BridgeVersions = {
  readonly bridge: string;
  readonly dsh: string;
};

export const start = (
  stdin: StdinLike,
  write_stdout: LineWriter,
  write_log: LineWriter,
  set_exit: (code: number) => void,
  versions: BridgeVersions,
  handlers?: SessionHandlers,
): void => {
  const shutdown = (): void => {
    set_exit(0);
    stdin.destroy();
  };
  const fatal = (): void => {
    set_exit(1);
    stdin.destroy();
  };
  const loop = create_loop(
    write_stdout,
    { ...versions, on_shutdown: shutdown },
    write_log,
    fatal,
    handlers,
  );
  stdin.setEncoding('utf8');
  stdin.on('data', (chunk) => loop.on_data(String(chunk)));
  stdin.on('end', () => {
    loop.on_end();
    shutdown();
  });
  stdin.on('close', () => {
    loop.on_end();
    shutdown();
  });
  stdin.on('error', (value) => {
    log_failure(write_log, 'stdin failed', value);
    fatal();
  });
};

export const on_stdout_error = (stdin: StdinLike, set_exit: (code: number) => void): void => {
  set_exit(1);
  stdin.destroy();
};

const start_real = (): void => {
  const versions = {
    bridge: String(manifest['version'] ?? '0.0.0'),
    dsh: String(manifest['dshVersion'] ?? 'unknown'),
  };
  start(
    process.stdin,
    (line) => {
      process.stdout.write(line);
    },
    (line) => {
      process.stderr.write(`${line}\n`);
    },
    (code) => {
      process.exitCode = code;
    },
    versions,
  );
  process.stdout.on('error', () => on_stdout_error(process.stdin, (code) => {
    process.exitCode = code;
  }));
};

if (process.argv[1] !== undefined && import.meta.url === `file://${resolve(process.argv[1])}`) start_real();
