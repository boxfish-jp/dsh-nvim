import { describe, it } from 'node:test';
import assert from 'node:assert/strict';
import { create_loop } from '../../src/main.ts';

const harness = (): {
  readonly out: string[];
  readonly logs: string[];
  readonly state: { closed: number };
  readonly loop: ReturnType<typeof create_loop>;
} => {
  const out: string[] = [];
  const logs: string[] = [];
  const state = { closed: 0 };
  const loop = create_loop(
    (line) => out.push(line),
    { bridge: '0.1.0', dsh: '0.2.2-rc.5', on_shutdown: () => { state.closed += 1; } },
    (line) => logs.push(line),
  );
  return { out, logs, state, loop };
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

  it('不正行を捨てて次を処理する', () => {
    const h = harness();
    h.loop.on_data('not json\n{"jsonrpc":"2.0","id":3,"method":"hello","params":{"client":"c","version":1}}\n');
    assert.equal(h.out.length, 1);
    assert.equal(h.logs.length, 1);
  });

  it('封筒不正を捨てて次を処理する', () => {
    const h = harness();
    h.loop.on_data('{"id":4}\n{"jsonrpc":"2.0","id":5,"method":"hello","params":{"client":"c","version":1}}\n');
    assert.equal(h.out.length, 1);
    assert.equal(h.logs.length, 1);
  });

  it('shutdownで閉じる', () => {
    const h = harness();
    h.loop.on_data('{"jsonrpc":"2.0","id":6,"method":"shutdown"}\n');
    assert.equal(h.state.closed, 1);
    assert.equal(h.out.length, 1);
  });

  it('on_endで残余を流す', () => {
    const h = harness();
    h.loop.on_data('{"jsonrpc":"2.0","id":7,"method":"hello","params":{"client":"c","version":1}}');
    h.loop.on_end();
    assert.equal(h.out.length, 1);
  });
});
