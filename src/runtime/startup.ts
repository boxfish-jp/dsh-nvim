import { realpath } from 'node:fs/promises'
import { resolve } from 'node:path'
import { Context } from '@deepseek-ai/cordis'
import type { JobFollowFrame, JobListFrame } from '@deepseek-ai/dsh-api-job-controller/types'
import type { SessionSelectModelValue } from '@deepseek-ai/dsh-api-session-controller/types'
import type { ModelCatalog } from '@deepseek-ai/dsh-api-settings-controller/types'
import type { IWorkspaces, WorkspaceId, WorkspaceSnapshot } from '@deepseek-ai/dsh-api-workspace-controller/client'
import type { CommandDescriptor } from '@deepseek-ai/dsh-commands/types'
import type { PermissionCatalog } from '@deepseek-ai/dsh-permission-presets/client'
import manifest from '../../package.json' with { type: 'json' }
import { type ApprovalListener, attach_interaction_broker, type QuestionListener } from '../interactions/broker.ts'
import { create_interaction_handlers } from '../interactions/handlers.ts'
import { type BridgeVersions, type LineWriter, log_failure, type StdinLike, start } from '../main.ts'
import { exchange_cookie, parse_token_url, type TokenEndpoint } from '../transport/connect.ts'
import { encode_line } from '../wire/framing.ts'
import { make_notification } from '../wire/protocol.ts'
import { create_activity_tracker, type JobRemote, type JobStream } from './activity.ts'
import {
  type BootOptions,
  boot_runtime,
  cookie_fetch,
  type DshRuntime,
  type RuntimeFetch,
  wait_ready,
} from './dsh_client.ts'
import { create_job_handlers } from './job_handlers.ts'
import {
  create_session_handlers,
  type SessionCatalog,
  type SessionHandlerSet,
  type SessionLifecycleObserver,
  type WorkspaceIdResolver,
} from './session_handlers.ts'
import { create_session_read, type SessionReadRemote, type SessionReadStream } from './session_read.ts'

export type StartupArgs =
  | { readonly ok: true; readonly endpoint: TokenEndpoint }
  | { readonly ok: false; readonly message: string }

export const resolve_startup = (argv: readonly string[]): StartupArgs => {
  if (argv.length !== 3) return { ok: false, message: 'usage: dsh-nvim <token-url>' }
  const raw = argv[2]
  if (raw === undefined || raw === '') return { ok: false, message: 'usage: dsh-nvim <token-url>' }
  try {
    return { ok: true, endpoint: parse_token_url(raw) }
  } catch {
    return { ok: false, message: 'usage: dsh-nvim <token-url>' }
  }
}

export type BridgeHooks = {
  readonly exchange: (fetch_impl: RuntimeFetch, endpoint: TokenEndpoint) => Promise<string>
  readonly boot: (options: BootOptions) => Promise<BridgeRuntime>
}

export type BridgeRemote = {
  readonly $on: {
    (event: 'approval/request', listener: ApprovalListener): () => void
    (event: 'user-questions/request', listener: QuestionListener): () => void
  }
}

export type BridgeRuntime = {
  readonly sessions: SessionCatalog
  readonly workspaces?: IWorkspaces
  readonly jobs?: JobRemote
  readonly sessionStatus?: SessionReadRemote
  readonly remote: BridgeRemote
  readonly close: () => Promise<void>
  readonly ready: () => Promise<void>
}

const remote_member = (owner: unknown, name: string): unknown => {
  if (typeof owner !== 'object' || owner === null) throw new Error(`runtime remote is missing ${name}`)
  return Reflect.get(owner, name)
}

const remote_function = (namespace: unknown, method: string): ((...args: unknown[]) => unknown) => {
  const fn = typeof namespace === 'object' && namespace !== null ? Reflect.get(namespace, method) : undefined
  if (typeof fn !== 'function') throw new Error(`runtime remote is missing ${method}`)
  return (...args) => Reflect.apply(fn, namespace, args)
}

const call_remote = async (namespace: unknown, method: string, args: readonly unknown[]): Promise<unknown> =>
  await remote_function(namespace, method)(...args)

const open_remote_stream = (namespace: unknown, method: string, args: readonly unknown[]): unknown =>
  remote_function(namespace, method)(...args)

const unwrap_remote = <T>(value: unknown): T => {
  if (typeof value !== 'object' || value === null) throw new Error('remote call returned no result')
  if (Reflect.get(value, 'ok') !== true) {
    const error = Reflect.get(value, 'error')
    const message =
      typeof error === 'object' && error !== null && typeof Reflect.get(error, 'message') === 'string'
        ? String(Reflect.get(error, 'message'))
        : 'remote call failed'
    throw new Error(message)
  }
  return Reflect.get(value, 'value') as T
}

export type WorkspaceListSnapshot = Pick<WorkspaceSnapshot, 'items' | 'phase' | 'error'>

