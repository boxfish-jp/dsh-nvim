import { describe, it } from 'vitest'
import assert from 'node:assert/strict'
import {
  ERROR_CODES,
  is_interaction_respond_params,
  is_items_change,
  is_known_method,
  is_record,
  is_transcript_item,
  is_wire_id,
  make_ack,
  make_error_response,
  make_notification,
  make_request,
  make_response,
  negotiate_hello,
  parse_message,
} from '../../src/wire/protocol.ts'

describe('parse_message', () => {
  it('requestのenvelopeを解釈する', () => {
    const outcome = parse_message({ jsonrpc: '2.0', id: 1, method: 'sessions.list' })
    assert.equal(outcome.ok, true)
    assert.deepEqual(outcome.ok ? outcome.message : undefined, { kind: 'request', id: 1, method: 'sessions.list' })
  })

  it('未知methodのrequestを落とさず保持する', () => {
    const outcome = parse_message({ jsonrpc: '2.0', id: 7, method: 'future.method', params: { a: 1 } })
    assert.equal(outcome.ok, true)
    assert.equal(outcome.ok && outcome.message.kind === 'request' ? outcome.message.method : undefined, 'future.method')
  })

  it('idなしのenvelopeをnotificationにする', () => {
    const outcome = parse_message({ jsonrpc: '2.0', method: 'session.items', params: { sessionId: 's1' } })
    assert.equal(outcome.ok, true)
    assert.deepEqual(outcome.ok ? outcome.message : undefined, {
      kind: 'notification',
      method: 'session.items',
      params: { sessionId: 's1' },
    })
  })

  it('paramsなしのrequestにparamsキーを作らない', () => {
    const request = make_request(1, 'sessions.list')
    assert.equal('params' in request, false)
    const outcome = parse_message({ jsonrpc: '2.0', id: request.id, method: request.method })
    assert.deepEqual(outcome.ok ? outcome.message : undefined, request)
  })

  it('resultのresponseを解釈する', () => {
    const outcome = parse_message({ jsonrpc: '2.0', id: 'a', result: { ok: true } })
    assert.equal(outcome.ok, true)
    assert.deepEqual(outcome.ok ? outcome.message : undefined, { kind: 'response', id: 'a', result: { ok: true } })
  })

  it('errorのresponseを解釈する', () => {
    const outcome = parse_message({
      jsonrpc: '2.0',
      id: 2,
      error: { code: ERROR_CODES.method_not_found, message: 'nope' },
    })
    assert.equal(outcome.ok, true)
    assert.deepEqual(outcome.ok ? outcome.message : undefined, {
      kind: 'response',
      id: 2,
      error: { code: ERROR_CODES.method_not_found, message: 'nope' },
    })
  })

  it('jsonrpcでないenvelopeをinvalid_requestにする', () => {
    const outcome = parse_message({ id: 1, method: 'hello' })
    assert.equal(outcome.ok, false)
    assert.equal(outcome.ok ? undefined : outcome.error.code, ERROR_CODES.invalid_request)
  })

  it('requestのidにnullが来たら境界でinvalid_requestにする', () => {
    const outcome = parse_message({ jsonrpc: '2.0', id: null, method: 'hello' })
    assert.equal(outcome.ok, false)
    assert.equal(outcome.ok ? undefined : outcome.error.code, ERROR_CODES.invalid_request)
  })

  it('responseのidにnullが来たら境界でinvalid_requestにする', () => {
    const outcome = parse_message({ jsonrpc: '2.0', id: null, result: { ok: true } })
    assert.equal(outcome.ok, false)
    assert.equal(outcome.ok ? undefined : outcome.error.code, ERROR_CODES.invalid_request)
  })

  it('resultもerrorもないresponseをinvalid_requestにする', () => {
    const outcome = parse_message({ jsonrpc: '2.0', id: 3 })
    assert.equal(outcome.ok, false)
    assert.equal(outcome.ok ? undefined : outcome.error.code, ERROR_CODES.invalid_request)
  })

  it('resultにundefined明示のresponseをinvalid_requestにする', () => {
    const outcome = parse_message({ jsonrpc: '2.0', id: 3, result: undefined })
    assert.equal(outcome.ok, false)
    assert.equal(outcome.ok ? undefined : outcome.error.code, ERROR_CODES.invalid_request)
  })

  it('errorにundefined明示のresponseをinvalid_requestにする', () => {
    const outcome = parse_message({ jsonrpc: '2.0', id: 3, error: undefined })
    assert.equal(outcome.ok, false)
    assert.equal(outcome.ok ? undefined : outcome.error.code, ERROR_CODES.invalid_request)
  })

  it('resultありerrorにundefined明示を通す', () => {
    const outcome = parse_message({ jsonrpc: '2.0', id: 3, result: null, error: undefined })
    assert.equal(outcome.ok, true)
    assert.deepEqual(outcome.ok ? outcome.message : undefined, { kind: 'response', id: 3, result: null })
  })

  it('errorありresultにundefined明示を通す', () => {
    const outcome = parse_message({
      jsonrpc: '2.0',
      id: 3,
      result: undefined,
      error: { code: ERROR_CODES.internal_error, message: 'bad' },
    })
    assert.equal(outcome.ok, true)
    assert.deepEqual(outcome.ok ? outcome.message : undefined, {
      kind: 'response',
      id: 3,
      error: { code: ERROR_CODES.internal_error, message: 'bad' },
    })
  })

  it('resultとerrorの両立をinvalid_requestにする', () => {
    const outcome = parse_message({
      jsonrpc: '2.0',
      id: 3,
      result: { ok: true },
      error: { code: ERROR_CODES.internal_error, message: 'both' },
    })
    assert.equal(outcome.ok, false)
    assert.equal(outcome.ok ? undefined : outcome.error.code, ERROR_CODES.invalid_request)
  })

  it('errorの中身不正をinvalid_requestにする', () => {
    const outcome = parse_message({ jsonrpc: '2.0', id: 3, error: { message: 'no code' } })
    assert.equal(outcome.ok, false)
    assert.equal(outcome.ok ? undefined : outcome.error.code, ERROR_CODES.invalid_request)
  })

  it('method空文字のrequestをinvalid_requestにする', () => {
    const outcome = parse_message({ jsonrpc: '2.0', id: 1, method: '' })
    assert.equal(outcome.ok, false)
    assert.equal(outcome.ok ? undefined : outcome.error.code, ERROR_CODES.invalid_request)
  })

  it('method空文字のnotificationをinvalid_requestにする', () => {
    const outcome = parse_message({ jsonrpc: '2.0', method: '' })
    assert.equal(outcome.ok, false)
    assert.equal(outcome.ok ? undefined : outcome.error.code, ERROR_CODES.invalid_request)
  })
})

