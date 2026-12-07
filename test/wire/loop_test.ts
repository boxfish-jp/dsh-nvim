import { describe, it } from 'node:test';
import assert from 'node:assert/strict';
import { create_loop, log_failure, on_stdout_error, start, type BridgeVersions, type StdinLike } from '../../src/main.ts';
import { ERROR_CODES } from '../../src/wire/protocol.ts';
import type { SessionHandlers } from '../../src/wire/server.ts';

const versions: BridgeVersions = { bridge: '0.1.0', dsh: '0.2.2-rc.5' };

const wait_for = async (read: () => boolean, what: string): Promise<void> => {
  const start = Date.now();
  for (;;) {
    if (read()) return;
    if (Date.now() - start > 1000) throw new Error(`timed out waiting for ${what}`);
    await new Promise((resolve) => setTimeout(resolve, 1));
  }
};

const harness = (): {
  readonly out: string[];
  readonly logs: string[];
  readonly state: { closed: number; fatal: unknown[] };
  readonly loop: ReturnType<typeof create_loop>;
} => {
  const out: string[] = [];
  const logs: string[] = [];
  const state: { closed: number; fatal: unknown[] } = { closed: 0, fatal: [] };
  const loop = create_loop(
    (line) => out.push(line),
    { ...versions, on_shutdown: () => { state.closed += 1; } },
    (line) => logs.push(line),
    (cause) => state.fatal.push(cause),
  );
  return { out, logs, state, loop };
};

const fake_stdin = (): {
  readonly listeners: Map<string, ((value?: unknown) => void)[]>;
  readonly state: { destroyed: number };
  readonly stdin: StdinLike;
} => {
  const listeners = new Map<string, ((value?: unknown) => void)[]>();
  const state = { destroyed: 0 };
  return {
    listeners,
    state,
    stdin: {
      setEncoding: () => undefined,
      on: (event, listener) => {
        listeners.set(event, [...(listeners.get(event) ?? []), listener]);
      },
      destroy: () => {
        state.destroyed += 1;
      },
    },
  };
};

const emit = (listeners: Map<string, ((value?: unknown) => void)[]>, event: string, value?: unknown): void => {
  for (const listener of listeners.get(event) ?? []) listener(value);
};

