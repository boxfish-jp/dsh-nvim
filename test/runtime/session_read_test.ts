import assert from 'node:assert/strict'
import type {
  SessionReadAction,
  SessionReadFrame,
  SessionReadState,
} from '@deepseek-ai/dsh-client-ui-session-status/types'
import type { SessionId } from '@deepseek-ai/dsh-session/types'
import { describe, it, vi } from 'vitest'
import {
  create_session_read,
  type SessionReadRemote,
  type SessionUnreadParams,
} from '../../src/runtime/session_read.ts'

const stream_with = <T>() => {
  const queue: T[] = []
  let pending: ((result: IteratorResult<T>) => void) | undefined
  let finished = false
  let disposed = false
  const finish = (): void => {
    finished = true
    if (pending !== undefined) {
      const resolve = pending
      pending = undefined
      resolve({ done: true, value: undefined })
    }
  }
  return {
    stream: {
      dispose: (): void => {
        disposed = true
        finish()
      },
      [Symbol.asyncIterator]: () => ({
        next: (): Promise<IteratorResult<T>> => {
          if (queue.length > 0) return Promise.resolve({ done: false, value: queue.shift() as T })
          if (finished) return Promise.resolve({ done: true, value: undefined })
          return new Promise((resolve) => {
            pending = resolve
          })
        },
      }),
    },
    push: (value: T): void => {
      if (pending !== undefined) {
        const resolve = pending
        pending = undefined
        resolve({ done: false, value })
        return
      }
      queue.push(value)
    },
    finish,
    disposed: (): boolean => disposed,
  }
}

const remote_with = () => {
  const follows: ReturnType<typeof stream_with<SessionReadFrame>>[] = []
  const signals: Array<AbortSignal | undefined> = []
  const marks: Array<{ readonly sessionId: string; readonly action: SessionReadAction }> = []
  let answer: (sessionId: string, action: SessionReadAction) => Promise<void> = async () => {}
  let nextFollowError: Error | undefined
  const remote: SessionReadRemote = {
    follow: (signal) => {
      signals.push(signal)
      const error = nextFollowError
      if (error !== undefined) {
        nextFollowError = undefined
        throw error
      }
      const created = stream_with<SessionReadFrame>()
      follows.push(created)
      return created.stream
    },
    mark: (sessionId, action) => {
      marks.push({ sessionId, action })
      return answer(sessionId, action)
    },
  }
  return {
    remote,
    follows,
    signals,
    marks,
    answer_with: (next: (sessionId: string, action: SessionReadAction) => Promise<void>): void => {
      answer = next
    },
    fail_next_follow: (error: Error): void => {
      nextFollowError = error
    },
  }
}

const record = (values: {
  readonly sessionId: string
  readonly completedTurn?: number
  readonly readTurn?: number
  readonly manualUnread?: boolean
  readonly failed?: boolean
}): SessionReadState => ({
  sessionId: values.sessionId as SessionId,
  completedTurn: values.completedTurn ?? 0,
  failed: values.failed ?? false,
  readTurn: values.readTurn ?? 0,
  manualUnread: values.manualUnread ?? false,
})

const open = (id: string) => ({ id })

const flush = (): Promise<void> => new Promise((resolve) => setTimeout(resolve, 0))

