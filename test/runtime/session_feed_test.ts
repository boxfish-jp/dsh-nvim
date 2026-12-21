import assert from 'node:assert/strict'
import type { SessionEventChange, SessionEventLikeEntry } from '@deepseek-ai/dsh-api-session-controller/client'
import { LlmAttemptId } from '@deepseek-ai/dsh-llm'
import { describe, it } from 'vitest'
import {
  create_session_feed,
  window_metrics,
  window_status,
  window_turn_state,
} from '../../src/runtime/session_feed.ts'
import type { SessionItemsParams, SessionStateView } from '../../src/wire/protocol.ts'
import { project_entries } from '../../src/view/transcript.ts'
import {
  assistant_event,
  assistant_usage_event,
  attempt_event,
  durable,
  live_chunk,
  request_context_event,
  step_start,
  text_block,
  tool_call_event,
  tool_result_event,
  turn_end,
  turn_start,
  user_event,
} from '../support/events.ts'

const change_between = (
  previous: readonly SessionEventLikeEntry[],
  next: readonly SessionEventLikeEntry[],
): SessionEventChange => {
  if (next.length >= previous.length && previous.every((entry, at) => next[at] === entry)) {
    return { kind: 'append', entries: next.slice(previous.length) }
  }
  if (
    next.length >= previous.length &&
    previous.every((entry, at) => next[next.length - previous.length + at] === entry)
  ) {
    return { kind: 'prepend', entries: next.slice(0, next.length - previous.length) }
  }
  return { kind: 'replace', entries: next }
}

const source_with = (entries: readonly SessionEventLikeEntry[], revision = 1, has_more = false) => {
  let entries_value = entries
  let revision_value = revision
  let has_more_value = has_more
  let change_value: SessionEventChange = { kind: 'replace', entries: entries_value }
  const listeners = new Set<() => void>()
  const publish_with = (
    change: SessionEventChange,
    next: readonly SessionEventLikeEntry[],
    next_revision: number,
    next_has_more: boolean,
  ) => {
    change_value = change
    entries_value = next
    revision_value = next_revision
    has_more_value = next_has_more
    for (const listener of [...listeners]) listener()
  }
  return {
    source: {
      getSnapshot: () => ({
        entries: entries_value,
        hasMore: has_more_value,
        revision: revision_value,
        change: change_value,
      }),
      subscribe: (listener: () => void) => {
        listeners.add(listener)
        return () => {
          listeners.delete(listener)
        }
      },
    },
    publish: (next: readonly SessionEventLikeEntry[], next_revision: number, next_has_more = has_more_value) => {
      publish_with(change_between(entries_value, next), next, next_revision, next_has_more)
    },
    publish_settle: (next: readonly SessionEventLikeEntry[], next_revision: number, attempt_id: string) => {
      publish_with(
        { kind: 'settle-assistant', attemptId: LlmAttemptId(attempt_id) },
        next,
        next_revision,
        has_more_value,
      )
    },
    count: () => listeners.size,
  }
}

const sinks_with = () => {
  const items: SessionItemsParams[] = []
  const states: SessionStateView[] = []
  return {
    items,
    states,
    sinks: {
      items: (params: SessionItemsParams) => {
        items.push(params)
      },
      state: (state: SessionStateView) => {
        states.push(state)
      },
    },
  }
}

describe('create_session_feedの初期読み', () => {
  it('初回窓を投影する', () => {
    const entries = [durable(turn_start(1, 0)), durable(user_event(2, 'hi'))]
    const { source } = source_with(entries, 7)
    const seen = sinks_with()
    const feed = create_session_feed('s1', source, seen.sinks)
    const read = feed.read()
    assert.equal(read.revision, 7)
    assert.deepEqual(read.items, [{ kind: 'user', id: 'e2', seq: 2, text: 'hi' }])
    assert.deepEqual(seen.items, [])
    feed.dispose()
  })
})

