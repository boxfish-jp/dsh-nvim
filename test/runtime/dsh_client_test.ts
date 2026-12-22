import { describe, it } from 'vitest'
import assert from 'node:assert/strict'
import { WebSocketServer } from 'ws'
import type { ClientTransportHooks, ConnectionWebSocketFactory } from '@deepseek-ai/dsh-client-connection/client'
import {
  boot_runtime,
  build_rpc_fetch,
  build_socket_factory,
  wait_ready,
  type DshRuntime,
} from '../../src/runtime/dsh_client.ts'

const dummy_factory: ConnectionWebSocketFactory = () => {
  const close_listeners = new Set<(event: object) => void>()
  let state = 0
  const fire_close = (): void => {
    if (state >= 2) return
    state = 3
    for (const listener of [...close_listeners]) {
      listener({})
    }
  }
  return {
    get readyState(): number {
      return state
    },
    send: (): void => {},
    close: (): void => {
      fire_close()
    },
    addEventListener: (
      event: 'open' | 'error' | 'close' | 'message',
      listener: (event: never) => void,
      options?: { readonly once?: boolean },
    ): void => {
      if (event !== 'close') return
      const close_listener = listener as (event: object) => void
      if (options?.once === true) {
        const once = (fired: object): void => {
          close_listeners.delete(once)
          close_listener(fired)
        }
        close_listeners.add(once)
        return
      }
      close_listeners.add(close_listener)
    },
    removeEventListener: (event: 'open' | 'error' | 'close' | 'message', listener: (event: never) => void): void => {
      if (event !== 'close') return
      close_listeners.delete(listener as (event: object) => void)
    },
  }
}

const fake_transport = (origin: string): ClientTransportHooks => ({
  fetch: build_rpc_fetch(origin, 'a=b', async () => {
    throw new Error('no active Connection')
  }),
  createWebSocket: dummy_factory,
  streamBaseUrl: origin,
})

const endpoint_of = (origin: string) => ({ origin, token: 'test-token' })

describe('build_rpc_fetch', () => {
  it('相対経路を基底に解決してcookieを載せる', async () => {
    const seen: Array<{ readonly url: string; readonly init: RequestInit }> = []
    const stub = async (input: string | URL | Request, init: RequestInit = {}): Promise<Response> => {
      seen.push({ url: typeof input === 'string' ? input : input instanceof URL ? input.href : input.url, init })
      return new Response('{}')
    }
    const rpc = build_rpc_fetch('http://127.0.0.1:3080', 'a=b', stub)
    await rpc('api/session/list', { method: 'POST' })
    assert.equal(seen.length, 1)
    assert.equal(seen[0]?.url, 'http://127.0.0.1:3080/api/session/list')
    assert.equal(new Headers(seen[0]?.init.headers).get('cookie'), 'a=b')
  })

  it('別originの絶対経路を拒否する', async () => {
    const stub = async (): Promise<Response> => new Response('{}')
    const rpc = build_rpc_fetch('http://127.0.0.1:3080', 'a=b', stub)
    await assert.rejects(rpc('http://example.invalid/api/x', {}), TypeError)
  })
})

describe('build_socket_factory', () => {
  it('cookieを載せて開き文面を受け取れる', async () => {
    const server = new WebSocketServer({ port: 0, host: '127.0.0.1' })
    try {
      await new Promise<void>((resolve) => {
        server.on('listening', () => resolve())
      })
      const address = server.address()
      if (typeof address !== 'object' || address === null || !('port' in address) || typeof address.port !== 'number') {
        throw new Error('test server did not listen')
      }
      const port = address.port
      assert.notEqual(port, 0)
      const received = new Promise<{ readonly cookie: string | undefined }>((resolve) => {
        server.on('connection', (socket, request) => {
          resolve({ cookie: request.headers['cookie'] })
          socket.send('hello')
        })
      })
      const factory = build_socket_factory('a=b')
      const socket = factory(`ws://127.0.0.1:${String(port)}/api/remote.mux`)
      const text = await new Promise<string>((resolve) => {
        socket.addEventListener('message', (event) => {
          assert.ok(typeof event.data === 'string')
          resolve(event.data)
        })
      })
      assert.equal(text, 'hello')
      assert.equal((await received).cookie, 'a=b')
      assert.equal(socket.readyState, 1)
      socket.close()
    } finally {
      server.close()
    }
  })
})

