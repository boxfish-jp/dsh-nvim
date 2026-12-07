import { describe, it } from 'node:test';
import assert from 'node:assert/strict';
import { open_socket, socket_headers, to_socket_url, type SocketEvents } from '../../src/transport/socket.ts';

const fake_factory = (): {
  readonly events: Map<string, (() => void)[]>;
  readonly state: { closed: number };
  readonly factory: (url: string, options: { readonly headers: Record<string, string> }) => SocketEvents;
} => {
  const events = new Map<string, (() => void)[]>();
  const state = { closed: 0 };
  return {
    events,
    state,
    factory: () => ({
      on: (event, listener) => {
        events.set(event, [...(events.get(event) ?? []), listener]);
      },
      close: () => {
        state.closed += 1;
      },
    }),
  };
};

const emit = (events: Map<string, (() => void)[]>, event: string): void => {
  for (const listener of events.get(event) ?? []) listener();
};

describe('to_socket_url', () => {
  it('httpをwsに変える', () => {
    assert.equal(to_socket_url('http://127.0.0.1:3080/api/remote.mux'), 'ws://127.0.0.1:3080/api/remote.mux');
  });

  it('httpsをwssに変える', () => {
    assert.equal(to_socket_url('https://example.invalid/api/remote.mux'), 'wss://example.invalid/api/remote.mux');
  });

  it('queryを落とす', () => {
    assert.equal(to_socket_url('http://127.0.0.1:3080/api/remote.mux?token=secret'), 'ws://127.0.0.1:3080/api/remote.mux');
  });

  it('fragmentを落とす', () => {
    assert.equal(to_socket_url('http://127.0.0.1:3080/api/remote.mux#top'), 'ws://127.0.0.1:3080/api/remote.mux');
  });

  it('http系以外でTypeErrorを投げる', () => {
    assert.throws(() => to_socket_url('ws://127.0.0.1:3080/x'), TypeError);
  });

  it('URLでない入力でTypeErrorを投げる', () => {
    assert.throws(() => to_socket_url('not a url'), TypeError);
  });
});

describe('socket_headers', () => {
  it('cookieを載せる', () => {
    assert.deepEqual(socket_headers('sid=xyz'), { headers: { cookie: 'sid=xyz' } });
  });
});