describe('create_session_feedの追従', () => {
  it('末尾追加をappendで送る', () => {
    const base = [durable(turn_start(1, 0)), durable(user_event(2, 'hi'))]
    const feeder = source_with(base, 1)
    const seen = sinks_with()
    const feed = create_session_feed('s1', feeder.source, seen.sinks)
    feed.read()
    feeder.publish([...base, durable(assistant_event(3, [text_block('yo')]))], 2)
    assert.equal(seen.items.length, 1)
    const first = seen.items[0]
    assert.ok(first !== undefined)
    assert.equal(first.sessionId, 's1')
    assert.equal(first.revision, 2)
    assert.equal(first.change.kind, 'append')
    assert.equal(first.change.kind === 'append' && first.change.items.length, 1)
    feed.dispose()
  })

  it('live行の伸びをpatchで送る', () => {
    const base = [durable(turn_start(1, 0)), durable(user_event(2, 'hi'))]
    const feeder = source_with(base, 1)
    const seen = sinks_with()
    const feed = create_session_feed('s1', feeder.source, seen.sinks)
    feed.read()
    feeder.publish([...base, live_chunk(3.5, 'a1', { type: 'text-delta', index: 0, text: 'he' })], 2)
    feeder.publish([...base, live_chunk(3.5, 'a1', { type: 'text-delta', index: 0, text: 'llo' })], 3)
    assert.equal(seen.items.length, 2)
    const change = seen.items[1]?.change
    assert.equal(change?.kind, 'patch')
    assert.equal(change?.kind === 'patch' && change.from, 1)
    assert.equal(change?.kind === 'patch' && change.items.length, 1)
    assert.equal(change?.kind === 'patch' && change.items[0]?.id, 'live:a1')
    feed.dispose()
  })

  it('行の無い先頭追加は送らない', () => {
    const base = [durable(user_event(2, 'hi'))]
    const feeder = source_with(base, 1)
    const seen = sinks_with()
    const feed = create_session_feed('s1', feeder.source, seen.sinks)
    feed.read()
    feeder.publish([durable(turn_start(1, 0)), ...base], 2)
    assert.equal(seen.items.length, 0)
    feed.dispose()
  })

  it('行の増える先頭追加をreplaceで送る', () => {
    const base = [durable(user_event(2, 'hi'))]
    const feeder = source_with(base, 1)
    const seen = sinks_with()
    const feed = create_session_feed('s1', feeder.source, seen.sinks)
    feed.read()
    feeder.publish([durable(user_event(1, 'old')), ...base], 2)
    assert.equal(seen.items.length, 1)
    assert.equal(seen.items[0]?.change.kind, 'replace')
    feed.dispose()
  })

  it('確定でlive行を落とす', () => {
    const base = [durable(turn_start(1, 0)), live_chunk(2.5, 'a1', { type: 'text-delta', index: 0, text: 'half' })]
    const feeder = source_with(base, 1)
    const seen = sinks_with()
    const feed = create_session_feed('s1', feeder.source, seen.sinks)
    feed.read()
    feeder.publish([durable(turn_start(1, 0)), durable(assistant_event(3, [text_block('half done')]))], 2)
    assert.equal(seen.items.length, 1)
    assert.equal(seen.items[0]?.change.kind, 'replace')
    feed.dispose()
  })

  it('変化が無ければ送らない', () => {
    const base = [durable(user_event(2, 'hi'))]
    const feeder = source_with(base, 1)
    const seen = sinks_with()
    const feed = create_session_feed('s1', feeder.source, seen.sinks)
    feed.read()
    feeder.publish([...base], 2)
    assert.equal(seen.items.length, 0)
    feed.dispose()
  })

  it('破棄後は送らない', () => {
    const base = [durable(user_event(2, 'hi'))]
    const feeder = source_with(base, 1)
    const seen = sinks_with()
    const feed = create_session_feed('s1', feeder.source, seen.sinks)
    assert.equal(feeder.count(), 1)
    feed.dispose()
    assert.equal(feeder.count(), 0)
    feeder.publish([...base, durable(assistant_event(3, [text_block('yo')]))], 2)
    assert.deepEqual(seen.items, [])
  })

  it('tool結果の確定をreplaceで送る', () => {
    const base = [durable(tool_call_event(4, 'c1', 'bash', '{}'))]
    const feeder = source_with(base, 1)
    const seen = sinks_with()
    const feed = create_session_feed('s1', feeder.source, seen.sinks)
    feed.read()
    feeder.publish([...base, durable(tool_result_event(5, 'c1', 'out'))], 2)
    assert.equal(seen.items.length, 1)
    assert.equal(seen.items[0]?.change.kind, 'replace')
    const items = seen.items[0]?.change.kind === 'replace' ? seen.items[0]?.change.items : []
    assert.equal(items?.length, 1)
    assert.equal(items?.[0]?.kind, 'tool')
    feed.dispose()
  })

  it('settle-assistantでlive行が確定行に置き換わる', () => {
    const head = durable(turn_start(1, 0))
    const asked = durable(user_event(2, 'hi'))
    const live = live_chunk(2.5, 'a1', { type: 'text-delta', index: 0, text: 'typing' })
    const feeder = source_with([head, asked, live], 1)
    const seen = sinks_with()
    const feed = create_session_feed('s1', feeder.source, seen.sinks)
    const before = feed.read().items
    const settled = [head, asked, durable(assistant_event(3, [text_block('typed')]))]
    feeder.publish_settle(settled, 2, 'a1')
    assert.equal(seen.items.length, 1)
    const change = seen.items[0]?.change
    assert.equal(change?.kind, 'patch')
    const applied = change?.kind === 'patch' ? [...before.slice(0, change.from), ...change.items] : []
    assert.deepEqual(applied, project_entries(settled))
    feed.dispose()
  })
})

