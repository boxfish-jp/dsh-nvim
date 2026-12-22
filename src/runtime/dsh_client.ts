import { Buffer } from 'node:buffer'
import { Context } from '@deepseek-ai/cordis'
import { apply as apply_gateway } from '@deepseek-ai/dsh-api-gateway/client'
import job_remote from '@deepseek-ai/dsh-api-job-controller/remote'
import type { ISessions } from '@deepseek-ai/dsh-api-session-controller/client'
import session_remote from '@deepseek-ai/dsh-api-session-controller/remote'
import settings_remote from '@deepseek-ai/dsh-api-settings-controller/remote'
import type { IWorkspaces } from '@deepseek-ai/dsh-api-workspace-controller/client'
import workspace_remote from '@deepseek-ai/dsh-api-workspace-controller/remote'
import {
  type ClientTransportHooks,
  type ConnectionHandle,
  type ConnectionWebSocket,
  type ConnectionWebSocketFactory,
  installConnection,
  type RpcFetch,
} from '@deepseek-ai/dsh-client-connection/client'
import session_status_remote from '@deepseek-ai/dsh-client-ui-session-status/remote'
import commands_remote from '@deepseek-ai/dsh-commands/remote'
import permission_remote from '@deepseek-ai/dsh-permission-presets/remote'
import subagents_remote from '@deepseek-ai/dsh-subagent/remote'
import { apply as apply_typert } from '@deepseek-ai/dsh-typert-registry/client'
import { WebSocket as WsSocket } from 'ws'
import { type CookieFetch, exchange_cookie, parse_token_url, type TokenEndpoint } from '../transport/connect.ts'
import {
  apply_file_upload,
  apply_session_controller,
  apply_workspace_controller,
  inject_file_upload,
  inject_session_controller,
  inject_workspace_controller,
} from './client_entries.ts'

export type RuntimeFetch = typeof fetch

export type DshRuntime = {
  readonly ctx: Context
  readonly connection: ConnectionHandle
  readonly sessions: ISessions
  readonly workspaces?: IWorkspaces
  readonly close: () => Promise<void>
}

export type BootOptions = {
  readonly endpoint: TokenEndpoint
  readonly cookie: string
  readonly fetchImpl?: RuntimeFetch
  readonly transport?: ClientTransportHooks
}

export const build_rpc_fetch =
  (base: string, cookie: string, fetch_impl: RuntimeFetch): RpcFetch =>
  async (input, init) => {
    const base_url = new URL(base)
    const resolved = new URL(String(input), base_url)
    if (resolved.origin !== base_url.origin) throw new TypeError('rpc is only sent to the connection origin')
    const headers = new Headers(init?.headers)
    headers.set('cookie', cookie)
    return fetch_impl(resolved, { ...init, headers })
  }

const to_text = (data: unknown): string => {
  if (typeof data === 'string') return data
  if (data instanceof Uint8Array) return Buffer.from(data.buffer, data.byteOffset, data.byteLength).toString('utf8')
  if (data instanceof ArrayBuffer) return Buffer.from(data).toString('utf8')
  if (Array.isArray(data)) return data.map(to_text).join('')
  return String(data)
}

const message_data = (raw: unknown): unknown =>
  typeof raw === 'object' && raw !== null && 'data' in raw ? (raw as { readonly data: unknown }).data : raw

export const build_socket_factory =
  (cookie: string): ConnectionWebSocketFactory =>
  (url: string): ConnectionWebSocket => {
    const socket = new WsSocket(url, { headers: { cookie } })
    const on = (
      event: 'open' | 'error' | 'close' | 'message',
      listener: (event: never) => void,
      once: boolean,
    ): void => {
      const wrapped = (raw: unknown): void => {
        if (once) socket.removeEventListener(event, wrapped as never)
        if (event === 'message') {
          ;(listener as (event: { readonly data: unknown }) => void)({ data: to_text(message_data(raw)) })
          return
        }
        ;(listener as (event: object) => void)({})
      }
      socket.addEventListener(event, wrapped as never)
    }
    return {
      get readyState(): number {
        return socket.readyState
      },
      send: (data: string): void => {
        socket.send(data)
      },
      close: (code?: number, reason?: string): void => {
        socket.close(code, reason)
      },
      addEventListener: (event, listener, options): void => {
        on(event, listener as (event: never) => void, options?.once === true)
      },
      removeEventListener: (event, listener): void => {
        socket.removeEventListener(event, listener as never)
      },
    }
  }

