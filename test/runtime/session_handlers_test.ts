import { describe, it } from 'vitest'
import assert from 'node:assert/strict'
import {
  ERROR_CODES,
  type SessionItemsParams,
  type SessionStateView,
  type WireResponse,
} from '../../src/wire/protocol.ts'
import type {
  ProjectionsFace,
  SessionEventChange,
  SessionEventLikeEntry,
} from '@deepseek-ai/dsh-api-session-controller/client'
import type { ObservableSnapshot } from '@deepseek-ai/dsh-client-store'
import type { WorkspaceId } from '@deepseek-ai/dsh-api-workspace-controller/client'
import { brandString } from '@deepseek-ai/dsh-brand'
import {
  create_session_handlers,
  type SessionCatalog,
  type SessionHandlerSet,
  type SessionLink,
  type SessionRetainer,
  type SessionView,
} from '../../src/runtime/session_handlers.ts'
import {
  assistant_event,
  durable,
  request_context_event,
  text_block,
  turn_end,
  turn_start,
  user_event,
} from '../support/events.ts'

const empty_change: SessionEventChange = { kind: 'append', entries: [] }

const window_of = (window?: {
  readonly hasMore?: boolean
  readonly revision?: number
  readonly entries?: readonly SessionEventLikeEntry[]
}) => ({
  entries: window?.entries ?? [],
  hasMore: window?.hasMore ?? false,
  revision: window?.revision ?? 1,
  change: empty_change,
})

const face_with = (overrides?: Partial<SessionView>): SessionView => ({
  prompt: async () => ({ ok: true, value: { accepted: true } }),
  cancel: async () => ({ ok: true, value: { accepted: true } }),
  loadOlder: async () => {},
  loadThrough: async () => {},
  updateQueue: async () => ({ ok: true, value: { accepted: true } }),
  rename: async (title: string) => ({ ok: true, value: { title, seq: 3 } }),
  command: async () => ({ ok: true, value: { matched: true } }),
  projections: {
    faceOf: () => ({
      getSnapshot: () => undefined,
      subscribe: () => () => {},
    }),
  },
  ...overrides,
})

const binding_with = (
  face: SessionView,
  window?: {
    readonly hasMore?: boolean
    readonly revision?: number
    readonly entries?: readonly SessionEventLikeEntry[]
  },
): SessionLink => ({
  sessionId: 's1',
  session: face,
  eventSource: {
    getSnapshot: () => window_of(window),
    subscribe: () => () => {},
  },
})

const binding_from_source = (face: SessionView, eventSource: SessionLink['eventSource']): SessionLink => ({
  sessionId: 's1',
  session: face,
  eventSource,
})

const growing_window = (pages: readonly (readonly SessionEventLikeEntry[])[]) => {
  let loaded = 0
  let entries: readonly SessionEventLikeEntry[] = pages[0] ?? []
  let change: SessionEventChange = { kind: 'replace', entries }
  const listeners = new Set<() => void>()
  const notify = (): void => {
    for (const listener of listeners) listener()
  }
  return {
    source: {
      getSnapshot: () => ({ entries, hasMore: loaded < pages.length - 1, revision: loaded + 1, change }),
      subscribe: (listener: () => void) => {
        listeners.add(listener)
        return () => {
          listeners.delete(listener)
        }
      },
    },
    load_older: async (): Promise<void> => {
      loaded += 1
      const older = pages[loaded] ?? []
      entries = [...older, ...entries]
      change = { kind: 'prepend', entries: older }
      notify()
    },
    replace: (next: readonly SessionEventLikeEntry[]): void => {
      entries = next
      change = { kind: 'replace', entries: next }
      notify()
    },
    loaded: (): number => loaded,
  }
}

const flush = (): Promise<void> => new Promise((resolve) => setImmediate(resolve))

const reference_with = (binding: SessionLink, ready?: Promise<SessionLink>) => {
  let released = false
  return {
    reference: {
      sessionId: binding.sessionId,
      binding,
      ready: ready ?? Promise.resolve(binding),
      release: (): void => {
        released = true
      },
    } satisfies SessionRetainer,
    released: () => released,
  }
}