describe('create_session_feedの遅延読み', () => {
  it('構築時には窓を読まない', () => {
    let calls = 0
    const change: SessionEventChange = { kind: 'replace', entries: [] }
    const source = {
      getSnapshot: () => {
        calls += 1
        return { entries: [], hasMore: false, revision: 1, change }
      },
      subscribe: (_listener: () => void) => () => {},
    }
    const seen = sinks_with()
    const feed = create_session_feed('s1', source, seen.sinks)
    assert.equal(calls, 0)
    const read = feed.read()
    assert.equal(calls, 1)
    assert.deepEqual(read.items, [])
    feed.dispose()
  })

  it('初回通知の前は全体を追加で送る', () => {
    const feeder = source_with([], 1)
    const seen = sinks_with()
    const feed = create_session_feed('s1', feeder.source, seen.sinks)
    feeder.publish([durable(user_event(2, 'hi'))], 2)
    assert.equal(seen.items.length, 1)
    assert.deepEqual(seen.items[0]?.change, {
      kind: 'append',
      items: [{ kind: 'user', id: 'e2', seq: 2, text: 'hi' }],
    })
    feed.dispose()
  })
})

describe('window_statusの判定', () => {
  it('空の窓は待機にする', () => {
    assert.equal(window_status([]), 'idle')
  })

  it('閉じていないturnがあると作業中にする', () => {
    assert.equal(window_status([durable(turn_start(1, 0))]), 'busy')
    assert.equal(
      window_status([
        durable(turn_start(1, 0)),
        durable(user_event(2, 'hi')),
        durable(turn_end(3, 0, { kind: 'completed' })),
        durable(turn_start(4, 1)),
      ]),
      'busy',
    )
  })

  it('閉じたturnだけなら待機にする', () => {
    assert.equal(
      window_status([
        durable(turn_start(1, 0)),
        durable(user_event(2, 'hi')),
        durable(turn_end(3, 0, { kind: 'completed' })),
      ]),
      'idle',
    )
  })

  it('失敗で閉じたturnがあると異常にする', () => {
    assert.equal(
      window_status([
        durable(turn_start(1, 0)),
        durable(turn_end(2, 0, { kind: 'error', error: { message: 'nope', code: 'E' } })),
      ]),
      'error',
    )
  })

  it('失敗の後は完了しても異常のままにする', () => {
    assert.equal(
      window_status([
        durable(turn_start(1, 0)),
        durable(turn_end(2, 0, { kind: 'error', error: { message: 'nope', code: 'E' } })),
        durable(turn_start(3, 1)),
        durable(turn_end(4, 1, { kind: 'completed' })),
      ]),
      'error',
    )
  })

  it('失敗の後の新しいturnは作業中にする', () => {
    assert.equal(
      window_status([
        durable(turn_start(1, 0)),
        durable(turn_end(2, 0, { kind: 'error', error: { message: 'nope', code: 'E' } })),
        durable(turn_start(3, 1)),
      ]),
      'busy',
    )
  })

  it('中断や上限の終了は待機にする', () => {
    assert.equal(window_status([durable(turn_start(1, 0)), durable(turn_end(2, 0, { kind: 'blocked' }))]), 'idle')
  })

  it('中止の終了は待機にする', () => {
    assert.equal(
      window_status([
        durable(turn_start(1, 0)),
        durable(turn_end(2, 0, { kind: 'aborted', reason: { kind: 'user' } })),
      ]),
      'idle',
    )
  })

  it('知らないturnの終了は無視する', () => {
    assert.equal(window_status([durable(turn_end(2, 9, { kind: 'completed' }))]), 'idle')
  })

  it('live塊があると作業中にする', () => {
    assert.equal(window_status([live_chunk(2.5, 'a1', { type: 'text-delta', index: 0, text: 'half' })]), 'busy')
  })
})

