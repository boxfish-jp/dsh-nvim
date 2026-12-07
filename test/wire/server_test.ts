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

describe('handle_hello', () => {
  it('helloに版と橋名を返す', () => {
    const reply = handle_message(make_request(1, 'hello', { client: 'dsh-nvim', version: 1 }), context());
    assert.deepEqual(reply, {
      kind: 'response',
      id: 1,
      result: { bridge: '0.1.0', dsh: '0.2.2-rc.5', version: 1 },
    });
  });

  it('版違いにversion_mismatchを返す', () => {
    const reply = handle_message(make_request(2, 'hello', { client: 'dsh-nvim', version: 9 }), context());
    assert.deepEqual(reply, {
      kind: 'response',
      id: 2,
      error: { code: ERROR_CODES.version_mismatch, message: 'unsupported wire version 9' },
    });
  });

  it('helloのparams欠如にinvalid_paramsを返す', () => {
    const reply = handle_message(make_request(3, 'hello'), context());
    assert.equal(reply?.kind, 'response');
    assert.equal(reply?.kind === 'response' && 'error' in reply ? reply.error.code : undefined, ERROR_CODES.invalid_params);
  });

  it('helloのparams型違いにinvalid_paramsを返す', () => {
    const reply = handle_message(make_request(3, 'hello', { client: 42, version: 1 }), context());
    assert.equal(reply?.kind, 'response');
    assert.equal(reply?.kind === 'response' && 'error' in reply ? reply.error.code : undefined, ERROR_CODES.invalid_params);
  });
});

describe('handle_shutdown', () => {
  it('shutdownにackを返す', () => {
    const reply = handle_message(make_request(4, 'shutdown'), context());
    assert.deepEqual(reply, { kind: 'response', id: 4, result: { ok: true } });
  });

  it('shutdownで閉じない', () => {
    let closed = 0;
    handle_message(
      make_request(4, 'shutdown'),
      context({ on_shutdown: () => { closed += 1; } }),
    );
    assert.equal(closed, 0);
  });
});

describe('handle_unknown', () => {
  it('未知methodにmethod_not_foundを返す', () => {
    const reply = handle_message(make_request(5, 'future.method'), context());
    assert.deepEqual(reply, {
      kind: 'response',
      id: 5,
      error: { code: ERROR_CODES.method_not_found, message: 'unknown method future.method' },
    });
  });
});

describe('handle_needs_session', () => {
  it('接続が必要なmethodにsession_requiredを返す', () => {
    const reply = handle_message(make_request(6, 'sessions.list'), context());
    assert.deepEqual(reply, {
      kind: 'response',
      id: 6,
      error: { code: ERROR_CODES.session_required, message: 'method sessions.list needs a live session' },
    });
  });

  it('session_requiredはmethod_not_foundと別の符号にする', () => {
    assert.notEqual(ERROR_CODES.session_required, ERROR_CODES.method_not_found);
  });
});

describe('handle_notification', () => {
  it('notificationに応答しない', () => {
    assert.equal(handle_message(make_notification('session.items', { a: 1 }), context()), undefined);
  });

  it('response種別の入力に応答しない', () => {
    assert.equal(handle_message(make_response(7, { ok: true }), context()), undefined);
  });
});