describe('open_socket', () => {
  it('ws化したURLとcookieを工場に渡す', () => {
    const seen: { url: string; cookie: string }[] = [];
    open_socket('http://127.0.0.1:3080/api/remote.mux', 'sid=xyz', (url, options) => {
      seen.push({ url, cookie: options.headers['cookie'] ?? '' });
      return fake_factory().factory(url, options);
    });
    assert.deepEqual(seen, [{ url: 'ws://127.0.0.1:3080/api/remote.mux', cookie: 'sid=xyz' }]);
  });

  it('query付きURLのqueryを工場に渡さない', () => {
    const seen: string[] = [];
    open_socket('http://127.0.0.1:3080/api/remote.mux?token=secret', 'sid=xyz', (url, options) => {
      seen.push(url);
      return fake_factory().factory(url, options);
    });
    assert.deepEqual(seen, ['ws://127.0.0.1:3080/api/remote.mux']);
  });

  it('開始時はconnectingを返す', () => {
    const double = fake_factory();
    const handle = open_socket('http://127.0.0.1:3080/api/remote.mux', 'sid=xyz', double.factory);
    assert.equal(handle.status(), 'connecting');
  });

  it('openで開く', () => {
    const double = fake_factory();
    const handle = open_socket('http://127.0.0.1:3080/api/remote.mux', 'sid=xyz', double.factory);
    emit(double.events, 'open');
    assert.equal(handle.status(), 'open');
  });

  it('closeで閉じて工場を閉じる', () => {
    const double = fake_factory();
    const made: SocketEvents[] = [];
    const handle = open_socket('http://127.0.0.1:3080/api/remote.mux', 'sid=xyz', (url, options) => {
      const socket = double.factory(url, options);
      made.push(socket);
      return socket;
    });
    emit(double.events, 'open');
    handle.close();
    assert.equal(handle.status(), 'closed');
    assert.equal(double.state.closed, 1);
    assert.equal(handle.socket, made[0]);
  });

  it('closeイベントで閉じる', () => {
    const double = fake_factory();
    const handle = open_socket('http://127.0.0.1:3080/api/remote.mux', 'sid=xyz', double.factory);
    emit(double.events, 'close');
    assert.equal(handle.status(), 'closed');
  });

  it('errorイベントで閉じる', () => {
    const double = fake_factory();
    const handle = open_socket('http://127.0.0.1:3080/api/remote.mux', 'sid=xyz', double.factory);
    emit(double.events, 'error');
    assert.equal(handle.status(), 'closed');
  });

  it('errorイベントで下層を閉じる', () => {
    const double = fake_factory();
    const handle = open_socket('http://127.0.0.1:3080/api/remote.mux', 'sid=xyz', double.factory);
    emit(double.events, 'error');
    assert.equal(handle.status(), 'closed');
    assert.equal(double.state.closed, 1);
  });

  it('open後のerrorで下層を1回だけ閉じる', () => {
    const double = fake_factory();
    const handle = open_socket('http://127.0.0.1:3080/api/remote.mux', 'sid=xyz', double.factory);
    emit(double.events, 'open');
    emit(double.events, 'error');
    emit(double.events, 'error');
    assert.equal(handle.status(), 'closed');
    assert.equal(double.state.closed, 1);
  });

  it('open後のcloseで下層を1回だけ閉じる', () => {
    const double = fake_factory();
    const handle = open_socket('http://127.0.0.1:3080/api/remote.mux', 'sid=xyz', double.factory);
    emit(double.events, 'open');
    emit(double.events, 'close');
    emit(double.events, 'close');
    assert.equal(handle.status(), 'closed');
    assert.equal(double.state.closed, 1);
  });

  it('closeイベント後のopenで開かない', () => {
    const double = fake_factory();
    const handle = open_socket('http://127.0.0.1:3080/api/remote.mux', 'sid=xyz', double.factory);
    emit(double.events, 'close');
    emit(double.events, 'open');
    assert.equal(handle.status(), 'closed');
    assert.equal(double.state.closed, 1);
  });

  it('二重errorで下層を1回だけ閉じる', () => {
    const double = fake_factory();
    const handle = open_socket('http://127.0.0.1:3080/api/remote.mux', 'sid=xyz', double.factory);
    emit(double.events, 'error');
    emit(double.events, 'error');
    assert.equal(handle.status(), 'closed');
    assert.equal(double.state.closed, 1);
  });

  it('close後のerrorで下層を増やさない', () => {
    const double = fake_factory();
    const handle = open_socket('http://127.0.0.1:3080/api/remote.mux', 'sid=xyz', double.factory);
    handle.close();
    emit(double.events, 'error');
    assert.equal(handle.status(), 'closed');
    assert.equal(double.state.closed, 1);
  });

  it('error後の手動closeで下層を増やさない', () => {
    const double = fake_factory();
    const handle = open_socket('http://127.0.0.1:3080/api/remote.mux', 'sid=xyz', double.factory);
    emit(double.events, 'error');
    handle.close();
    assert.equal(handle.status(), 'closed');
    assert.equal(double.state.closed, 1);
  });

  it('error後のopenで開かない', () => {
    const double = fake_factory();
    const handle = open_socket('http://127.0.0.1:3080/api/remote.mux', 'sid=xyz', double.factory);
    emit(double.events, 'error');
    emit(double.events, 'open');
    assert.equal(handle.status(), 'closed');
  });

  it('closeイベント二重で下層を1回だけ閉じる', () => {
    const double = fake_factory();
    const handle = open_socket('http://127.0.0.1:3080/api/remote.mux', 'sid=xyz', double.factory);
    emit(double.events, 'close');
    emit(double.events, 'close');
    assert.equal(handle.status(), 'closed');
    assert.equal(double.state.closed, 1);
  });

  it('errorの後のcloseで下層を増やさない', () => {
    const double = fake_factory();
    const handle = open_socket('http://127.0.0.1:3080/api/remote.mux', 'sid=xyz', double.factory);
    emit(double.events, 'error');
    emit(double.events, 'close');
    assert.equal(handle.status(), 'closed');
    assert.equal(double.state.closed, 1);
  });

  it('close二重呼び出しで下層を1回だけ閉じる', () => {
    const double = fake_factory();
    const handle = open_socket('http://127.0.0.1:3080/api/remote.mux', 'sid=xyz', double.factory);
    handle.close();
    handle.close();
    assert.equal(handle.status(), 'closed');
    assert.equal(double.state.closed, 1);
  });

  it('手動close後のcloseイベントで下層を増やさない', () => {
    const double = fake_factory();
    const handle = open_socket('http://127.0.0.1:3080/api/remote.mux', 'sid=xyz', double.factory);
    handle.close();
    emit(double.events, 'close');
    assert.equal(handle.status(), 'closed');
    assert.equal(double.state.closed, 1);
  });

  it('closeイベント後の手動closeで下層を増やさない', () => {
    const double = fake_factory();
    const handle = open_socket('http://127.0.0.1:3080/api/remote.mux', 'sid=xyz', double.factory);
    emit(double.events, 'close');
    handle.close();
    assert.equal(handle.status(), 'closed');
    assert.equal(double.state.closed, 1);
  });

  it('閉じた後にopenが来ても開かない', () => {
    const double = fake_factory();
    const handle = open_socket('http://127.0.0.1:3080/api/remote.mux', 'sid=xyz', double.factory);
    handle.close();
    emit(double.events, 'open');
    assert.equal(handle.status(), 'closed');
  });

  it('不正URLを伝える', () => {
    assert.throws(() => open_socket('ws://127.0.0.1:3080/x', 'sid=xyz', fake_factory().factory), TypeError);
  });

  it('工場の失敗を伝える', () => {
    assert.throws(
      () => open_socket('http://127.0.0.1:3080/api/remote.mux', 'sid=xyz', () => {
        throw new Error('down');
      }),
      /down/,
    );
  });
});