export const workspace_id_at_canonical_path = (
  view: WorkspaceListSnapshot,
  canonical_cwd: string,
): WorkspaceId | undefined =>
  view.phase === 'ready' && view.error === null
    ? view.items.find((item) => item.path === canonical_cwd)?.workspaceId
    : undefined

export const create_workspace_resolver =
  (workspaces: IWorkspaces): WorkspaceIdResolver =>
  async (cwd) => {
    const view = workspaces.list.getSnapshot()
    if (view.phase !== 'ready' || view.error !== null) return undefined
    let canonical_cwd: string
    try {
      canonical_cwd = await realpath(cwd)
    } catch {
      return undefined
    }
    return workspace_id_at_canonical_path(view, canonical_cwd)
  }

const to_bridge = (runtime: DshRuntime): BridgeRuntime => {
  const remote_value: unknown = Reflect.get(runtime.ctx, 'remote')
  const on_value: unknown =
    typeof remote_value === 'object' && remote_value !== null ? Reflect.get(remote_value, '$on') : undefined
  if (typeof on_value !== 'function') throw new Error('runtime remote is missing $on')
  const remote: BridgeRemote = {
    $on: (event, listener) => Reflect.apply(on_value, remote_value, [event, listener]),
  }
  const sessions = runtime.sessions
  const catalog: SessionCatalog = {
    list: sessions.list,
    retain: (target, options) => sessions.retain(target, options),
    refresh: () => sessions.refresh(),
    refreshProjections: (session_id) => sessions.refreshProjections(session_id),
    create: (opts) => sessions.create(opts),
    search: (query, signal) => sessions.search(query, signal),
    scopeOf: (owner) => sessions.scopeOf(owner),
    listCommands: async (session_id) =>
      unwrap_remote<readonly CommandDescriptor[]>(
        await call_remote(remote_member(remote_value, 'commands'), 'list', [session_id]),
      ),
    modelCatalog: async () =>
      unwrap_remote<ModelCatalog>(await call_remote(remote_member(remote_value, 'models'), 'catalog', [])),
    permissionCatalog: async () =>
      unwrap_remote<PermissionCatalog>(
        await call_remote(remote_member(remote_value, 'permissionPresets'), 'catalog', []),
      ),
    selectModel: async (request) =>
      unwrap_remote<SessionSelectModelValue>(
        await call_remote(remote_member(remote_value, 'session'), 'selectModel', [request]),
      ),
  }
  const job_namespace = remote_member(remote_value, 'job')
  const jobs: JobRemote | undefined =
    typeof job_namespace === 'object' && job_namespace !== null
      ? {
          list: (request, signal) =>
            open_remote_stream(job_namespace, 'list', [request, signal]) as unknown as JobStream<JobListFrame>,
          follow: (request, signal) =>
            open_remote_stream(job_namespace, 'follow', [request, signal]) as unknown as JobStream<JobFollowFrame>,
          kill: async (request) =>
            unwrap_remote<{ readonly outcome: string }>(await call_remote(job_namespace, 'kill', [request])),
        }
      : undefined
  const session_status_namespace: unknown =
    typeof remote_value === 'object' && remote_value !== null ? Reflect.get(remote_value, 'sessionStatus') : undefined
  const sessionStatus: SessionReadRemote | undefined =
    typeof session_status_namespace === 'object' && session_status_namespace !== null
      ? {
          follow: (signal) => open_remote_stream(session_status_namespace, 'follow', [signal]) as SessionReadStream,
          mark: async (sessionId, action) =>
            unwrap_remote<void>(await call_remote(session_status_namespace, 'mark', [sessionId, action])),
        }
      : undefined
  return {
    sessions: catalog,
    ...(runtime.workspaces === undefined ? {} : { workspaces: runtime.workspaces }),
    ...(jobs === undefined ? {} : { jobs }),
    ...(sessionStatus === undefined ? {} : { sessionStatus }),
    remote,
    close: () => runtime.close(),
    ready: () => wait_ready(runtime),
  }
}

export const default_hooks = (): BridgeHooks => ({
  exchange: (impl, endpoint) => exchange_cookie(cookie_fetch(impl), endpoint),
  boot: async (options) => to_bridge(await boot_runtime(options)),
})

export type BridgeIO = {
  readonly stdin: StdinLike
  readonly write_stdout: LineWriter
  readonly write_log: LineWriter
  readonly set_exit: (code: number) => void
  readonly versions: BridgeVersions
  readonly argv: readonly string[]
}

export const tracked_stop = (stops: Array<() => void>, stop: () => void): (() => void) => {
  stops.push(stop)
  let done = false
  return () => {
    if (done) return
    done = true
    const at = stops.indexOf(stop)
    if (at >= 0) stops.splice(at, 1)
    stop()
  }
}