describe('create_loop', () => {
  it('hello往復ができる', () => {
    const h = harness();
    h.loop.on_data('{"jsonrpc":"2.0","id":1,"method":"hello","params":{"client":"dsh-nvim","version":1}}\n');
    assert.equal(h.out.length, 1);
    assert.deepEqual(JSON.parse(h.out[0] ?? ''), {
      kind: 'response',
      id: 1,
      result: { bridge: '0.1.0', dsh: '0.2.2-rc.5', version: 1 },
    });
  });

  it('分割受信を結合する', () => {
    const h = harness();
    h.loop.on_data('{"jsonrpc":"2.0","id":2,');
    assert.equal(h.out.length, 0);
    h.loop.on_data('"method":"hello","params":{"client":"c","version":1}}\n');
    assert.equal(h.out.length, 1);
  });

  it('空行を捨てて次を処理する', () => {
    const h = harness();
    h.loop.on_data('\n{"jsonrpc":"2.0","id":2,"method":"hello","params":{"client":"c","version":1}}\n');
    assert.equal(h.out.length, 1);
    assert.equal(h.logs.length, 0);
  });

  it('不正行を捨てて次を処理する', () => {
    const h = harness();
    h.loop.on_data('not json\n{"jsonrpc":"2.0","id":3,"method":"hello","params":{"client":"c","version":1}}\n');
    assert.equal(h.out.length, 1);
    assert.equal(h.logs.length, 1);
  });

  it('不正行の文言を記録する', () => {
    const h = harness();
    h.loop.on_data('not json\n');
    assert.deepEqual(h.logs, ['discarding unparsable line']);
  });

  it('封筒不正を捨てて次を処理する', () => {
    const h = harness();
    h.loop.on_data('{"id":4}\n{"jsonrpc":"2.0","id":5,"method":"hello","params":{"client":"c","version":1}}\n');
    assert.equal(h.out.length, 1);
    assert.equal(h.logs.length, 1);
  });

  it('封筒不正の符号を記録する', () => {
    const h = harness();
    h.loop.on_data('{"id":4}\n');
    assert.deepEqual(h.logs, ['discarding invalid envelope -32600']);
  });

  it('shutdownでackを書いてから閉じる', () => {
    const out: string[] = [];
    const state = { closed: 0, at_close: -1 };
    const loop = create_loop(
      (line) => out.push(line),
      {
        ...versions,
        on_shutdown: () => {
          state.at_close = out.length;
          state.closed += 1;
        },
      },
      () => undefined,
      () => undefined,
    );
    loop.on_data('{"jsonrpc":"2.0","id":6,"method":"shutdown"}\n');
    assert.equal(state.closed, 1);
    assert.equal(state.at_close, 1);
    assert.deepEqual(JSON.parse(out[0] ?? ''), { kind: 'response', id: 6, result: { ok: true } });
  });

  it('二重shutdownで二回閉じる', () => {
    const h = harness();
    h.loop.on_data('{"jsonrpc":"2.0","id":6,"method":"shutdown"}\n{"jsonrpc":"2.0","id":7,"method":"shutdown"}\n');
    assert.equal(h.state.closed, 2);
    assert.equal(h.out.length, 2);
  });

  it('notificationに応答しない', () => {
    const h = harness();
    h.loop.on_data('{"jsonrpc":"2.0","method":"log","params":{"text":"hi"}}\n');
    assert.equal(h.out.length, 0);
  });

  it('書き込み失敗でfatalに回す', () => {
    const h = harness();
    const failing = create_loop(
      () => {
        throw new Error('EPIPE');
      },
      { ...versions, on_shutdown: () => undefined },
      (line) => h.logs.push(line),
      (cause) => h.state.fatal.push(cause),
    );
    failing.on_data('{"jsonrpc":"2.0","id":8,"method":"hello","params":{"client":"c","version":1}}\n');
    assert.equal(h.out.length, 0);
    assert.equal(h.state.fatal.length, 1);
    assert.equal(h.logs.length, 1);
    assert.equal((h.logs[0] ?? '').startsWith('message handling failed: '), true);
    assert.equal((h.logs[0] ?? '').includes('EPIPE'), true);
  });

  it('書き込み失敗の文言を秘匿して記録する', () => {
    const h = harness();
    const failing = create_loop(
      () => {
        throw new Error('EPIPE http://example.invalid/?token=leaked');
      },
      { ...versions, on_shutdown: () => undefined },
      (line) => h.logs.push(line),
      (cause) => h.state.fatal.push(cause),
    );
    failing.on_data('{"jsonrpc":"2.0","id":8,"method":"hello","params":{"client":"c","version":1}}\n');
    assert.equal(h.state.fatal.length, 1);
    assert.equal(h.logs.length, 1);
    assert.equal((h.logs[0] ?? '').includes('leaked'), false);
    assert.equal((h.logs[0] ?? '').includes('[redacted]'), true);
  });

  it('on_endで残余を流す', () => {
    const h = harness();
    h.loop.on_data('{"jsonrpc":"2.0","id":7,"method":"hello","params":{"client":"c","version":1}}');
    h.loop.on_end();
    assert.equal(h.out.length, 1);
  });
});

describe('on_stdout_error', () => {
  it('異常終了してstdinを壊す', () => {
    const double = fake_stdin();
    const codes: number[] = [];
    on_stdout_error(double.stdin, (code) => codes.push(code));
    assert.deepEqual(codes, [1]);
    assert.equal(double.state.destroyed, 1);
  });
});

describe('log_failure', () => {
  it('文言を秘匿境界に通して出す', () => {
    const logs: string[] = [];
    log_failure((line) => logs.push(line), 'stdin failed', new Error('EIO http://example.invalid/?token=leaked'));
    assert.equal(logs.length, 1);
    assert.equal((logs[0] ?? '').startsWith('stdin failed: '), true);
    assert.equal((logs[0] ?? '').includes('leaked'), false);
    assert.equal((logs[0] ?? '').includes('[redacted]'), true);
  });

  it('Errorでない値も落とさず出す', () => {
    const logs: string[] = [];
    log_failure((line) => logs.push(line), 'message handling failed', 'plain');
    assert.deepEqual(logs, ['message handling failed: plain']);
  });

  it('詳細が空のときはラベルのみ出す', () => {
    const logs: string[] = [];
    log_failure((line) => logs.push(line), 'stdin failed', undefined);
    assert.deepEqual(logs, ['stdin failed']);
  });

  it('空白のみの詳細のときはラベルのみ出す', () => {
    const logs: string[] = [];
    log_failure((line) => logs.push(line), 'stdin failed', '   ');
    assert.deepEqual(logs, ['stdin failed']);
  });
});