export const cookie_fetch =
  (fetch_impl: RuntimeFetch): CookieFetch =>
  async (url: string) => {
    const response = await fetch_impl(url, { redirect: 'manual' })
    return { headers: { getSetCookie: () => response.headers.getSetCookie() } }
  }

const sleep = (ms: number): Promise<void> =>
  new Promise((resolve) => {
    setTimeout(resolve, ms)
  })

const wait_for = async <T>(read: () => T | undefined, timeout_ms: number, message: string): Promise<T> => {
  const start = Date.now()
  for (;;) {
    const found = read()
    if (found !== undefined) return found
    if (Date.now() - start > timeout_ms) throw new Error(message)
    await sleep(10)
  }
}

export const boot_runtime = async (options: BootOptions): Promise<DshRuntime> => {
  const fetch_impl = options.fetchImpl ?? fetch
  const transport: ClientTransportHooks = options.transport ?? {
    fetch: build_rpc_fetch(options.endpoint.origin, options.cookie, fetch_impl),
    createWebSocket: build_socket_factory(options.cookie),
    streamBaseUrl: options.endpoint.origin,
  }
  const ctx = new Context()
  try {
    installConnection(ctx, { interactions: 'answer', transport })
    await ctx.plugin({ inject: [], apply: apply_typert })
    await ctx.plugin({ inject: ['typert', 'connection'], apply: apply_gateway })
    const remote = (
      ctx as unknown as {
        readonly remote: { readonly $mount: (contribution: unknown) => Promise<() => Promise<void>> }
      }
    ).remote
    await remote.$mount(session_remote)
    await remote.$mount(settings_remote)
    await remote.$mount(commands_remote)
    await remote.$mount(permission_remote)
    await remote.$mount(subagents_remote)
    await remote.$mount(job_remote)
    await remote.$mount(session_status_remote).catch(() => undefined)
    await ctx.plugin({ inject: inject_file_upload, apply: apply_file_upload })
    await ctx.plugin({ inject: inject_session_controller, apply: apply_session_controller })
    const sessions = await wait_for(
      () => (ctx as unknown as { readonly sessions?: ISessions }).sessions,
      10000,
      'session controller did not start',
    )
    let workspaces: IWorkspaces | undefined
    try {
      await remote.$mount(workspace_remote)
      await ctx.plugin({ inject: inject_workspace_controller, apply: apply_workspace_controller })
      workspaces = await wait_for(
        () => (ctx as unknown as { readonly workspaces?: IWorkspaces }).workspaces,
        10000,
        'workspace controller did not start',
      )
    } catch {
      workspaces = undefined
    }
    const connection = ctx.get('connection') as unknown as ConnectionHandle
    return {
      ctx,
      connection,
      sessions,
      workspaces,
      close: async (): Promise<void> => {
        await ctx.fiber.dispose()
      },
    }
  } catch (cause) {
    await ctx.fiber.dispose()
    throw cause
  }
}

export const open_runtime = async (token_url: string, fetch_impl?: RuntimeFetch): Promise<DshRuntime> => {
  const endpoint = parse_token_url(token_url)
  const cookie = await exchange_cookie(cookie_fetch(fetch_impl ?? fetch), endpoint)
  return boot_runtime({ endpoint, cookie, fetchImpl: fetch_impl })
}

export const wait_ready = async (
  runtime: DshRuntime,
  options?: {
    readonly timeoutMs?: number
    readonly workspaceTimeoutMs?: number
    readonly signal?: AbortSignal
  },
): Promise<void> => {
  const timeout_ms = options?.timeoutMs ?? 30000
  const start = Date.now()
  let refreshed = false
  for (;;) {
    options?.signal?.throwIfAborted()
    if (runtime.sessions.list.getSnapshot().phase === 'ready') break
    if (!refreshed && runtime.connection.generation.getSnapshot() !== undefined) {
      refreshed = true
      await runtime.sessions.refresh().catch(() => {})
    }
    if (Date.now() - start >= timeout_ms) throw new Error('timed out waiting for the session list')
    await sleep(50)
  }
  const workspaces = runtime.workspaces
  if (workspaces === undefined) return
  const workspace_timeout_ms = options?.workspaceTimeoutMs ?? 2000
  const workspace_start = Date.now()
  for (;;) {
    options?.signal?.throwIfAborted()
    const snapshot = workspaces.list.getSnapshot()
    if (snapshot.error !== null || snapshot.phase === 'ready') return
    if (Date.now() - workspace_start >= workspace_timeout_ms) return
    await sleep(50)
  }
}