const projections_with = (values: Record<string, unknown>) => {
  const current = { ...values }
  const faces = new Map<string, ObservableSnapshot<unknown>>()
  const listeners = new Map<string, Set<() => void>>()
  const faceOf = (key: string): ObservableSnapshot<unknown> => {
    const existing = faces.get(key)
    if (existing !== undefined) return existing
    const face: ObservableSnapshot<unknown> = {
      getSnapshot: () => current[key],
      subscribe: (listener: () => void) => {
        const set = listeners.get(key) ?? new Set()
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
  const reader: ProjectionsFace = { faceOf }
  return {
    reader,
    set: (key: string, value: unknown): void => {
      current[key] = value
      for (const listener of listeners.get(key) ?? []) listener()
    },
    set_all: (next: Record<string, unknown>): void => {
      for (const [key, value] of Object.entries(next)) current[key] = value
      for (const set of listeners.values()) {
        for (const listener of set) listener()
      }
    },
    listenerCount: (key: string): number => listeners.get(key)?.size ?? 0,
  }
}

const sessions_with = (overrides?: Partial<SessionCatalog>): SessionCatalog => ({
  list: {
    getSnapshot: () => ({
      ids: [],
      byId: {},
      phase: 'pending',
      projectionsBySession: {},
    }),
    subscribe: () => () => {},
  },
  retain: () => {
    throw new Error('unexpected retain')
  },
  refresh: async () => {},
  refreshProjections: async () => {},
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
  ...overrides,
})

const result_of = (reply: WireResponse) => {
  assert.equal(reply.kind, 'response')
  if ('error' in reply) throw new Error('unexpected error in reply')
  return reply.result
}

const error_of = (reply: WireResponse) => {
  assert.equal(reply.kind, 'response')
  if (!('error' in reply)) throw new Error('missing error in reply')
  return reply.error
}

describe('sessions.list', () => {
  it('行一覧と到達段階を返す', async () => {
    const { handlers } = create_session_handlers(
      sessions_with({
        list: {
          getSnapshot: () => ({
            ids: ['s1', 's2'],
            byId: {
              s1: { displayTitle: 'first', running: true },
              s2: { displayTitle: 'second', running: false },
            },
            phase: 'ready',
            projectionsBySession: {},
          }),
          subscribe: () => () => {},
        },
      }),
    )
    const result = result_of(await handlers['sessions.list']!('1', undefined))
    assert.deepEqual(result, {
      sessions: [
        { id: 's1', title: 'first', status: 'busy' },
        { id: 's2', title: 'second', status: 'idle' },
      ],
      phase: 'ready',
    })
  })

  it('行欠如は識別名と待機で落とす', async () => {
    const { handlers } = create_session_handlers(
      sessions_with({
        list: {
          getSnapshot: () => ({ ids: ['s9'], byId: {}, phase: 'ready', projectionsBySession: {} }),
          subscribe: () => () => {},
        },
      }),
    )
    const result = result_of(await handlers['sessions.list']!('1', undefined))
    assert.deepEqual(result, { sessions: [{ id: 's9', title: 's9', status: 'idle' }], phase: 'ready' })
  })

  it('subagent行も親子情報付きで返す', async () => {
    const { handlers } = create_session_handlers(
      sessions_with({
        list: {
          getSnapshot: () => ({
            ids: ['s1', 's2', 's3', 's4', 's5'],
            byId: {
              s1: { displayTitle: 'first', running: false },
              s2: { displayTitle: 'worker', running: true, origin: 'subagent', parentId: 's1' },
              s3: { displayTitle: 'third', running: false, parentId: 's1' },
              s4: { displayTitle: 'fourth', running: false, origin: 'team', parentId: '' },
              s5: { displayTitle: 'fifth', running: false, parentId: 123 },
            },
            phase: 'ready',
            projectionsBySession: {},
          }),
          subscribe: () => () => {},
        },
      }),
    )
    const result = result_of(await handlers['sessions.list']!('1', undefined))
    assert.deepEqual(result, {
      sessions: [
        { id: 's1', title: 'first', status: 'idle' },
        { id: 's2', title: 'worker', status: 'busy', parentId: 's1', origin: 'subagent' },
        { id: 's3', title: 'third', status: 'idle', parentId: 's1' },
        { id: 's4', title: 'fourth', status: 'idle' },
        { id: 's5', title: 'fifth', status: 'idle' },
      ],
      phase: 'ready',
    })
  })

  it('作業場所を写す', async () => {
    const { handlers } = create_session_handlers(
      sessions_with({
        list: {
          getSnapshot: () => ({
            ids: ['s1', 's2', 's3', 's4'],
            byId: {
              s1: { displayTitle: 'first', running: false, cwd: '/home/u/proj' },
              s2: { displayTitle: 'second', running: false },
              s3: { displayTitle: 'third', running: false, cwd: '' },
              s4: { displayTitle: 'fourth', running: false, cwd: 123 },
            },
            phase: 'ready',
            projectionsBySession: {},
          }),
          subscribe: () => () => {},
        },
      }),
    )
    const result = result_of(await handlers['sessions.list']!('1', undefined))
    assert.deepEqual(result, {
      sessions: [
        { id: 's1', title: 'first', status: 'idle', cwd: '/home/u/proj' },
        { id: 's2', title: 'second', status: 'idle' },
        { id: 's3', title: 'third', status: 'idle' },
        { id: 's4', title: 'fourth', status: 'idle' },
      ],
      phase: 'ready',
    })
  })
})

describe('sessions.refresh', () => {
  it('更新後に段階を返す', async () => {
    let refreshed = false
    const { handlers } = create_session_handlers(
      sessions_with({
        refresh: async () => {
          refreshed = true
        },
        list: {
          getSnapshot: () => ({ ids: [], byId: {}, phase: 'ready', projectionsBySession: {} }),
          subscribe: () => () => {},
        },
      }),
    )
    const result = result_of(await handlers['sessions.refresh']!('1', undefined))
    assert.equal(refreshed, true)
    assert.deepEqual(result, { phase: 'ready' })
  })

  it('更新失敗をhost_errorにする', async () => {
    const { handlers } = create_session_handlers(
      sessions_with({
        refresh: async () => {
          throw new Error('net down')
        },
      }),
    )
    assert.equal(error_of(await handlers['sessions.refresh']!('1', undefined)).code, ERROR_CODES.host_error)
  })
})

describe('sessions.create', () => {
  it('作業場所と型を受け取って作る', async () => {
    let seen: unknown
    const { handlers } = create_session_handlers(
      sessions_with({
        create: async (opts: unknown) => {
          seen = opts
          return 'new-id'
        },
      }),
    )
    const result = result_of(await handlers['sessions.create']!('1', { cwd: '/tmp/work', agentPreset: 'code' }))
    assert.deepEqual(seen, { cwd: '/tmp/work', agentPreset: 'code' })
    assert.deepEqual(result, { sessionId: 'new-id' })
  })

  it('引数なしで作る', async () => {
    let seen: unknown = 'unset'
    const { handlers } = create_session_handlers(
      sessions_with({
        create: async (opts: unknown) => {
          seen = opts
          return 'new-id'
        },
      }),
    )
    await handlers['sessions.create']!('1', {})
    assert.deepEqual(seen, {})
  })

  it('Workspaceが解決できればworkspaceIdで作る', async () => {
    let seen: unknown
    const { handlers } = create_session_handlers(
      sessions_with({
        create: async (opts: unknown) => {
          seen = opts
          return 'new-id'
        },
      }),
      undefined,
      async () => brandString<WorkspaceId>('w1'),
    )
    await handlers['sessions.create']!('1', { cwd: '/tmp/work', agentPreset: 'code' })
    assert.deepEqual(seen, { workspaceId: 'w1', agentPreset: 'code' })
  })

  it('Workspaceが解決できなければ作業場所で作る', async () => {
    let seen: unknown
    const { handlers } = create_session_handlers(
      sessions_with({
        create: async (opts: unknown) => {
          seen = opts
          return 'new-id'
        },
      }),
      undefined,
      async () => undefined,
    )
    await handlers['sessions.create']!('1', { cwd: '/tmp/work' })
    assert.deepEqual(seen, { cwd: '/tmp/work' })
  })

  it('作業場所がなければresolverを呼ばない', async () => {
    let called = 0
    const { handlers } = create_session_handlers(sessions_with({}), undefined, async () => {
      called += 1
      return brandString<WorkspaceId>('w1')
    })
    await handlers['sessions.create']!('1', {})
    assert.equal(called, 0)
  })

  it('Workspaceが見つからなければ作業場所で作り直す', async () => {
    const calls: Array<{ readonly cwd?: string; readonly workspaceId?: string; readonly agentPreset?: string }> = []
    const { handlers } = create_session_handlers(
      sessions_with({
        create: async (
          opts: { readonly cwd?: string; readonly workspaceId?: string; readonly agentPreset?: string } = {},
        ) => {
          calls.push(opts)
          if (calls.length === 1) {
            throw Object.assign(new Error('workspace gone'), { rpcError: { code: 'workspace/not-found' } })
          }
          return 'new-id'
        },
      }),
      undefined,
      async () => brandString<WorkspaceId>('w1'),
    )
    const result = result_of(await handlers['sessions.create']!('1', { cwd: '/tmp/work', agentPreset: 'code' }))
    assert.deepEqual(result, { sessionId: 'new-id' })
    assert.deepEqual(calls, [
      { workspaceId: 'w1', agentPreset: 'code' },
      { cwd: '/tmp/work', agentPreset: 'code' },
    ])
  })

  it('Workspace以外の作成失敗では作り直さない', async () => {
    const calls: unknown[] = []
    const { handlers } = create_session_handlers(
      sessions_with({
        create: async (opts: unknown) => {
          calls.push(opts)
          throw Object.assign(new Error('boom'), { rpcError: { code: 'gateway/internal' } })
        },
      }),
      undefined,
      async () => brandString<WorkspaceId>('w1'),
    )
    const failure = error_of(await handlers['sessions.create']!('1', { cwd: '/tmp/work' }))
    assert.equal(failure.code, ERROR_CODES.host_error)
    assert.deepEqual(calls, [{ workspaceId: 'w1' }])
  })

  it('Workspaceへの所属失敗では作り直さない', async () => {
    const calls: unknown[] = []
    const { handlers } = create_session_handlers(
      sessions_with({
        create: async (opts: unknown) => {
          calls.push(opts)
          throw Object.assign(new Error('attach failed'), {
            rpcError: { code: 'session/workspace-attach-failed' },
          })
        },
      }),
      undefined,
      async () => brandString<WorkspaceId>('w1'),
    )
    const failure = error_of(await handlers['sessions.create']!('1', { cwd: '/tmp/work' }))
    assert.equal(failure.code, ERROR_CODES.host_error)
    assert.deepEqual(calls, [{ workspaceId: 'w1' }])
  })

  it('resolverが失敗すれば作業場所で作る', async () => {
    let seen: unknown
    const { handlers } = create_session_handlers(
      sessions_with({
        create: async (opts: unknown) => {
          seen = opts
          return 'new-id'
        },
      }),
      undefined,
      async () => {
        throw new Error('workspace list broke')
      },
    )
    await handlers['sessions.create']!('1', { cwd: '/tmp/work' })
    assert.deepEqual(seen, { cwd: '/tmp/work' })
  })

  it('型違いをinvalid_paramsにする', async () => {
    const { handlers } = create_session_handlers(sessions_with({}))
    assert.equal(error_of(await handlers['sessions.create']!('1', { cwd: 42 })).code, ERROR_CODES.invalid_params)
  })

  it('作成失敗をhost_errorにする', async () => {
    const { handlers } = create_session_handlers(
      sessions_with({
        create: async () => {
          throw new Error('SessionCreateError: no')
        },
      }),
    )
    const failure = error_of(await handlers['sessions.create']!('1', {}))
    assert.equal(failure.code, ERROR_CODES.host_error)
    assert.match(failure.message, /no/)
  })
})

describe('sessions.search', () => {
  it('一致と継続を返す', async () => {
    const { handlers } = create_session_handlers(
      sessions_with({
        search: async () => ({ ok: true, value: { items: [{ sessionId: 's1', snippet: 'hit' }], hasMore: true } }),
      }),
    )
    const result = result_of(await handlers['sessions.search']!('1', { query: 'hit' }))
    assert.deepEqual(result, { items: [{ sessionId: 's1', snippet: 'hit' }], hasMore: true })
  })

  it('空文言をinvalid_paramsにする', async () => {
    const { handlers } = create_session_handlers(sessions_with({}))
    assert.equal(error_of(await handlers['sessions.search']!('1', { query: '  ' })).code, ERROR_CODES.invalid_params)
    assert.equal(error_of(await handlers['sessions.search']!('1', {})).code, ERROR_CODES.invalid_params)
  })

  it('業務失敗をhost_errorにする', async () => {
    const { handlers } = create_session_handlers(
      sessions_with({
        search: async () => ({ ok: false, error: { code: 'SEARCH_FAILED', message: 'bad index' } }),
      }),
    )
    const failure = error_of(await handlers['sessions.search']!('1', { query: 'q' }))
    assert.equal(failure.code, ERROR_CODES.host_error)
    assert.equal(failure.message, 'bad index')
  })
})

describe('session.open', () => {
  it('確保して状態を返す', async () => {
    const face = face_with({})
    const { reference } = reference_with(binding_with(face, { hasMore: true, revision: 7 }))
    const { handlers } = create_session_handlers(
      sessions_with({
        retain: () => reference,
      }),
    )
    const result = result_of(await handlers['session.open']!('1', { sessionId: 's1' }))
    assert.deepEqual(result, {
      sessionId: 's1',
      state: { sessionId: 's1', status: 'idle', hasMore: true, revision: 7 },
      items: [],
      revision: 7,
      meta: { sessionId: 's1' },
      queue: [],
    })
  })

  it('inboxのnext-turnをキューの表示用に正規化する', async () => {
    const projections = projections_with({
      inbox: {
        'next-turn': [
          {
            id: 'm1',
            content: [
              { type: 'text', text: 'first' },
              { type: 'text', text: ' second' },
            ],
          },
          {
            id: 'm2',
            content: [
              { type: 'text', text: 'look' },
              { type: 'image', attachment: { attachmentId: 'a1' } },
            ],
          },
          { id: 'm3', content: [{ type: 'file', attachment: { attachmentId: 'a2' } }] },
          { content: [{ type: 'text', text: 'no id' }] },
        ],
        'next-step': [{ id: 'm4', content: [{ type: 'text', text: 'ignored' }] }],
      },
    })
    const { reference } = reference_with(binding_with(face_with({ projections: projections.reader })))
    const { handlers } = create_session_handlers(sessions_with({ retain: () => reference }))
    const result = result_of(await handlers['session.open']!('1', { sessionId: 's1' }))
    assert.deepEqual((result as { queue: unknown }).queue, [
      { id: 'm1', text: 'first second', attachments: [], editable: true },
      { id: 'm2', text: 'look', attachments: ['image'], editable: false },
      { id: 'm3', text: '', attachments: ['file'], editable: false },
    ])
  })

  it('inboxの変更をキュー通知に流す', async () => {
    const queues: unknown[] = []
    const projections = projections_with({
      inbox: { 'next-turn': [{ id: 'm1', content: [{ type: 'text', text: 'one' }] }], 'next-step': [] },
    })
    const { reference } = reference_with(binding_with(face_with({ projections: projections.reader })))
    const { handlers } = create_session_handlers(sessions_with({ retain: () => reference }), {
      items: () => {},
      state: () => {},
      meta: () => {},
      queue: (params) => queues.push(params),
    })
    await handlers['session.open']!('1', { sessionId: 's1' })
    projections.set('inbox', { 'next-turn': [{ id: 'm1', content: [{ type: 'text', text: 'one' }] }], 'next-step': [] })
    assert.deepEqual(queues, [])
    projections.set('inbox', { 'next-turn': [{ id: 'm1', content: [{ type: 'text', text: 'two' }] }], 'next-step': [] })
    assert.deepEqual(queues, [{ sessionId: 's1', items: [{ id: 'm1', text: 'two', attachments: [], editable: true }] }])
    projections.set('inbox', {
      'next-turn': [
        {
          id: 'm1',
          content: [
            { type: 'text', text: 'two' },
            { type: 'image', attachment: { attachmentId: 'a1' } },
          ],
        },
      ],
      'next-step': [],
    })
    assert.deepEqual(queues, [
      { sessionId: 's1', items: [{ id: 'm1', text: 'two', attachments: [], editable: true }] },
      { sessionId: 's1', items: [{ id: 'm1', text: 'two', attachments: ['image'], editable: false }] },
    ])
    projections.set('inbox', { 'next-turn': [], 'next-step': [] })
    assert.deepEqual(queues, [
      { sessionId: 's1', items: [{ id: 'm1', text: 'two', attachments: [], editable: true }] },
      { sessionId: 's1', items: [{ id: 'm1', text: 'two', attachments: ['image'], editable: false }] },
      { sessionId: 's1', items: [] },
    ])
  })

  it('context windowが窓に無ければ古い履歴を読み進める', async () => {
    const states: SessionStateView[] = []
    const window = growing_window([[], [durable(request_context_event(2, 128000))]])
    const { reference } = reference_with(
      binding_from_source(face_with({ loadOlder: window.load_older }), window.source),
    )
    const { handlers } = create_session_handlers(sessions_with({ retain: () => reference }), {
      items: () => {},
      state: (state) => states.push(state),
      meta: () => {},
      queue: () => {},
    })
    await handlers['session.open']!('1', { sessionId: 's1' })
    await flush()
    assert.equal(window.loaded(), 1)
    assert.equal(states[states.length - 1]?.metrics?.contextWindow, 128000)
  })

  it('context windowが窓にあれば古い履歴を読み進めない', async () => {
    const window = growing_window([[durable(request_context_event(1, 64000))], []])
    const { reference } = reference_with(
      binding_from_source(face_with({ loadOlder: window.load_older }), window.source),
    )
    const { handlers } = create_session_handlers(sessions_with({ retain: () => reference }))
    await handlers['session.open']!('1', { sessionId: 's1' })
    await flush()
    assert.equal(window.loaded(), 0)
  })

  it('最新のrequest/contextがcontext windowを広告しないなら読み進めない', async () => {
    let calls = 0
    const window = growing_window([[durable(request_context_event(1, undefined))], []])
    const { reference } = reference_with(
      binding_from_source(
        face_with({
          loadOlder: async () => {
            calls += 1
          },
        }),
        window.source,
      ),
    )
    const { handlers } = create_session_handlers(sessions_with({ retain: () => reference }))
    await handlers['session.open']!('1', { sessionId: 's1' })
    await flush()
    assert.equal(calls, 0)
  })

  it('これ以上履歴が無ければcontext windowを読み進めない', async () => {
    const window = growing_window([[]])
    const { reference } = reference_with(
      binding_from_source(face_with({ loadOlder: window.load_older }), window.source),
    )
    const { handlers } = create_session_handlers(sessions_with({ retain: () => reference }))
    await handlers['session.open']!('1', { sessionId: 's1' })
    await flush()
    assert.equal(window.loaded(), 0)
  })

  it('context windowの読み込みは上限で打ち切る', async () => {
    let calls = 0
    const window = growing_window(Array.from({ length: 20 }, () => [] as SessionEventLikeEntry[]))
    const { reference } = reference_with(
      binding_from_source(
        face_with({
          loadOlder: async () => {
            calls += 1
          },
        }),
        window.source,
      ),
    )
    const { handlers } = create_session_handlers(sessions_with({ retain: () => reference }))
    await handlers['session.open']!('1', { sessionId: 's1' })
    await flush()
    assert.equal(calls, 8)
  })

  it('releaseでcontext windowの読み込みを止める', async () => {
    let calls = 0
    let finish: (() => void) | undefined
    const gate = new Promise<void>((resolve) => {
      finish = resolve
    })
    const window = growing_window(Array.from({ length: 20 }, () => [] as SessionEventLikeEntry[]))
    const { reference } = reference_with(
      binding_from_source(
        face_with({
          loadOlder: async () => {
            calls += 1
            await gate
          },
        }),
        window.source,
      ),
    )
    const { handlers } = create_session_handlers(sessions_with({ retain: () => reference }))
    await handlers['session.open']!('1', { sessionId: 's1' })
    await handlers['session.release']!('2', { sessionId: 's1' })
    finish?.()
    await flush()
    assert.equal(calls, 1)
  })

  it('一度得たcontext windowは窓から消えても残す', async () => {
    const states: SessionStateView[] = []
    const window = growing_window([[], [durable(request_context_event(2, 128000))]])
    const { reference } = reference_with(
      binding_from_source(face_with({ loadOlder: window.load_older }), window.source),
    )
    const { handlers } = create_session_handlers(sessions_with({ retain: () => reference }), {
      items: () => {},
      state: (state) => states.push(state),
      meta: () => {},
      queue: () => {},
    })
    await handlers['session.open']!('1', { sessionId: 's1' })
    await flush()
    window.replace([])
    assert.equal(states[states.length - 1]?.metrics?.contextWindow, 128000)
    const result = result_of(await handlers['session.open']!('3', { sessionId: 's1' }))
    assert.ok(typeof result === 'object' && result !== null && 'state' in result)
    assert.equal((result as { state: SessionStateView }).state.metrics?.contextWindow, 128000)
  })

  it('初回窓のcontext windowも窓から消えた後まで保持する', async () => {
    const window = growing_window([[durable(request_context_event(1, 64000))]])
    const { reference } = reference_with(
      binding_from_source(face_with({ loadOlder: window.load_older }), window.source),
    )
    const { handlers } = create_session_handlers(sessions_with({ retain: () => reference }))
    await handlers['session.open']!('1', { sessionId: 's1' })
    window.replace([])
    const result = result_of(await handlers['session.open']!('2', { sessionId: 's1' }))
    assert.ok(typeof result === 'object' && result !== null && 'state' in result)
    assert.equal((result as { state: SessionStateView }).state.metrics?.contextWindow, 64000)
  })

  it('最新のrequest/contextがcontext windowを広告しなくなったら保持値を捨てる', async () => {
    const states: SessionStateView[] = []
    const window = growing_window([[durable(request_context_event(1, 64000))], []])
    const { reference } = reference_with(
      binding_from_source(face_with({ loadOlder: window.load_older }), window.source),
    )
    const { handlers } = create_session_handlers(sessions_with({ retain: () => reference }), {
      items: () => {},
      state: (state) => states.push(state),
      meta: () => {},
      queue: () => {},
    })
    await handlers['session.open']!('1', { sessionId: 's1' })
    window.replace([durable(request_context_event(3, undefined))])
    assert.equal(states[states.length - 1]?.metrics?.contextWindow, undefined)
  })

  it('loadOlderが失敗したら読み込みを止める', async () => {
    let calls = 0
    const window = growing_window(Array.from({ length: 20 }, () => [] as SessionEventLikeEntry[]))
    const { reference } = reference_with(
      binding_from_source(
        face_with({
          loadOlder: async () => {
            calls += 1
            throw new Error('load failed')
          },
        }),
        window.source,
      ),
    )
    const { handlers } = create_session_handlers(sessions_with({ retain: () => reference }))
    await handlers['session.open']!('1', { sessionId: 's1' })
    await flush()
    assert.equal(calls, 1)
  })

  it('disposeでcontext windowの読み込みを止める', async () => {
    let calls = 0
    let finish: (() => void) | undefined
    const gate = new Promise<void>((resolve) => {
      finish = resolve
    })
    const window = growing_window(Array.from({ length: 20 }, () => [] as SessionEventLikeEntry[]))
    const { reference } = reference_with(
      binding_from_source(
        face_with({
          loadOlder: async () => {
            calls += 1
            await gate
          },
        }),
        window.source,
      ),
    )
    const { handlers, dispose } = create_session_handlers(sessions_with({ retain: () => reference }))
    await handlers['session.open']!('1', { sessionId: 's1' })
    dispose()
    finish?.()
    await flush()
    assert.equal(calls, 1)
  })

  it('読み込み中に開き直しても二重に読み込まない', async () => {
    let calls = 0
    let finish: (() => void) | undefined
    const gate = new Promise<void>((resolve) => {
      finish = resolve
    })
    const window = growing_window(Array.from({ length: 20 }, () => [] as SessionEventLikeEntry[]))
    const { reference } = reference_with(
      binding_from_source(
        face_with({
          loadOlder: async () => {
            calls += 1
            await gate
          },
        }),
        window.source,
      ),
    )
    const { handlers } = create_session_handlers(sessions_with({ retain: () => reference }))
    await handlers['session.open']!('1', { sessionId: 's1' })
    await handlers['session.open']!('2', { sessionId: 's1' })
    assert.equal(calls, 1)
    finish?.()
    await flush()
  })

  it('上限で打ち切った後に開き直しても追加で読み込まない', async () => {
    let calls = 0
    const window = growing_window(Array.from({ length: 40 }, () => [] as SessionEventLikeEntry[]))
    const { reference } = reference_with(
      binding_from_source(
        face_with({
          loadOlder: async () => {
            calls += 1
          },
        }),
        window.source,
      ),
    )
    const { handlers } = create_session_handlers(sessions_with({ retain: () => reference }))
    await handlers['session.open']!('1', { sessionId: 's1' })
    await flush()
    assert.equal(calls, 8)
    await handlers['session.open']!('2', { sessionId: 's1' })
    await flush()
    assert.equal(calls, 8)
  })

  it('解放して開き直すとcontext windowの読み込み上限が戻る', async () => {
    let calls = 0
    const window = growing_window(Array.from({ length: 40 }, () => [] as SessionEventLikeEntry[]))
    const { reference } = reference_with(
      binding_from_source(
        face_with({
          loadOlder: async () => {
            calls += 1
          },
        }),
        window.source,
      ),
    )
    const { handlers } = create_session_handlers(sessions_with({ retain: () => reference }))
    await handlers['session.open']!('1', { sessionId: 's1' })
    await flush()
    assert.equal(calls, 8)
    await handlers['session.release']!('2', { sessionId: 's1' })
    await handlers['session.open']!('3', { sessionId: 's1' })
    await flush()
    assert.equal(calls, 16)
  })

  it('モデルと権限のprojectionをメタに載せる', async () => {
    const projections = projections_with({
      modelSelection: {
        lastUsed: { provider: 'deepseek', model: 'old' },
        next: { provider: 'deepseek', model: 'chat', reasoningEffort: 'high' },
      },
      permissions: { currentValue: 'workspace-write' },
    })
    const { reference } = reference_with(binding_with(face_with({ projections: projections.reader })))
    const { handlers } = create_session_handlers(sessions_with({ retain: () => reference }))
    const result = result_of(await handlers['session.open']!('1', { sessionId: 's1' }))
    assert.ok(typeof result === 'object' && result !== null && 'meta' in result)
    assert.deepEqual(result.meta, {
      sessionId: 's1',
      provider: 'deepseek',
      model: 'chat',
      effort: 'high',
      permission: 'workspace-write',
    })
  })

  it('projectionの変更を通知する', async () => {
    const metas: unknown[] = []
    const projections = projections_with({
      modelSelection: { lastUsed: null, next: { provider: 'deepseek', model: 'chat' } },
      permissions: { currentValue: 'workspace-write' },
    })
    const { reference } = reference_with(binding_with(face_with({ projections: projections.reader })))
    const { handlers } = create_session_handlers(sessions_with({ retain: () => reference }), {
      items: () => {},
      state: () => {},
      meta: (params) => metas.push(params),
      queue: () => {},
    })
    await handlers['session.open']!('1', { sessionId: 's1' })
    projections.set('permissions', { currentValue: 'danger-full-access' })
    assert.deepEqual(metas, [
      {
        sessionId: 's1',
        provider: 'deepseek',
        model: 'chat',
        permission: 'danger-full-access',
      },
    ])
  })

  it('解放で購読を止める', async () => {
    const projections = projections_with({
      modelSelection: { lastUsed: null, next: { provider: 'deepseek', model: 'chat' } },
      permissions: { currentValue: 'workspace-write' },
      inbox: { 'next-turn': [], 'next-step': [] },
    })
    const { reference } = reference_with(binding_with(face_with({ projections: projections.reader })))
    const { handlers } = create_session_handlers(sessions_with({ retain: () => reference }))
    await handlers['session.open']!('1', { sessionId: 's1' })
    assert.equal(projections.listenerCount('modelSelection'), 1)
    assert.equal(projections.listenerCount('permissions'), 1)
    assert.equal(projections.listenerCount('inbox'), 1)
    await handlers['session.release']!('2', { sessionId: 's1' })
    assert.equal(projections.listenerCount('modelSelection'), 0)
    assert.equal(projections.listenerCount('permissions'), 0)
    assert.equal(projections.listenerCount('inbox'), 0)
  })

  it('破棄で購読を止める', async () => {
    const projections = projections_with({
      modelSelection: { lastUsed: null, next: { provider: 'deepseek', model: 'chat' } },
      permissions: { currentValue: 'workspace-write' },
    })
    const { reference } = reference_with(binding_with(face_with({ projections: projections.reader })))
    const { handlers, dispose } = create_session_handlers(sessions_with({ retain: () => reference }))
    await handlers['session.open']!('1', { sessionId: 's1' })
    dispose()
    assert.equal(projections.listenerCount('modelSelection'), 0)
    assert.equal(projections.listenerCount('permissions'), 0)
  })

  it('想定外の形は落とす', async () => {
    const projections = projections_with({
      modelSelection: { lastUsed: { provider: 'deepseek', model: 'fallback' }, next: { provider: '', model: 3 } },
      permissions: { currentValue: 42 },
    })
    const { reference } = reference_with(binding_with(face_with({ projections: projections.reader })))
    const { handlers } = create_session_handlers(sessions_with({ retain: () => reference }))
    const result = result_of(await handlers['session.open']!('1', { sessionId: 's1' }))
    assert.ok(typeof result === 'object' && result !== null && 'meta' in result)
    assert.deepEqual(result.meta, { sessionId: 's1' })
  })

  it('同じセッションを開き直しても購読を増やさない', async () => {
    const projections = projections_with({
      modelSelection: { lastUsed: null, next: { provider: 'deepseek', model: 'chat' } },
      permissions: { currentValue: 'workspace-write' },
    })
    const { reference } = reference_with(binding_with(face_with({ projections: projections.reader })))
    const { handlers } = create_session_handlers(sessions_with({ retain: () => reference }))
    await handlers['session.open']!('1', { sessionId: 's1' })
    await handlers['session.open']!('2', { sessionId: 's1' })
    assert.equal(projections.listenerCount('modelSelection'), 1)
    assert.equal(projections.listenerCount('permissions'), 1)
  })

  it('projectionが無ければメタ通知を送らない', async () => {
    const metas: unknown[] = []
    const { reference } = reference_with(binding_with(face_with({})))
    const { handlers } = create_session_handlers(sessions_with({ retain: () => reference }), {
      items: () => {},
      state: () => {},
      meta: (params) => metas.push(params),
      queue: () => {},
    })
    const result = result_of(await handlers['session.open']!('1', { sessionId: 's1' }))
    assert.ok(typeof result === 'object' && result !== null && 'meta' in result)
    assert.deepEqual(result.meta, { sessionId: 's1' })
    assert.deepEqual(metas, [])
  })

  it('projection設定の失敗で解放し購読を残さない', async () => {
    const stopped: string[] = []
    const faces = new Map<string, ObservableSnapshot<unknown>>()
    const projections: ProjectionsFace = {
      faceOf: (key: string) => {
        const existing = faces.get(key)
        if (existing !== undefined) return existing
        const face: ObservableSnapshot<unknown> = {
          getSnapshot: () => undefined,
          subscribe: () => {
            if (key === 'permissions') throw new Error('subscribe failed')
            return () => {
              stopped.push(key)
            }
          },
        }
        faces.set(key, face)
        return face
      },
    }
    const { reference, released } = reference_with(binding_with(face_with({ projections })))
    const { handlers } = create_session_handlers(sessions_with({ retain: () => reference }))
    const failure = error_of(await handlers['session.open']!('1', { sessionId: 's1' }))
    assert.equal(failure.code, ERROR_CODES.host_error)
    assert.equal(failure.message, 'subscribe failed')
    assert.deepEqual(stopped, ['modelSelection'])
    assert.equal(released(), true)
    assert.equal(
      error_of(await handlers['session.release']!('2', { sessionId: 's1' })).code,
      ERROR_CODES.session_required,
    )
  })

  it('projectionの読み出しが失敗しても解放する', async () => {
    const model_face: ObservableSnapshot<unknown> = {
      getSnapshot: () => undefined,
      subscribe: () => () => {},
    }
    const projections: ProjectionsFace = {
      faceOf: (key: string) => {
        if (key === 'permissions') throw new Error('face failed')
        return model_face
      },
    }
    const { reference, released } = reference_with(binding_with(face_with({ projections })))
    const { handlers } = create_session_handlers(sessions_with({ retain: () => reference }))
    const failure = error_of(await handlers['session.open']!('1', { sessionId: 's1' }))
    assert.equal(failure.code, ERROR_CODES.host_error)
    assert.equal(failure.message, 'face failed')
    assert.equal(released(), true)
    assert.equal(
      error_of(await handlers['session.release']!('2', { sessionId: 's1' })).code,
      ERROR_CODES.session_required,
    )
  })

  it('初回窓の読み出しが失敗しても解放する', async () => {
    const binding: SessionLink = {
      sessionId: 's1',
      session: face_with({}),
      eventSource: {
        getSnapshot: () => {
          throw new Error('snapshot failed')
        },
        subscribe: () => () => {},
      },
    }
    const { reference, released } = reference_with(binding)
    const { handlers } = create_session_handlers(sessions_with({ retain: () => reference }))
    const failure = error_of(await handlers['session.open']!('1', { sessionId: 's1' }))
    assert.equal(failure.code, ERROR_CODES.host_error)
    assert.equal(failure.message, 'snapshot failed')
    assert.equal(released(), true)
    assert.equal(
      error_of(await handlers['session.release']!('2', { sessionId: 's1' })).code,
      ERROR_CODES.session_required,
    )
  })

  it('変わった値が同じなら一度だけ通知する', async () => {
    const metas: unknown[] = []
    const projections = projections_with({
      modelSelection: { lastUsed: null, next: { provider: 'deepseek', model: 'chat' } },
      permissions: { currentValue: 'workspace-write' },
    })
    const { reference } = reference_with(binding_with(face_with({ projections: projections.reader })))
    const { handlers } = create_session_handlers(sessions_with({ retain: () => reference }), {
      items: () => {},
      state: () => {},
      meta: (params) => metas.push(params),
      queue: () => {},
    })
    await handlers['session.open']!('1', { sessionId: 's1' })
    projections.set_all({
      modelSelection: { lastUsed: null, next: { provider: 'deepseek', model: 'other' } },
      permissions: { currentValue: 'danger-full-access' },
    })
    assert.deepEqual(metas, [
      {
        sessionId: 's1',
        provider: 'deepseek',
        model: 'other',
        permission: 'danger-full-access',
      },
    ])
  })

  it('開いた窓に閉じていないturnがあると作業中にする', async () => {
    const face = face_with({})
    const binding = binding_with(face, {
      entries: [durable(turn_start(1, 0)), durable(user_event(2, 'hi'))],
    })
    const { reference } = reference_with(binding)
    const { handlers } = create_session_handlers(sessions_with({ retain: () => reference }))
    const result = result_of(await handlers['session.open']!('1', { sessionId: 's1' }))
    assert.ok(typeof result === 'object' && result !== null && 'state' in result)
    const state: unknown = result.state
    assert.ok(typeof state === 'object' && state !== null && 'status' in state)
    assert.equal(state.status, 'busy')
  })

  it('失敗で閉じたturnがあると異常にする', async () => {
    const face = face_with({})
    const binding = binding_with(face, {
      entries: [
        durable(turn_start(1, 0)),
        durable(turn_end(2, 0, { kind: 'error', error: { message: 'nope', code: 'E' } })),
      ],
    })
    const { reference } = reference_with(binding)
    const { handlers } = create_session_handlers(sessions_with({ retain: () => reference }))
    const result = result_of(await handlers['session.open']!('1', { sessionId: 's1' }))
    assert.ok(typeof result === 'object' && result !== null && 'state' in result)
    const state: unknown = result.state
    assert.ok(typeof state === 'object' && state !== null && 'status' in state)
    assert.equal(state.status, 'error')
  })

  it('sessionId欠如をinvalid_paramsにする', async () => {
    const { handlers } = create_session_handlers(sessions_with({}))
    assert.equal(error_of(await handlers['session.open']!('1', {})).code, ERROR_CODES.invalid_params)
  })

  it('開設失敗は放してhost_errorにする', async () => {
    const { reference, released } = reference_with(
      binding_with(face_with({})),
      Promise.reject(new Error('open failed')),
    )
    const { handlers } = create_session_handlers(sessions_with({ retain: () => reference }))
    const failure = error_of(await handlers['session.open']!('1', { sessionId: 's1' }))
    assert.equal(failure.code, ERROR_CODES.host_error)
    assert.equal(released(), true)
  })

  it('確保失敗をhost_errorにする', async () => {
    const { handlers } = create_session_handlers(
      sessions_with({
        retain: () => {
          throw new Error('retain failed')
        },
      }),
    )
    assert.equal(error_of(await handlers['session.open']!('1', { sessionId: 's1' })).code, ERROR_CODES.host_error)
  })

  it('二重確保後の単解放で参照を落とす', async () => {
    const { reference, released } = reference_with(binding_with(face_with({})))
    const { handlers } = create_session_handlers(sessions_with({ retain: () => reference }))
    await handlers['session.open']!('1', { sessionId: 's1' })
    await handlers['session.open']!('2', { sessionId: 's1' })
    assert.deepEqual(result_of(await handlers['session.release']!('3', { sessionId: 's1' })), { done: true })
    assert.equal(released(), true)
    assert.equal(
      error_of(await handlers['session.release']!('4', { sessionId: 's1' })).code,
      ERROR_CODES.session_required,
    )
  })

  it('並行のopenはretainを一度だけして同じ結果を返す', async () => {
    let finish: (() => void) | undefined
    const gate = new Promise<void>((resolve) => {
      finish = resolve
    })
    let retained = 0
    const projections = projections_with({
      modelSelection: { next: { provider: 'p', model: 'm' } },
      permissions: { currentValue: 'auto' },
    })
    const { reference, released } = reference_with(
      binding_with(face_with({ projections: projections.reader }), { hasMore: false, revision: 3 }),
      gate.then(() => binding_with(face_with({ projections: projections.reader }))),
    )
    const { handlers } = create_session_handlers(
      sessions_with({
        retain: () => {
          retained += 1
          return reference
        },
      }),
    )
    const pending_replies = Promise.all(
      Array.from({ length: 20 }, (_, index) => handlers['session.open']!(`${index}`, { sessionId: 's1' })),
    )
    finish?.()
    const replies = await pending_replies
    await flush()
    assert.equal(retained, 1)
    assert.equal(released(), false)
    for (const reply of replies) {
      assert.deepEqual(result_of(reply), result_of(replies[0]!))
    }
    assert.equal(projections.listenerCount('modelSelection'), 1)
    assert.deepEqual(result_of(await handlers['session.release']!('21', { sessionId: 's1' })), { done: true })
    assert.equal(released(), true)
  })

  it('並行のopenはlifecycleのopenedを一度だけ起動する', async () => {
    let finish: (() => void) | undefined
    const gate = new Promise<void>((resolve) => {
      finish = resolve
    })
    const opened: string[] = []
    const closed: string[] = []
    const { reference } = reference_with(
      binding_with(face_with({})),
      gate.then(() => binding_with(face_with({}))),
    )
    const { handlers, dispose } = create_session_handlers(
      sessions_with({ retain: () => reference }),
      { items: () => {}, state: () => {}, meta: () => {}, queue: () => {} },
      undefined,
      {
        lifecycle: {
          opened: (open) => opened.push(open.id),
          closed: (session_id) => closed.push(session_id),
        },
      },
    )
    const pending_replies = Promise.all(
      Array.from({ length: 10 }, (_, index) => handlers['session.open']!(`${index}`, { sessionId: 's1' })),
    )
    finish?.()
    await pending_replies
    await flush()
    assert.deepEqual(opened, ['s1'])
    dispose()
    assert.deepEqual(closed, ['s1'])
  })

  it('並行のopenが失敗するとreferenceを解放して再試行できる', async () => {
    let finish: (() => void) | undefined
    const gate = new Promise<void>((resolve) => {
      finish = resolve
    })
    const first = reference_with(
      binding_with(face_with({})),
      gate.then(() => {
        throw new Error('open failed')
      }),
    )
    const second = reference_with(binding_with(face_with({})))
    const references = [first.reference, second.reference]
    let retained = 0
    const { handlers } = create_session_handlers(
      sessions_with({
        retain: () => {
          const current = references[retained]
          retained += 1
          if (current === undefined) throw new Error('unexpected retain')
          return current
        },
      }),
    )
    const pending_replies = Promise.all([
      handlers['session.open']!('1', { sessionId: 's1' }),
      handlers['session.open']!('2', { sessionId: 's1' }),
    ])
    finish?.()
    const replies = await pending_replies
    await flush()
    for (const reply of replies) {
      assert.equal(error_of(reply).code, ERROR_CODES.host_error)
    }
    assert.equal(first.released(), true)
    assert.equal(second.released(), false)
    assert.equal(
      (result_of(await handlers['session.open']!('3', { sessionId: 's1' })) as { sessionId: string }).sessionId,
      's1',
    )
    assert.deepEqual(result_of(await handlers['session.release']!('4', { sessionId: 's1' })), { done: true })
    assert.equal(second.released(), true)
  })

  it('破棄後のopenはretainせずhost_errorにする', async () => {
    let retained = 0
    const { reference, released } = reference_with(binding_with(face_with({})))
    const { handlers, dispose } = create_session_handlers(
      sessions_with({
        retain: () => {
          retained += 1
          return reference
        },
      }),
    )
    dispose()
    const failure = error_of(await handlers['session.open']!('1', { sessionId: 's1' }))
    assert.equal(failure.code, ERROR_CODES.host_error)
    assert.equal(retained, 0)
    assert.equal(released(), false)
  })

  it('retain完了前のreleaseはin-flightをキャンセルしてinstallしない', async () => {
    let finish: (() => void) | undefined
    const gate = new Promise<void>((resolve) => {
      finish = resolve
    })
    const opened: string[] = []
    const closed: string[] = []
    const projections = projections_with({
      modelSelection: { next: { provider: 'p', model: 'm' } },
      permissions: { currentValue: 'auto' },
    })
    const { reference, released } = reference_with(
      binding_with(face_with({ projections: projections.reader })),
      gate.then(() => binding_with(face_with({ projections: projections.reader }))),
    )
    const { handlers } = create_session_handlers(
      sessions_with({ retain: () => reference }),
      { items: () => {}, state: () => {}, meta: () => {}, queue: () => {} },
      undefined,
      {
        lifecycle: {
          opened: (open) => opened.push(open.id),
          closed: (session_id) => closed.push(session_id),
        },
      },
    )
    const pending_open = handlers['session.open']!('1', { sessionId: 's1' })
    assert.deepEqual(result_of(await handlers['session.release']!('2', { sessionId: 's1' })), { done: true })
    finish?.()
    assert.equal(error_of(await pending_open).code, ERROR_CODES.session_required)
    assert.equal(released(), true)
    assert.equal(projections.listenerCount('modelSelection'), 0)
    assert.equal(projections.listenerCount('permissions'), 0)
    assert.deepEqual(opened, [])
    assert.deepEqual(closed, [])
    assert.equal(
      error_of(await handlers['session.release']!('3', { sessionId: 's1' })).code,
      ERROR_CODES.session_required,
    )
  })

  it('dispose中にretainが完了してもinstallせず解放する', async () => {
    let finish: (() => void) | undefined
    const gate = new Promise<void>((resolve) => {
      finish = resolve
    })
    const opened: string[] = []
    const projections = projections_with({
      modelSelection: { next: { provider: 'p', model: 'm' } },
      permissions: { currentValue: 'auto' },
    })
    const { reference, released } = reference_with(
      binding_with(face_with({ projections: projections.reader })),
      gate.then(() => binding_with(face_with({ projections: projections.reader }))),
    )
    const { handlers, dispose } = create_session_handlers(
      sessions_with({ retain: () => reference }),
      { items: () => {}, state: () => {}, meta: () => {}, queue: () => {} },
      undefined,
      { lifecycle: { opened: (open) => opened.push(open.id), closed: () => {} } },
    )
    const pending_open = handlers['session.open']!('1', { sessionId: 's1' })
    dispose()
    finish?.()
    assert.equal(error_of(await pending_open).code, ERROR_CODES.session_required)
    assert.equal(released(), true)
    assert.equal(projections.listenerCount('modelSelection'), 0)
    assert.deepEqual(opened, [])
  })

  it('確保済みのセッションを開き直すたびにlifecycleのopenedを起動する', async () => {
    const opened: string[] = []
    const closed: string[] = []
    const { reference } = reference_with(binding_with(face_with({})))
    const { handlers } = create_session_handlers(
      sessions_with({ retain: () => reference }),
      { items: () => {}, state: () => {}, meta: () => {}, queue: () => {} },
      undefined,
      {
        lifecycle: {
          opened: (open) => opened.push(open.id),
          closed: (session_id) => closed.push(session_id),
        },
      },
    )
    await handlers['session.open']!('1', { sessionId: 's1' })
    await handlers['session.open']!('2', { sessionId: 's1' })
    assert.deepEqual(opened, ['s1', 's1'])
    assert.deepEqual(closed, [])
    await handlers['session.release']!('3', { sessionId: 's1' })
    assert.deepEqual(closed, ['s1'])
  })

  it('opened通知から同期でreleaseしてもretainedを解放する', async () => {
    const closed: string[] = []
    const projections = projections_with({
      modelSelection: { next: { provider: 'p', model: 'm' } },
      permissions: { currentValue: 'auto' },
    })
    const { reference, released } = reference_with(binding_with(face_with({ projections: projections.reader })))
    const created: SessionHandlerSet = create_session_handlers(
      sessions_with({ retain: () => reference }),
      { items: () => {}, state: () => {}, meta: () => {}, queue: () => {} },
      undefined,
      {
        lifecycle: {
          opened: () => {
            void created.handlers['session.release']!('2', { sessionId: 's1' })
          },
          closed: (session_id) => closed.push(session_id),
        },
      },
    )
    assert.equal(
      (result_of(await created.handlers['session.open']!('1', { sessionId: 's1' })) as { sessionId: string }).sessionId,
      's1',
    )
    assert.equal(released(), true)
    assert.deepEqual(closed, ['s1'])
    assert.equal(projections.listenerCount('modelSelection'), 0)
    assert.equal(projections.listenerCount('permissions'), 0)
    assert.equal(
      error_of(await created.handlers['session.release']!('3', { sessionId: 's1' })).code,
      ERROR_CODES.session_required,
    )
  })

  it('opened通知から同期でdisposeしてもretainedを解放する', async () => {
    const closed: string[] = []
    const projections = projections_with({
      modelSelection: { next: { provider: 'p', model: 'm' } },
      permissions: { currentValue: 'auto' },
    })
    const { reference, released } = reference_with(binding_with(face_with({ projections: projections.reader })))
    const created: SessionHandlerSet = create_session_handlers(
      sessions_with({ retain: () => reference }),
      { items: () => {}, state: () => {}, meta: () => {}, queue: () => {} },
      undefined,
      {
        lifecycle: {
          opened: () => created.dispose(),
          closed: (session_id) => closed.push(session_id),
        },
      },
    )
    assert.equal(
      (result_of(await created.handlers['session.open']!('1', { sessionId: 's1' })) as { sessionId: string }).sessionId,
      's1',
    )
    assert.equal(released(), true)
    assert.deepEqual(closed, ['s1'])
    assert.equal(projections.listenerCount('modelSelection'), 0)
    assert.equal(projections.listenerCount('permissions'), 0)
  })
})

describe('session.release', () => {
  it('放して終える', async () => {
    const { reference, released } = reference_with(binding_with(face_with({})))
    const { handlers } = create_session_handlers(sessions_with({ retain: () => reference }))
    await handlers['session.open']!('1', { sessionId: 's1' })
    const result = result_of(await handlers['session.release']!('2', { sessionId: 's1' }))
    assert.deepEqual(result, { done: true })
    assert.equal(released(), true)
  })

  it('未確保はsession_requiredにする', async () => {
    const { handlers } = create_session_handlers(sessions_with({}))
    assert.equal(
      error_of(await handlers['session.release']!('1', { sessionId: 's1' })).code,
      ERROR_CODES.session_required,
    )
  })

  it('二重解放はsession_requiredにする', async () => {
    const { reference } = reference_with(binding_with(face_with({})))
    const { handlers } = create_session_handlers(sessions_with({ retain: () => reference }))
    await handlers['session.open']!('1', { sessionId: 's1' })
    await handlers['session.release']!('2', { sessionId: 's1' })
    assert.equal(
      error_of(await handlers['session.release']!('3', { sessionId: 's1' })).code,
      ERROR_CODES.session_required,
    )
  })

  it('破棄は確保中を全部放す', async () => {
    const released: string[] = []
    const by_id = (session_id: string) => {
      const binding = { ...binding_with(face_with({})), sessionId: session_id }
      return {
        sessionId: session_id,
        binding,
        ready: Promise.resolve(binding),
        release: (): void => {
          released.push(session_id)
        },
      }
    }
    const { handlers, dispose } = create_session_handlers(
      sessions_with({
        retain: (target: unknown) => by_id(String(target)),
      }),
    )
    await handlers['session.open']!('1', { sessionId: 's1' })
    await handlers['session.open']!('2', { sessionId: 's2' })
    dispose()
    assert.deepEqual(released.sort(), ['s1', 's2'])
    assert.equal(
      error_of(await handlers['session.release']!('3', { sessionId: 's1' })).code,
      ERROR_CODES.session_required,
    )
    assert.equal(
      error_of(await handlers['session.prompt']!('4', { sessionId: 's2', text: 'hi' })).code,
      ERROR_CODES.session_required,
    )
  })

  it('二重確保は既存を使い回す', async () => {
    let retained = 0
    const { reference } = reference_with(binding_with(face_with({})))
    const { handlers } = create_session_handlers(
      sessions_with({
        retain: () => {
          retained += 1
          return reference
        },
      }),
    )
    const first = result_of(await handlers['session.open']!('1', { sessionId: 's1' }))
    const second = result_of(await handlers['session.open']!('2', { sessionId: 's1' }))
    assert.deepEqual(second, first)
    assert.equal(retained, 1)
  })
})

describe('session.prompt', () => {
  const opened = () => {
    const { reference } = reference_with(binding_with(face_with({})))
    return create_session_handlers(sessions_with({ retain: () => reference })).handlers
  }

  it('文言をqueueで送る', async () => {
    let seen: unknown
    const face = face_with({
      prompt: async (content: unknown, mode: unknown) => {
        seen = { content, mode }
        return { ok: true, value: { accepted: true } }
      },
    })
    const { reference } = reference_with(binding_with(face))
    const { handlers } = create_session_handlers(sessions_with({ retain: () => reference }))
    await handlers['session.open']!('1', { sessionId: 's1' })
    const result = result_of(await handlers['session.prompt']!('2', { sessionId: 's1', text: 'hi' }))
    assert.deepEqual(seen, { content: [{ type: 'text', text: 'hi' }], mode: 'queue' })
    assert.deepEqual(result, { accepted: true })
  })

  it('空文言をinvalid_paramsにする', async () => {
    assert.equal(
      error_of(await opened()['session.prompt']!('1', { sessionId: 's1', text: '' })).code,
      ERROR_CODES.invalid_params,
    )
  })

  it('未確保はsession_requiredにする', async () => {
    assert.equal(
      error_of(await opened()['session.prompt']!('1', { sessionId: 's9', text: 'hi' })).code,
      ERROR_CODES.session_required,
    )
  })

  it('却下をhost_errorにする', async () => {
    const face = face_with({ prompt: async () => ({ ok: false, error: { code: 'P', message: 'rejected' } }) })
    const { reference } = reference_with(binding_with(face))
    const { handlers } = create_session_handlers(sessions_with({ retain: () => reference }))
    await handlers['session.open']!('1', { sessionId: 's1' })
    assert.equal(
      error_of(await handlers['session.prompt']!('2', { sessionId: 's1', text: 'hi' })).code,
      ERROR_CODES.host_error,
    )
  })
})

describe('session.cancel', () => {
  it('中断を受け付ける', async () => {
    const { reference } = reference_with(binding_with(face_with({})))
    const { handlers } = create_session_handlers(sessions_with({ retain: () => reference }))
    await handlers['session.open']!('1', { sessionId: 's1' })
    assert.deepEqual(result_of(await handlers['session.cancel']!('2', { sessionId: 's1' })), { accepted: true })
  })

  it('未確保はsession_requiredにする', async () => {
    const { handlers } = create_session_handlers(sessions_with({}))
    assert.equal(
      error_of(await handlers['session.cancel']!('1', { sessionId: 's1' })).code,
      ERROR_CODES.session_required,
    )
  })

  it('失敗をhost_errorにする', async () => {
    const face = face_with({ cancel: async () => ({ ok: false, error: { code: 'C', message: 'nope' } }) })
    const { reference } = reference_with(binding_with(face))
    const { handlers } = create_session_handlers(sessions_with({ retain: () => reference }))
    await handlers['session.open']!('1', { sessionId: 's1' })
    assert.equal(error_of(await handlers['session.cancel']!('2', { sessionId: 's1' })).code, ERROR_CODES.host_error)
  })
})

describe('session.loadOlder', () => {
  it('履歴を足して終える', async () => {
    let loaded = false
    const face = face_with({
      loadOlder: async () => {
        loaded = true
      },
    })
    const { reference } = reference_with(binding_with(face))
    const { handlers } = create_session_handlers(sessions_with({ retain: () => reference }))
    await handlers['session.open']!('1', { sessionId: 's1' })
    assert.deepEqual(result_of(await handlers['session.loadOlder']!('2', { sessionId: 's1' })), { done: true })
    assert.equal(loaded, true)
  })

  it('未確保はsession_requiredにする', async () => {
    const { handlers } = create_session_handlers(sessions_with({}))
    assert.equal(
      error_of(await handlers['session.loadOlder']!('1', { sessionId: 's1' })).code,
      ERROR_CODES.session_required,
    )
  })

  it('読込失敗をhost_errorにする', async () => {
    const face = face_with({
      loadOlder: async () => {
        throw new Error('older failed')
      },
    })
    const { reference } = reference_with(binding_with(face))
    const { handlers } = create_session_handlers(sessions_with({ retain: () => reference }))
    await handlers['session.open']!('1', { sessionId: 's1' })
    assert.equal(error_of(await handlers['session.loadOlder']!('2', { sessionId: 's1' })).code, ERROR_CODES.host_error)
  })
})

describe('session.loadThrough', () => {
  it('指定seqまで足して終える', async () => {
    let seen: unknown
    const face = face_with({
      loadThrough: async (seq: unknown) => {
        seen = seq
      },
    })
    const { reference } = reference_with(binding_with(face))
    const { handlers } = create_session_handlers(sessions_with({ retain: () => reference }))
    await handlers['session.open']!('1', { sessionId: 's1' })
    assert.deepEqual(result_of(await handlers['session.loadThrough']!('2', { sessionId: 's1', seq: 42 })), {
      done: true,
    })
    assert.equal(seen, 42)
  })

  it('seq不正をinvalid_paramsにする', async () => {
    const { handlers } = create_session_handlers(sessions_with({}))
    assert.equal(
      error_of(await handlers['session.loadThrough']!('1', { sessionId: 's1', seq: -1 })).code,
      ERROR_CODES.invalid_params,
    )
    assert.equal(
      error_of(await handlers['session.loadThrough']!('1', { sessionId: 's1' })).code,
      ERROR_CODES.invalid_params,
    )
  })

  it('未確保はsession_requiredにする', async () => {
    const { handlers } = create_session_handlers(sessions_with({}))
    assert.equal(
      error_of(await handlers['session.loadThrough']!('1', { sessionId: 's1', seq: 1 })).code,
      ERROR_CODES.session_required,
    )
  })

  it('読込失敗をhost_errorにする', async () => {
    const face = face_with({
      loadThrough: async () => {
        throw new Error('through failed')
      },
    })
    const { reference } = reference_with(binding_with(face))
    const { handlers } = create_session_handlers(sessions_with({ retain: () => reference }))
    await handlers['session.open']!('1', { sessionId: 's1' })
    assert.equal(
      error_of(await handlers['session.loadThrough']!('2', { sessionId: 's1', seq: 1 })).code,
      ERROR_CODES.host_error,
    )
  })
})

describe('session.updateQueue', () => {
  const opened_with = (face: ReturnType<typeof face_with>) => {
    const { reference } = reference_with(binding_with(face))
    return create_session_handlers(sessions_with({ retain: () => reference })).handlers
  }

  it('editを文言付きで送る', async () => {
    let seen: unknown
    const face = face_with({
      updateQueue: async (item_id: unknown, action: unknown) => {
        seen = { item_id, action }
        return { ok: true, value: { accepted: true } }
      },
    })
    const handlers = opened_with(face)
    await handlers['session.open']!('1', { sessionId: 's1' })
    assert.deepEqual(
      result_of(
        await handlers['session.updateQueue']!('2', { sessionId: 's1', itemId: 'q1', action: 'edit', text: 'new' }),
      ),
      { accepted: true },
    )
    assert.deepEqual(seen, { item_id: 'q1', action: { kind: 'edit', content: [{ type: 'text', text: 'new' }] } })
  })

  it('removeを送る', async () => {
    let seen: unknown
    const face = face_with({
      updateQueue: async (_item_id: unknown, action: unknown) => {
        seen = action
        return { ok: true, value: { accepted: true } }
      },
    })
    const handlers = opened_with(face)
    await handlers['session.open']!('1', { sessionId: 's1' })
    await handlers['session.updateQueue']!('2', { sessionId: 's1', itemId: 'q1', action: 'remove' })
    assert.deepEqual(seen, { kind: 'remove' })
  })

  it('removeの文言を黙殺する', async () => {
    let seen: unknown
    const face = face_with({
      updateQueue: async (_item_id: unknown, action: unknown) => {
        seen = action
        return { ok: true, value: { accepted: true } }
      },
    })
    const handlers = opened_with(face)
    await handlers['session.open']!('1', { sessionId: 's1' })
    await handlers['session.updateQueue']!('2', { sessionId: 's1', itemId: 'q1', action: 'remove', text: 'ignored' })
    assert.deepEqual(seen, { kind: 'remove' })
  })

  it('steerを文言なしで送る', async () => {
    let seen: unknown
    const face = face_with({
      updateQueue: async (_item_id: unknown, action: unknown) => {
        seen = action
        return { ok: true, value: { accepted: true } }
      },
    })
    const handlers = opened_with(face)
    await handlers['session.open']!('1', { sessionId: 's1' })
    await handlers['session.updateQueue']!('2', { sessionId: 's1', itemId: 'q1', action: 'steer' })
    assert.deepEqual(seen, { kind: 'steer' })
  })

  it('steerの文言を黙殺する', async () => {
    let seen: unknown
    const face = face_with({
      updateQueue: async (_item_id: unknown, action: unknown) => {
        seen = action
        return { ok: true, value: { accepted: true } }
      },
    })
    const handlers = opened_with(face)
    await handlers['session.open']!('1', { sessionId: 's1' })
    await handlers['session.updateQueue']!('2', { sessionId: 's1', itemId: 'q1', action: 'steer', text: 'ignored' })
    assert.deepEqual(seen, { kind: 'steer' })
  })

  it('editの空文言をinvalid_paramsにする', async () => {
    const handlers = opened_with(face_with({}))
    await handlers['session.open']!('1', { sessionId: 's1' })
    assert.equal(
      error_of(await handlers['session.updateQueue']!('2', { sessionId: 's1', itemId: 'q1', action: 'edit', text: '' }))
        .code,
      ERROR_CODES.invalid_params,
    )
  })

  it('action不正をinvalid_paramsにする', async () => {
    const handlers = opened_with(face_with({}))
    await handlers['session.open']!('1', { sessionId: 's1' })
    assert.equal(
      error_of(await handlers['session.updateQueue']!('2', { sessionId: 's1', itemId: 'q1', action: 'drop' })).code,
      ERROR_CODES.invalid_params,
    )
  })

  it('未確保はsession_requiredにする', async () => {
    const handlers = opened_with(face_with({}))
    assert.equal(
      error_of(await handlers['session.updateQueue']!('1', { sessionId: 's9', itemId: 'q1', action: 'remove' })).code,
      ERROR_CODES.session_required,
    )
  })

  it('失敗をhost_errorにする', async () => {
    const face = face_with({ updateQueue: async () => ({ ok: false, error: { code: 'Q', message: 'gone' } }) })
    const handlers = opened_with(face)
    await handlers['session.open']!('1', { sessionId: 's1' })
    assert.equal(
      error_of(await handlers['session.updateQueue']!('2', { sessionId: 's1', itemId: 'q1', action: 'remove' })).code,
      ERROR_CODES.host_error,
    )
  })
})

describe('session.rename', () => {
  it('改名を通す', async () => {
    const { reference } = reference_with(binding_with(face_with({})))
    const { handlers } = create_session_handlers(sessions_with({ retain: () => reference }))
    await handlers['session.open']!('1', { sessionId: 's1' })
    assert.deepEqual(result_of(await handlers['session.rename']!('2', { sessionId: 's1', title: 'new name' })), {
      title: 'new name',
      seq: 3,
    })
  })

  it('空題をinvalid_paramsにする', async () => {
    const { handlers } = create_session_handlers(sessions_with({}))
    assert.equal(
      error_of(await handlers['session.rename']!('1', { sessionId: 's1', title: '' })).code,
      ERROR_CODES.invalid_params,
    )
  })

  it('未確保はsession_requiredにする', async () => {
    const { handlers } = create_session_handlers(sessions_with({}))
    assert.equal(
      error_of(await handlers['session.rename']!('1', { sessionId: 's9', title: 't' })).code,
      ERROR_CODES.session_required,
    )
  })

  it('失敗をhost_errorにする', async () => {
    const face = face_with({ rename: async () => ({ ok: false, error: { code: 'R', message: 'taken' } }) })
    const { reference } = reference_with(binding_with(face))
    const { handlers } = create_session_handlers(sessions_with({ retain: () => reference }))
    await handlers['session.open']!('1', { sessionId: 's1' })
    assert.equal(
      error_of(await handlers['session.rename']!('2', { sessionId: 's1', title: 't' })).code,
      ERROR_CODES.host_error,
    )
  })
})

describe('session.command', () => {
  it('行を送る', async () => {
    let seen: unknown
    const face = face_with({
      command: async (line: unknown) => {
        seen = line
        return { ok: true, value: { matched: true } }
      },
    })
    const { reference } = reference_with(binding_with(face))
    const { handlers } = create_session_handlers(sessions_with({ retain: () => reference }))
    await handlers['session.open']!('1', { sessionId: 's1' })
    assert.deepEqual(result_of(await handlers['session.command']!('2', { sessionId: 's1', line: '/export' })), {
      matched: true,
    })
    assert.equal(seen, '/export')
  })

  it('空行をinvalid_paramsにする', async () => {
    const { handlers } = create_session_handlers(sessions_with({}))
    assert.equal(
      error_of(await handlers['session.command']!('1', { sessionId: 's1', line: '' })).code,
      ERROR_CODES.invalid_params,
    )
  })

  it('未確保はsession_requiredにする', async () => {
    const { handlers } = create_session_handlers(sessions_with({}))
    assert.equal(
      error_of(await handlers['session.command']!('1', { sessionId: 's9', line: '/x' })).code,
      ERROR_CODES.session_required,
    )
  })

  it('失敗をhost_errorにする', async () => {
    const face = face_with({ command: async () => ({ ok: false, error: { code: 'X', message: 'unknown command' } }) })
    const { reference } = reference_with(binding_with(face))
    const { handlers } = create_session_handlers(sessions_with({ retain: () => reference }))
    await handlers['session.open']!('1', { sessionId: 's1' })
    assert.equal(
      error_of(await handlers['session.command']!('2', { sessionId: 's1', line: '/x' })).code,
      ERROR_CODES.host_error,
    )
  })
})

describe('session.permission', () => {
  const projections_with = (value: unknown) => ({
    faceOf: (key: string) => ({
      getSnapshot: () => (key === 'permissions' ? value : undefined),
      subscribe: () => () => {},
    }),
  })

  it('現在の権限を返す', async () => {
    const { reference } = reference_with(
      binding_with(
        face_with({
          projections: projections_with({ currentValue: 'workspace-write' }),
        }),
      ),
    )
    const { handlers } = create_session_handlers(sessions_with({ retain: () => reference }))
    await handlers['session.open']!('1', { sessionId: 's1' })
    assert.deepEqual(result_of(await handlers['session.permission']!('2', { sessionId: 's1' })), {
      current: 'workspace-write',
      defaultPreset: 'workspace-write',
      options: [],
    })
  })

  it('permissions projection が無ければ current を出さない', async () => {
    const { reference } = reference_with(binding_with(face_with({})))
    const { handlers } = create_session_handlers(sessions_with({ retain: () => reference }))
    await handlers['session.open']!('1', { sessionId: 's1' })
    assert.deepEqual(result_of(await handlers['session.permission']!('2', { sessionId: 's1' })), {
      defaultPreset: 'workspace-write',
      options: [],
    })
  })

  it('カタログの選択肢を写す', async () => {
    const { reference } = reference_with(binding_with(face_with({})))
    const { handlers } = create_session_handlers(
      sessions_with({
        retain: () => reference,
        permissionCatalog: async () => ({
          options: [
            { value: 'read-only', name: 'Read only', description: 'No writes' },
            { value: 'broken', name: '' },
          ],
          defaultOptions: [],
          defaultPreset: 'read-only',
        }),
      }),
    )
    await handlers['session.open']!('1', { sessionId: 's1' })
    assert.deepEqual(result_of(await handlers['session.permission']!('2', { sessionId: 's1' })), {
      defaultPreset: 'read-only',
      options: [{ value: 'read-only', name: 'Read only', description: 'No writes' }],
    })
  })

  it('未確保はsession_requiredにする', async () => {
    const { handlers } = create_session_handlers(sessions_with({}))
    assert.equal(
      error_of(await handlers['session.permission']!('1', { sessionId: 's9' })).code,
      ERROR_CODES.session_required,
    )
  })
})

describe('session.selectModel', () => {
  it('選択を送って結果を返す', async () => {
    let seen: unknown
    const { reference } = reference_with(binding_with(face_with({})))
    const { handlers } = create_session_handlers(
      sessions_with({
        retain: () => reference,
        selectModel: async (request) => {
          seen = request
          return {
            selected: {
              provider: request.provider,
              model: request.model,
              ...(request.reasoningEffort === undefined ? {} : { reasoningEffort: request.reasoningEffort }),
            },
          }
        },
      }),
    )
    await handlers['session.open']!('1', { sessionId: 's1' })
    assert.deepEqual(
      result_of(
        await handlers['session.selectModel']!('2', {
          sessionId: 's1',
          provider: 'deepseek',
          model: 'chat',
          effort: 'high',
        }),
      ),
      { selected: { provider: 'deepseek', model: 'chat', effort: 'high' } },
    )
    assert.deepEqual(seen, {
      sessionId: 's1',
      provider: 'deepseek',
      model: 'chat',
      reasoningEffort: 'high',
    })
  })

  it('effort省略を通す', async () => {
    let seen: unknown
    const { reference } = reference_with(binding_with(face_with({})))
    const { handlers } = create_session_handlers(
      sessions_with({
        retain: () => reference,
        selectModel: async (request) => {
          seen = request
          return { selected: { provider: request.provider, model: request.model } }
        },
      }),
    )
    await handlers['session.open']!('1', { sessionId: 's1' })
    result_of(await handlers['session.selectModel']!('2', { sessionId: 's1', provider: 'p', model: 'm' }))
    assert.deepEqual(seen, { sessionId: 's1', provider: 'p', model: 'm' })
  })

  it('不正paramsをinvalid_paramsにする', async () => {
    const { handlers } = create_session_handlers(sessions_with({}))
    assert.equal(
      error_of(await handlers['session.selectModel']!('1', { sessionId: 's1', provider: '', model: 'm' })).code,
      ERROR_CODES.invalid_params,
    )
    assert.equal(
      error_of(await handlers['session.selectModel']!('2', { sessionId: 's1', provider: 'p', model: 'm', effort: 3 }))
        .code,
      ERROR_CODES.invalid_params,
    )
  })

  it('未確保はsession_requiredにする', async () => {
    const { handlers } = create_session_handlers(sessions_with({}))
    assert.equal(
      error_of(await handlers['session.selectModel']!('1', { sessionId: 's9', provider: 'p', model: 'm' })).code,
      ERROR_CODES.session_required,
    )
  })

  it('失敗をhost_errorにする', async () => {
    const { reference } = reference_with(binding_with(face_with({})))
    const { handlers } = create_session_handlers(
      sessions_with({
        retain: () => reference,
        selectModel: async () => {
          throw new Error('unavailable')
        },
      }),
    )
    await handlers['session.open']!('1', { sessionId: 's1' })
    assert.equal(
      error_of(await handlers['session.selectModel']!('2', { sessionId: 's1', provider: 'p', model: 'm' })).code,
      ERROR_CODES.host_error,
    )
  })
})

describe('commands.list', () => {
  it('ディスクリプタを要約して返す', async () => {
    const { reference } = reference_with(binding_with(face_with({})))
    const { handlers } = create_session_handlers(
      sessions_with({
        retain: () => reference,
        listCommands: async () => [
          { name: 'compact', description: 'Condense the conversation', input: { hint: '<message>' } },
          { name: 'goal', description: 'Set a goal' },
        ],
      }),
    )
    await handlers['session.open']!('1', { sessionId: 's1' })
    assert.deepEqual(result_of(await handlers['commands.list']!('1', { sessionId: 's1' })), {
      commands: [
        { name: 'compact', description: 'Condense the conversation', hint: '<message>' },
        { name: 'goal', description: 'Set a goal' },
      ],
    })
  })

  it('不正なディスクリプタを落とす', async () => {
    const { reference } = reference_with(binding_with(face_with({})))
    const { handlers } = create_session_handlers(
      sessions_with({
        retain: () => reference,
        listCommands: async () =>
          [
            { name: 'ok', description: 'OK', input: { hint: 3 } },
            { name: '', description: 'empty name' },
            { name: 'no-description' },
          ] as never,
      }),
    )
    await handlers['session.open']!('1', { sessionId: 's1' })
    assert.deepEqual(result_of(await handlers['commands.list']!('1', { sessionId: 's1' })), {
      commands: [{ name: 'ok', description: 'OK' }],
    })
  })

  it('sessionId欠如をinvalid_paramsにする', async () => {
    const { handlers } = create_session_handlers(sessions_with({}))
    assert.equal(error_of(await handlers['commands.list']!('1', {})).code, ERROR_CODES.invalid_params)
  })

  it('未確保はsession_requiredにする', async () => {
    const { handlers } = create_session_handlers(sessions_with({}))
    assert.equal(
      error_of(await handlers['commands.list']!('1', { sessionId: 's9' })).code,
      ERROR_CODES.session_required,
    )
  })

  it('失敗をhost_errorにする', async () => {
    const { reference } = reference_with(binding_with(face_with({})))
    const { handlers } = create_session_handlers(
      sessions_with({
        retain: () => reference,
        listCommands: async () => {
          throw new Error('catalog unavailable')
        },
      }),
    )
    await handlers['session.open']!('1', { sessionId: 's1' })
    assert.equal(error_of(await handlers['commands.list']!('2', { sessionId: 's1' })).code, ERROR_CODES.host_error)
  })
})

describe('models.list', () => {
  it('カタログを検証して返す', async () => {
    const { handlers } = create_session_handlers(
      sessions_with({
        modelCatalog: async () => ({
          default: { provider: 'deepseek', model: 'chat', reasoningEffort: 'high' },
          routableProviders: ['deepseek'],
          groups: [
            {
              id: 'deepseek',
              name: 'DeepSeek',
              models: [
                {
                  id: 'chat',
                  name: 'Chat',
                  reasoning: {
                    efforts: [
                      { id: 'low', name: 'Low' },
                      { id: 'high', name: 'High' },
                    ],
                    defaultEffort: 'high',
                  },
                },
              ],
            },
          ],
          failures: [{ id: 'other', name: 'Other', message: 'no key' }],
        }),
      }),
    )
    assert.deepEqual(result_of(await handlers['models.list']!('1', undefined)), {
      default: { provider: 'deepseek', model: 'chat', effort: 'high' },
      groups: [
        {
          id: 'deepseek',
          name: 'DeepSeek',
          models: [
            {
              id: 'chat',
              name: 'Chat',
              efforts: [
                { id: 'low', name: 'Low' },
                { id: 'high', name: 'High' },
              ],
              defaultEffort: 'high',
            },
          ],
        },
      ],
      failures: [{ id: 'other', name: 'Other', message: 'no key' }],
    })
  })

  it('不正な項目を落とす', async () => {
    const { handlers } = create_session_handlers(
      sessions_with({
        modelCatalog: async () =>
          ({
            default: { provider: '', model: 'm' },
            routableProviders: [],
            groups: [
              {
                id: 'p',
                name: 'P',
                models: [
                  { id: 'm', name: 'M' },
                  { id: 3, name: 'bad' },
                ],
              },
              { id: '', name: 'bad', models: [] },
            ],
            failures: [{ id: 'x', name: 'X' }],
          }) as never,
      }),
    )
    assert.deepEqual(result_of(await handlers['models.list']!('1', undefined)), {
      groups: [{ id: 'p', name: 'P', models: [{ id: 'm', name: 'M', efforts: [] }] }],
      failures: [],
    })
  })

  it('失敗をhost_errorにする', async () => {
    const { handlers } = create_session_handlers(
      sessions_with({
        modelCatalog: async () => {
          throw new Error('catalog unavailable')
        },
      }),
    )
    assert.equal(error_of(await handlers['models.list']!('1', undefined)).code, ERROR_CODES.host_error)
  })
})

describe('session.openの初回窓', () => {
  it('窓の項目と版を返す', async () => {
    const entries = [durable(turn_start(1, 0)), durable(user_event(2, 'hi'))]
    const face = face_with({})
    const { reference } = reference_with(binding_with(face, { revision: 7, entries }))
    const { handlers } = create_session_handlers(
      sessions_with({
        retain: () => reference,
      }),
    )
    const result = result_of(await handlers['session.open']!('1', { sessionId: 's1' }))
    assert.deepEqual(result, {
      sessionId: 's1',
      state: { sessionId: 's1', status: 'busy', hasMore: false, revision: 7, turnStartedAt: 1 },
      items: [{ kind: 'user', id: 'e2', seq: 2, text: 'hi' }],
      revision: 7,
      meta: { sessionId: 's1' },
      queue: [],
    })
  })
})

describe('窓購読の通知', () => {
  const live_source_with = (entries: readonly SessionEventLikeEntry[], revision = 1) => {
    let entries_value = entries
    let revision_value = revision
    let change_value: SessionEventChange = { kind: 'replace', entries }
    const listeners = new Set<() => void>()
    return {
      source: {
        getSnapshot: () => ({
          entries: entries_value,
          hasMore: false,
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
      publish: (next: readonly SessionEventLikeEntry[], next_revision: number) => {
        change_value = { kind: 'append', entries: next.slice(entries_value.length) }
        entries_value = next
        revision_value = next_revision
        for (const listener of [...listeners]) listener()
      },
    }
  }

  it('追記をsession.itemsで送る', async () => {
    const base = [durable(turn_start(1, 0)), durable(user_event(2, 'hi'))]
    const feeder = live_source_with(base, 1)
    const face = face_with({})
    const binding: SessionLink = { sessionId: 's1', session: face, eventSource: feeder.source }
    const { reference } = reference_with(binding)
    const seen: SessionItemsParams[] = []
    const { handlers } = create_session_handlers(sessions_with({ retain: () => reference }), {
      items: (params) => {
        seen.push(params)
      },
      state: () => {},
      meta: () => {},
      queue: () => {},
    })
    await handlers['session.open']!('1', { sessionId: 's1' })
    feeder.publish([...base, durable(assistant_event(3, [text_block('yo')]))], 2)
    assert.equal(seen.length, 1)
    const first = seen[0]
    assert.ok(first !== undefined)
    assert.equal(first.sessionId, 's1')
    assert.equal(first.revision, 2)
    assert.equal(first.change.kind, 'append')
  })

  it('release後は送らない', async () => {
    const base = [durable(user_event(2, 'hi'))]
    const feeder = live_source_with(base, 1)
    const face = face_with({})
    const binding: SessionLink = { sessionId: 's1', session: face, eventSource: feeder.source }
    const { reference } = reference_with(binding)
    const seen: SessionItemsParams[] = []
    const { handlers } = create_session_handlers(sessions_with({ retain: () => reference }), {
      items: (params) => {
        seen.push(params)
      },
      state: () => {},
      meta: () => {},
      queue: () => {},
    })
    await handlers['session.open']!('1', { sessionId: 's1' })
    await handlers['session.release']!('2', { sessionId: 's1' })
    feeder.publish([...base, durable(assistant_event(3, [text_block('yo')]))], 2)
    assert.deepEqual(seen, [])
  })
})

describe('窓購読の状態通知', () => {
  const states_with = () => {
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
        meta: () => {},
        queue: () => {},
      },
    }
  }

  const live_source_with = (entries: readonly SessionEventLikeEntry[], revision = 1) => {
    let entries_value = entries
    let revision_value = revision
    let change_value: SessionEventChange = { kind: 'replace', entries }
    const listeners = new Set<() => void>()
    return {
      source: {
        getSnapshot: () => ({
          entries: entries_value,
          hasMore: false,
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
      publish: (next: readonly SessionEventLikeEntry[], next_revision: number) => {
        change_value = { kind: 'append', entries: next.slice(entries_value.length) }
        entries_value = next
        revision_value = next_revision
        for (const listener of [...listeners]) listener()
      },
    }
  }

  const opened_with = async (entries: readonly SessionEventLikeEntry[]) => {
    const feeder = live_source_with(entries, 1)
    const face = face_with({})
    const binding: SessionLink = { sessionId: 's1', session: face, eventSource: feeder.source }
    const { reference } = reference_with(binding)
    const seen = states_with()
    const { handlers } = create_session_handlers(sessions_with({ retain: () => reference }), seen.sinks)
    const opened = await handlers['session.open']!('1', { sessionId: 's1' })
    return { feeder, handlers, seen, opened }
  }

  it('開く待機から作業中を経て待機に戻る', async () => {
    const { feeder, handlers, seen, opened } = await opened_with([])
    const result = result_of(opened)
    assert.ok(typeof result === 'object' && result !== null && 'state' in result)
    assert.deepEqual(result.state, {
      sessionId: 's1',
      status: 'idle',
      hasMore: false,
      revision: 1,
    })
    assert.deepEqual(seen.states, [])
    feeder.publish([durable(turn_start(1, 0)), durable(user_event(2, 'hi'))], 2)
    assert.deepEqual(seen.states, [
      {
        sessionId: 's1',
        status: 'busy',
        hasMore: false,
        revision: 2,
        turnStartedAt: 1,
      },
    ])
    feeder.publish(
      [durable(turn_start(1, 0)), durable(user_event(2, 'hi')), durable(turn_end(3, 0, { kind: 'completed' }))],
      3,
    )
    assert.deepEqual(seen.states, [
      {
        sessionId: 's1',
        status: 'busy',
        hasMore: false,
        revision: 2,
        turnStartedAt: 1,
      },
      {
        sessionId: 's1',
        status: 'idle',
        hasMore: false,
        revision: 3,
      },
    ])
    await handlers['session.release']!('2', { sessionId: 's1' })
  })

  it('変化が無いと送らない', async () => {
    const base = [durable(user_event(2, 'hi'))]
    const { feeder, handlers, seen } = await opened_with(base)
    feeder.publish([...base], 2)
    assert.equal(seen.items.length, 0)
    assert.deepEqual(seen.states, [])
    await handlers['session.release']!('2', { sessionId: 's1' })
  })

  it('release後は送らない', async () => {
    const base = [durable(turn_start(1, 0))]
    const { feeder, handlers, seen } = await opened_with(base)
    await handlers['session.release']!('2', { sessionId: 's1' })
    feeder.publish([...base, durable(turn_end(2, 0, { kind: 'completed' }))], 2)
    assert.deepEqual(seen.states, [])
  })
})

describe('activity連携', () => {
  it('session.openでセッションを渡しsession.releaseで閉じる', async () => {
    const opened: string[] = []
    const closed: string[] = []
    const { reference } = reference_with(binding_with(face_with({})))
    const { handlers } = create_session_handlers(
      sessions_with({ retain: () => reference }),
      { items: () => {}, state: () => {}, meta: () => {}, queue: () => {} },
      undefined,
      {
        lifecycle: {
          opened: (open) => opened.push(open.id),
          closed: (session_id) => closed.push(session_id),
        },
      },
    )
    await handlers['session.open']!('1', { sessionId: 's1' })
    await handlers['session.release']!('2', { sessionId: 's1' })
    assert.deepEqual(opened, ['s1'])
    assert.deepEqual(closed, ['s1'])
  })

  it('別セッションをreleaseしても開いているセッションは閉じない', async () => {
    const closed: string[] = []
    const first = reference_with(binding_with(face_with({}))).reference
    const second = reference_with(binding_with(face_with({}))).reference
    const by_target = (target: unknown) => (String(target) === 's1' ? first : second)
    const { handlers } = create_session_handlers(
      sessions_with({ retain: by_target }),
      { items: () => {}, state: () => {}, meta: () => {}, queue: () => {} },
      undefined,
      {
        lifecycle: {
          opened: () => {},
          closed: (session_id) => closed.push(session_id),
        },
      },
    )
    await handlers['session.open']!('1', { sessionId: 's1' })
    await handlers['session.open']!('2', { sessionId: 's2' })
    await handlers['session.release']!('3', { sessionId: 's2' })
    assert.deepEqual(closed, ['s2'])
    await handlers['session.release']!('4', { sessionId: 's1' })
    assert.deepEqual(closed, ['s2', 's1'])
  })

  it('lifecycleがthrowしてもopenとreleaseは成功する', async () => {
    const made = reference_with(binding_with(face_with({})))
    const { handlers } = create_session_handlers(
      sessions_with({ retain: () => made.reference }),
      { items: () => {}, state: () => {}, meta: () => {}, queue: () => {} },
      undefined,
      {
        lifecycle: {
          opened: () => {
            throw new Error('observer failed')
          },
          closed: () => {
            throw new Error('observer failed')
          },
        },
      },
    )
    const opened = await handlers['session.open']!('1', { sessionId: 's1' })
    assert.equal('error' in opened, false)
    const released = await handlers['session.release']!('2', { sessionId: 's1' })
    assert.equal('error' in released, false)
    assert.equal(made.released(), true)
  })

  it('disposeでも保持中のセッションをclosedで知らせる', async () => {
    const closed: string[] = []
    const made = reference_with(binding_with(face_with({})))
    const { handlers, dispose } = create_session_handlers(
      sessions_with({ retain: () => made.reference }),
      { items: () => {}, state: () => {}, meta: () => {}, queue: () => {} },
      undefined,
      {
        lifecycle: {
          opened: () => {},
          closed: (session_id) => closed.push(session_id),
        },
      },
    )
    await handlers['session.open']!('1', { sessionId: 's1' })
    dispose()
    assert.deepEqual(closed, ['s1'])
    assert.equal(made.released(), true)
  })
})