describe('start', () => {
  it('dataでhello往復ができる', () => {
    const double = fake_stdin();
    const out: string[] = [];
    start(double.stdin, (line) => out.push(line), () => undefined, () => undefined, versions);
    emit(double.listeners, 'data', '{"jsonrpc":"2.0","id":1,"method":"hello","params":{"client":"c","version":1}}\n');
    assert.equal(out.length, 1);
  });

  it('endで残余を流して正常終了する', () => {
    const double = fake_stdin();
    const out: string[] = [];
    const codes: number[] = [];
    start(double.stdin, (line) => out.push(line), () => undefined, (code) => codes.push(code), versions);
    emit(double.listeners, 'data', '{"jsonrpc":"2.0","id":1,"method":"hello","params":{"client":"c","version":1}}');
    emit(double.listeners, 'end');
    assert.equal(out.length, 1);
    assert.deepEqual(codes, [0]);
    assert.equal(double.state.destroyed, 1);
  });

  it('closeで残余を流して正常終了する', () => {
    const double = fake_stdin();
    const out: string[] = [];
    const codes: number[] = [];
    start(double.stdin, (line) => out.push(line), () => undefined, (code) => codes.push(code), versions);
    emit(double.listeners, 'data', '{"jsonrpc":"2.0","id":1,"method":"hello","params":{"client":"c","version":1}}');
    emit(double.listeners, 'close');
    assert.equal(out.length, 1);
    assert.deepEqual(codes, [0]);
    assert.equal(double.state.destroyed, 1);
  });

  it('stdin異常で異常終了する', () => {
    const double = fake_stdin();
    const logs: string[] = [];
    const codes: number[] = [];
    start(double.stdin, () => undefined, (line) => logs.push(line), (code) => codes.push(code), versions);
    emit(double.listeners, 'error', new Error('EIO'));
    assert.deepEqual(codes, [1]);
    assert.equal(double.state.destroyed, 1);
    assert.equal(logs.length, 1);
    assert.equal((logs[0] ?? '').startsWith('stdin failed: '), true);
    assert.equal((logs[0] ?? '').includes('EIO'), true);
  });

  it('stdin異常の文言を秘匿して記録する', () => {
    const double = fake_stdin();
    const logs: string[] = [];
    start(double.stdin, () => undefined, (line) => logs.push(line), () => undefined, versions);
    emit(double.listeners, 'error', new Error('EIO http://example.invalid/?token=leaked'));
    assert.equal(logs.length, 1);
    assert.equal((logs[0] ?? '').includes('leaked'), false);
    assert.equal((logs[0] ?? '').includes('[redacted]'), true);
  });

  it('shutdownでackを書いてから正常終了する', () => {
    const double = fake_stdin();
    const out: string[] = [];
    const codes: number[] = [];
    start(double.stdin, (line) => out.push(line), () => undefined, (code) => codes.push(code), versions);
    emit(double.listeners, 'data', '{"jsonrpc":"2.0","id":9,"method":"shutdown"}\n');
    assert.equal(out.length, 1);
    assert.deepEqual(JSON.parse(out[0] ?? ''), { kind: 'response', id: 9, result: { ok: true } });
    assert.deepEqual(codes, [0]);
    assert.equal(double.state.destroyed, 1);
  });

  it('書き込み失敗で異常終了する', () => {
    const double = fake_stdin();
    const codes: number[] = [];
    start(
      double.stdin,
      () => {
        throw new Error('EPIPE');
      },
      () => undefined,
      (code) => codes.push(code),
      versions,
    );
    emit(double.listeners, 'data', '{"jsonrpc":"2.0","id":1,"method":"hello","params":{"client":"c","version":1}}\n');
    assert.deepEqual(codes, [1]);
    assert.equal(double.state.destroyed, 1);
  });
});