describe('is_known_method', () => {
  it('既知methodを認識する', () => {
    assert.equal(is_known_method('hello'), true)
    assert.equal(is_known_method('session.open'), true)
    assert.equal(is_known_method('session.items'), true)
    assert.equal(is_known_method('activity'), true)
  })

  it('未知methodを未知にする', () => {
    assert.equal(is_known_method('future.method'), false)
  })
})

describe('is_wire_id', () => {
  it('stringとnumberを通す', () => {
    assert.equal(is_wire_id('a'), true)
    assert.equal(is_wire_id(1), true)
  })

  it('nullとobjectを落とす', () => {
    assert.equal(is_wire_id(null), false)
    assert.equal(is_wire_id({}), false)
  })
})

describe('negotiate_hello', () => {
  it('version一致でHelloResultを返す', () => {
    const outcome = negotiate_hello({ client: 'dsh-nvim', version: 2 }, { bridge: '0.1.0', dsh: '0.3.0-rc.1' })
    assert.equal(outcome.ok, true)
    assert.deepEqual(outcome.ok ? outcome.result : undefined, { bridge: '0.1.0', dsh: '0.3.0-rc.1', version: 2 })
  })

  it('version不一致でversion_mismatchを返す', () => {
    const outcome = negotiate_hello({ client: 'dsh-nvim', version: 99 }, { bridge: '0.1.0', dsh: '0.3.0-rc.1' })
    assert.equal(outcome.ok, false)
    assert.equal(outcome.ok ? undefined : outcome.error.code, ERROR_CODES.version_mismatch)
  })

  it('client空文字でinvalid_paramsを返す', () => {
    const outcome = negotiate_hello({ client: '', version: 2 }, { bridge: '0.1.0', dsh: '0.3.0-rc.1' })
    assert.equal(outcome.ok, false)
    assert.equal(outcome.ok ? undefined : outcome.error.code, ERROR_CODES.invalid_params)
  })

  it('nullのparamsでinvalid_paramsを返す', () => {
    const outcome = negotiate_hello(null, { bridge: '0.1.0', dsh: '0.3.0-rc.1' })
    assert.equal(outcome.ok, false)
    assert.equal(outcome.ok ? undefined : outcome.error.code, ERROR_CODES.invalid_params)
  })

  it('配列のparamsでinvalid_paramsを返す', () => {
    const outcome = negotiate_hello([{ client: 'dsh-nvim', version: 2 }], { bridge: '0.1.0', dsh: '0.3.0-rc.1' })
    assert.equal(outcome.ok, false)
    assert.equal(outcome.ok ? undefined : outcome.error.code, ERROR_CODES.invalid_params)
  })

  it('version非数値でinvalid_paramsを返す', () => {
    const outcome = negotiate_hello({ client: 'dsh-nvim', version: '1' }, { bridge: '0.1.0', dsh: '0.3.0-rc.1' })
    assert.equal(outcome.ok, false)
    assert.equal(outcome.ok ? undefined : outcome.error.code, ERROR_CODES.invalid_params)
  })

  it('client欠如でinvalid_paramsを返す', () => {
    const outcome = negotiate_hello({ version: 2 }, { bridge: '0.1.0', dsh: '0.3.0-rc.1' })
    assert.equal(outcome.ok, false)
    assert.equal(outcome.ok ? undefined : outcome.error.code, ERROR_CODES.invalid_params)
  })
})

