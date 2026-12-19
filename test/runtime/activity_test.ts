import assert from 'node:assert/strict'
import type { JobFollowFrame, JobListFrame, JobView } from '@deepseek-ai/dsh-api-job-controller/types'
import type { ProjectionsFace } from '@deepseek-ai/dsh-api-session-controller/client'
import type { ObservableSnapshot } from '@deepseek-ai/dsh-client-store'
import { describe, it } from 'vitest'
import { create_activity_tracker, type JobRemote } from '../../src/runtime/activity.ts'
import type { SessionCatalog, SessionListView } from '../../src/runtime/session_handlers.ts'
import type { ActivitySnapshotParams, JobOutputParams } from '../../src/wire/protocol.ts'

const list_with = (initial: SessionListView) => {
  let current = initial
  const listeners = new Set<() => void>()
  return {
    source: {
      getSnapshot: () => current,
      subscribe: (listener: () => void) => {
        listeners.add(listener)
        return () => {
          listeners.delete(listener)
        }
      },
    },
    set: (next: SessionListView): void => {
      current = next
      for (const listener of listeners) listener()
    },
    listener_count: (): number => listeners.size,
  }
}

const face_with = (initial: Record<string, unknown>) => {
  const values = { ...initial }
  const faces = new Map<string, ObservableSnapshot<unknown>>()
  const listeners = new Map<string, Set<() => void>>()
  const faceOf = (key: string): ObservableSnapshot<unknown> => {
    const existing = faces.get(key)
    if (existing !== undefined) return existing
    const face: ObservableSnapshot<unknown> = {
      getSnapshot: () => values[key],
      subscribe: (listener: () => void) => {
        const set = listeners.get(key) ?? new Set<() => void>()
        set.add(listener)
        listeners.set(key, set)
        return () => {
          set.delete(listener)
        }
      },
    }
    faces.set(key, face)
    return face
  }
  return {
    reader: { faceOf } satisfies ProjectionsFace,
    set: (key: string, value: unknown): void => {
      values[key] = value
      for (const listener of listeners.get(key) ?? []) listener()
    },
    listener_count: (key: string): number => listeners.get(key)?.size ?? 0,
  }
}

const catalog_with = (
  list: SessionCatalog['list'],
  refreshProjections: SessionCatalog['refreshProjections'] = async () => {},
): SessionCatalog => ({
  list,
  retain: () => {
    throw new Error('unexpected retain')
  },
  refresh: async () => {},
  refreshProjections,
  create: async () => 'created-id',
  search: async () => ({ ok: true, value: { items: [], hasMore: false } }),
  scopeOf: () => undefined,
  listCommands: async () => [],
  modelCatalog: async () => ({
    default: { provider: 'p', model: 'm' },
    routableProviders: [],
    groups: [],
    failures: [],
  }),
  permissionCatalog: async () => ({
    options: [],
    defaultOptions: [],
    defaultPreset: 'workspace-write',
  }),
  selectModel: async (request) => ({
    selected: {
      provider: request.provider,
      model: request.model,
      ...(request.reasoningEffort === undefined ? {} : { reasoningEffort: request.reasoningEffort }),
    },
  }),
})

const timing = (values: {
  readonly settledMs: number
  readonly since?: number
  readonly completed?: boolean
  readonly endedAt?: number
}) => ({
  settledMs: values.settledMs,
  ...(values.since === undefined ? {} : { active: { since: values.since, through: values.since } }),
  ...(values.completed === undefined ? {} : { lastTurnCompleted: values.completed }),
  ...(values.endedAt === undefined ? {} : { lastTurnEndedAt: values.endedAt }),
})

const last_of = (pushed: readonly ActivitySnapshotParams[]): ActivitySnapshotParams => {
  const last = pushed[pushed.length - 1]
  assert.ok(last !== undefined)
  return last
}

const snapshot_clone = (view: SessionListView): SessionListView => ({
  ids: [...view.ids],
  byId: { ...view.byId },
  phase: view.phase,
  ...(view.projectionsBySession === undefined ? {} : { projectionsBySession: { ...view.projectionsBySession } }),
})

