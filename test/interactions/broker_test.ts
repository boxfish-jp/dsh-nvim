import { describe, it } from 'vitest'
import assert from 'node:assert/strict'
import {
  attach_interaction_broker,
  create_interaction_broker,
  type ApprovalInput,
  type BrokerSinks,
  type InteractionBroker,
  type QuestionInput,
} from '../../src/interactions/broker.ts'
import type { InteractionClosedParams, InteractionEventParams } from '../../src/wire/protocol.ts'

const never_next = (): Promise<never> => {
  throw new Error('must claim, not delegate')
}

const sinks_with = () => {
  const notified: InteractionEventParams[] = []
  const closed: InteractionClosedParams[] = []
  const logs: string[] = []
  const sinks: BrokerSinks = {
    notify: (params) => {
      notified.push(params)
    },
    closed: (params) => {
      closed.push(params)
    },
    log: (line) => {
      logs.push(line)
    },
  }
  return { sinks, notified, closed, logs }
}

const owner = { session: 's1' }

const scope_of = (holder: unknown): string | undefined => {
  if (typeof holder !== 'object' || holder === null) return undefined
  const session = (holder as { readonly session?: unknown }).session
  return typeof session === 'string' ? session : undefined
}

const broker_with = (
  scope: (owner: unknown) => string | undefined = scope_of,
): {
  broker: InteractionBroker
  notified: InteractionEventParams[]
  closed: InteractionClosedParams[]
  logs: string[]
} => {
  const parts = sinks_with()
  return { broker: create_interaction_broker(parts.sinks, scope), ...parts }
}

const approval_request = (overrides?: Partial<ApprovalInput>): ApprovalInput => ({
  agent: { instance: 'agent-1' },
  toolName: 'bash',
  ...overrides,
})

const question_request = (overrides?: Partial<QuestionInput>): QuestionInput => ({
  agent: { instance: 'agent-1' },
  questions: [{ id: 'q1', question: 'Pick one' }],
  ...overrides,
})

const flush = (): Promise<void> =>
  new Promise((resolve) => {
    setTimeout(resolve, 0)
  })

