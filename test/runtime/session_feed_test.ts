import { describe, it } from 'node:test';
import assert from 'node:assert/strict';
import type { SessionEventLikeEntry } from '@deepseek-ai/dsh-api-session-controller/client';
import type { SessionItemsParams } from '../../src/wire/protocol.ts';
import { create_session_feed } from '../../src/runtime/session_feed.ts';
import {
  assistant_event,
  durable,
  live_chunk,
  text_block,
  tool_call_event,
  tool_result_event,
  turn_start,
  user_event,
} from '../support/events.ts';

const source_with = (entries: readonly SessionEventLikeEntry[], revision = 1) => {
  let entries_value = entries;
  let revision_value = revision;
  const listeners = new Set<() => void>();
  return {
    source: {
      getSnapshot: () => ({ entries: entries_value, hasMore: false, revision: revision_value }),
      subscribe: (listener: () => void) => {
        listeners.add(listener);
        return () => {
          listeners.delete(listener);
        };
      },
    },
    publish: (next: readonly SessionEventLikeEntry[], next_revision: number) => {
      entries_value = next;
      revision_value = next_revision;
      for (const listener of [...listeners]) listener();
    },
    count: () => listeners.size,
  };
};

describe('create_session_feedの初期読み', () => {
  it('初回窓を投影する', () => {
    const entries = [durable(turn_start(1, 0)), durable(user_event(2, 'hi'))];
    const { source } = source_with(entries, 7);
    const seen: SessionItemsParams[] = [];
    const feed = create_session_feed('s1', source, (params) => {
      seen.push(params);
    });
    const read = feed.read();
    assert.equal(read.revision, 7);
    assert.deepEqual(read.items, [{ kind: 'user', id: 'e2', seq: 2, text: 'hi' }]);
    assert.deepEqual(seen, []);
    feed.dispose();
  });
});

describe('create_session_feedの追従', () => {
  it('末尾追加をappendで送る', () => {
    const base = [durable(turn_start(1, 0)), durable(user_event(2, 'hi'))];
    const feeder = source_with(base, 1);
    const seen: SessionItemsParams[] = [];
    const feed = create_session_feed('s1', feeder.source, (params) => {
      seen.push(params);
    });
    feed.read();
    feeder.publish([...base, durable(assistant_event(3, [text_block('yo')]))], 2);
    assert.equal(seen.length, 1);
    const first = seen[0];
    assert.ok(first !== undefined);
    assert.equal(first.sessionId, 's1');
    assert.equal(first.revision, 2);
    assert.equal(first.change.kind, 'append');
    assert.equal(first.change.kind === 'append' && first.change.items.length, 1);
    feed.dispose();
  });

  it('行の無い先頭追加は空のappendで送る', () => {
    const base = [durable(user_event(2, 'hi'))];
    const feeder = source_with(base, 1);
    const seen: SessionItemsParams[] = [];
    const feed = create_session_feed('s1', feeder.source, (params) => {
      seen.push(params);
    });
    feed.read();
    feeder.publish([durable(turn_start(1, 0)), ...base], 2);
    assert.equal(seen.length, 1);
    assert.deepEqual(seen[0]?.change, { kind: 'append', items: [] });
    feed.dispose();
  });

  it('行の増える先頭追加をreplaceで送る', () => {
    const base = [durable(user_event(2, 'hi'))];
    const feeder = source_with(base, 1);
    const seen: SessionItemsParams[] = [];
    const feed = create_session_feed('s1', feeder.source, (params) => {
      seen.push(params);
    });
    feed.read();
    feeder.publish([durable(user_event(1, 'old')), ...base], 2);
    assert.equal(seen.length, 1);
    assert.equal(seen[0]?.change.kind, 'replace');
    feed.dispose();
  });

  it('確定でlive行を落とす', () => {
    const base = [
      durable(turn_start(1, 0)),
      live_chunk(2.5, 'a1', { type: 'text-delta', index: 0, text: 'half' }),
    ];
    const feeder = source_with(base, 1);
    const seen: SessionItemsParams[] = [];
    const feed = create_session_feed('s1', feeder.source, (params) => {
      seen.push(params);
    });
    feed.read();
    feeder.publish(
      [durable(turn_start(1, 0)), durable(assistant_event(3, [text_block('half done')]))],
      2,
    );
    assert.equal(seen.length, 1);
    assert.equal(seen[0]?.change.kind, 'replace');
    feed.dispose();
  });

  it('変化が無くても版を送る', () => {
    const base = [durable(user_event(2, 'hi'))];
    const feeder = source_with(base, 1);
    const seen: SessionItemsParams[] = [];
    const feed = create_session_feed('s1', feeder.source, (params) => {
      seen.push(params);
    });
    feed.read();
    feeder.publish([...base], 2);
    assert.equal(seen.length, 1);
    assert.equal(seen[0]?.revision, 2);
    assert.deepEqual(seen[0]?.change, { kind: 'append', items: [] });
    feed.dispose();
  });

  it('破棄後は送らない', () => {
    const base = [durable(user_event(2, 'hi'))];
    const feeder = source_with(base, 1);
    const seen: SessionItemsParams[] = [];
    const feed = create_session_feed('s1', feeder.source, (params) => {
      seen.push(params);
    });
    assert.equal(feeder.count(), 1);
    feed.dispose();
    assert.equal(feeder.count(), 0);
    feeder.publish([...base, durable(assistant_event(3, [text_block('yo')]))], 2);
    assert.deepEqual(seen, []);
  });

  it('tool結果の確定をreplaceで送る', () => {
    const base = [durable(tool_call_event(4, 'c1', 'bash', '{}'))];
    const feeder = source_with(base, 1);
    const seen: SessionItemsParams[] = [];
    const feed = create_session_feed('s1', feeder.source, (params) => {
      seen.push(params);
    });
    feed.read();
    feeder.publish([...base, durable(tool_result_event(5, 'c1', 'out'))], 2);
    assert.equal(seen.length, 1);
    assert.equal(seen[0]?.change.kind, 'replace');
    const items = seen[0]?.change.kind === 'replace' ? seen[0]?.change.items : [];
    assert.equal(items?.length, 1);
    assert.equal(items?.[0]?.kind, 'tool');
    feed.dispose();
  });
});

describe('create_session_feedの遅延読み', () => {
  it('構築時には窓を読まない', () => {
    let calls = 0;
    const source = {
      getSnapshot: () => {
        calls += 1;
        return { entries: [], hasMore: false, revision: 1 };
      },
      subscribe: (_listener: () => void) => () => {},
    };
    const seen: SessionItemsParams[] = [];
    const feed = create_session_feed('s1', source, (params) => {
      seen.push(params);
    });
    assert.equal(calls, 0);
    const read = feed.read();
    assert.equal(calls, 1);
    assert.deepEqual(read.items, []);
    feed.dispose();
  });

  it('初回通知の前は全体を追加で送る', () => {
    const feeder = source_with([], 1);
    const seen: SessionItemsParams[] = [];
    const feed = create_session_feed('s1', feeder.source, (params) => {
      seen.push(params);
    });
    feeder.publish([durable(user_event(2, 'hi'))], 2);
    assert.equal(seen.length, 1);
    assert.deepEqual(seen[0]?.change, {
      kind: 'append',
      items: [{ kind: 'user', id: 'e2', seq: 2, text: 'hi' }],
    });
    feed.dispose();
  });
});