describe('create_activity_tracker', () => {
  it('開いているセッションの直下subagentだけを行にする', () => {
    const pushed: ActivitySnapshotParams[] = []
    const list = list_with({
      ids: ['root', 'child', 'grand', 'other'],
      byId: {
        root: { displayTitle: 'root', running: true },
        child: { displayTitle: 'child', running: true, parentId: 'root' },
        grand: { displayTitle: 'grand', running: true, parentId: 'child' },
        other: { displayTitle: 'other', running: true },
      },
      phase: 'ready',
    })
    const face = face_with({ subagentCatalog: [] })
    const tracker = create_activity_tracker(catalog_with(list.source), (params) => pushed.push(params), {
      now: () => 0,
    })
    tracker.opened({ id: 'root', projections: face.reader })
    assert.deepEqual(
      last_of(pushed).rows.map((row) => row.id),
      ['child'],
    )
    assert.equal(last_of(pushed).sessionId, 'root')
    tracker.dispose()
  })

  it('稼働中は立ち上げ順、終了したものは新しい終了順に並べる', () => {
    const pushed: ActivitySnapshotParams[] = []
    const list = list_with({
      ids: ['root', 'a', 'b', 'c', 'd'],
      byId: {
        root: { displayTitle: 'root', running: true },
        a: { displayTitle: 'a', running: true, parentId: 'root' },
        b: { displayTitle: 'b', running: true, parentId: 'root' },
        c: { displayTitle: 'c', running: false, parentId: 'root' },
        d: { displayTitle: 'd', running: false, parentId: 'root' },
      },
      phase: 'ready',
      projectionsBySession: {
        a: { values: { subagentTiming: timing({ settledMs: 0 }) } },
        b: { values: { subagentTiming: timing({ settledMs: 0 }) } },
        c: { values: { subagentTiming: timing({ settledMs: 10, completed: true, endedAt: 500 }) } },
        d: { values: { subagentTiming: timing({ settledMs: 10, completed: true, endedAt: 900 }) } },
      },
    })
    const face = face_with({
      subagentCatalog: [
        { id: 'a', createdAt: 300 },
        { id: 'b', createdAt: 100 },
        { id: 'c', createdAt: 50 },
        { id: 'd', createdAt: 60 },
      ],
    })
    const tracker = create_activity_tracker(catalog_with(list.source), (params) => pushed.push(params), {
      now: () => 1000,
    })
    tracker.opened({ id: 'root', projections: face.reader })
    assert.deepEqual(
      last_of(pushed).rows.map((row) => row.id),
      ['b', 'a', 'd', 'c'],
    )
    tracker.dispose()
  })

  it('稼働中はactive開始からの経過、無ければcreatedAtからの経過を出す', () => {
    const pushed: ActivitySnapshotParams[] = []
    const list = list_with({
      ids: ['root', 'timed', 'plain'],
      byId: {
        root: { displayTitle: 'root', running: true },
        timed: { displayTitle: 'timed', running: true, parentId: 'root' },
        plain: { displayTitle: 'plain', running: true, parentId: 'root' },
      },
      phase: 'ready',
      projectionsBySession: {
        timed: { values: { subagentTiming: timing({ settledMs: 1000, since: 5000 }) } },
      },
    })
    const face = face_with({
      subagentCatalog: [
        { id: 'timed', createdAt: 100 },
        { id: 'plain', createdAt: 4000 },
      ],
    })
    const tracker = create_activity_tracker(catalog_with(list.source), (params) => pushed.push(params), {
      now: () => 10000,
    })
    tracker.opened({ id: 'root', projections: face.reader })
    const elapsed = new Map(last_of(pushed).rows.map((row) => [row.id, row.elapsedMs]))
    assert.equal(elapsed.get('timed'), 6000)
    assert.equal(elapsed.get('plain'), 6000)
    tracker.dispose()
  })

  it('runningがfalseでもtimingのactiveがあれば稼働中として扱う', () => {
    const pushed: ActivitySnapshotParams[] = []
    const list = list_with({
      ids: ['root', 'child', 'done'],
      byId: {
        root: { displayTitle: 'root', running: true },
        child: { displayTitle: 'child', running: false, parentId: 'root' },
        done: { displayTitle: 'done', running: false, parentId: 'root' },
      },
      phase: 'ready',
      projectionsBySession: {
        child: { values: { subagentTiming: timing({ settledMs: 1000, since: 5000 }) } },
        done: { values: { subagentTiming: timing({ settledMs: 10, completed: true }) } },
      },
    })
    const tracker = create_activity_tracker(catalog_with(list.source), (params) => pushed.push(params), {
      now: () => 10000,
    })
    tracker.opened({ id: 'root', projections: face_with({ subagentCatalog: [] }).reader })
    const rows = last_of(pushed).rows
    assert.equal(rows[0]?.id, 'child')
    assert.equal(rows[0]?.state, 'running')
    assert.equal(rows[0]?.elapsedMs, 6000)
    tracker.dispose()
  })

  it('runningでactiveが無いtimingはsettledMsを経過にする', () => {
    const pushed: ActivitySnapshotParams[] = []
    const list = list_with({
      ids: ['root', 'child'],
      byId: {
        root: { displayTitle: 'root', running: true },
        child: { displayTitle: 'child', running: true, parentId: 'root' },
      },
      phase: 'ready',
      projectionsBySession: {
        child: { values: { subagentTiming: timing({ settledMs: 7000 }) } },
      },
    })
    const tracker = create_activity_tracker(catalog_with(list.source), (params) => pushed.push(params), {
      now: () => 10000,
    })
    tracker.opened({
      id: 'root',
      projections: face_with({ subagentCatalog: [{ id: 'child', createdAt: 100 }] }).reader,
    })
    assert.equal(last_of(pushed).rows[0]?.elapsedMs, 7000)
    tracker.dispose()
  })

  it('正常終了・異常終了・不明を分ける', () => {
    const pushed: ActivitySnapshotParams[] = []
    const list = list_with({
      ids: ['root', 'ok', 'bad', 'unknown', 'live'],
      byId: {
        root: { displayTitle: 'root', running: true },
        ok: { displayTitle: 'ok', running: false, parentId: 'root' },
        bad: { displayTitle: 'bad', running: false, parentId: 'root' },
        unknown: { displayTitle: 'unknown', running: false, parentId: 'root' },
        live: { displayTitle: 'live', running: true, parentId: 'root' },
      },
      phase: 'ready',
      projectionsBySession: {
        ok: { values: { subagentTiming: timing({ settledMs: 10, completed: true }) } },
        bad: { values: { subagentTiming: timing({ settledMs: 10, completed: false }) } },
      },
    })
    const tracker = create_activity_tracker(catalog_with(list.source), (params) => pushed.push(params), {
      now: () => 0,
    })
    tracker.opened({ id: 'root', projections: face_with({ subagentCatalog: [] }).reader })
    const state = new Map(last_of(pushed).rows.map((row) => [row.id, row.state]))
    assert.equal(state.get('ok'), 'completed')
    assert.equal(state.get('bad'), 'failed')
    assert.equal(state.get('unknown'), 'unknown')
    assert.equal(state.get('live'), 'running')
    tracker.dispose()
  })

  it('subagentを開いているときは親のidを含める', () => {
    const pushed: ActivitySnapshotParams[] = []
    const list = list_with({
      ids: ['root', 'child'],
      byId: {
        root: { displayTitle: 'root title', running: true },
        child: { displayTitle: 'child', running: true, parentId: 'root' },
      },
      phase: 'ready',
    })
    const tracker = create_activity_tracker(catalog_with(list.source), (params) => pushed.push(params), {
      now: () => 0,
    })
    tracker.opened({ id: 'child', projections: face_with({ subagentCatalog: [] }).reader })
    assert.equal(last_of(pushed).parent, 'root')
    tracker.dispose()
  })

  it('catalogと一覧の子をidで合わせる', () => {
    const pushed: ActivitySnapshotParams[] = []
    const list = list_with({
      ids: ['root', 'a', 'b'],
      byId: {
        root: { displayTitle: 'root', running: true },
        a: { displayTitle: 'a', running: true, parentId: 'root' },
        b: { displayTitle: 'b', running: true, parentId: 'root' },
      },
      phase: 'ready',
    })
    const face = face_with({
      subagentCatalog: [
        { id: 'a', createdAt: 100 },
        { id: 'c', createdAt: 300 },
      ],
    })
    const tracker = create_activity_tracker(catalog_with(list.source), (params) => pushed.push(params), {
      now: () => 0,
    })
    tracker.opened({ id: 'root', projections: face.reader })
    assert.deepEqual(
      last_of(pushed)
        .rows.map((row) => row.id)
        .sort(),
      ['a', 'b', 'c'],
    )
    tracker.dispose()
  })

  it('externalのcatalog行は出さない', () => {
    const pushed: ActivitySnapshotParams[] = []
    const list = list_with({ ids: ['root'], byId: { root: { displayTitle: 'root', running: true } }, phase: 'ready' })
    const face = face_with({
      subagentCatalog: [
        { id: 'ext', createdAt: 100, mode: 'external' },
        { id: 'local', createdAt: 200, mode: 'continuable' },
      ],
    })
    const tracker = create_activity_tracker(catalog_with(list.source), (params) => pushed.push(params), {
      now: () => 0,
    })
    tracker.opened({ id: 'root', projections: face.reader })
    assert.deepEqual(
      last_of(pushed).rows.map((row) => row.id),
      ['local'],
    )
    tracker.dispose()
  })

  it('同じ内容は一度しかpushしない', () => {
    const pushed: ActivitySnapshotParams[] = []
    const list = list_with({
      ids: ['root', 'child'],
      byId: {
        root: { displayTitle: 'root', running: true },
        child: { displayTitle: 'child', running: true, parentId: 'root' },
      },
      phase: 'ready',
    })
    const face = face_with({ subagentCatalog: [{ id: 'child', createdAt: 100 }] })
    const tracker = create_activity_tracker(catalog_with(list.source), (params) => pushed.push(params), {
      now: () => 500,
    })
    tracker.opened({ id: 'root', projections: face.reader })
    tracker.opened({ id: 'root', projections: face.reader })
    list.set(snapshot_clone(list.source.getSnapshot()))
    assert.equal(pushed.length, 1)
    tracker.dispose()
  })

  it('catalogが変われば行を更新する', () => {
    const pushed: ActivitySnapshotParams[] = []
    const list = list_with({
      ids: ['root', 'child'],
      byId: {
        root: { displayTitle: 'root', running: true },
        child: { displayTitle: 'child', running: true, parentId: 'root' },
      },
      phase: 'ready',
    })
    const face = face_with({ subagentCatalog: [{ id: 'child', createdAt: 1000 }] })
    const tracker = create_activity_tracker(catalog_with(list.source), (params) => pushed.push(params), {
      now: () => 4000,
    })
    tracker.opened({ id: 'root', projections: face.reader })
    face.set('subagentCatalog', [{ id: 'child', createdAt: 2000 }])
    assert.equal(last_of(pushed).rows[0]?.elapsedMs, 2000)
    tracker.dispose()
  })

  it('openが変わると前のcatalog購読を解除する', () => {
    const list = list_with({ ids: [], byId: {}, phase: 'ready' })
    const first = face_with({ subagentCatalog: [] })
    const second = face_with({ subagentCatalog: [] })
    const tracker = create_activity_tracker(catalog_with(list.source), () => {}, { now: () => 0 })
    tracker.opened({ id: 'first', projections: first.reader })
    assert.equal(first.listener_count('subagentCatalog'), 1)
    tracker.opened({ id: 'second', projections: second.reader })
    assert.equal(first.listener_count('subagentCatalog'), 0)
    assert.equal(second.listener_count('subagentCatalog'), 1)
    tracker.dispose()
  })

  it('閉じたセッションは空の行で消す', () => {
    const pushed: ActivitySnapshotParams[] = []
    const list = list_with({
      ids: ['root', 'child'],
      byId: {
        root: { displayTitle: 'root', running: true },
        child: { displayTitle: 'child', running: true, parentId: 'root' },
      },
      phase: 'ready',
    })
    const tracker = create_activity_tracker(catalog_with(list.source), (params) => pushed.push(params), {
      now: () => 0,
    })
    tracker.opened({ id: 'root', projections: face_with({ subagentCatalog: [] }).reader })
    tracker.closed('root')
    assert.deepEqual(last_of(pushed).rows, [])
    tracker.dispose()
  })

  it('別セッションを閉じても開いている行は消えない', () => {
    const pushed: ActivitySnapshotParams[] = []
    const list = list_with({
      ids: ['root', 'child'],
      byId: {
        root: { displayTitle: 'root', running: true },
        child: { displayTitle: 'child', running: true, parentId: 'root' },
      },
      phase: 'ready',
    })
    const tracker = create_activity_tracker(catalog_with(list.source), (params) => pushed.push(params), {
      now: () => 0,
    })
    tracker.opened({ id: 'root', projections: face_with({ subagentCatalog: [] }).reader })
    tracker.closed('other')
    assert.deepEqual(
      last_of(pushed).rows.map((row) => row.id),
      ['child'],
    )
    tracker.dispose()
  })

  it('disposeで購読を解除する', () => {
    const list = list_with({ ids: [], byId: {}, phase: 'ready' })
    const face = face_with({ subagentCatalog: [] })
    const tracker = create_activity_tracker(catalog_with(list.source), () => {}, { now: () => 0 })
    tracker.opened({ id: 'root', projections: face.reader })
    assert.equal(list.listener_count(), 1)
    assert.equal(face.listener_count('subagentCatalog'), 1)
    tracker.dispose()
    assert.equal(list.listener_count(), 0)
    assert.equal(face.listener_count('subagentCatalog'), 0)
  })

  it('dispose後の読み直しはpushしない', async () => {
    const pushed: ActivitySnapshotParams[] = []
    let finish: () => void = () => {}
    const list = list_with({
      ids: ['root', 'child'],
      byId: {
        root: { displayTitle: 'root', running: true },
        child: { displayTitle: 'child', running: true, parentId: 'root' },
      },
      phase: 'ready',
    })
    const tracker = create_activity_tracker(
      catalog_with(list.source, () => {
        return new Promise<void>((resolve) => {
          finish = resolve
        })
      }),
      (params) => pushed.push(params),
      { now: () => 0 },
    )
    tracker.opened({ id: 'root', projections: face_with({ subagentCatalog: [] }).reader })
    const before = pushed.length
    tracker.dispose()
    finish()
    await Promise.resolve()
    assert.equal(pushed.length, before)
  })

  it('timingが無い子は一度だけ読み直す', async () => {
    const asked: string[] = []
    let finish: () => void = () => {}
    const list = list_with({
      ids: ['root', 'child'],
      byId: {
        root: { displayTitle: 'root', running: true },
        child: { displayTitle: 'child', running: true, parentId: 'root' },
      },
      phase: 'ready',
    })
    const tracker = create_activity_tracker(
      catalog_with(list.source, (session_id) => {
        asked.push(String(session_id))
        return new Promise<void>((resolve) => {
          finish = resolve
        })
      }),
      () => {},
      { now: () => 0 },
    )
    tracker.opened({ id: 'root', projections: face_with({ subagentCatalog: [] }).reader })
    list.set(snapshot_clone(list.source.getSnapshot()))
    assert.deepEqual(asked, ['child'])
    finish()
    await Promise.resolve()
    tracker.dispose()
  })

  it('終了した子のtimingも一度読み直す', async () => {
    const asked: string[] = []
    const list = list_with({
      ids: ['root', 'child'],
      byId: {
        root: { displayTitle: 'root', running: true },
        child: { displayTitle: 'child', running: false, parentId: 'root' },
      },
      phase: 'ready',
    })
    const tracker = create_activity_tracker(
      catalog_with(list.source, (session_id) => {
        asked.push(String(session_id))
        return Promise.resolve()
      }),
      () => {},
      { now: () => 0 },
    )
    tracker.opened({ id: 'root', projections: face_with({ subagentCatalog: [] }).reader })
    await Promise.resolve()
    assert.deepEqual(asked, ['child'])
    tracker.dispose()
  })

  it('timingの読み直しに失敗したら次のpushで再試行する', async () => {
    const asked: string[] = []
    let attempts = 0
    const list = list_with({
      ids: ['root', 'child'],
      byId: {
        root: { displayTitle: 'root', running: true },
        child: { displayTitle: 'child', running: true, parentId: 'root' },
      },
      phase: 'ready',
    })
    const tracker = create_activity_tracker(
      catalog_with(list.source, (session_id) => {
        asked.push(String(session_id))
        attempts += 1
        return attempts === 1 ? Promise.reject(new Error('unavailable')) : Promise.resolve()
      }),
      () => {},
      { now: () => 0 },
    )
    tracker.opened({ id: 'root', projections: face_with({ subagentCatalog: [] }).reader })
    await Promise.resolve()
    await Promise.resolve()
    list.set(snapshot_clone(list.source.getSnapshot()))
    assert.deepEqual(asked, ['child', 'child'])
    tracker.dispose()
  })

  it('読み直しがerror状態で解決したら次のpushで再試行する', async () => {
    const asked: string[] = []
    const list = list_with({
      ids: ['root', 'child'],
      byId: {
        root: { displayTitle: 'root', running: true },
        child: { displayTitle: 'child', running: true, parentId: 'root' },
      },
      phase: 'ready',
      projectionsBySession: {
        child: { values: {}, state: 'error' },
      },
    })
    const tracker = create_activity_tracker(
      catalog_with(list.source, (session_id) => {
        asked.push(String(session_id))
        return Promise.resolve()
      }),
      () => {},
      { now: () => 0 },
    )
    tracker.opened({ id: 'root', projections: face_with({ subagentCatalog: [] }).reader })
    await Promise.resolve()
    await Promise.resolve()
    list.set(snapshot_clone(list.source.getSnapshot()))
    assert.deepEqual(asked, ['child', 'child'])
    tracker.dispose()
  })
})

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
    disposed: (): boolean => disposed,
  }
}

