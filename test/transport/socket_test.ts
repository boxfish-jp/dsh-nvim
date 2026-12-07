import { describe, it } from 'node:test';
import assert from 'node:assert/strict';
import { open_socket, socket_headers, to_socket_url } from '../../src/transport/socket.ts';

describe('to_socket_url', () => {
  it('httpをwsに変える', () => {
    assert.equal(to_socket_url('http://127.0.0.1:3080/api/remote.mux'), 'ws://127.0.0.1:3080/api/remote.mux');
  });

  it('httpsをwssに変える', () => {
    assert.equal(to_socket_url('https://example.invalid/api/remote.mux'), 'wss://example.invalid/api/remote.mux');
  });

  it('http系以外でTypeErrorを投げる', () => {
    assert.throws(() => to_socket_url('ws://127.0.0.1:3080/x'), TypeError);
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
      return undefined;
    });
    assert.deepEqual(seen, [{ url: 'ws://127.0.0.1:3080/api/remote.mux', cookie: 'sid=xyz' }]);
  });
});
