import { describe, it } from 'vitest'
import assert from 'node:assert/strict'
import { realpath } from 'node:fs/promises'
import { join } from 'node:path'
import { Context } from '@deepseek-ai/cordis'
import type {
  IWorkspaces,
  WorkspaceId,
  WorkspaceListPhase,
  WorkspaceSnapshot,
  WorkspaceView,
} from '@deepseek-ai/dsh-api-workspace-controller/client'
import { brandString } from '@deepseek-ai/dsh-brand'
import type { SessionReadAction, SessionReadFrame } from '@deepseek-ai/dsh-client-ui-session-status/types'
import type { SessionId } from '@deepseek-ai/dsh-session/types'
import {
  create_workspace_resolver,
  resolve_startup,
  start_bridge,
  tracked_stop,
  workspace_id_at_canonical_path,
  type BridgeHooks,
  type BridgeIO,
  type BridgeRuntime,
  type WorkspaceListSnapshot,
} from '../../src/runtime/startup.ts'
import type { SessionCatalog, SessionRetainer } from '../../src/runtime/session_handlers.ts'
import type { SessionReadRemote } from '../../src/runtime/session_read.ts'
import type { StdinLike } from '../../src/main.ts'
import type { ApprovalListener, QuestionListener } from '../../src/interactions/broker.ts'
import { is_record } from '../../src/wire/protocol.ts'
const sessions_with = (overrides?: Partial<SessionCatalog>): SessionCatalog => ({
  list: {
    getSnapshot: () => ({ ids: [], byId: {}, phase: 'ready' }),
    subscribe: () => () => {},
  },
  retain: (): never => {
    throw new Error('unused retain')
  },
  refresh: async () => {},
  refreshProjections: async () => {},
  create: async () => 'created-id',
  search: async () => ({ ok: true, value: { items: [], hasMore: false } }),
  scopeOf: () => 's-stub',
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

const workspaces_with = (
  items: readonly WorkspaceView[] = [],
  phase: WorkspaceListPhase = 'ready',
  error: WorkspaceSnapshot['error'] = null,
): IWorkspaces =>
  ({
    list: {
      getSnapshot: (): WorkspaceSnapshot => ({
        items,
        archivedSessionIds: [],
        pinnedSessionIds: [],
        state: 'idle',
        phase,
        error,
      }),
      subscribe: () => () => {},
    },
  }) as unknown as IWorkspaces

const workspace_row = (path: string, workspaceId: string): WorkspaceView => ({
  path,
  workspaceId: brandString<WorkspaceId>(workspaceId),
  title: path,
  sessionIds: [],
  createdAt: '2026-01-01T00:00:00.000Z',
  updatedAt: '2026-01-01T00:00:00.000Z',
})

const failure_with = (path: string): WorkspaceListSnapshot['error'] => ({
  isDSHRemoteError: true,
  name: 'RemoteError',
  message: 'bad path',
  code: 'workspace/invalid-path',
  details: { path },
})

const view_with = (phase: WorkspaceListPhase, error: WorkspaceListSnapshot['error'] = null): WorkspaceListSnapshot => ({
  items: [workspace_row('/work/a', 'w1'), workspace_row('/work/b', 'w2')],
  phase,
  error,
})

const stdin_with = () => {
  const listeners = new Map<string, (value?: unknown) => void>()
  let destroyed = 0
  const stdin: StdinLike = {
    setEncoding: () => {},
    on: (event, listener) => {
      listeners.set(event, listener)
    },
    destroy: () => {
      destroyed += 1
    },
  }
  return { stdin, listeners, destroyed: () => destroyed }
}

const io_with = (argv: readonly string[]) => {
  const lines: string[] = []
  const logs: string[] = []
  const exits: number[] = []
  const fake = stdin_with()
  const io: BridgeIO = {
    stdin: fake.stdin,
    write_stdout: (line) => {
      lines.push(line)
    },
    write_log: (line) => {
      logs.push(line)
    },
    set_exit: (code) => {
      exits.push(code)
    },
    versions: { bridge: 'test', dsh: 'test' },
    argv,
  }
  return { io, lines, logs, exits, ...fake }
}

const runtime_with = (overrides?: {
  sessions?: SessionCatalog
  workspaces?: IWorkspaces
  sessionStatus?: SessionReadRemote
  closed?: () => void
  readied?: () => void
}) => {
  const calls: Array<{ event: string; listener: ApprovalListener | QuestionListener }> = []
  const unsubscribed: string[] = []
  let closed = 0
  let readied = 0
  const runtime: BridgeRuntime = {
    sessions: overrides?.sessions ?? sessions_with(),
    workspaces: overrides?.workspaces ?? workspaces_with(),
    ...(overrides?.sessionStatus === undefined ? {} : { sessionStatus: overrides.sessionStatus }),
    remote: {
      $on: (
        event: 'approval/request' | 'user-questions/request',
        listener: ApprovalListener | QuestionListener,
      ): (() => void) => {
        calls.push({ event, listener })
        return () => {
          unsubscribed.push(event)
        }
      },
    },
    close: async (): Promise<void> => {
      closed += 1
      overrides?.closed?.()
    },
    ready: async (): Promise<void> => {
      readied += 1
      overrides?.readied?.()
    },
  }
  const approval_listener = (): ApprovalListener | QuestionListener => {
    const entry = calls.find((call) => call.event === 'approval/request')
    assert.ok(entry !== undefined)
    return entry.listener
  }
  const question_listener = (): ApprovalListener | QuestionListener => {
    const entry = calls.find((call) => call.event === 'user-questions/request')
    assert.ok(entry !== undefined)
    return entry.listener
  }
  return {
    runtime,
    approval_listener,
    question_listener,
    unsubscribed,
    closed: () => closed,
    readied: () => readied,
  }
}

const read_remote_with = () => {
  const marks: Array<{ readonly sessionId: string; readonly action: SessionReadAction }> = []
  let signal: AbortSignal | undefined
  let disposed = false
  let pushed: ((frame: SessionReadFrame) => void) | undefined
  const remote: SessionReadRemote = {
    follow: (given) => {
      signal = given
      return {
        dispose: () => {
          disposed = true
        },
        [Symbol.asyncIterator]: () => ({
          next: () =>
            new Promise<IteratorResult<SessionReadFrame>>((resolve) => {
              pushed = (frame) => {
                resolve({ done: false, value: frame })
              }
            }),
        }),
      }
    },
    mark: async (sessionId, action) => {
      marks.push({ sessionId, action })
    },
  }
  return {
    remote,
    push: (frame: SessionReadFrame): void => pushed?.(frame),
    signal: (): AbortSignal | undefined => signal,
    disposed: (): boolean => disposed,
    marks,
  }
}

const read_state = (values: {
  readonly sessionId: string
  readonly completedTurn: number
  readonly readTurn?: number
  readonly manualUnread?: boolean
}) => ({
  sessionId: values.sessionId as SessionId,
  completedTurn: values.completedTurn,
  failed: false,
  readTurn: values.readTurn ?? 0,
  manualUnread: values.manualUnread ?? false,
})

const reference_with = (): SessionRetainer => {
  const binding = {
    sessionId: 's1',
    session: {
      projections: {
        faceOf: () => ({ getSnapshot: () => undefined, subscribe: () => () => {} }),
      },
    },
    eventSource: {
      getSnapshot: () => ({ entries: [], hasMore: false, revision: 1, change: { kind: 'replace', entries: [] } }),
      subscribe: () => () => {},
    },
  }
  const link = binding as unknown as SessionRetainer['binding']
  return { sessionId: 's1', binding: link, ready: Promise.resolve(link), release: () => {} }
}

const hooks_with = (parts: ReturnType<typeof runtime_with>, exchanged?: { endpoint?: unknown; cookie?: unknown }) => {
  const hooks: BridgeHooks = {
    exchange: async (_fetch_impl, endpoint) => {
      if (exchanged !== undefined) exchanged.endpoint = endpoint
      return 'cookie123'
    },
    boot: async (options) => {
      if (exchanged !== undefined) exchanged.cookie = options.cookie
      return parts.runtime
    },
  }
  return hooks
}

const send = (_io: BridgeIO, listeners: Map<string, (value?: unknown) => void>, value: unknown): void => {
  listeners.get('data')?.(`${JSON.stringify(value)}\n`)
}

const flush = (): Promise<void> =>
  new Promise((resolve) => {
    setTimeout(resolve, 0)
  })

const replies_of = (lines: string[]) => lines.map((line) => JSON.parse(line) as unknown)

describe('resolve_startup', () => {
  it('tokenURLを受け付ける', () => {
    const resolved = resolve_startup(['node', 'dsh-nvim', 'http://127.0.0.1:1/connect?token=abc'])
    assert.equal(resolved.ok, true)
    assert.equal(resolved.ok ? resolved.endpoint.origin : undefined, 'http://127.0.0.1:1')
  })

  it('引数不足を使い方にする', () => {
    assert.deepEqual(resolve_startup(['node', 'dsh-nvim']), { ok: false, message: 'usage: dsh-nvim <token-url>' })
    assert.deepEqual(resolve_startup(['node', 'dsh-nvim', 'a', 'b']), {
      ok: false,
      message: 'usage: dsh-nvim <token-url>',
    })
    assert.deepEqual(resolve_startup(['node', 'dsh-nvim', '']), { ok: false, message: 'usage: dsh-nvim <token-url>' })
  })

  it('壊れたURLを使い方にする', () => {
    assert.deepEqual(resolve_startup(['node', 'dsh-nvim', 'not a url']), {
      ok: false,
      message: 'usage: dsh-nvim <token-url>',
    })
    assert.deepEqual(resolve_startup(['node', 'dsh-nvim', 'http://127.0.0.1:1/']), {
      ok: false,
      message: 'usage: dsh-nvim <token-url>',
    })
  })
})

describe('workspace_id_at_canonical_path', () => {
  it('準備済みで一致するWorkspaceのidを返す', () => {
    assert.equal(workspace_id_at_canonical_path(view_with('ready'), '/work/b'), 'w2')
  })

  it('一致しなければundefinedを返す', () => {
    assert.equal(workspace_id_at_canonical_path(view_with('ready'), '/work/c'), undefined)
  })

  it('一覧が未準備ならundefinedを返す', () => {
    assert.equal(workspace_id_at_canonical_path(view_with('pending'), '/work/a'), undefined)
  })

  it('一覧がエラーならundefinedを返す', () => {
    assert.equal(workspace_id_at_canonical_path(view_with('ready', failure_with('/work/a')), '/work/a'), undefined)
  })
})

describe('create_workspace_resolver', () => {
  it('実パスに一致するWorkspaceを解決する', async () => {
    const cwd = process.cwd()
    const resolver = create_workspace_resolver(workspaces_with([workspace_row(await realpath(cwd), 'w1')]))
    assert.equal(await resolver(cwd), 'w1')
  })

  it('一致するWorkspaceがなければundefinedを返す', async () => {
    const resolver = create_workspace_resolver(workspaces_with([workspace_row('/work/other', 'w1')]))
    assert.equal(await resolver(process.cwd()), undefined)
  })

  it('存在しない作業場所はundefinedにする', async () => {
    const resolver = create_workspace_resolver(workspaces_with())
    assert.equal(await resolver(join(process.cwd(), 'no-such-dir')), undefined)
  })

  it('一覧が未準備ならundefinedを返す', async () => {
    const cwd = process.cwd()
    const resolver = create_workspace_resolver(workspaces_with([workspace_row(await realpath(cwd), 'w1')], 'pending'))
    assert.equal(await resolver(cwd), undefined)
  })

  it('一覧がエラーならundefinedを返す', async () => {
    const cwd = process.cwd()
    const resolver = create_workspace_resolver(
      workspaces_with([workspace_row(await realpath(cwd), 'w1')], 'ready', failure_with(cwd)),
    )
    assert.equal(await resolver(cwd), undefined)
  })
})

describe('start_bridge', () => {
  it('引数不足で終了する', async () => {
    const parts = io_with(['node', 'dsh-nvim'])
    const fakes = runtime_with()
    await start_bridge(parts.io, hooks_with(fakes))
    assert.deepEqual(parts.exits, [2])
    assert.ok(parts.logs.some((line) => line.includes('usage')))
    assert.equal(parts.destroyed(), 1)
    assert.equal(fakes.closed(), 0)
  })

  it('交換失敗で終了する', async () => {
    const parts = io_with(['node', 'dsh-nvim', 'http://127.0.0.1:1/connect?token=abc'])
    const fakes = runtime_with()
    const hooks: BridgeHooks = {
      ...hooks_with(fakes),
      exchange: async () => {
        throw new Error('down')
      },
    }
    await start_bridge(parts.io, hooks)
    assert.deepEqual(parts.exits, [1])
    assert.ok(parts.logs.some((line) => line.includes('bridge startup failed')))
    assert.ok(parts.logs.every((line) => !line.includes('abc')))
    assert.equal(fakes.closed(), 0)
  })

  it('起動準備の失敗で生成済みを閉じる', async () => {
    const parts = io_with(['node', 'dsh-nvim', 'http://127.0.0.1:1/connect?token=abc'])
    const fakes = runtime_with({
      readied: () => {
        throw new Error('not ready')
      },
    })
    await start_bridge(parts.io, hooks_with(fakes))
    assert.deepEqual(parts.exits, [1])
    assert.ok(parts.logs.some((line) => line.includes('bridge startup failed')))
    assert.ok(parts.logs.every((line) => !line.includes('abc')))
    assert.equal(fakes.closed(), 1)
    assert.equal(parts.destroyed(), 1)
  })

  it('起動後の組み立て失敗で生成済みを閉じる', async () => {
    const parts = io_with(['node', 'dsh-nvim', 'http://127.0.0.1:1/connect?token=abc'])
    const fakes = runtime_with()
    const hooks: BridgeHooks = {
      ...hooks_with(fakes),
      boot: async () => ({
        ...fakes.runtime,
        remote: {
          $on: (): never => {
            throw new Error('no subscribe')
          },
        },
      }),
    }
    await start_bridge(parts.io, hooks)
    assert.deepEqual(parts.exits, [1])
    assert.ok(parts.logs.some((line) => line.includes('bridge startup failed')))
    assert.ok(parts.logs.every((line) => !line.includes('abc')))
    assert.equal(fakes.closed(), 1)
    assert.equal(parts.destroyed(), 1)
  })

  it('組み立て途中の失敗で部分購読を閉じる', async () => {
    const parts = io_with(['node', 'dsh-nvim', 'http://127.0.0.1:1/connect?token=abc'])
    const fakes = runtime_with()
    const unsubscribed: string[] = []
    const hooks: BridgeHooks = {
      ...hooks_with(fakes),
      boot: async () => ({
        ...fakes.runtime,
        remote: {
          $on: (event: 'approval/request' | 'user-questions/request'): (() => void) => {
            if (event === 'user-questions/request') throw new Error('no question')
            return () => {
              unsubscribed.push(event)
            }
          },
        },
      }),
    }
    await start_bridge(parts.io, hooks)
    assert.deepEqual(parts.exits, [1])
    assert.ok(parts.logs.some((line) => line.includes('bridge startup failed')))
    assert.ok(parts.logs.every((line) => !line.includes('abc')))
    assert.deepEqual(unsubscribed, ['approval/request'])
    assert.equal(fakes.closed(), 1)
    assert.equal(parts.destroyed(), 1)
  })

  it('失敗時のteardownは無効にする', async () => {
    const parts = io_with(['node', 'dsh-nvim', 'http://127.0.0.1:1/connect?token=abc'])
    const fakes = runtime_with()
    const hooks: BridgeHooks = {
      ...hooks_with(fakes),
      exchange: async () => {
        throw new Error('down')
      },
    }
    const control = await start_bridge(parts.io, hooks)
    control.teardown(9)
    assert.equal(fakes.closed(), 0)
    assert.deepEqual(parts.exits, [1])
  })

  it('生成済み終了の失敗でも終了する', async () => {
    const parts = io_with(['node', 'dsh-nvim', 'http://127.0.0.1:1/connect?token=abc'])
    const fakes = runtime_with({
      readied: () => {
        throw new Error('not ready')
      },
      closed: () => {
        throw new Error('close down')
      },
    })
    await start_bridge(parts.io, hooks_with(fakes))
    await flush()
    assert.deepEqual(parts.exits, [1])
    assert.ok(parts.logs.some((line) => line.includes('runtime close failed')))
    assert.ok(parts.logs.every((line) => !line.includes('abc')))
    assert.equal(fakes.closed(), 1)
    assert.equal(parts.destroyed(), 1)
  })

  it('起動して一覧に応答する', async () => {
    const parts = io_with(['node', 'dsh-nvim', 'http://127.0.0.1:1/connect?token=abc'])
    const exchanged: { endpoint?: unknown; cookie?: unknown } = {}
    const fakes = runtime_with()
    await start_bridge(parts.io, hooks_with(fakes, exchanged))
    assert.equal(fakes.readied(), 1)
    assert.deepEqual(exchanged.cookie, 'cookie123')
    send(parts.io, parts.listeners, { jsonrpc: '2.0', id: 1, method: 'sessions.list' })
    await flush()
    const replies = replies_of(parts.lines)
    assert.deepEqual(replies, [{ kind: 'response', id: 1, result: { sessions: [], phase: 'ready' } }])
  })

  it('activity trackerを作って終了で解除する', async () => {
    const parts = io_with(['node', 'dsh-nvim', 'http://127.0.0.1:1/connect?token=abc'])
    const base = sessions_with()
    let listeners = 0
    const sessions: SessionCatalog = {
      ...base,
      list: {
        getSnapshot: base.list.getSnapshot,
        subscribe: (listener: () => void) => {
          listeners += 1
          const unsubscribe = base.list.subscribe(listener)
          return () => {
            listeners -= 1
            unsubscribe()
          }
        },
      },
    }
    await start_bridge(parts.io, hooks_with(runtime_with({ sessions })))
    assert.equal(listeners, 1)
    send(parts.io, parts.listeners, { jsonrpc: '2.0', id: 9, method: 'shutdown' })
    await flush()
    assert.equal(listeners, 0)
  })

  it('未読の変化をsession.unreadへ流し終了で止める', async () => {
    const parts = io_with(['node', 'dsh-nvim', 'http://127.0.0.1:1/connect?token=abc'])
    const read = read_remote_with()
    await start_bridge(parts.io, hooks_with(runtime_with({ sessionStatus: read.remote })))
    read.push({ type: 'baseline', items: [] })
    await flush()
    assert.deepEqual(replies_of(parts.lines), [
      { kind: 'notification', method: 'session.unread', params: { type: 'baseline', unread: [] } },
    ])
    send(parts.io, parts.listeners, { jsonrpc: '2.0', id: 9, method: 'shutdown' })
    await flush()
    assert.equal(read.disposed(), true)
    assert.equal(read.signal()?.aborted, true)
  })

  it('session.openで開いたセッションをreadにする', async () => {
    const parts = io_with(['node', 'dsh-nvim', 'http://127.0.0.1:1/connect?token=abc'])
    const read = read_remote_with()
    const sessions = sessions_with({ retain: () => reference_with() })
    await start_bridge(parts.io, hooks_with(runtime_with({ sessions, sessionStatus: read.remote })))
    read.push({ type: 'baseline', items: [read_state({ sessionId: 's1', completedTurn: 2 })] })
    await flush()
    send(parts.io, parts.listeners, { jsonrpc: '2.0', id: 1, method: 'session.open', params: { sessionId: 's1' } })
    await flush()
    assert.deepEqual(read.marks, [{ sessionId: 's1', action: { type: 'read', throughTurn: 2 } }])
    send(parts.io, parts.listeners, { jsonrpc: '2.0', id: 9, method: 'shutdown' })
    await flush()
  })

  it('activityの失敗でもsession.openのreadを届ける', async () => {
    const parts = io_with(['node', 'dsh-nvim', 'http://127.0.0.1:1/connect?token=abc'])
    const read = read_remote_with()
    const sessions: SessionCatalog = {
      ...sessions_with({ retain: () => reference_with() }),
      list: {
        getSnapshot: () => {
          throw new Error('list exploded')
        },
        subscribe: () => () => {},
      },
    }
    await start_bridge(parts.io, hooks_with(runtime_with({ sessions, sessionStatus: read.remote })))
    read.push({ type: 'baseline', items: [read_state({ sessionId: 's1', completedTurn: 2 })] })
    await flush()
    send(parts.io, parts.listeners, { jsonrpc: '2.0', id: 1, method: 'session.open', params: { sessionId: 's1' } })
    await flush()
    assert.deepEqual(read.marks, [{ sessionId: 's1', action: { type: 'read', throughTurn: 2 } }])
    send(parts.io, parts.listeners, { jsonrpc: '2.0', id: 9, method: 'shutdown' })
    await flush()
  })

  it('作業場所に一致するWorkspaceでセッションを作る', { timeout: 5000 }, async () => {
    const parts = io_with(['node', 'dsh-nvim', 'http://127.0.0.1:1/connect?token=abc'])
    const cwd = process.cwd()
    let settle: (opts: unknown) => void = () => {}
    const seen = new Promise<unknown>((resolve) => {
      settle = resolve
    })
    const fakes = runtime_with({
      sessions: sessions_with({
        create: async (opts: unknown) => {
          settle(opts)
          return 'new-id'
        },
      }),
      workspaces: workspaces_with([workspace_row(await realpath(cwd), 'w1')]),
    })
    await start_bridge(parts.io, hooks_with(fakes))
    send(parts.io, parts.listeners, { jsonrpc: '2.0', id: 1, method: 'sessions.create', params: { cwd } })
    assert.deepEqual(await seen, { workspaceId: 'w1' })
  })

  it('承認を通告して回答を返す', async () => {
    const parts = io_with(['node', 'dsh-nvim', 'http://127.0.0.1:1/connect?token=abc'])
    const fakes = runtime_with()
    await start_bridge(parts.io, hooks_with(fakes))
    const owner = new Context()
    const answered = Reflect.apply(fakes.approval_listener(), owner, [
      { toolName: 'bash', reason: 'run tests' },
      () => {
        throw new Error('must claim, not delegate')
      },
    ])
    await flush()
    const notices = replies_of(parts.lines)
    assert.deepEqual(notices, [
      {
        kind: 'notification',
        method: 'interaction',
        params: {
          request: {
            kind: 'approval',
            id: 'a1',
            sessionId: 's-stub',
            toolName: 'bash',
            reason: 'run tests',
          },
        },
      },
    ])
    send(parts.io, parts.listeners, {
      jsonrpc: '2.0',
      id: 7,
      method: 'interaction.respond',
      params: { id: 'a1', outcome: 'rejected' },
    })
    await flush()
    assert.equal(await answered, 'rejected')
    const tails = replies_of(parts.lines.slice(notices.length))
    assert.deepEqual(tails, [
      { kind: 'notification', method: 'interaction.closed', params: { id: 'a1', outcome: 'rejected' } },
      { kind: 'response', id: 7, result: { ok: true } },
    ])
  })

  it('終了で後片付けする', async () => {
    const parts = io_with(['node', 'dsh-nvim', 'http://127.0.0.1:1/connect?token=abc'])
    const fakes = runtime_with()
    await start_bridge(parts.io, hooks_with(fakes))
    const answered = Reflect.apply(fakes.approval_listener(), {}, [
      { toolName: 'bash' },
      () => {
        throw new Error('must claim, not delegate')
      },
    ])
    send(parts.io, parts.listeners, { jsonrpc: '2.0', id: 9, method: 'shutdown' })
    await flush()
    assert.equal(await answered, 'unavailable')
    assert.deepEqual(parts.exits, [0])
    assert.equal(fakes.closed(), 1)
    assert.deepEqual(fakes.unsubscribed, ['approval/request', 'user-questions/request'])
    assert.equal(parts.destroyed(), 1)
  })

  it('質問の保留中に終了で落とす', async () => {
    const parts = io_with(['node', 'dsh-nvim', 'http://127.0.0.1:1/connect?token=abc'])
    const fakes = runtime_with()
    await start_bridge(parts.io, hooks_with(fakes))
    const answered = Reflect.apply(fakes.question_listener(), {}, [
      {
        questions: [{ id: 'q1', question: 'Pick' }],
      },
      () => {
        throw new Error('must claim, not delegate')
      },
    ])
    const settled = assert.rejects(answered, /interaction channel closed/)
    send(parts.io, parts.listeners, { jsonrpc: '2.0', id: 9, method: 'shutdown' })
    await flush()
    await settled
    assert.deepEqual(parts.exits, [0])
    assert.equal(fakes.closed(), 1)
    assert.deepEqual(fakes.unsubscribed, ['approval/request', 'user-questions/request'])
    const closed = replies_of(parts.lines).filter((line) => is_record(line) && line['method'] === 'interaction.closed')
    assert.deepEqual(closed, [
      {
        kind: 'notification',
        method: 'interaction.closed',
        params: { id: 'q1', outcome: 'unavailable' },
      },
    ])
  })

  it('teardownは正式な終了経路に寄せる', async () => {
    const parts = io_with(['node', 'dsh-nvim', 'http://127.0.0.1:1/connect?token=abc'])
    const fakes = runtime_with()
    const control = await start_bridge(parts.io, hooks_with(fakes))
    control.teardown(1)
    assert.deepEqual(parts.exits, [1])
    assert.deepEqual(fakes.unsubscribed, ['approval/request', 'user-questions/request'])
    assert.equal(fakes.closed(), 1)
  })

  it('teardownは先勝ちにする', async () => {
    const parts = io_with(['node', 'dsh-nvim', 'http://127.0.0.1:1/connect?token=abc'])
    const fakes = runtime_with()
    const control = await start_bridge(parts.io, hooks_with(fakes))
    send(parts.io, parts.listeners, { jsonrpc: '2.0', id: 9, method: 'shutdown' })
    await flush()
    assert.deepEqual(parts.exits, [0])
    control.teardown(1)
    assert.deepEqual(parts.exits, [0])
    assert.equal(fakes.closed(), 1)
  })
})

describe('tracked_stop', () => {
  it('二重呼び出しで内側を1回だけ呼ぶ', () => {
    const stops: Array<() => void> = []
    let calls = 0
    const stop = tracked_stop(stops, () => {
      calls += 1
    })
    stop()
    stop()
    assert.equal(calls, 1)
  })

  it('呼び出しで登録を取り除く', () => {
    const stops: Array<() => void> = []
    const stop = tracked_stop(stops, () => {})
    assert.equal(stops.length, 1)
    stop()
    assert.deepEqual(stops, [])
  })
})
