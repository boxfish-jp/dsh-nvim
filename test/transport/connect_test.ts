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

  it('末尾スラッシュ付きoriginを正規化する', () => {
    const url = build_connect_url({ origin: 'http://127.0.0.1:3080/', token: 'abc123' });
    assert.equal(url, 'http://127.0.0.1:3080/connect?token=abc123&interactions=answer');
  });

  it('空tokenでTypeErrorを投げる', () => {
    assert.throws(() => build_connect_url({ origin: 'http://127.0.0.1:3080', token: '' }), TypeError);
  });

  it('originでない入力でTypeErrorを投げる', () => {
    assert.throws(() => build_connect_url({ origin: 'not a url', token: 'abc123' }), TypeError);
  });
});

describe('redact_url', () => {
  it('token値を隠す', () => {
    const redacted = redact_url('http://127.0.0.1:3080/connect?token=secret123&interactions=answer');
    assert.equal(redacted.includes('secret123'), false);
    assert.equal(redacted, 'http://127.0.0.1:3080/connect?token=[redacted]&interactions=answer');
  });

  it('複数のtokenをすべて隠す', () => {
    const redacted = redact_url('http://127.0.0.1:3080/x?token=one&next=1&token=two');
    assert.equal(redacted.includes('one'), false);
    assert.equal(redacted.includes('two'), false);
    assert.equal(redacted, 'http://127.0.0.1:3080/x?token=[redacted]&next=1&token=[redacted]');
  });

  it('fragment内のtokenを隠す', () => {
    const redacted = redact_url('http://127.0.0.1:3080/x#token=shard');
    assert.equal(redacted.includes('shard'), false);
    assert.equal(redacted, 'http://127.0.0.1:3080/x#token=[redacted]');
  });

  it('tokenがない行は変えない', () => {
    assert.equal(redact_url('http://127.0.0.1:3080/sessions'), 'http://127.0.0.1:3080/sessions');
  });
});

describe('exchange_cookie', () => {
  it('set-cookieから対を束ねて返す', async () => {
    const cookie = await exchange_cookie(
      async () => ({ headers: { getSetCookie: () => ['sid=xyz; Path=/; HttpOnly', 'theme=dark; Path=/'] } }),
      { origin: 'http://127.0.0.1:3080', token: 't' },
    );
    assert.equal(cookie, 'sid=xyz; theme=dark');
  });

  it('endpointからconnect先を組み立てる', async () => {
    const seen: string[] = [];
    await exchange_cookie(
      async (url) => {
        seen.push(url);
        return { headers: { getSetCookie: () => ['sid=xyz; Path=/'] } };
      },
      { origin: 'http://127.0.0.1:3080/', token: 'abc123' },
    );
    assert.deepEqual(seen, ['http://127.0.0.1:3080/connect?token=abc123&interactions=answer']);
  });

  it('属性だけの行を落とす', async () => {
    const cookie = await exchange_cookie(
      async () => ({ headers: { getSetCookie: () => ['; Path=/', 'sid=xyz; Path=/'] } }),
      { origin: 'http://example.invalid', token: 't' },
    );
    assert.equal(cookie, 'sid=xyz');
  });

  it('cookieがない応答で投げる', async () => {
    await assert.rejects(
      exchange_cookie(async () => ({ headers: { getSetCookie: () => [] } }), { origin: 'http://example.invalid', token: 't' }),
      /no cookie/,
    );
  });

  it('交換失敗の文言と原因にtokenを含めない', async () => {
    const failure = await exchange_cookie(
      async () => {
        throw new Error('fetch http://example.invalid/connect?token=leaked failed');
      },
      { origin: 'http://example.invalid', token: 'leaked' },
    ).then(
      () => undefined,
      (cause: unknown) => cause,
    );
    assert.ok(failure instanceof Error);
    assert.equal(failure.message.includes('leaked'), false);
    assert.equal(String(failure.cause).includes('leaked'), false);
  });

  it('交換失敗の原因を等価に残す', async () => {
    const root = new Error('down');
    const failure = await exchange_cookie(
      async () => {
        throw root;
      },
      { origin: 'http://example.invalid', token: 'leaked' },
    ).then(
      () => undefined,
      (cause: unknown) => cause,
    );
    assert.ok(failure instanceof Error);
    const inner = failure.cause;
    assert.ok(inner instanceof Error);
    assert.notEqual(inner, root);
    assert.equal(inner.message, 'down');
  });

  it('原因連鎖の内側のtokenを隠す', async () => {
    const failure = await exchange_cookie(
      async () => {
        throw new Error('outer', { cause: new Error('get http://example.invalid/connect?token=leaked failed') });
      },
      { origin: 'http://example.invalid', token: 'leaked' },
    ).then(
      () => undefined,
      (cause: unknown) => cause,
    );
    assert.ok(failure instanceof Error);
    assert.equal(String(failure.cause).includes('leaked'), false);
  });

  it('Errorでない原因はそのまま残す', async () => {
    const failure = await exchange_cookie(
      async () => {
        throw 'plain';
      },
      { origin: 'http://example.invalid', token: 'leaked' },
    ).then(
      () => undefined,
      (cause: unknown) => cause,
    );
    assert.ok(failure instanceof Error);
    assert.equal(failure.cause, 'plain');
  });

  it('空tokenでTypeErrorを投げる', async () => {
    await assert.rejects(
      exchange_cookie(async () => ({ headers: { getSetCookie: () => [] } }), { origin: 'http://example.invalid', token: '' }),
      TypeError,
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

  it('同一originの絶対URLにcookieを付ける', async () => {
    const seen: { url: string; cookie: string }[] = [];
    const get = fetch_with_cookie(
      async (url, init) => {
        seen.push({ url: url.toString(), cookie: init.headers['cookie'] ?? '' });
        return undefined;
      },
      'http://127.0.0.1:3080',
      'sid=xyz',
    );
    await get('http://127.0.0.1:3080/api/session/list');
    assert.deepEqual(seen, [{ url: 'http://127.0.0.1:3080/api/session/list', cookie: 'sid=xyz' }]);
  });

  it('別originの絶対URLでTypeErrorを投げる', async () => {
    const get = fetch_with_cookie(
      async () => undefined,
      'http://127.0.0.1:3080',
      'sid=xyz',
    );
    await assert.rejects(get('https://example.invalid/api/session/list'), TypeError);
  });

  it('fetchの拒否を伝える', async () => {
    const get = fetch_with_cookie(
      async () => {
        throw new Error('down');
      },
      'http://127.0.0.1:3080',
      'sid=xyz',
    );
    await assert.rejects(get('/api/session/list'), /down/);
  });
});
