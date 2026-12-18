import { describe, it } from 'vitest'
import assert from 'node:assert/strict'
import { ERROR_CODES } from '../../src/wire/protocol.ts'
import { create_interaction_handlers } from '../../src/interactions/handlers.ts'
import { create_interaction_broker, type BrokerSinks } from '../../src/interactions/broker.ts'
import type { InteractionClosedParams, InteractionEventParams } from '../../src/wire/protocol.ts'

const broker_with = () => {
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
  const broker = create_interaction_broker(sinks, () => 's1')
  return { broker, handlers: create_interaction_handlers(broker), notified, closed }
}

const owner = { session: 's1' }

const never_next = (): Promise<never> => {
  throw new Error('must claim, not delegate')
}

describe('interaction.respond', () => {
  it('承認を解決してokを返す', async () => {
    const { broker, handlers } = broker_with()
    const answered = broker.approval_listener.call(owner, { toolName: 'bash' }, never_next)
    const reply = await handlers['interaction.respond']!('1', { id: 'a1', outcome: 'allowed-once' })
    assert.equal(reply.kind, 'response')
    assert.deepEqual(reply.kind === 'response' && 'result' in reply ? reply.result : undefined, { ok: true })
    assert.equal(await answered, 'allowed-once')
  })

  it('質問を解決してokを返す', async () => {
    const { broker, handlers } = broker_with()
    const answered = broker.question_listener.call(
      owner,
      {
        questions: [{ id: 'q1', question: 'Pick' }],
      },
      never_next,
    )
    const reply = await handlers['interaction.respond']!('2', {
      id: 'q1',
      outcome: 'answered',
      answers: [{ questionId: 'q1', selected: ['A'] }],
    })
    assert.equal(reply.kind, 'response')
    assert.deepEqual(await answered, { answers: [{ id: 'q1', selected: ['A'] }] })
  })

  it('unknownな応答をinvalid_paramsにする', async () => {
    const { handlers } = broker_with()
    const reply = await handlers['interaction.respond']!('3', { id: 'nope', outcome: 'rejected' })
    assert.equal(reply.kind, 'response')
    assert.equal(
      reply.kind === 'response' && 'error' in reply ? reply.error.code : undefined,
      ERROR_CODES.invalid_params,
    )
  })

  it('形違いの応答をinvalid_paramsにする', async () => {
    const { broker, handlers } = broker_with()
    const answered = broker.approval_listener.call(owner, { toolName: 'bash' }, never_next)
    const reply = await handlers['interaction.respond']!('4', { id: 'a1', outcome: 'answered', answers: [] })
    assert.equal(reply.kind, 'response')
    assert.equal(
      reply.kind === 'response' && 'error' in reply ? reply.error.code : undefined,
      ERROR_CODES.invalid_params,
    )
    assert.equal(broker.pending_count(), 1)
    broker.respond({ id: 'a1', outcome: 'rejected' })
    assert.equal(await answered, 'rejected')
  })
})