describe('boot_runtime', () => {
  it('構成を組み立てて待機可能にする', async () => {
    const runtime = await boot_runtime({
      endpoint: endpoint_of('http://127.0.0.1:9'),
      cookie: 'a=b',
      transport: fake_transport('http://127.0.0.1:9'),
    })
    try {
      assert.equal(runtime.connection.interactions, 'answer')
      assert.equal(runtime.connection.isLoopback, true)
      assert.notEqual(runtime.sessions, undefined)
      assert.notEqual(runtime.workspaces, undefined)
      assert.equal(runtime.sessions.list.getSnapshot().phase, 'pending')
      const remote: unknown = Reflect.get(runtime.ctx, 'remote')
      assert.ok(typeof remote === 'object' && remote !== null && 'namespaces' in remote)
      const namespaces: unknown = remote.namespaces
      assert.ok(namespaces instanceof Map)
      assert.equal(namespaces.has('session'), true)
      assert.equal(namespaces.has('commands'), true)
      assert.equal(namespaces.has('subagents'), true)
      assert.equal(namespaces.has('workspace'), true)
      assert.equal(namespaces.has('sessionStatus'), true)
      await runtime.sessions.refresh()
      assert.equal(runtime.sessions.list.getSnapshot().phase, 'pending')
    } finally {
      await runtime.close()
    }
  })

  it('生成が来ないと待機が期限切れになる', async () => {
    const runtime = await boot_runtime({
      endpoint: endpoint_of('http://127.0.0.1:9'),
      cookie: 'a=b',
      transport: fake_transport('http://127.0.0.1:9'),
    })
    try {
      await assert.rejects(wait_ready(runtime, { timeoutMs: 200 }), /timed out/)
    } finally {
      await runtime.close()
    }
  })
})

describe('wait_ready', () => {
  const fake_runtime = (
    workspace_phase: () => 'pending' | 'ready',
    workspace_error: () => unknown = () => null,
  ): DshRuntime =>
    ({
      sessions: { list: { getSnapshot: () => ({ phase: 'ready' }) } },
      workspaces: {
        list: {
          getSnapshot: () => ({ phase: workspace_phase(), error: workspace_error() }),
        },
      },
      connection: { generation: { getSnapshot: () => undefined } },
    }) as unknown as DshRuntime

  it('Workspaceが無ければ即座に終える', async () => {
    const runtime = {
      sessions: { list: { getSnapshot: () => ({ phase: 'ready' }) } },
      connection: { generation: { getSnapshot: () => undefined } },
    } as unknown as DshRuntime
    const started = Date.now()
    await wait_ready(runtime, { workspaceTimeoutMs: 10000 })
    assert.ok(Date.now() - started < 1000)
  })

  it('Workspace一覧が準備できなくても待機を打ち切る', async () => {
    const started = Date.now()
    await wait_ready(
      fake_runtime(() => 'pending'),
      { workspaceTimeoutMs: 0 },
    )
    assert.ok(Date.now() - started < 1000)
  })

  it('Workspace一覧がエラーなら待たない', async () => {
    const started = Date.now()
    await wait_ready(
      fake_runtime(
        () => 'pending',
        () => ({ code: 'workspace/follow-failed' }),
      ),
      { workspaceTimeoutMs: 10000 },
    )
    assert.ok(Date.now() - started < 1000)
  })

  it('Workspace一覧が準備できるまで待つ', async () => {
    let phase: 'pending' | 'ready' = 'pending'
    const waiting = wait_ready(
      fake_runtime(() => phase),
      { workspaceTimeoutMs: 2000 },
    )
    setTimeout(() => {
      phase = 'ready'
    }, 20)
    await waiting
    assert.equal(phase, 'ready')
  })
})