describe('window_turn_stateの開始時刻', () => {
  it('開いているturnの開始時刻を返す', () => {
    assert.deepEqual(window_turn_state([durable(turn_start(1, 0, 1000))]), { status: 'busy', startedAt: 1000 })
  })

  it('複数のturnが開いていれば新しい開始時刻を返す', () => {
    assert.deepEqual(window_turn_state([durable(turn_start(1, 0, 1000)), durable(turn_start(5, 1, 4000))]), {
      status: 'busy',
      startedAt: 4000,
    })
  })

  it('turnが閉じれば開始時刻を落とす', () => {
    assert.deepEqual(
      window_turn_state([durable(turn_start(1, 0, 1000)), durable(turn_end(2, 0, { kind: 'completed' }))]),
      { status: 'idle' },
    )
  })

  it('開始イベントが窓に無ければ開始時刻を省く', () => {
    assert.deepEqual(window_turn_state([live_chunk(2.5, 'a1', { type: 'text-delta', index: 0, text: 'half' })]), {
      status: 'busy',
    })
  })

  it('空の窓は待機にする', () => {
    assert.deepEqual(window_turn_state([]), { status: 'idle' })
  })
})

describe('create_session_feedの状態通知', () => {
  it('初回読みでは送らない', () => {
    const feeder = source_with([durable(turn_start(1, 0))], 1)
    const seen = sinks_with()
    const feed = create_session_feed('s1', feeder.source, seen.sinks)
    const read = feed.read()
    assert.equal(read.state.status, 'busy')
    assert.deepEqual(seen.states, [])
    feed.dispose()
  })

  it('状態が変わると送る', () => {
    const base = [durable(turn_start(1, 0)), durable(user_event(2, 'hi'))]
    const feeder = source_with(base, 1)
    const seen = sinks_with()
    const feed = create_session_feed('s1', feeder.source, seen.sinks)
    feed.read()
    feeder.publish([...base, durable(turn_end(3, 0, { kind: 'completed' }))], 2)
    assert.equal(seen.states.length, 1)
    assert.deepEqual(seen.states[0], {
      sessionId: 's1',
      status: 'idle',
      hasMore: false,
      revision: 2,
    })
    feed.dispose()
  })

  it('失敗で閉じると異常を送る', () => {
    const base = [durable(turn_start(1, 0))]
    const feeder = source_with(base, 1)
    const seen = sinks_with()
    const feed = create_session_feed('s1', feeder.source, seen.sinks)
    feed.read()
    assert.equal(seen.states.length, 0)
    feeder.publish([...base, durable(turn_end(2, 0, { kind: 'error', error: { message: 'nope', code: 'E' } }))], 2)
    assert.equal(seen.states.length, 1)
    assert.equal(seen.states[0]?.status, 'error')
    feed.dispose()
  })

  it('版のみの更新では送らない', () => {
    const base = [durable(user_event(2, 'hi'))]
    const feeder = source_with(base, 1)
    const seen = sinks_with()
    const feed = create_session_feed('s1', feeder.source, seen.sinks)
    feed.read()
    feeder.publish([...base], 2)
    assert.equal(seen.items.length, 0)
    assert.deepEqual(seen.states, [])
    feed.dispose()
  })

  it('hasMoreのみの変化で送る', () => {
    const base = [durable(user_event(2, 'hi'))]
    const feeder = source_with(base, 1)
    const seen = sinks_with()
    const feed = create_session_feed('s1', feeder.source, seen.sinks)
    feed.read()
    assert.deepEqual(seen.states, [])
    feeder.publish([...base], 2, true)
    assert.equal(seen.states.length, 1)
    assert.deepEqual(seen.states[0], {
      sessionId: 's1',
      status: 'idle',
      hasMore: true,
      revision: 2,
    })
    feed.dispose()
  })

  it('破棄後は送らない', () => {
    const base = [durable(turn_start(1, 0))]
    const feeder = source_with(base, 1)
    const seen = sinks_with()
    const feed = create_session_feed('s1', feeder.source, seen.sinks)
    feed.read()
    feed.dispose()
    feeder.publish([...base, durable(turn_end(2, 0, { kind: 'completed' }))], 2)
    assert.deepEqual(seen.states, [])
  })
})