describe('approval', () => {
  it('要求を通告して回答で解決する', async () => {
    const { broker, notified, closed, logs } = broker_with()
    const answered = broker.approval_listener.call(owner, approval_request({ reason: 'run tests' }), never_next)
    assert.equal(broker.pending_count(), 1)
    assert.deepEqual(notified, [
      {
        request: {
          kind: 'approval',
          id: 'a1',
          sessionId: 's1',
          toolName: 'bash',
          reason: 'run tests',
        },
      },
    ])
    assert.ok(logs.some((line) => line.includes('a1') && line.includes('approval')))
    const result = broker.respond({ id: 'a1', outcome: 'rejected' })
    assert.deepEqual(result, { settled: true, id: 'a1' })
    assert.equal(await answered, 'rejected')
    assert.deepEqual(closed, [{ id: 'a1', outcome: 'rejected' }])
    assert.equal(broker.pending_count(), 0)
  })

  it('reason無しを通告する', async () => {
    const { broker, notified } = broker_with()
    const answered = broker.approval_listener.call(owner, approval_request(), never_next)
    assert.deepEqual(notified, [
      {
        request: { kind: 'approval', id: 'a1', sessionId: 's1', toolName: 'bash' },
      },
    ])
    broker.respond({ id: 'a1', outcome: 'allowed-once' })
    assert.equal(await answered, 'allowed-once')
  })

  it('unknownな応答を落とす', () => {
    const { broker } = broker_with()
    assert.deepEqual(broker.respond({ id: 'nope', outcome: 'rejected' }), {
      settled: false,
      message: 'unknown interaction nope',
    })
    assert.deepEqual(broker.respond({ id: 'a1' }), {
      settled: false,
      message: 'respond needs an id, outcome, and answers for answered',
    })
  })

  it('answeredとanswers付きを落とす', async () => {
    const { broker } = broker_with()
    const answered = broker.approval_listener.call(owner, approval_request(), never_next)
    assert.deepEqual(broker.respond({ id: 'a1', outcome: 'answered', answers: [] }), {
      settled: false,
      message: 'approval takes an outcome without answers',
    })
    assert.deepEqual(
      broker.respond({
        id: 'a1',
        outcome: 'allowed-once',
        answers: [{ questionId: 'q', selected: [] }],
      }),
      {
        settled: false,
        message: 'respond needs an id, outcome, and answers for answered',
      },
    )
    broker.respond({ id: 'a1', outcome: 'cancelled' })
    assert.equal(await answered, 'cancelled')
  })

  it('二重応答を落とす', async () => {
    const { broker } = broker_with()
    const answered = broker.approval_listener.call(owner, approval_request(), never_next)
    assert.deepEqual(broker.respond({ id: 'a1', outcome: 'rejected' }), { settled: true, id: 'a1' })
    assert.deepEqual(broker.respond({ id: 'a1', outcome: 'rejected' }), {
      settled: false,
      message: 'unknown interaction a1',
    })
    assert.equal(await answered, 'rejected')
  })

  it('signal中断でcancelledに倒す', async () => {
    const { broker, notified, closed } = broker_with()
    const controller = new AbortController()
    const answered = broker.approval_listener.call(owner, approval_request({ signal: controller.signal }), never_next)
    assert.equal(notified.length, 1)
    controller.abort()
    assert.equal(await answered, 'cancelled')
    assert.deepEqual(closed, [{ id: 'a1', outcome: 'cancelled' }])
    assert.equal(broker.pending_count(), 0)
  })

  it('事前中断は通告しない', async () => {
    const { broker, notified, closed } = broker_with()
    const controller = new AbortController()
    controller.abort()
    const answered = broker.approval_listener.call(owner, approval_request({ signal: controller.signal }), never_next)
    assert.equal(await answered, 'cancelled')
    assert.deepEqual(notified, [])
    assert.deepEqual(closed, [])
    assert.equal(broker.pending_count(), 0)
  })

  it('切断時はunavailableに倒す', async () => {
    const { broker, closed } = broker_with()
    const answered = broker.approval_listener.call(owner, approval_request(), never_next)
    broker.dispose()
    assert.equal(await answered, 'unavailable')
    assert.deepEqual(closed, [{ id: 'a1', outcome: 'unavailable' }])
    assert.equal(broker.pending_count(), 0)
  })

  it('sessionId不明はunknownにする', async () => {
    const { broker, notified } = broker_with(() => undefined)
    const answered = broker.approval_listener.call({}, approval_request(), never_next)
    assert.deepEqual(notified, [
      {
        request: { kind: 'approval', id: 'a1', sessionId: 'unknown', toolName: 'bash' },
      },
    ])
    broker.respond({ id: 'a1', outcome: 'rejected' })
    assert.equal(await answered, 'rejected')
  })

  it('理由文をログに出さない', async () => {
    const { broker, logs } = broker_with()
    const answered = broker.approval_listener.call(owner, approval_request({ reason: 'secret-marker' }), never_next)
    broker.respond({ id: 'a1', outcome: 'allowed-once' })
    await answered
    assert.ok(logs.length > 0)
    assert.ok(logs.every((line) => !line.includes('secret-marker')))
  })

  it('複数承認を並べる', async () => {
    const { broker } = broker_with(scope_of)
    const first = broker.approval_listener.call({ session: 's1' }, approval_request({ toolName: 'bash' }), never_next)
    const second = broker.approval_listener.call({ session: 's2' }, approval_request({ toolName: 'read' }), never_next)
    assert.equal(broker.pending_count(), 2)
    broker.respond({ id: 'a2', outcome: 'rejected' })
    broker.respond({ id: 'a1', outcome: 'allowed-once' })
    assert.equal(await first, 'allowed-once')
    assert.equal(await second, 'rejected')
    assert.equal(broker.pending_count(), 0)
  })

  it('黙って許可しない', async () => {
    const { broker } = broker_with()
    const answered = broker.approval_listener.call(owner, approval_request(), never_next)
    const state = await Promise.race([answered.then(() => 'settled'), flush().then(() => 'pending')])
    assert.equal(state, 'pending')
    broker.dispose()
    assert.equal(await answered, 'unavailable')
  })
})