const jobs_with = () => {
  const lists: ReturnType<typeof stream_with<JobListFrame>>[] = []
  const follows: ReturnType<typeof stream_with<JobFollowFrame>>[] = []
  const list_requests: unknown[] = []
  const follow_requests: unknown[] = []
  const kill_requests: unknown[] = []
  const remote: JobRemote = {
    list: (request) => {
      list_requests.push(request)
      const created = stream_with<JobListFrame>()
      lists.push(created)
      return created.stream
    },
    follow: (request) => {
      follow_requests.push(request)
      const created = stream_with<JobFollowFrame>()
      follows.push(created)
      return created.stream
    },
    kill: async (request) => {
      kill_requests.push(request)
      return { outcome: 'requested' }
    },
  }
  return { remote, lists, follows, list_requests, follow_requests, kill_requests }
}

const flush = (): Promise<void> => new Promise((resolve) => setTimeout(resolve, 0))

const job = (values: {
  readonly id: string
  readonly status: JobView['status']
  readonly startedAt: number
  readonly finishedAt?: number
  readonly exitCode?: number
  readonly label?: string
  readonly owner?: string
}): JobView => ({
  id: values.id,
  kind: 'bash',
  label: values.label ?? values.id,
  status: values.status,
  startedAt: values.startedAt,
  output: { total: 0, earliest: 0 },
  ...(values.finishedAt === undefined ? {} : { finishedAt: values.finishedAt }),
  ...(values.exitCode === undefined ? {} : { exitCode: values.exitCode }),
  ...(values.owner === undefined ? {} : { owner: values.owner }),
})

