import { describe, it } from 'node:test';
import assert from 'node:assert/strict';
import { ERROR_CODES, make_notification, make_request, make_response } from '../../src/wire/protocol.ts';
import { handle_message, type ServerContext } from '../../src/wire/server.ts';

const context = (overrides?: Partial<ServerContext>): ServerContext => ({
  bridge: '0.1.0',
  dsh: '0.2.2-rc.5',
  on_shutdown: () => undefined,
  ...overrides,
});

describe('handle_message', () => {
  it('helloに版と橋名を返す', async () => {
    const reply = await handle_message(make_request(1, 'hello', { client: 'dsh-nvim', version: 1 }), context());
    assert.deepEqual(reply, {
      kind: 'response',
      id: 1,
      result: { bridge: '0.1.0', dsh: '0.2.2-rc.5', version: 1 },
    });
  });

  it('helloの版違いにversion_mismatchを返す', async () => {
    const reply = await handle_message(make_request(2, 'hello', { client: 'dsh-nvim', version: 9 }), context());
    assert.deepEqual(reply, {
      kind: 'response',
      id: 2,
      error: { code: ERROR_CODES.version_mismatch, message: 'unsupported wire version 9' },
    });
  });

  it('helloのparams欠如にinvalid_paramsを返す', async () => {
    const reply = await handle_message(make_request(3, 'hello'), context());
    assert.equal(reply?.kind, 'response');
    assert.equal(reply?.kind === 'response' && 'error' in reply ? reply.error.code : undefined, ERROR_CODES.invalid_params);
  });

  it('helloのparams型違いにinvalid_paramsを返す', async () => {
    const reply = await handle_message(make_request(3, 'hello', { client: 42, version: 1 }), context());
    assert.equal(reply?.kind, 'response');
    assert.equal(reply?.kind === 'response' && 'error' in reply ? reply.error.code : undefined, ERROR_CODES.invalid_params);
  });

  it('shutdownにackを返す', async () => {
    const reply = await handle_message(make_request(4, 'shutdown'), context());
    assert.deepEqual(reply, { kind: 'response', id: 4, result: { ok: true } });
  });

  it('shutdownで閉じない', async () => {
    let closed = 0;
    handle_message(
      make_request(4, 'shutdown'),
      context({ on_shutdown: () => { closed += 1; } }),
    );
    assert.equal(closed, 0);
  });

  it('未知methodにmethod_not_foundを返す', async () => {
    const reply = await handle_message(make_request(5, 'future.method'), context());
    assert.deepEqual(reply, {
      kind: 'response',
      id: 5,
      error: { code: ERROR_CODES.method_not_found, message: 'unknown method future.method' },
    });
  });

  it('接続が必要なmethodにsession_requiredを返す', async () => {
    const reply = await handle_message(make_request(6, 'sessions.list'), context());
    assert.deepEqual(reply, {
      kind: 'response',
      id: 6,
      error: { code: ERROR_CODES.session_required, message: 'method sessions.list needs a live session' },
    });
  });

  it('session_requiredはmethod_not_foundと別の符号にする', () => {
    assert.notEqual(ERROR_CODES.session_required, ERROR_CODES.method_not_found);
  });

  it('表があるmethodは委譲する', async () => {
    const reply = await handle_message(
      make_request(6, 'sessions.list', undefined),
      context(),
      { 'sessions.list': async (id) => make_response(id, { sessions: [], phase: 'pending' }) },
    );
    assert.deepEqual(reply, {
      kind: 'response',
      id: 6,
      result: { sessions: [], phase: 'pending' },
    });
  });

  it('表にない既知methodはsession_requiredにする', async () => {
    const reply = await handle_message(
      make_request(6, 'sessions.list', undefined),
      context(),
      {},
    );
    assert.deepEqual(reply, {
      kind: 'response',
      id: 6,
      error: { code: ERROR_CODES.session_required, message: 'method sessions.list needs a live session' },
    });
  });

  it('委譲の失敗はinternal_errorにする', async () => {
    const reply = await handle_message(
      make_request(6, 'sessions.list', undefined),
      context(),
      {
        'sessions.list': async () => {
          throw new Error('broken handler');
        },
      },
    );
    assert.ok(reply);
    assert.equal(reply.kind, 'response');
    const failure = reply.kind === 'response' && 'error' in reply ? reply.error : undefined;
    assert.ok(failure !== undefined);
    assert.equal(failure.code, ERROR_CODES.internal_error);
    assert.equal(failure.message.startsWith('session handler failed: '), true);
    assert.equal(failure.message.includes('broken handler'), true);
  });

  it('委譲の失敗文を秘匿して返す', async () => {
    const reply = await handle_message(
      make_request(6, 'sessions.list', undefined),
      context(),
      {
        'sessions.list': async () => {
          throw new Error('fetch http://example.invalid/?token=leaked failed');
        },
      },
    );
    assert.ok(reply);
    assert.equal(reply.kind, 'response');
    const failure = reply.kind === 'response' && 'error' in reply ? reply.error : undefined;
    assert.ok(failure !== undefined);
    assert.equal(failure.code, ERROR_CODES.internal_error);
    assert.equal(failure.message.includes('leaked'), false);
    assert.equal(failure.message.includes('[redacted]'), true);
  });

  it('同期の失敗はinternal_errorにする', async () => {
    const reply = await handle_message(
      make_request(6, 'sessions.list', undefined),
      context(),
      {
        'sessions.list': (): Promise<never> => {
          throw new Error('sync broken');
        },
      },
    );
    assert.ok(reply);
    assert.equal(reply.kind, 'response');
    const failure = reply.kind === 'response' && 'error' in reply ? reply.error : undefined;
    assert.ok(failure !== undefined);
    assert.equal(failure.code, ERROR_CODES.internal_error);
    assert.equal(failure.message.startsWith('session handler failed: '), true);
    assert.equal(failure.message.includes('sync broken'), true);
  });

  it('notificationに応答しない', () => {
    assert.equal(handle_message(make_notification('session.items', { a: 1 }), context()), undefined);
  });

  it('response種別の入力に応答しない', () => {
    assert.equal(handle_message(make_response(7, { ok: true }), context()), undefined);
  });
});