describe('create_loop with handlers', () => {
  const harness_with = (handlers: SessionHandlers) => {
    const out: string[] = [];
    const logs: string[] = [];
    const state: { closed: number; fatal: unknown[] } = { closed: 0, fatal: [] };
    const loop = create_loop(
      (line) => out.push(line),
      { ...versions, on_shutdown: () => { state.closed += 1; } },
      (line) => logs.push(line),
      (cause) => state.fatal.push(cause),
      handlers,
    );
    return { out, logs, state, loop };
  };

  it('遅延応答を確定後に書く', async () => {
    const h = harness_with({
      'sessions.list': async (id) => ({ kind: 'response', id, result: { sessions: [], phase: 'pending' } }),
    });
    h.loop.on_data('{"jsonrpc":"2.0","id":1,"method":"sessions.list"}\n');
    assert.equal(h.out.length, 0);
    await wait_for(() => h.out.length === 1, 'delayed reply');
    assert.deepEqual(JSON.parse(h.out[0] ?? ''), { kind: 'response', id: 1, result: { sessions: [], phase: 'pending' } });
  });

  it('委譲失敗を書いて続けられる', async () => {
    const h = harness_with({
      'sessions.list': async () => {
        throw new Error('broken');
      },
    });
    h.loop.on_data('{"jsonrpc":"2.0","id":1,"method":"sessions.list"}\n');
    await wait_for(() => h.out.length === 1, 'delegated failure');
    const decoded: unknown = JSON.parse(h.out[0] ?? '');
    assert.ok(typeof decoded === 'object' && decoded !== null && 'error' in decoded);
    const failure: unknown = decoded.error;
    assert.ok(typeof failure === 'object' && failure !== null && 'code' in failure && 'message' in failure);
    assert.equal(failure.code, ERROR_CODES.internal_error);
    assert.ok(typeof failure.message === 'string' && failure.message.startsWith('session handler failed: '));
    assert.ok(typeof failure.message === 'string' && failure.message.includes('broken'));
    assert.deepEqual(h.state.fatal, []);
    h.loop.on_data('{"jsonrpc":"2.0","id":2,"method":"hello","params":{"client":"c","version":1}}\n');
    assert.equal(h.out.length, 2);
  });

  it('shutdownは処理中応答の確定を待って閉じる', async () => {
    const out: string[] = [];
    let closed = 0;
    let release: (() => void) | undefined;
    const loop = create_loop(
      (line) => out.push(line),
      { ...versions, on_shutdown: () => { closed += 1; } },
      () => undefined,
      () => undefined,
      {
        'sessions.list': (id) => new Promise((resolve) => {
          release = () => resolve({ kind: 'response', id, result: { ok: true } });
        }),
      },
    );
    loop.on_data('{"jsonrpc":"2.0","id":1,"method":"sessions.list"}\n');
    loop.on_data('{"jsonrpc":"2.0","id":2,"method":"shutdown"}\n');
    assert.equal(closed, 0);
    assert.equal(out.length, 1);
    assert.deepEqual(JSON.parse(out[0] ?? ''), { kind: 'response', id: 2, result: { ok: true } });
    release?.();
    await wait_for(() => out.length === 2 && closed === 1, 'drained shutdown');
    assert.deepEqual(JSON.parse(out[1] ?? ''), { kind: 'response', id: 1, result: { ok: true } });
  });

  it('閉鎖中は新規受付を断る', async () => {
    const out: string[] = [];
    let closed = 0;
    let release: (() => void) | undefined;
    const loop = create_loop(
      (line) => out.push(line),
      { ...versions, on_shutdown: () => { closed += 1; } },
      () => undefined,
      () => undefined,
      {
        'sessions.list': (id) => new Promise((resolve) => {
          release = () => resolve({ kind: 'response', id, result: { ok: true } });
        }),
      },
    );
    loop.on_data('{"jsonrpc":"2.0","id":1,"method":"sessions.list"}\n');
    loop.on_data('{"jsonrpc":"2.0","id":2,"method":"shutdown"}\n');
    loop.on_data('{"jsonrpc":"2.0","id":3,"method":"sessions.list"}\n');
    loop.on_data('{"jsonrpc":"2.0","method":"log","params":{"text":"hi"}}\n');
    assert.equal(out.length, 2);
    assert.deepEqual(JSON.parse(out[1] ?? ''), {
      kind: 'response',
      id: 3,
      error: { code: ERROR_CODES.internal_error, message: 'server is shutting down' },
    });
    release?.();
    await wait_for(() => closed === 1, 'refused shutdown');
  });

  it('異常時は閉鎖完了を抑える', async () => {
    const out: string[] = [];
    let closed = 0;
    const fatals: unknown[] = [];
    let release: (() => void) | undefined;
    const loop = create_loop(
      (line) => {
        if (line.includes('"id":1')) throw new Error('EPIPE');
        out.push(line);
      },
      { ...versions, on_shutdown: () => { closed += 1; } },
      () => undefined,
      (cause) => fatals.push(cause),
      {
        'sessions.list': (id) => new Promise((resolve) => {
          release = () => resolve({ kind: 'response', id, result: { ok: true } });
        }),
      },
    );
    loop.on_data('{"jsonrpc":"2.0","id":1,"method":"sessions.list"}\n');
    loop.on_data('{"jsonrpc":"2.0","id":2,"method":"shutdown"}\n');
    release?.();
    await wait_for(() => fatals.length === 1, 'suppressed shutdown');
    assert.equal(closed, 0);
  });

  it('遅延応答の書き込み失敗で異常終了する', async () => {
    const fatals: unknown[] = [];
    const logs: string[] = [];
    const loop = create_loop(
      () => {
        throw new Error('EPIPE');
      },
      { ...versions, on_shutdown: () => undefined },
      (line) => logs.push(line),
      (cause) => fatals.push(cause),
      {
        'sessions.list': async (id) => ({ kind: 'response', id, result: { sessions: [], phase: 'pending' } }),
      },
    );
    loop.on_data('{"jsonrpc":"2.0","id":1,"method":"sessions.list"}\n');
    await wait_for(() => fatals.length === 1 && logs.length === 1, 'async write failure');
    const first = fatals[0];
    assert.match(first instanceof Error ? first.message : String(first), /EPIPE/);
    assert.equal(logs.length, 1);
    assert.equal((logs[0] ?? '').startsWith('session reply failed: '), true);
  });
});