describe('create_activity_tracker with jobs', () => {
  const root_list = () =>
    list_with({
      ids: ['root', 'child'],
      byId: {
        root: { displayTitle: 'root', running: true },
        child: { displayTitle: 'child', running: true, parentId: 'root' },
      },
      phase: 'ready',
    })

  it('jobのrosterをsubagentと混ぜて並べる', async () => {
    const pushed: ActivitySnapshotParams[] = []
    const list = root_list()
    const jobs = jobs_with()
    const face = face_with({ subagentCatalog: [{ id: 'child', createdAt: 150 }] })
    const tracker = create_activity_tracker(catalog_with(list.source), (params) => pushed.push(params), {
      now: () => 1000,
      jobs: jobs.remote,
    })
    tracker.opened({ id: 'root', projections: face.reader })
    jobs.lists[0]?.push({
      type: 'rows',
      jobs: [
        job({ id: 'j2', status: 'running', startedAt: 200 }),
        job({ id: 'j1', status: 'running', startedAt: 100 }),
        job({ id: 'j0', status: 'completed', startedAt: 50, finishedAt: 300, exitCode: 0 }),
      ],
    })
    await flush()
    assert.deepEqual(
      last_of(pushed).rows.map((entry) => entry.id),
      ['j1', 'child', 'j2', 'j0'],
    )
    assert.deepEqual(jobs.list_requests[0], { sessionId: 'root' })
    tracker.dispose()
  })

  it('jobの状態を印に分ける', async () => {
    const pushed: ActivitySnapshotParams[] = []
    const list = root_list()
    const jobs = jobs_with()
    const tracker = create_activity_tracker(catalog_with(list.source), (params) => pushed.push(params), {
      now: () => 1000,
      jobs: jobs.remote,
    })
    tracker.opened({ id: 'root', projections: face_with({ subagentCatalog: [] }).reader })
    jobs.lists[0]?.push({
      type: 'rows',
      jobs: [
        job({ id: 'a', status: 'running', startedAt: 10 }),
        job({ id: 'b', status: 'stopping', startedAt: 20 }),
        job({ id: 'c', status: 'completed', startedAt: 30, finishedAt: 40, exitCode: 0 }),
        job({ id: 'd', status: 'completed', startedAt: 50, finishedAt: 60, exitCode: 2 }),
        job({ id: 'e', status: 'failed', startedAt: 70, finishedAt: 80 }),
        job({ id: 'f', status: 'killed', startedAt: 90, finishedAt: 100 }),
      ],
    })
    await flush()
    const states = new Map(last_of(pushed).rows.map((entry) => [entry.id, entry.state]))
    assert.equal(states.get('a'), 'running')
    assert.equal(states.get('b'), 'running')
    assert.equal(states.get('c'), 'completed')
    assert.equal(states.get('d'), 'failed')
    assert.equal(states.get('e'), 'failed')
    assert.equal(states.get('f'), 'stopped')
    tracker.dispose()
  })

  it('終了時刻が無いjobは開始時刻で止まる', async () => {
    const pushed: ActivitySnapshotParams[] = []
    const list = root_list()
    const jobs = jobs_with()
    const tracker = create_activity_tracker(catalog_with(list.source), (params) => pushed.push(params), {
      now: () => 1000,
      jobs: jobs.remote,
    })
    tracker.opened({ id: 'root', projections: face_with({ subagentCatalog: [] }).reader })
    jobs.lists[0]?.push({ type: 'rows', jobs: [job({ id: 'j1', status: 'completed', startedAt: 50, exitCode: 0 })] })
    await flush()
    const row = last_of(pushed).rows.find((entry) => entry.id === 'j1')
    assert.equal(row?.state, 'completed')
    assert.equal(row?.elapsedMs, 0)
    tracker.dispose()
  })

  it('followの開始が失敗したらabortしてエラーにする', () => {
    const list = root_list()
    let signal: AbortSignal | undefined
    const remote: JobRemote = {
      ...jobs_with().remote,
      follow: (_request, given) => {
        signal = given
        throw new Error('boom')
      },
    }
    const tracker = create_activity_tracker(catalog_with(list.source), () => {}, { jobs: remote })
    tracker.opened({ id: 'root', projections: face_with({ subagentCatalog: [] }).reader })
    assert.throws(() => tracker.follow('j1'), /boom/)
    assert.equal(signal?.aborted, true)
    tracker.dispose()
  })

  it('listが同期的にthrowしてもabortを解放し、開き直すと再試行する', () => {
    const list = root_list()
    const signals: Array<AbortSignal | undefined> = []
    let attempts = 0
    const remote: JobRemote = {
      ...jobs_with().remote,
      list: (_request, signal) => {
        attempts += 1
        signals.push(signal)
        if (attempts === 1) throw new Error('boom')
        return stream_with<JobListFrame>().stream
      },
    }
    const face = face_with({ subagentCatalog: [] })
    const tracker = create_activity_tracker(catalog_with(list.source), () => {}, { jobs: remote })
    tracker.opened({ id: 'root', projections: face.reader })
    assert.equal(signals[0]?.aborted, true)
    tracker.closed('root')
    tracker.opened({ id: 'root', projections: face.reader })
    assert.equal(attempts, 2)
    tracker.dispose()
  })

  it('job機能が無ければfollowはmethod_not_foundで失敗する', () => {
    const list = root_list()
    const tracker = create_activity_tracker(catalog_with(list.source), () => {}, {})
    tracker.opened({ id: 'root', projections: face_with({ subagentCatalog: [] }).reader })
    assert.throws(
      () => tracker.follow('j1'),
      (cause: unknown) => (cause as { readonly code?: string }).code === 'method_not_found',
    )
    tracker.dispose()
  })

  it('timingが取れた後に失われたらもう一度読み直す', async () => {
    const asked: string[] = []
    const list = list_with({
      ids: ['root', 'child'],
      byId: {
        root: { displayTitle: 'root', running: true },
        child: { displayTitle: 'child', running: true, parentId: 'root' },
      },
      phase: 'ready',
      projectionsBySession: { child: { values: {}, state: 'ready' } },
    })
    const tracker = create_activity_tracker(
      catalog_with(list.source, async (session_id) => {
        asked.push(String(session_id))
        const view = snapshot_clone(list.source.getSnapshot())
        list.set({
          ...view,
          projectionsBySession: {
            child: { values: { subagentTiming: timing({ settledMs: 5, since: 0 }) }, state: 'ready' },
          },
        })
      }),
      () => {},
      { now: () => 0 },
    )
    tracker.opened({ id: 'root', projections: face_with({ subagentCatalog: [] }).reader })
    await Promise.resolve()
    await Promise.resolve()
    assert.deepEqual(asked, ['child'])
    list.set({
      ...snapshot_clone(list.source.getSnapshot()),
      projectionsBySession: { child: { values: {}, state: 'ready' } },
    })
    await Promise.resolve()
    await Promise.resolve()
    assert.deepEqual(asked, ['child', 'child'])
    tracker.dispose()
  })

  it('killは開いているセッションとjob idを渡す', async () => {
    const list = root_list()
    const jobs = jobs_with()
    const tracker = create_activity_tracker(catalog_with(list.source), () => {}, { jobs: jobs.remote })
    tracker.opened({ id: 'root', projections: face_with({ subagentCatalog: [] }).reader })
    const result = await tracker.kill('j1')
    assert.deepEqual(jobs.kill_requests[0], { sessionId: 'root', jobId: 'j1' })
    assert.equal(result.outcome, 'requested')
    tracker.dispose()
  })

  it('followのframeをjob.outputへ流す', async () => {
    const outputs: JobOutputParams[] = []
    const list = root_list()
    const jobs = jobs_with()
    const tracker = create_activity_tracker(catalog_with(list.source), () => {}, {
      jobs: jobs.remote,
      output: (params) => outputs.push(params),
    })
    tracker.opened({ id: 'root', projections: face_with({ subagentCatalog: [] }).reader })
    jobs.lists[0]?.push({ type: 'rows', jobs: [job({ id: 'j1', status: 'running', startedAt: 1, owner: 'root' })] })
    await flush()
    tracker.follow('j1')
    assert.deepEqual(jobs.follow_requests[0], { sessionId: 'root', jobId: 'j1' })
    jobs.follows[0]?.push({ type: 'opened', job: job({ id: 'j1', status: 'running', startedAt: 1 }), from: 0 })
    jobs.follows[0]?.push({ type: 'output', chunks: [{ text: 'hi' }], next: 2 })
    jobs.follows[0]?.push({ type: 'status', job: job({ id: 'j1', status: 'completed', startedAt: 1 }) })
    await flush()
    assert.deepEqual(
      outputs.map((params) => params.frame.type),
      ['opened', 'output', 'status'],
    )
    tracker.dispose()
  })

  it('open切替・unfollow・disposeでstreamを止める', async () => {
    const list = root_list()
    const jobs = jobs_with()
    const tracker = create_activity_tracker(catalog_with(list.source), () => {}, { jobs: jobs.remote })
    tracker.opened({ id: 'root', projections: face_with({ subagentCatalog: [] }).reader })
    tracker.follow('j1')
    const first = jobs.follows[0]
    tracker.unfollow('j1')
    assert.equal(first?.disposed(), true)
    tracker.follow('j1')
    const second = jobs.follows[1]
    tracker.opened({ id: 'other', projections: face_with({ subagentCatalog: [] }).reader })
    assert.equal(second?.disposed(), true)
    assert.equal(jobs.lists[0]?.disposed(), true)
    tracker.follow('j2')
    const third = jobs.follows[2]
    tracker.dispose()
    assert.equal(third?.disposed(), true)
    assert.equal(jobs.lists[1]?.disposed(), true)
  })
})