describe('create_session_feedの開始時刻', () => {
  const live_only = [live_chunk(2.5, 'a1', { type: 'text-delta', index: 0, text: 'half' })]

  it('初回読みでturnの開始時刻を返す', () => {
    const feeder = source_with([durable(turn_start(1, 0, 1000))], 1)
    const seen = sinks_with()
    const feed = create_session_feed('s1', feeder.source, seen.sinks, () => 9000)
    assert.equal(feed.read().state.turnStartedAt, 1000)
    feed.dispose()
  })

  it('開始イベントが窓に無ければ時計の時刻から数える', () => {
    const feeder = source_with(live_only, 1)
    const seen = sinks_with()
    const feed = create_session_feed('s1', feeder.source, seen.sinks, () => 5000)
    assert.equal(feed.read().state.turnStartedAt, 5000)
    feed.dispose()
  })

  it('fallbackは同じturnの間は動かさない', () => {
    const feeder = source_with(live_only, 1)
    const seen = sinks_with()
    let clock = 5000
    const feed = create_session_feed('s1', feeder.source, seen.sinks, () => clock)
    feed.read()
    clock = 9000
    feeder.publish(live_only, 2, true)
    assert.equal(seen.states.length, 1)
    assert.equal(seen.states[0]?.turnStartedAt, 5000)
    feed.dispose()
  })

  it('turnが終わればfallbackを捨てる', () => {
    const feeder = source_with(live_only, 1)
    const seen = sinks_with()
    let clock = 5000
    const feed = create_session_feed('s1', feeder.source, seen.sinks, () => clock)
    feed.read()
    feeder.publish([durable(turn_start(1, 0, 1000)), durable(turn_end(3, 0, { kind: 'completed' }))], 2)
    assert.equal(seen.states[0]?.status, 'idle')
    assert.equal(seen.states[0]?.turnStartedAt, undefined)
    clock = 9000
    feeder.publish([durable(turn_start(1, 0, 1000)), durable(turn_end(3, 0, { kind: 'completed' })), ...live_only], 3)
    assert.equal(seen.states[1]?.turnStartedAt, 9000)
    feed.dispose()
  })

  it('開始イベントが後から窓に入れば開始時刻に切り替える', () => {
    const feeder = source_with(live_only, 1)
    const seen = sinks_with()
    const feed = create_session_feed('s1', feeder.source, seen.sinks, () => 5000)
    feed.read()
    feeder.publish([durable(turn_start(1, 0, 1000)), ...live_only], 2)
    assert.equal(seen.states.length, 1)
    assert.equal(seen.states[0]?.turnStartedAt, 1000)
    feed.dispose()
  })
})