describe('make_request', () => {
  it('requestを作れる', () => {
    const request = make_request(1, 'sessions.list')
    assert.deepEqual(request, { kind: 'request', id: 1, method: 'sessions.list' })
    const outcome = parse_message({ jsonrpc: '2.0', id: request.id, method: request.method })
    assert.deepEqual(outcome.ok ? outcome.message : undefined, request)
  })

  it('params付きrequestの往復で形状が一致する', () => {
    const request = make_request(1, 'session.open', { sessionId: 's1' })
    const outcome = parse_message({ jsonrpc: '2.0', id: request.id, method: request.method, params: request.params })
    assert.deepEqual(outcome.ok ? outcome.message : undefined, request)
  })

  it('不正idでTypeErrorを投げる', () => {
    assert.throws(() => Reflect.apply(make_request, undefined, [null, 'hello']), TypeError)
  })

  it('空methodでTypeErrorを投げる', () => {
    assert.throws(() => make_request(1, ''), TypeError)
  })

  it('method型不正でTypeErrorを投げる', () => {
    assert.throws(() => Reflect.apply(make_request, undefined, [1, null]), TypeError)
    assert.throws(() => Reflect.apply(make_request, undefined, [1, 42]), TypeError)
  })
})

describe('make_notification', () => {
  it('notificationを作れる', () => {
    const notification = make_notification('session.items', { sessionId: 's1' })
    assert.deepEqual(notification, { kind: 'notification', method: 'session.items', params: { sessionId: 's1' } })
    const outcome = parse_message({ jsonrpc: '2.0', method: notification.method, params: notification.params })
    assert.deepEqual(outcome.ok ? outcome.message : undefined, notification)
  })

  it('空methodでTypeErrorを投げる', () => {
    assert.throws(() => make_notification(''), TypeError)
  })

  it('method型不正でTypeErrorを投げる', () => {
    assert.throws(() => Reflect.apply(make_notification, undefined, [null]), TypeError)
    assert.throws(() => Reflect.apply(make_notification, undefined, [42]), TypeError)
  })
})

describe('make_response', () => {
  it('resultのresponseを作れる', () => {
    const response = make_response(1, { bridge: '0.1.0', dsh: '0.3.0-rc.1', version: 2 })
    const outcome = parse_message({ jsonrpc: '2.0', id: response.id, result: response.result })
    assert.equal(outcome.ok, true)
    assert.deepEqual(outcome.ok ? outcome.message : undefined, {
      kind: 'response',
      id: 1,
      result: { bridge: '0.1.0', dsh: '0.3.0-rc.1', version: 2 },
    })
  })

  it('resultにundefinedを渡したらTypeErrorを投げる', () => {
    assert.throws(() => make_response(1, undefined), TypeError)
  })

  it('不正idでTypeErrorを投げる', () => {
    assert.throws(() => Reflect.apply(make_response, undefined, [null, { ok: true }]), TypeError)
  })
})

