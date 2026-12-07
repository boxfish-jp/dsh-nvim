import { describe, it } from 'node:test';
import assert from 'node:assert/strict';
import { build_connect_url, exchange_cookie, fetch_with_cookie, parse_token_url, redact_url } from '../../src/transport/connect.ts';

describe('parse_token_url', () => {
  it('token付きURLからoriginとtokenを読む', () => {
    const endpoint = parse_token_url('http://127.0.0.1:3080/?token=abc123');
    assert.deepEqual(endpoint, { origin: 'http://127.0.0.1:3080', token: 'abc123' });
  });

  it('tokenがないURLでTypeErrorを投げる', () => {
    assert.throws(() => parse_token_url('http://127.0.0.1:3080/'), TypeError);
  });

  it('空tokenでTypeErrorを投げる', () => {
    assert.throws(() => parse_token_url('http://127.0.0.1:3080/?token='), TypeError);
  });

  it('URLでない入力でTypeErrorを投げる', () => {
    assert.throws(() => parse_token_url('not a url'), TypeError);
  });
});

describe('build_connect_url', () => {
  it('interactions=answer付きのconnect先を作る', () => {
    const url = build_connect_url({ origin: 'http://127.0.0.1:3080', token: 'abc123' });
    assert.equal(url, 'http://127.0.0.1:3080/connect?token=abc123&interactions=answer');
  });

  it('tokenをエンコードする', () => {
    const url = build_connect_url({ origin: 'http://127.0.0.1:3080', token: 'a&b=c' });
    assert.equal(url, 'http://127.0.0.1:3080/connect?token=a%26b%3Dc&interactions=answer');
  });
});

describe('redact_url', () => {
  it('token値を隠す', () => {
    const redacted = redact_url('http://127.0.0.1:3080/connect?token=secret123&interactions=answer');
    assert.equal(redacted.includes('secret123'), false);
    assert.equal(redacted, 'http://127.0.0.1:3080/connect?token=[redacted]&interactions=answer');
  });

  it('tokenがない行は変えない', () => {
    assert.equal(redact_url('http://127.0.0.1:3080/sessions'), 'http://127.0.0.1:3080/sessions');
  });
});

describe('exchange_cookie', () => {
  it('set-cookieから対を束ねて返す', async () => {
    const cookie = await exchange_cookie(
      async () => ({ headers: { getSetCookie: () => ['sid=xyz; Path=/; HttpOnly', 'theme=dark; Path=/'] } }),
      'http://127.0.0.1:3080/connect?token=t&interactions=answer',
    );
    assert.equal(cookie, 'sid=xyz; theme=dark');
  });

  it('属性だけの行を落とす', async () => {
    const cookie = await exchange_cookie(
      async () => ({ headers: { getSetCookie: () => ['; Path=/', 'sid=xyz; Path=/'] } }),
      'http://example.invalid/connect',
    );
    assert.equal(cookie, 'sid=xyz');
  });

  it('cookieがない応答で投げる', async () => {
    await assert.rejects(
      exchange_cookie(async () => ({ headers: { getSetCookie: () => [] } }), 'http://example.invalid/connect'),
      /no cookie/,
    );
  });
});

describe('fetch_with_cookie', () => {
  it('baseに対する相対解決とcookie付与ができる', async () => {
    const seen: { url: string; cookie: string }[] = [];
    const get = fetch_with_cookie(
      async (url, init) => {
        seen.push({ url: url.toString(), cookie: init.headers['cookie'] ?? '' });
        return undefined;
      },
      'http://127.0.0.1:3080',
      'sid=xyz',
    );
    await get('/api/session/list');
    assert.deepEqual(seen, [{ url: 'http://127.0.0.1:3080/api/session/list', cookie: 'sid=xyz' }]);
  });
});