describe('create_session_read', () => {
  it('baselineを未読のid配列でsinkへ流す', async () => {
    const frames: SessionUnreadParams[] = []
    const fake = remote_with()
    const follower = create_session_read(fake.remote, (params) => frames.push(params))
    fake.follows[0]?.push({
      type: 'baseline',
      items: [
        record({ sessionId: 'a', completedTurn: 2, readTurn: 1 }),
        record({ sessionId: 'b', completedTurn: 2, readTurn: 2 }),
        record({ sessionId: 'c', completedTurn: 0, readTurn: 0, manualUnread: true }),
      ],
    })
    await flush()
    assert.deepEqual(frames, [{ type: 'baseline', unread: ['a', 'c'] }])
    follower.dispose()
  })

  it('changedを1件の真偽でsinkへ流す', async () => {
    const frames: SessionUnreadParams[] = []
    const fake = remote_with()
    const follower = create_session_read(fake.remote, (params) => frames.push(params))
    fake.follows[0]?.push({ type: 'changed', state: record({ sessionId: 'a', completedTurn: 2, readTurn: 1 }) })
    fake.follows[0]?.push({ type: 'changed', state: record({ sessionId: 'a', completedTurn: 2, readTurn: 2 }) })
    await flush()
    assert.deepEqual(frames, [
      { type: 'changed', sessionId: 'a', unread: true },
      { type: 'changed', sessionId: 'a', unread: false },
    ])
    follower.dispose()
  })

  it('openedはrecordが無ければmarkしない', () => {
    const fake = remote_with()
    const follower = create_session_read(fake.remote, () => {})
    follower.opened(open('a'))
    assert.deepEqual(fake.marks, [])
    follower.dispose()
  })

  it('openedは未読のセッションをreadにする', async () => {
    const fake = remote_with()
    const follower = create_session_read(fake.remote, () => {})
    fake.follows[0]?.push({ type: 'baseline', items: [record({ sessionId: 'a', completedTurn: 3, readTurn: 1 })] })
    await flush()
    follower.opened(open('a'))
    assert.deepEqual(fake.marks, [{ sessionId: 'a', action: { type: 'read', throughTurn: 3 } }])
    follower.dispose()
  })

  it('openedは既読のセッションをmarkしない', async () => {
    const fake = remote_with()
    const follower = create_session_read(fake.remote, () => {})
    fake.follows[0]?.push({ type: 'baseline', items: [record({ sessionId: 'a', completedTurn: 3, readTurn: 3 })] })
    await flush()
    follower.opened(open('a'))
    assert.deepEqual(fake.marks, [])
    follower.dispose()
  })

  it('openedはmanualUnreadをreadで消す', async () => {
    const fake = remote_with()
    const follower = create_session_read(fake.remote, () => {})
    fake.follows[0]?.push({
      type: 'baseline',
      items: [record({ sessionId: 'a', completedTurn: 3, readTurn: 3, manualUnread: true })],
    })
    await flush()
    follower.opened(open('a'))
    assert.deepEqual(fake.marks, [{ sessionId: 'a', action: { type: 'read', throughTurn: 3 } }])
    follower.dispose()
  })

  it('open中のchangedはacknowledgeで再既読する', async () => {
    const fake = remote_with()
    const follower = create_session_read(fake.remote, () => {})
    fake.follows[0]?.push({ type: 'baseline', items: [record({ sessionId: 'a', completedTurn: 3, readTurn: 3 })] })
    await flush()
    follower.opened(open('a'))
    fake.follows[0]?.push({ type: 'changed', state: record({ sessionId: 'a', completedTurn: 5, readTurn: 3 }) })
    await flush()
    assert.deepEqual(fake.marks, [{ sessionId: 'a', action: { type: 'acknowledge', throughTurn: 5 } }])
    follower.dispose()
  })

  it('open中のmanualUnreadは消さずacknowledgeだけにする', async () => {
    const frames: SessionUnreadParams[] = []
    const fake = remote_with()
    const follower = create_session_read(fake.remote, (params) => frames.push(params))
    follower.opened(open('a'))
    fake.follows[0]?.push({
      type: 'changed',
      state: record({ sessionId: 'a', completedTurn: 5, readTurn: 4, manualUnread: true }),
    })
    await flush()
    assert.deepEqual(fake.marks, [{ sessionId: 'a', action: { type: 'acknowledge', throughTurn: 5 } }])
    assert.deepEqual(frames, [{ type: 'changed', sessionId: 'a', unread: true }])
    follower.dispose()
  })

  it('acknowledgeするopenセッションは未読を表示しない', async () => {
    const frames: SessionUnreadParams[] = []
    const fake = remote_with()
    const follower = create_session_read(fake.remote, (params) => frames.push(params))
    follower.opened(open('a'))
    fake.follows[0]?.push({ type: 'changed', state: record({ sessionId: 'a', completedTurn: 5, readTurn: 4 }) })
    await flush()
    assert.deepEqual(frames, [{ type: 'changed', sessionId: 'a', unread: false }])
    follower.dispose()
  })

  it('同じターンへは一度しかmarkしない', async () => {
    const fake = remote_with()
    const follower = create_session_read(fake.remote, () => {})
    follower.opened(open('a'))
    fake.follows[0]?.push({ type: 'changed', state: record({ sessionId: 'a', completedTurn: 5, readTurn: 4 }) })
    fake.follows[0]?.push({ type: 'changed', state: record({ sessionId: 'a', completedTurn: 5, readTurn: 4 }) })
    await flush()
    assert.equal(fake.marks.length, 1)
    follower.dispose()
  })

  it('markの失敗後は同じターンを再送する', async () => {
    const fake = remote_with()
    const follower = create_session_read(fake.remote, () => {})
    fake.follows[0]?.push({ type: 'baseline', items: [record({ sessionId: 'a', completedTurn: 1 })] })
    await flush()
    let attempts = 0
    fake.answer_with(async () => {
      attempts += 1
      if (attempts === 1) throw new Error('mark rejected')
    })
    follower.opened(open('a'))
    await flush()
    fake.follows[0]?.push({ type: 'changed', state: record({ sessionId: 'a', completedTurn: 1 }) })
    await flush()
    assert.deepEqual(
      fake.marks.map((entry) => entry.action),
      [
        { type: 'read', throughTurn: 1 },
        { type: 'acknowledge', throughTurn: 1 },
      ],
    )
    follower.dispose()
  })

  it('同じidの再openではmarkしない', async () => {
    const fake = remote_with()
    const follower = create_session_read(fake.remote, () => {})
    fake.follows[0]?.push({ type: 'baseline', items: [record({ sessionId: 'a', completedTurn: 2 })] })
    await flush()
    follower.opened(open('a'))
    follower.opened(open('a'))
    assert.equal(fake.marks.length, 1)
    follower.dispose()
  })

  it('recordが後から届いたbaselineでmanualUnreadをreadで消す', async () => {
    const fake = remote_with()
    const follower = create_session_read(fake.remote, () => {})
    follower.opened(open('a'))
    assert.deepEqual(fake.marks, [])
    fake.follows[0]?.push({
      type: 'baseline',
      items: [record({ sessionId: 'a', completedTurn: 2, readTurn: 2, manualUnread: true })],
    })
    await flush()
    assert.deepEqual(fake.marks, [{ sessionId: 'a', action: { type: 'read', throughTurn: 2 } }])
    follower.dispose()
  })

  it('別セッションのchangedではmarkしない', async () => {
    const fake = remote_with()
    const follower = create_session_read(fake.remote, () => {})
    follower.opened(open('a'))
    fake.follows[0]?.push({ type: 'changed', state: record({ sessionId: 'b', completedTurn: 5 }) })
    await flush()
    assert.deepEqual(fake.marks, [])
    follower.dispose()
  })

  it('closedはmarkせず解除する', async () => {
    const fake = remote_with()
    const follower = create_session_read(fake.remote, () => {})
    fake.follows[0]?.push({ type: 'baseline', items: [record({ sessionId: 'a', completedTurn: 3, readTurn: 1 })] })
    await flush()
    follower.opened(open('a'))
    follower.closed('a')
    fake.follows[0]?.push({ type: 'changed', state: record({ sessionId: 'a', completedTurn: 6 }) })
    await flush()
    assert.deepEqual(fake.marks, [{ sessionId: 'a', action: { type: 'read', throughTurn: 3 } }])
    follower.dispose()
  })

  it('disposeでabortしてstreamをdisposeする', () => {
    const fake = remote_with()
    const follower = create_session_read(fake.remote, () => {})
    follower.dispose()
    assert.equal(fake.signals[0]?.aborted, true)
    assert.equal(fake.follows[0]?.disposed(), true)
  })

  it('markの失敗をlogに流して投げない', async () => {
    const logs: string[] = []
    const fake = remote_with()
    const follower = create_session_read(
      fake.remote,
      () => {},
      (message) => logs.push(message),
    )
    fake.follows[0]?.push({ type: 'baseline', items: [record({ sessionId: 'a', completedTurn: 1 })] })
    await flush()
    fake.answer_with(async () => {
      throw new Error('mark rejected')
    })
    follower.opened(open('a'))
    await flush()
    assert.deepEqual(logs, ['mark rejected'])
    follower.dispose()
  })

  it('markの同期失敗もlogに流す', async () => {
    const logs: string[] = []
    const fake = remote_with()
    const follower = create_session_read(
      fake.remote,
      () => {},
      (message) => logs.push(message),
    )
    fake.follows[0]?.push({ type: 'baseline', items: [record({ sessionId: 'a', completedTurn: 1 })] })
    await flush()
    fake.answer_with(() => {
      throw new Error('mark exploded')
    })
    assert.doesNotThrow(() => follower.opened(open('a')))
    assert.deepEqual(logs, ['mark exploded'])
    follower.dispose()
  })

  it('followの同期失敗を1回だけlogして再試行する', async () => {
    vi.useFakeTimers()
    try {
      const logs: string[] = []
      const fake = remote_with()
      fake.fail_next_follow(new Error('follow failed'))
      const follower = create_session_read(
        fake.remote,
        () => {},
        (message) => logs.push(message),
      )
      assert.equal(fake.follows.length, 0)
      assert.deepEqual(logs, ['follow failed'])
      await vi.advanceTimersByTimeAsync(1000)
      assert.equal(fake.follows.length, 1)
      follower.dispose()
    } finally {
      vi.useRealTimers()
    }
  })

  it('再購読は指数バックオフし、フレームで1秒に戻る', async () => {
    vi.useFakeTimers()
    try {
      const fake = remote_with()
      const follower = create_session_read(fake.remote, () => {})
      fake.follows[0]?.finish()
      await vi.advanceTimersByTimeAsync(0)
      await vi.advanceTimersByTimeAsync(1000)
      assert.equal(fake.follows.length, 2)
      fake.follows[1]?.finish()
      await vi.advanceTimersByTimeAsync(0)
      await vi.advanceTimersByTimeAsync(1000)
      assert.equal(fake.follows.length, 2)
      await vi.advanceTimersByTimeAsync(1000)
      assert.equal(fake.follows.length, 3)
      fake.follows[2]?.push({ type: 'changed', state: record({ sessionId: 'a' }) })
      await vi.advanceTimersByTimeAsync(0)
      fake.follows[2]?.finish()
      await vi.advanceTimersByTimeAsync(0)
      await vi.advanceTimersByTimeAsync(1000)
      assert.equal(fake.follows.length, 4)
      follower.dispose()
    } finally {
      vi.useRealTimers()
    }
  })

  it('同じ失敗の連続は1回だけlogする', async () => {
    vi.useFakeTimers()
    try {
      const logs: string[] = []
      const fake = remote_with()
      const follower = create_session_read(
        fake.remote,
        () => {},
        (message) => logs.push(message),
      )
      fake.follows[0]?.finish()
      await vi.advanceTimersByTimeAsync(0)
      await vi.advanceTimersByTimeAsync(1000)
      fake.follows[1]?.finish()
      await vi.advanceTimersByTimeAsync(0)
      assert.deepEqual(logs, ['session reading stream ended'])
      follower.dispose()
    } finally {
      vi.useRealTimers()
    }
  })

  it('再購読の間隔は30秒で頭打ちになる', async () => {
    vi.useFakeTimers()
    try {
      const fake = remote_with()
      const follower = create_session_read(fake.remote, () => {})
      for (const delay of [1000, 2000, 4000, 8000, 16000, 30000]) {
        fake.follows.at(-1)?.finish()
        await vi.advanceTimersByTimeAsync(0)
        await vi.advanceTimersByTimeAsync(delay)
      }
      const capped = fake.follows.length
      fake.follows.at(-1)?.finish()
      await vi.advanceTimersByTimeAsync(0)
      await vi.advanceTimersByTimeAsync(29000)
      assert.equal(fake.follows.length, capped)
      await vi.advanceTimersByTimeAsync(1000)
      assert.equal(fake.follows.length, capped + 1)
      follower.dispose()
    } finally {
      vi.useRealTimers()
    }
  })

  it('待機中のdisposeでは再購読しない', async () => {
    vi.useFakeTimers()
    try {
      const fake = remote_with()
      const follower = create_session_read(fake.remote, () => {})
      fake.follows[0]?.finish()
      await vi.advanceTimersByTimeAsync(0)
      follower.dispose()
      await vi.advanceTimersByTimeAsync(60000)
      assert.equal(fake.follows.length, 1)
    } finally {
      vi.useRealTimers()
    }
  })
})