export const start_bridge = async (io: BridgeIO, hooks: BridgeHooks): Promise<BridgeControl> => {
  const resolved = resolve_startup(io.argv)
  if (!resolved.ok) {
    io.write_log(resolved.message)
    io.set_exit(2)
    io.stdin.destroy()
    return { teardown: () => {} }
  }
  let torn = false
  let attached: ReturnType<typeof attach_interaction_broker> | undefined
  let session_set: SessionHandlerSet | undefined
  let runtime: BridgeRuntime | undefined
  const stops: Array<() => void> = []
  const teardown = (code: number): void => {
    if (torn) return
    torn = true
    attached?.detach()
    // session handlers first: their dispose notifies the activity tracker before it is disposed
    session_set?.dispose()
    while (stops.length > 0) stops.pop()?.()
    if (runtime !== undefined) {
      const closing = runtime
      void closing.close().then(undefined, (cause) => log_failure(io.write_log, 'runtime close failed', cause))
    }
    io.set_exit(code)
  }
  try {
    const cookie = await hooks.exchange(fetch, resolved.endpoint)
    runtime = await hooks.boot({ endpoint: resolved.endpoint, cookie })
    const live: BridgeRuntime = runtime
    await live.ready()
    const emit = (method: string, params: unknown): void => {
      try {
        io.write_stdout(encode_line(make_notification(method, params)))
      } catch (cause) {
        log_failure(io.write_log, 'notify failed', cause)
      }
    }
    const resolve_workspace_id = live.workspaces === undefined ? undefined : create_workspace_resolver(live.workspaces)
    const activity = create_activity_tracker(live.sessions, (params) => emit('activity', params), {
      ...(live.jobs === undefined ? {} : { jobs: live.jobs }),
      output: (params) => emit('job.output', params),
    })
    stops.push(activity.dispose)
    const read =
      live.sessionStatus === undefined
        ? undefined
        : create_session_read(live.sessionStatus, (params) => emit('session.unread', params), io.write_log)
    if (read !== undefined) stops.push(read.dispose)
    const run_isolated = (label: string, run: () => void): void => {
      try {
        run()
      } catch (cause) {
        log_failure(io.write_log, label, cause)
      }
    }
    const lifecycle: SessionLifecycleObserver = {
      opened: (open) => {
        run_isolated('activity open failed', () => activity.opened(open))
        run_isolated('session read open failed', () => read?.opened(open))
      },
      closed: (sessionId) => {
        run_isolated('activity close failed', () => activity.closed(sessionId))
        run_isolated('session read close failed', () => read?.closed(sessionId))
      },
    }
    const session = create_session_handlers(
      live.sessions,
      {
        items: (params) => emit('session.items', params),
        state: (state) => emit('session.state', state),
        meta: (params) => emit('session.meta', params),
        queue: (params) => emit('session.queue', params),
      },
      resolve_workspace_id,
      { lifecycle },
    )
    session_set = session
    attached = attach_interaction_broker(
      (listener: ApprovalListener) => tracked_stop(stops, live.remote.$on('approval/request', listener)),
      (listener: QuestionListener) => tracked_stop(stops, live.remote.$on('user-questions/request', listener)),
      (owner) => {
        if (!(owner instanceof Context)) return undefined
        return live.sessions.scopeOf(owner)
      },
      {
        notify: (params) => emit('interaction', params),
        closed: (params) => emit('interaction.closed', params),
        log: io.write_log,
      },
    )
    const interaction = create_interaction_handlers(attached)
    const handlers = { ...session.handlers, ...interaction, ...create_job_handlers(activity) }
    start(io.stdin, io.write_stdout, io.write_log, teardown, io.versions, handlers)
    return { teardown }
  } catch (cause) {
    log_failure(io.write_log, 'bridge startup failed', cause)
    teardown(1)
    io.stdin.destroy()
    return { teardown: () => {} }
  }
}

export type BridgeControl = {
  readonly teardown: (code: number) => void
}

const start_real = (): void => {
  const io: BridgeIO = {
    stdin: process.stdin,
    write_stdout: (line) => {
      process.stdout.write(line)
    },
    write_log: (line) => {
      process.stderr.write(`${line}\n`)
    },
    set_exit: (code) => {
      process.exitCode = code
    },
    versions: {
      bridge: String(manifest['version'] ?? '0.0.0'),
      dsh: String(manifest['dshVersion'] ?? 'unknown'),
    },
    argv: process.argv,
  }
  let finish = (code: number): void => {
    process.exitCode = code
    process.stdin.destroy()
  }
  process.stdout.on('error', () => {
    finish(1)
  })
  void start_bridge(io, default_hooks()).then(
    (control) => {
      finish = (code) => {
        control.teardown(code)
        process.stdin.destroy()
      }
    },
    (cause) => {
      log_failure(io.write_log, 'bridge startup failed', cause)
      finish(1)
    },
  )
}

if (process.argv[1] !== undefined && import.meta.url === `file://${resolve(process.argv[1])}`) start_real()