describe('make_ack', () => {
  it('ackのresponseを作れる', () => {
    const ack = make_ack(9)
    assert.deepEqual(ack, { kind: 'response', id: 9, result: null })
    const outcome = parse_message({ jsonrpc: '2.0', id: ack.id, result: ack.result })
    assert.equal(outcome.ok, true)
    assert.deepEqual(outcome.ok ? outcome.message : undefined, { kind: 'response', id: 9, result: null })
  })

  it('不正idでTypeErrorを投げる', () => {
    assert.throws(() => Reflect.apply(make_ack, undefined, [null]), TypeError)
  })
})

describe('make_error_response', () => {
  it('errorのresponseを作れる', () => {
    const failure = make_error_response(4, ERROR_CODES.method_not_found, 'unknown')
    assert.deepEqual(failure, {
      kind: 'response',
      id: 4,
      error: { code: ERROR_CODES.method_not_found, message: 'unknown' },
    })
    const outcome = parse_message({ jsonrpc: '2.0', id: failure.id, error: failure.error })
    assert.deepEqual(outcome.ok ? outcome.message : undefined, failure)
  })

  it('不正idでTypeErrorを投げる', () => {
    assert.throws(
      () => Reflect.apply(make_error_response, undefined, [null, ERROR_CODES.method_not_found, 'unknown']),
      TypeError,
    )
  })

  it('不正codeでTypeErrorを投げる', () => {
    assert.throws(() => Reflect.apply(make_error_response, undefined, [4, 'nope', 'unknown']), TypeError)
  })

  it('空messageでTypeErrorを投げる', () => {
    assert.throws(() => make_error_response(4, ERROR_CODES.method_not_found, ''), TypeError)
  })
})

describe('is_transcript_item', () => {
  it('6種のitemを通す', () => {
    assert.equal(is_transcript_item({ kind: 'user', id: 'u1', seq: 2, text: 'hi' }), true)
    assert.equal(is_transcript_item({ kind: 'agent', id: 'g1', seq: 7, text: 'task' }), true)
    assert.equal(is_transcript_item({ kind: 'assistant', id: 'a1', seq: 3, text: 'yo', streaming: false }), true)
    assert.equal(
      is_transcript_item({ kind: 'tool', id: 't1', seq: 4, name: 'bash', status: 'done', text: 'ok', args: '{}' }),
      true,
    )
    assert.equal(is_transcript_item({ kind: 'notice', id: 'n1', seq: 5, level: 'warn', text: 'careful' }), true)
    assert.equal(is_transcript_item({ kind: 'thinking', id: 'k1', seq: 6, text: 'hmm', streaming: true }), true)
  })

  it('thinkingのstreaming不正を落とす', () => {
    assert.equal(is_transcript_item({ kind: 'thinking', id: 'k1', seq: 6, text: 'hmm' }), false)
    assert.equal(is_transcript_item({ kind: 'thinking', id: 'k1', seq: 6, text: 'hmm', streaming: 'yes' }), false)
  })

  it('assistantのturnEndedAtに安全な整数を通す', () => {
    assert.equal(
      is_transcript_item({
        kind: 'assistant',
        id: 'a1',
        seq: 3,
        text: 'yo',
        streaming: false,
        turnEndedAt: 1700000000000,
      }),
      true,
    )
  })

  it('assistantのturnEndedAtに文字列や安全な整数でない数を落とす', () => {
    for (const turnEndedAt of [
      '1700000000000',
      Number.NaN,
      Number.POSITIVE_INFINITY,
      Number.NEGATIVE_INFINITY,
      1e300,
      1.5,
      null,
      {},
    ]) {
      assert.equal(
        is_transcript_item({ kind: 'assistant', id: 'a1', seq: 3, text: 'yo', streaming: false, turnEndedAt }),
        false,
      )
    }
  })

  it('toolのtitleは文字列なら通し非文字列を落とす', () => {
    assert.equal(
      is_transcript_item({
        kind: 'tool',
        id: 't1',
        seq: 4,
        name: 'bash',
        status: 'done',
        text: 'ok',
        args: '{}',
        title: 'lsする',
      }),
      true,
    )
    assert.equal(
      is_transcript_item({
        kind: 'tool',
        id: 't1',
        seq: 4,
        name: 'bash',
        status: 'done',
        text: 'ok',
        args: '{}',
        title: 42,
      }),
      false,
    )
  })

  it('kind不正を落とす', () => {
    assert.equal(is_transcript_item({ kind: 'image', id: 'x1', seq: 1, text: 't' }), false)
  })

  it('必須欠如を落とす', () => {
    assert.equal(is_transcript_item({ kind: 'user', id: 'u1', text: 'hi' }), false)
    assert.equal(is_transcript_item({ kind: 'agent', id: 'g1', seq: 7 }), false)
    assert.equal(is_transcript_item({ kind: 'assistant', id: 'a1', seq: 1, text: 't' }), false)
    assert.equal(is_transcript_item({ kind: 'tool', id: 't1', seq: 1, status: 'done', text: 't' }), false)
    assert.equal(is_transcript_item({ kind: 'tool', id: 't1', seq: 1, name: 'bash', status: 'done', text: 't' }), false)
  })
})