describe('window_metricsの投影', () => {
  it('データが無ければ省く', () => {
    assert.equal(window_metrics([]), undefined)
  })

  it('usageのpromptを未キャッシュ・キャッシュ読み・キャッシュ書きの合計にする', () => {
    const metrics = window_metrics([
      durable(
        assistant_usage_event(3, { inputTokens: 100, outputTokens: 5, cacheReadTokens: 20, cacheWriteTokens: 3 }),
      ),
    ])
    assert.equal(metrics?.promptTokens, 123)
  })

  it('request/contextのcontext windowを取る', () => {
    assert.equal(window_metrics([durable(request_context_event(2, 128000))])?.contextWindow, 128000)
  })

  it('step開始からassistantまでの時間で速度を出す', () => {
    const metrics = window_metrics([
      durable(step_start(1, 0, 0, 1000)),
      durable(assistant_usage_event(3, { inputTokens: 10, outputTokens: 50 }, 3000)),
    ])
    assert.equal(metrics?.tokensPerSecond, 25)
  })

  it('step開始が窓に無ければ速度を出さない', () => {
    const metrics = window_metrics([durable(assistant_usage_event(3, { inputTokens: 10, outputTokens: 50 }, 3000))])
    assert.equal(metrics?.promptTokens, 10)
    assert.equal(metrics?.tokensPerSecond, undefined)
  })

  it('時間が0以下なら速度を出さない', () => {
    assert.equal(
      window_metrics([
        durable(step_start(1, 0, 0, 3000)),
        durable(assistant_usage_event(3, { inputTokens: 10, outputTokens: 50 }, 3000)),
      ])?.tokensPerSecond,
      undefined,
    )
    assert.equal(
      window_metrics([
        durable(step_start(1, 0, 0, 4000)),
        durable(assistant_usage_event(3, { inputTokens: 10, outputTokens: 50 }, 3000)),
      ])?.tokensPerSecond,
      undefined,
    )
  })

  it('出力0でも経過時間があれば速度0を出す', () => {
    assert.equal(
      window_metrics([
        durable(step_start(1, 0, 0, 1000)),
        durable(assistant_usage_event(3, { inputTokens: 10, outputTokens: 0 }, 3000)),
      ])?.tokensPerSecond,
      0,
    )
  })

  it('複数stepでは最後のusageを取る', () => {
    const metrics = window_metrics([
      durable(step_start(1, 0, 0, 1000)),
      durable(assistant_usage_event(3, { inputTokens: 10, outputTokens: 50 }, 2000)),
      durable(step_start(4, 0, 1, 3000)),
      durable(assistant_usage_event(6, { inputTokens: 70, outputTokens: 30 }, 6000, 0, 1)),
    ])
    assert.equal(metrics?.promptTokens, 70)
    assert.equal(metrics?.tokensPerSecond, 10)
  })

  it('usageの無いassistantでは直前の値を残す', () => {
    assert.deepEqual(
      window_metrics([
        durable(assistant_usage_event(3, { inputTokens: 10, outputTokens: 50 }, 2000)),
        durable(assistant_event(5, [text_block('plain')])),
      ]),
      { promptTokens: 10 },
    )
  })

  it('失敗したattemptでは直前の値を残す', () => {
    assert.equal(
      window_metrics([
        durable(assistant_usage_event(3, { inputTokens: 10, outputTokens: 50 }, 2000)),
        durable(attempt_event(5, 0)),
      ])?.promptTokens,
      10,
    )
  })

  it('中断したassistantのusageも取る', () => {
    assert.equal(
      window_metrics([durable(assistant_usage_event(3, { inputTokens: 10, outputTokens: 50 }, 2000, 0, 0, true))])
        ?.promptTokens,
      10,
    )
  })

  it('直近のstep開始時刻から速度を出す', () => {
    const metrics = window_metrics([
      durable(step_start(1, 0, 0, 1000)),
      durable(assistant_usage_event(3, { inputTokens: 10, outputTokens: 50 }, 3000, 0, 0)),
      durable(step_start(5, 1, 0, 10000)),
      durable(assistant_usage_event(7, { inputTokens: 20, outputTokens: 40 }, 14000, 1, 0)),
    ])
    assert.equal(metrics?.promptTokens, 20)
    assert.equal(metrics?.tokensPerSecond, 10)
  })

  it('最新のrequest/contextがcontext windowを広告しなければ消す', () => {
    assert.equal(
      window_metrics([durable(request_context_event(2, 128000)), durable(request_context_event(4, undefined))])
        ?.contextWindow,
      undefined,
    )
  })
})

describe('create_session_feedのmetrics', () => {
  it('初回読みでmetricsを返す', () => {
    const feeder = source_with(
      [
        durable(request_context_event(1, 64000)),
        durable(assistant_usage_event(2, { inputTokens: 10, outputTokens: 5 })),
      ],
      1,
    )
    const feed = create_session_feed('s1', feeder.source, sinks_with().sinks)
    assert.deepEqual(feed.read().state.metrics, { promptTokens: 10, contextWindow: 64000 })
    feed.dispose()
  })

  it('usageが届くと状態を送る', () => {
    const base = [durable(request_context_event(1, 64000))]
    const feeder = source_with(base, 1)
    const seen = sinks_with()
    const feed = create_session_feed('s1', feeder.source, seen.sinks)
    feed.read()
    feeder.publish([...base, durable(assistant_usage_event(2, { inputTokens: 10, outputTokens: 5 }))], 2)
    assert.equal(seen.states.length, 1)
    assert.deepEqual(seen.states[0]?.metrics, { promptTokens: 10, contextWindow: 64000 })
    feed.dispose()
  })

  it('metricsが変わらなければ送らない', () => {
    const base = [
      durable(step_start(1, 0, 0, 1000)),
      durable(assistant_usage_event(2, { inputTokens: 10, outputTokens: 5 }, 2000)),
    ]
    const feeder = source_with(base, 1)
    const seen = sinks_with()
    const feed = create_session_feed('s1', feeder.source, seen.sinks)
    feed.read()
    feeder.publish([...base, durable(user_event(3, 'hi'))], 2)
    assert.deepEqual(seen.states, [])
    feed.dispose()
  })
})