describe('question', () => {
  it('要求を通告して回答で解決する', async () => {
    const { broker, notified } = broker_with()
    const answered = broker.question_listener.call(
      owner,
      question_request({
        questions: [
          {
            id: 'q1',
            question: 'Pick one',
            detail: 'detail-marker',
            header: 'Choose',
            options: [{ label: 'A', description: 'first' }, { label: 'B' }],
            multiSelect: true,
            intent: { kind: 'plan-review', approve: 'Yes' },
          },
        ],
      }),
      never_next,
    )
    assert.deepEqual(notified, [
      {
        request: {
          kind: 'question',
          id: 'q1',
          sessionId: 's1',
          questions: [
            {
              id: 'q1',
              question: 'Pick one',
              detail: 'detail-marker',
              header: 'Choose',
              options: [{ label: 'A', description: 'first' }, { label: 'B' }],
              multiSelect: true,
            },
          ],
        },
      },
    ])
    const result = broker.respond({
      id: 'q1',
      outcome: 'answered',
      answers: [{ questionId: 'q1', selected: ['A'], custom: 'mine' }],
    })
    assert.deepEqual(result, { settled: true, id: 'q1' })
    assert.deepEqual(await answered, { answers: [{ id: 'q1', selected: ['A'], custom: 'mine' }] })
  })

  it('回答の被覆を検証する', async () => {
    const { broker } = broker_with()
    const answered = broker.question_listener.call(
      owner,
      question_request({
        questions: [
          { id: 'q1', question: 'First' },
          { id: 'q2', question: 'Second' },
        ],
      }),
      never_next,
    )
    assert.deepEqual(
      broker.respond({
        id: 'q1',
        outcome: 'answered',
        answers: [{ questionId: 'q1', selected: [] }],
      }),
      {
        settled: false,
        message: 'answers must cover each question once',
      },
    )
    assert.deepEqual(
      broker.respond({
        id: 'q1',
        outcome: 'answered',
        answers: [
          { questionId: 'q1', selected: [] },
          { questionId: 'q9', selected: [] },
        ],
      }),
      {
        settled: false,
        message: 'answers must cover each question once',
      },
    )
    assert.deepEqual(
      broker.respond({
        id: 'q1',
        outcome: 'answered',
        answers: [
          { questionId: 'q1', selected: [] },
          { questionId: 'q1', selected: [] },
        ],
      }),
      {
        settled: false,
        message: 'answers must cover each question once',
      },
    )
    assert.deepEqual(broker.respond({ id: 'q1', outcome: 'answered', answers: 'yes' }), {
      settled: false,
      message: 'respond needs an id, outcome, and answers for answered',
    })
    assert.equal(broker.pending_count(), 1)
    broker.respond({
      id: 'q1',
      outcome: 'answered',
      answers: [
        { questionId: 'q1', selected: [] },
        { questionId: 'q2', selected: ['x'] },
      ],
    })
    assert.deepEqual(await answered, {
      answers: [
        { id: 'q1', selected: [] },
        { id: 'q2', selected: ['x'] },
      ],
    })
  })

  it('answered以外は拒否にする', async () => {
    const { broker, closed } = broker_with()
    const answered = broker.question_listener.call(owner, question_request(), never_next)
    assert.deepEqual(broker.respond({ id: 'q1', outcome: 'cancelled' }), { settled: true, id: 'q1' })
    await assert.rejects(answered, /question q1 cancelled/)
    assert.deepEqual(closed, [{ id: 'q1', outcome: 'cancelled' }])
  })

  it('承認語彙の応答は質問語彙に正規化する', async () => {
    const { broker, closed } = broker_with()
    const first = broker.question_listener.call(owner, question_request(), never_next)
    assert.deepEqual(broker.respond({ id: 'q1', outcome: 'allowed-once' }), { settled: true, id: 'q1' })
    await assert.rejects(first, /question q1 allowed-once/)
    assert.deepEqual(closed, [{ id: 'q1', outcome: 'cancelled' }])
    const second = broker.question_listener.call(owner, question_request(), never_next)
    assert.deepEqual(broker.respond({ id: 'q2', outcome: 'rejected' }), { settled: true, id: 'q2' })
    await assert.rejects(second, /question q2 rejected/)
    assert.deepEqual(closed, [
      { id: 'q1', outcome: 'cancelled' },
      { id: 'q2', outcome: 'cancelled' },
    ])
  })

  it('unavailableは質問側でも保つ', async () => {
    const { broker, closed } = broker_with()
    const answered = broker.question_listener.call(owner, question_request(), never_next)
    assert.deepEqual(broker.respond({ id: 'q1', outcome: 'unavailable' }), { settled: true, id: 'q1' })
    await assert.rejects(answered, /question q1 unavailable/)
    assert.deepEqual(closed, [{ id: 'q1', outcome: 'unavailable' }])
  })

  it('signal中断でsignal理由で落とす', async () => {
    const { broker, closed } = broker_with()
    const controller = new AbortController()
    const answered = broker.question_listener.call(owner, question_request({ signal: controller.signal }), never_next)
    const reason = new Error('turn gone')
    controller.abort(reason)
    await assert.rejects(answered, (cause: unknown) => cause === reason)
    assert.deepEqual(closed, [{ id: 'q1', outcome: 'cancelled' }])
    assert.equal(broker.pending_count(), 0)
  })

  it('事前中断は通告しない', async () => {
    const { broker, notified, closed } = broker_with()
    const reason = new Error('already gone')
    const answered = broker.question_listener.call(
      owner,
      question_request({ signal: AbortSignal.abort(reason) }),
      never_next,
    )
    await assert.rejects(answered, (cause: unknown) => cause === reason)
    assert.deepEqual(notified, [])
    assert.deepEqual(closed, [])
  })

  it('切断時は落とす', async () => {
    const { broker, closed } = broker_with()
    const answered = broker.question_listener.call(owner, question_request(), never_next)
    broker.dispose()
    await assert.rejects(answered, /interaction channel closed/)
    assert.deepEqual(closed, [{ id: 'q1', outcome: 'unavailable' }])
    assert.equal(broker.pending_count(), 0)
  })

  it('質問文と回答をログに出さない', async () => {
    const { broker, logs } = broker_with()
    const answered = broker.question_listener.call(
      owner,
      question_request({
        questions: [{ id: 'q1', question: 'secret-question', options: [{ label: 'secret-option' }] }],
      }),
      never_next,
    )
    broker.respond({
      id: 'q1',
      outcome: 'answered',
      answers: [{ questionId: 'q1', selected: ['secret-answer'], custom: 'secret-custom' }],
    })
    assert.deepEqual(await answered, {
      answers: [{ id: 'q1', selected: ['secret-answer'], custom: 'secret-custom' }],
    })
    assert.ok(logs.length > 0)
    for (const marker of ['secret-question', 'secret-option', 'secret-answer', 'secret-custom']) {
      assert.ok(
        logs.every((line) => !line.includes(marker)),
        marker,
      )
    }
  })

  it('二重中断は通告を増やさない', async () => {
    const { broker, closed } = broker_with()
    const approval_controller = new AbortController()
    const approval = broker.approval_listener.call(
      owner,
      approval_request({ signal: approval_controller.signal }),
      never_next,
    )
    approval_controller.abort()
    approval_controller.abort()
    assert.equal(await approval, 'cancelled')
    const question_controller = new AbortController()
    const question_reason = new Error('gone twice')
    const question = broker.question_listener.call(
      owner,
      question_request({ signal: question_controller.signal }),
      never_next,
    )
    question_controller.abort(question_reason)
    question_controller.abort(question_reason)
    await assert.rejects(question, (cause: unknown) => cause === question_reason)
    assert.deepEqual(closed, [
      { id: 'a1', outcome: 'cancelled' },
      { id: 'q2', outcome: 'cancelled' },
    ])
  })

  it('二重破棄は通告を増やさない', async () => {
    const { broker, closed } = broker_with()
    const approval = broker.approval_listener.call(owner, approval_request(), never_next)
    const question = broker.question_listener.call(owner, question_request(), never_next)
    broker.dispose()
    broker.dispose()
    assert.equal(await approval, 'unavailable')
    await assert.rejects(question, /interaction channel closed/)
    assert.deepEqual(closed, [
      { id: 'a1', outcome: 'unavailable' },
      { id: 'q2', outcome: 'unavailable' },
    ])
  })

  it('承認と質問の混在を破棄する', async () => {
    const { broker, closed } = broker_with()
    const approval = broker.approval_listener.call({ session: 's1' }, approval_request(), never_next)
    const question = broker.question_listener.call({ session: 's2' }, question_request(), never_next)
    assert.equal(broker.pending_count(), 2)
    broker.dispose()
    assert.equal(await approval, 'unavailable')
    await assert.rejects(question, /interaction channel closed/)
    assert.deepEqual(closed, [
      { id: 'a1', outcome: 'unavailable' },
      { id: 'q2', outcome: 'unavailable' },
    ])
    assert.equal(broker.pending_count(), 0)
  })

  it('承認と質問のid空間を分ける', async () => {
    const { broker } = broker_with()
    const approval = broker.approval_listener.call(owner, approval_request(), never_next)
    const question = broker.question_listener.call(owner, question_request(), never_next)
    assert.equal(broker.pending_count(), 2)
    broker.respond({ id: 'a1', outcome: 'rejected' })
    broker.respond({ id: 'q2', outcome: 'answered', answers: [{ questionId: 'q1', selected: [] }] })
    assert.equal(await approval, 'rejected')
    assert.deepEqual(await question, { answers: [{ id: 'q1', selected: [] }] })
  })
})

describe('attach', () => {
  it('両方のwaterfallを購読してdetachで外す', async () => {
    const subscribed: string[] = []
    const unsubscribed: string[] = []
    const parts = sinks_with()
    const attached = attach_interaction_broker(
      (_listener) => {
        subscribed.push('approval/request')
        return () => {
          unsubscribed.push('approval/request')
        }
      },
      (_listener) => {
        subscribed.push('user-questions/request')
        return () => {
          unsubscribed.push('user-questions/request')
        }
      },
      scope_of,
      parts.sinks,
    )
    assert.deepEqual(subscribed, ['approval/request', 'user-questions/request'])
    const answered = attached.approval_listener.call(owner, approval_request(), never_next)
    attached.detach()
    assert.deepEqual(unsubscribed, ['approval/request', 'user-questions/request'])
    assert.equal(await answered, 'unavailable')
    assert.deepEqual(parts.closed, [{ id: 'a1', outcome: 'unavailable' }])
    assert.equal(attached.pending_count(), 0)
  })
})