describe('is_items_change', () => {
  it('appendとreplaceを通す', () => {
    assert.equal(is_items_change({ kind: 'append', items: [{ kind: 'user', id: 'u1', seq: 1, text: 'hi' }] }), true)
    assert.equal(is_items_change({ kind: 'replace', items: [] }), true)
  })

  it('fromを持つpatchを通す', () => {
    assert.equal(is_items_change({ kind: 'patch', from: 0, items: [] }), true)
    assert.equal(
      is_items_change({ kind: 'patch', from: 3, items: [{ kind: 'user', id: 'u1', seq: 1, text: 'hi' }] }),
      true,
    )
  })

  it('patchのfromが不正なら落とす', () => {
    assert.equal(is_items_change({ kind: 'patch', from: -1, items: [] }), false)
    assert.equal(is_items_change({ kind: 'patch', from: 1.5, items: [] }), false)
    assert.equal(is_items_change({ kind: 'patch', from: '1', items: [] }), false)
  })

  it('kind不正とitem不正を落とす', () => {
    assert.equal(is_items_change({ kind: 'patch', items: [] }), false)
    assert.equal(is_items_change({ kind: 'append', items: [{ kind: 'user', id: 'u1' }] }), false)
    assert.equal(is_items_change({ kind: 'append' }), false)
  })
})

describe('hello往復', () => {
  it('helloのrequestからHelloResultのresponseを作れる', () => {
    const hello = make_request(1, 'hello', { client: 'dsh-nvim', version: 2 })
    const parsed = parse_message({ jsonrpc: '2.0', id: hello.id, method: hello.method, params: hello.params })
    assert.equal(parsed.ok, true)
    const hello_params: unknown = parsed.ok && parsed.message.kind === 'request' ? parsed.message.params : undefined
    const negotiated = negotiate_hello(hello_params, { bridge: '0.1.0', dsh: '0.3.0-rc.1' })
    assert.equal(negotiated.ok, true)
    const hello_response = negotiated.ok ? make_response(1, negotiated.result) : undefined
    assert.deepEqual(hello_response, {
      kind: 'response',
      id: 1,
      result: { bridge: '0.1.0', dsh: '0.3.0-rc.1', version: 2 },
    })
  })

  it('helloのversion不一致をerrorのresponseにできる', () => {
    const hello = make_request(1, 'hello', { client: 'dsh-nvim', version: 99 })
    const parsed = parse_message({ jsonrpc: '2.0', id: hello.id, method: hello.method, params: hello.params })
    assert.equal(parsed.ok, true)
    const hello_params: unknown = parsed.ok && parsed.message.kind === 'request' ? parsed.message.params : undefined
    const negotiated = negotiate_hello(hello_params, { bridge: '0.1.0', dsh: '0.3.0-rc.1' })
    assert.equal(negotiated.ok, false)
    const failure = negotiated.ok ? undefined : make_error_response(1, negotiated.error.code, negotiated.error.message)
    assert.equal(
      failure !== undefined && 'error' in failure ? failure.error.code : undefined,
      ERROR_CODES.version_mismatch,
    )
  })

  it('helloのparams不正をinvalid_paramsにできる', () => {
    const parsed = parse_message({ jsonrpc: '2.0', id: 1, method: 'hello', params: null })
    assert.equal(parsed.ok, true)
    const hello_params: unknown = parsed.ok && parsed.message.kind === 'request' ? parsed.message.params : undefined
    const negotiated = negotiate_hello(hello_params, { bridge: '0.1.0', dsh: '0.3.0-rc.1' })
    assert.equal(negotiated.ok, false)
    assert.equal(negotiated.ok ? undefined : negotiated.error.code, ERROR_CODES.invalid_params)
  })
})

describe('sessions.list往復', () => {
  it('sessions.listのrequestを通す', () => {
    const list = make_request(2, 'sessions.list')
    assert.equal(parse_message({ jsonrpc: '2.0', id: list.id, method: list.method }).ok, true)
  })

  it('sessions.listのid不正をinvalid_requestにする', () => {
    const outcome = parse_message({ jsonrpc: '2.0', id: null, method: 'sessions.list' })
    assert.equal(outcome.ok, false)
    assert.equal(outcome.ok ? undefined : outcome.error.code, ERROR_CODES.invalid_request)
  })
})

describe('session.open往復', () => {
  it('session.openのrequestを通す', () => {
    const open = make_request(3, 'session.open', { sessionId: 's1' })
    assert.equal(is_known_method(open.method), true)
    assert.equal(parse_message({ jsonrpc: '2.0', id: open.id, method: open.method, params: open.params }).ok, true)
  })

  it('session.openのmethod空文字を落とす', () => {
    const outcome = parse_message({ jsonrpc: '2.0', id: 3, method: '' })
    assert.equal(outcome.ok, false)
    assert.equal(outcome.ok ? undefined : outcome.error.code, ERROR_CODES.invalid_request)
  })
})

describe('session.items往復', () => {
  it('session.itemsのnotificationからItemsChangeを読める', () => {
    const items = make_notification('session.items', {
      sessionId: 's1',
      revision: 1,
      change: { kind: 'append', items: [{ kind: 'user', id: 'u1', seq: 2, text: 'list files' }] },
    })
    const itemsParsed = parse_message({ jsonrpc: '2.0', method: items.method, params: items.params })
    assert.equal(itemsParsed.ok, true)
    const notice_params: unknown =
      itemsParsed.ok && itemsParsed.message.kind === 'notification' ? itemsParsed.message.params : undefined
    const change: unknown = is_record(notice_params) ? notice_params['change'] : undefined
    assert.equal(is_items_change(change), true)
  })

  it('session.itemsのchange不正を落とす', () => {
    const items = make_notification('session.items', {
      sessionId: 's1',
      revision: 1,
      change: { kind: 'patch', items: [] },
    })
    const itemsParsed = parse_message({ jsonrpc: '2.0', method: items.method, params: items.params })
    assert.equal(itemsParsed.ok, true)
    const notice_params: unknown =
      itemsParsed.ok && itemsParsed.message.kind === 'notification' ? itemsParsed.message.params : undefined
    const change: unknown = is_record(notice_params) ? notice_params['change'] : undefined
    assert.equal(is_items_change(change), false)
  })
})

describe('is_interaction_respond_params', () => {
  it('承認の応答を通す', () => {
    assert.equal(is_interaction_respond_params({ id: 'a1', outcome: 'rejected' }), true)
    assert.equal(is_interaction_respond_params({ id: 'a1', outcome: 'allowed-once' }), true)
  })

  it('質問の回答を通す', () => {
    assert.equal(
      is_interaction_respond_params({
        id: 'q1',
        outcome: 'answered',
        answers: [{ questionId: 'q1', selected: ['A'], custom: 'free' }],
      }),
      true,
    )
    assert.equal(
      is_interaction_respond_params({
        id: 'q1',
        outcome: 'answered',
        answers: [{ questionId: 'q1', selected: [] }],
      }),
      true,
    )
  })

  it('型違いを落とす', () => {
    assert.equal(is_interaction_respond_params(undefined), false)
    assert.equal(is_interaction_respond_params({ id: '', outcome: 'rejected' }), false)
    assert.equal(is_interaction_respond_params({ id: 'a1', outcome: 'maybe' }), false)
    assert.equal(is_interaction_respond_params({ id: 'a1' }), false)
  })

  it('answeredとanswersの不整合を落とす', () => {
    assert.equal(is_interaction_respond_params({ id: 'a1', outcome: 'answered' }), false)
    assert.equal(is_interaction_respond_params({ id: 'a1', outcome: 'rejected', answers: [] }), false)
    assert.equal(
      is_interaction_respond_params({
        id: 'q1',
        outcome: 'answered',
        answers: [{ questionId: 'q1', selected: 'A' }],
      }),
      false,
    )
    assert.equal(
      is_interaction_respond_params({
        id: 'q1',
        outcome: 'answered',
        answers: [{ questionId: '', selected: [] }],
      }),
      false,
    )
    assert.equal(
      is_interaction_respond_params({
        id: 'q1',
        outcome: 'answered',
        answers: [{ questionId: 'q1', selected: [], custom: 42 }],
      }),
      false,
    )
  })
})
