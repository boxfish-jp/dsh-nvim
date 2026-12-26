import type { Context } from '@deepseek-ai/cordis'
import {
  ERROR_CODES,
  make_error_response,
  make_response,
  type SessionMetaParams,
  type CommandSummaryView,
  type ModelEffortView,
  type ModelFailureView,
  type ModelGroupView,
  type ModelSelectionView,
  type ModelView,
  type ModelsListResult,
  type PermissionOptionView,
  type SessionStateView,
  type SessionQueueAttachment,
  type SessionQueueItemView,
  type SessionQueueParams,
  type SessionSummaryView,
  type SessionUpdateQueueAction,
  type WireId,
  type WireResponse,
} from '../wire/protocol.ts'
import type { SessionHandlers } from '../wire/server.ts'
import {
  context_window_probe,
  create_session_feed,
  type ContextWindowProbe,
  type SessionEventFeed,
  type SessionFeed,
  type SessionSinks,
} from './session_feed.ts'
import type {
  ProjectionsFace,
  SessionEventLikeEntry,
  SessionListPhase,
  SessionRetainOptions,
  SessionTarget,
} from '@deepseek-ai/dsh-api-session-controller/client'
import type {
  PromptContentPart,
  QueueAction,
  SessionSelectModelRequest,
  SessionSelectModelValue,
} from '@deepseek-ai/dsh-api-session-controller/types'
import { extractTextContent } from '@deepseek-ai/dsh-llm/message'
import type { ContentBlock } from '@deepseek-ai/dsh-llm/types'
import type { ModelCatalog } from '@deepseek-ai/dsh-api-settings-controller/types'
import type { CommandDescriptor } from '@deepseek-ai/dsh-commands/types'
import type { PermissionCatalog } from '@deepseek-ai/dsh-permission-presets/client'
import type { MessageId } from '@deepseek-ai/dsh-llm'
import type { SessionId, SessionSeq } from '@deepseek-ai/dsh-session/types'
import type { WorkspaceId } from '@deepseek-ai/dsh-api-workspace-controller/client'
import { brandNumber, brandString } from '@deepseek-ai/dsh-brand'
import { session_source } from './client_entries.ts'

export type SnapshotReader<T> = {
  readonly getSnapshot: () => T
}

export type SessionOutcome<T> =
  | { readonly ok: true; readonly value: T }
  | { readonly ok: false; readonly error: { readonly code: string; readonly message: string } }

export type SessionListRow = {
  readonly displayTitle?: unknown
  readonly running?: unknown
  readonly origin?: unknown
  readonly cwd?: unknown
  readonly parentId?: unknown
  readonly updatedAt?: unknown
}

export type SessionListView = {
  readonly ids: readonly string[]
  readonly byId: Readonly<Record<string, SessionListRow>>
  readonly phase: SessionListPhase
  readonly projectionsBySession?: Readonly<Record<string, unknown>>
}

export type SessionWindowView = {
  readonly hasMore: boolean
  readonly revision: number
  readonly entries: readonly SessionEventLikeEntry[]
}

export type SessionView = {
  readonly prompt: (
    content: PromptContentPart[],
    mode: 'queue' | 'steer',
  ) => Promise<SessionOutcome<{ readonly accepted: true }>>
  readonly cancel: () => Promise<SessionOutcome<{ readonly accepted: true }>>
  readonly loadOlder: (options?: { readonly deferConsumption?: boolean }) => Promise<void>
  readonly loadThrough: (seq: SessionSeq) => Promise<void>
  readonly updateQueue: (itemId: MessageId, action: QueueAction) => Promise<SessionOutcome<{ readonly accepted: true }>>
  readonly rename: (title: string) => Promise<SessionOutcome<{ readonly title: string; readonly seq: number }>>
  readonly command: (line: string) => Promise<SessionOutcome<{ readonly matched: boolean }>>
  readonly projections: ProjectionsFace
}

export type SessionLink = {
  readonly sessionId: string
  readonly session: SessionView
  readonly eventSource: SessionEventFeed
}

export type SessionRetainer = {
  readonly sessionId: string
  readonly binding: SessionLink
  readonly ready: Promise<SessionLink>
  readonly release: () => void
}

export type SessionSearchItem = {
  readonly sessionId: string
  readonly snippet: string
}

export type SessionCatalog = {
  readonly list: SnapshotReader<SessionListView> & {
    readonly subscribe: (listener: () => void) => () => void
  }
  readonly retain: (target: SessionTarget, options: SessionRetainOptions) => SessionRetainer
  readonly refresh: () => Promise<void>
  readonly refreshProjections: (sessionId: SessionId) => Promise<void>
  readonly create: (opts?: {
    readonly cwd?: string
    readonly workspaceId?: WorkspaceId
    readonly agentPreset?: string
  }) => Promise<string>
  readonly search: (
    query: string,
    signal: AbortSignal,
  ) => Promise<SessionOutcome<{ readonly items: readonly SessionSearchItem[]; readonly hasMore: boolean }>>
  readonly scopeOf: (owner: Context) => string | undefined
  readonly listCommands: (sessionId: SessionId) => Promise<readonly CommandDescriptor[]>
  readonly modelCatalog: () => Promise<ModelCatalog>
  readonly permissionCatalog: () => Promise<PermissionCatalog>
  readonly selectModel: (request: SessionSelectModelRequest) => Promise<SessionSelectModelValue>
}

export type WorkspaceIdResolver = (cwd: string) => Promise<WorkspaceId | undefined>

const is_record = (value: unknown): value is Record<string, unknown> =>
  typeof value === 'object' && value !== null && !Array.isArray(value)

const non_empty = (value: unknown): value is string => typeof value === 'string' && value.length > 0

const optional_string = (value: unknown): value is string | undefined =>
  value === undefined || typeof value === 'string'

const field_of = (params: unknown, name: string): unknown => (is_record(params) ? params[name] : undefined)

const invalid = (id: WireId, what: string): WireResponse => make_error_response(id, ERROR_CODES.invalid_params, what)

const string_field = (value: unknown, key: string): string | undefined => {
  if (!is_record(value)) return undefined
  const field = value[key]
  return non_empty(field) ? field : undefined
}

const selection_of = (
  value: unknown,
): {
  readonly provider: string | undefined
  readonly model: string | undefined
  readonly effort: string | undefined
} => {
  if (!is_record(value)) return { provider: undefined, model: undefined, effort: undefined }
  const chosen = value['next'] ?? value['lastUsed']
  return {
    provider: string_field(chosen, 'provider'),
    model: string_field(chosen, 'model'),
    effort: string_field(chosen, 'reasoningEffort'),
  }
}

const session_meta = (session_id: string, projections: ProjectionsFace): SessionMetaParams => {
  const chosen = selection_of(projections?.faceOf('modelSelection').getSnapshot())
  const permission = string_field(projections?.faceOf('permissions').getSnapshot(), 'currentValue')
  return {
    sessionId: session_id,
    ...(chosen.provider === undefined ? {} : { provider: chosen.provider }),
    ...(chosen.model === undefined ? {} : { model: chosen.model }),
    ...(chosen.effort === undefined ? {} : { effort: chosen.effort }),
    ...(permission === undefined ? {} : { permission }),
  }
}

const same_meta = (left: SessionMetaParams, right: SessionMetaParams): boolean =>
  left.sessionId === right.sessionId &&
  left.provider === right.provider &&
  left.model === right.model &&
  left.effort === right.effort &&
  left.permission === right.permission

const queue_item_view = (value: unknown): SessionQueueItemView | undefined => {
  if (!is_record(value)) return undefined
  const id = string_field(value, 'id')
  if (id === undefined) return undefined
  const raw = Array.isArray(value['content']) ? value['content'] : []
  const text_blocks: ContentBlock[] = []
  const attachments: SessionQueueAttachment[] = []
  let editable = raw.length > 0
  for (const block of raw) {
    if (!is_record(block)) {
      editable = false
      continue
    }
    if (block['type'] === 'text' && typeof block['text'] === 'string') {
      text_blocks.push({ type: 'text', text: block['text'] })
    } else {
      editable = false
      if (block['type'] === 'image') attachments.push('image')
      if (block['type'] === 'file') attachments.push('file')
    }
  }
  return { id, text: extractTextContent(text_blocks), attachments, editable }
}

const queue_items = (projections: ProjectionsFace): readonly SessionQueueItemView[] => {
  const snapshot = projections.faceOf('inbox').getSnapshot()
  const rows = is_record(snapshot) && Array.isArray(snapshot['next-turn']) ? snapshot['next-turn'] : []
  const items: SessionQueueItemView[] = []
  for (const row of rows) {
    const view = queue_item_view(row)
    if (view !== undefined) items.push(view)
  }
  return items
}

const same_queue = (left: readonly SessionQueueItemView[], right: readonly SessionQueueItemView[]): boolean =>
  left.length === right.length &&
  left.every((item, index) => {
    const other = right[index]
    return (
      other !== undefined &&
      item.id === other.id &&
      item.text === other.text &&
      item.editable === other.editable &&
      item.attachments.length === other.attachments.length &&
      item.attachments.every((kind, at) => kind === other.attachments[at])
    )
  })

const run_all_settled = (steps: readonly (() => void)[]): void => {
  for (const step of steps) {
    try {
      step()
    } catch {}
  }
}

const CONTEXT_BACKFILL_PAGE_LIMIT = 8

type ContextWindowCell = { value: number | undefined }

type RetainedSession = {
  readonly reference: SessionRetainer
  readonly feed: SessionFeed
  readonly release: () => void
  readonly context_window: ContextWindowCell
}

const with_context_window = (
  cell: ContextWindowCell,
  state: SessionStateView,
  probe: ContextWindowProbe,
): SessionStateView => {
  if (probe.kind === 'known') {
    cell.value = probe.value
    return state
  }
  if (probe.kind === 'unknown') {
    cell.value = undefined
    return state
  }
  if (cell.value === undefined) return state
  return { ...state, metrics: { ...(state.metrics ?? {}), contextWindow: cell.value } }
}

const selection_view = (value: unknown): ModelSelectionView | undefined => {
  const provider = string_field(value, 'provider')
  const model = string_field(value, 'model')
  if (provider === undefined || model === undefined) return undefined
  const effort = string_field(value, 'reasoningEffort')
  return { provider, model, ...(effort === undefined ? {} : { effort }) }
}

const effort_view_of = (value: unknown): ModelEffortView | undefined => {
  const id = string_field(value, 'id')
  const name = string_field(value, 'name')
  if (id === undefined || name === undefined) return undefined
  const description = string_field(value, 'description')
  return { id, name, ...(description === undefined ? {} : { description }) }
}

const model_view_of = (value: unknown): ModelView | undefined => {
  const id = string_field(value, 'id')
  const name = string_field(value, 'name')
  if (id === undefined || name === undefined) return undefined
  const description = string_field(value, 'description')
  const reasoning = is_record(value) && is_record(value['reasoning']) ? value['reasoning'] : undefined
  const efforts: ModelEffortView[] = []
  if (reasoning !== undefined && Array.isArray(reasoning['efforts'])) {
    for (const raw of reasoning['efforts']) {
      const effort = effort_view_of(raw)
      if (effort !== undefined) efforts.push(effort)
    }
  }
  const default_effort = reasoning === undefined ? undefined : string_field(reasoning, 'defaultEffort')
  return {
    id,
    name,
    ...(description === undefined ? {} : { description }),
    efforts,
    ...(default_effort === undefined ? {} : { defaultEffort: default_effort }),
  }
}

const group_view_of = (value: unknown): ModelGroupView | undefined => {
  const id = string_field(value, 'id')
  const name = string_field(value, 'name')
  if (id === undefined || name === undefined) return undefined
  const models: ModelView[] = []
  if (is_record(value) && Array.isArray(value['models'])) {
    for (const raw of value['models']) {
      const model = model_view_of(raw)
      if (model !== undefined) models.push(model)
    }
  }
  return { id, name, models }
}

const failure_view_of = (value: unknown): ModelFailureView | undefined => {
  const id = string_field(value, 'id')
  const name = string_field(value, 'name')
  const message = string_field(value, 'message')
  if (id === undefined || name === undefined || message === undefined) return undefined
  return { id, name, message }
}

const catalog_view = (value: unknown): ModelsListResult => {
  const groups: ModelGroupView[] = []
  const failures: ModelFailureView[] = []
  if (is_record(value)) {
    if (Array.isArray(value['groups'])) {
      for (const raw of value['groups']) {
        const group = group_view_of(raw)
        if (group !== undefined) groups.push(group)
      }
    }
    if (Array.isArray(value['failures'])) {
      for (const raw of value['failures']) {
        const failure = failure_view_of(raw)
        if (failure !== undefined) failures.push(failure)
      }
    }
  }
  const default_selection = is_record(value) ? selection_view(value['default']) : undefined
  return {
    ...(default_selection === undefined ? {} : { default: default_selection }),
    groups,
    failures,
  }
}

const command_view = (value: unknown): CommandSummaryView | undefined => {
  if (!is_record(value)) return undefined
  const name = string_field(value, 'name')
  const description = string_field(value, 'description')
  if (name === undefined || description === undefined) return undefined
  const input = is_record(value['input']) ? value['input'] : undefined
  const hint = input === undefined ? undefined : input['hint']
  return {
    name,
    description,
    ...(typeof hint === 'string' && hint !== '' ? { hint } : {}),
  }
}

const permission_option_view = (value: unknown): PermissionOptionView | undefined => {
  const option_value = string_field(value, 'value')
  const name = string_field(value, 'name')
  if (option_value === undefined || name === undefined) return undefined
  const description = string_field(value, 'description')
  return { value: option_value, name, ...(description === undefined ? {} : { description }) }
}

const host_failure = (id: WireId, error: unknown): WireResponse => {
  if (typeof error === 'object' && error !== null && 'message' in error && typeof error.message === 'string') {
    const code = 'code' in error && typeof error.code === 'string' ? error.code : undefined
    return code === undefined
      ? make_error_response(id, ERROR_CODES.host_error, error.message)
      : make_error_response(id, ERROR_CODES.host_error, error.message, { code })
  }
  return make_error_response(id, ERROR_CODES.host_error, 'host request failed')
}

const rpc_code_of = (cause: unknown): string | undefined => {
  if (typeof cause !== 'object' || cause === null || !('rpcError' in cause)) return undefined
  const rpc = cause.rpcError
  return typeof rpc === 'object' && rpc !== null && 'code' in rpc && typeof rpc.code === 'string' ? rpc.code : undefined
}

const missing_session = (id: WireId, session_id: string): WireResponse =>
  make_error_response(id, ERROR_CODES.session_required, `no live session ${session_id}`)

const summary_view = (id: string, row: SessionListRow | undefined): SessionSummaryView => ({
  id,
  title: typeof row?.displayTitle === 'string' ? row.displayTitle : id,
  status: row?.running === true ? 'busy' : 'idle',
  ...(typeof row?.cwd === 'string' && row.cwd !== '' ? { cwd: row.cwd } : {}),
  ...(typeof row?.parentId === 'string' && row.parentId !== '' ? { parentId: row.parentId } : {}),
  ...(row?.origin === 'subagent' ? { origin: 'subagent' as const } : {}),
})

const queue_action_of = (action: SessionUpdateQueueAction, text: string | undefined): QueueAction | undefined => {
  if (action === 'remove') return { kind: 'remove' }
  if (action === 'steer') return { kind: 'steer' }
  if (text === undefined || text === '') return undefined
  return { kind: 'edit', content: [{ type: 'text', text }] }
}

export type SessionHandlerSet = {
  readonly handlers: SessionHandlers
  readonly dispose: () => void
}

export type SessionHandlerSinks = SessionSinks & {
  readonly meta: (params: SessionMetaParams) => void
  readonly queue: (params: SessionQueueParams) => void
}

export type SessionLifecycleObserver = {
  readonly opened: (open: { readonly id: string; readonly projections: ProjectionsFace }) => void
  readonly closed: (sessionId: string) => void
}

export type SessionHandlerOptions = {
  readonly lifecycle?: SessionLifecycleObserver
}

export const create_session_handlers = (
  sessions: SessionCatalog,
  sinks: SessionHandlerSinks = { items: () => {}, state: () => {}, meta: () => {}, queue: () => {} },
  resolve_workspace_id?: WorkspaceIdResolver,
  options: SessionHandlerOptions = {},
): SessionHandlerSet => {
  type OpeningToken = { cancelled: boolean }
  type OpeningSession = { readonly token: OpeningToken; readonly ready: Promise<RetainedSession> }
  const retained = new Map<string, RetainedSession>()
  const opening = new Map<string, OpeningSession>()
  let disposed = false
  const face_of = (session_id: string) => retained.get(session_id)?.reference.binding.session
  const notify_lifecycle = (run: () => void): void => {
    try {
      run()
    } catch {
      return
    }
  }

  const backfill_context_window = async (session_id: string, entry: RetainedSession): Promise<void> => {
    for (let page = 0; page < CONTEXT_BACKFILL_PAGE_LIMIT; page += 1) {
      if (retained.get(session_id) !== entry || entry.context_window.value !== undefined) return
      if (!entry.reference.binding.eventSource.getSnapshot().hasMore) return
      try {
        await entry.reference.binding.session.loadOlder()
      } catch {
        return
      }
    }
  }

  const dispose = (): void => {
    disposed = true
    for (const pending of opening.values()) pending.token.cancelled = true
    opening.clear()
    for (const [session_id, entry] of retained) {
      notify_lifecycle(() => options.lifecycle?.closed(session_id))
      entry.release()
    }
    retained.clear()
  }

  const install_retained = async (session_id: string, token: OpeningToken): Promise<RetainedSession> => {
    let reference: SessionRetainer | undefined
    let feed: SessionFeed | undefined
    const stops: Array<() => void> = []
    const stop_subscriptions = (): void => {
      while (stops.length > 0) {
        try {
          stops.pop()?.()
        } catch {}
      }
    }
    const release = (): void => run_all_settled([stop_subscriptions, () => feed?.dispose(), () => reference?.release()])
    try {
      reference = sessions.retain(brandString<SessionId>(session_id), { source: session_source })
      await reference.ready
      if (disposed || token.cancelled) throw new Error('session open cancelled')
      const opened = reference
      const context_window: ContextWindowCell = { value: undefined }
      const probe_window = (): ContextWindowProbe =>
        context_window_probe(opened.binding.eventSource.getSnapshot().entries)
      const session_sinks: SessionSinks = {
        items: sinks.items,
        state: (state) => sinks.state(with_context_window(context_window, state, probe_window())),
      }
      feed = create_session_feed(session_id, opened.binding.eventSource, session_sinks)
      const projections = opened.binding.session.projections
      const meta = session_meta(session_id, projections)
      let previous = meta
      const notify = (): void => {
        const next = session_meta(session_id, projections)
        if (same_meta(previous, next)) return
        previous = next
        sinks.meta(next)
      }
      stops.push(projections.faceOf('modelSelection').subscribe(notify))
      stops.push(projections.faceOf('permissions').subscribe(notify))
      let previous_queue = queue_items(projections)
      stops.push(
        projections.faceOf('inbox').subscribe(() => {
          const next = queue_items(projections)
          if (same_queue(previous_queue, next)) return
          previous_queue = next
          sinks.queue({ sessionId: session_id, items: next })
        }),
      )
      const entry: RetainedSession = {
        reference: opened,
        feed,
        release,
        context_window,
      }
      retained.set(session_id, entry)
      opening.delete(session_id)
      const read = feed.read()
      const probe = probe_window()
      if (probe.kind === 'absent' && read.hasMore) {
        void backfill_context_window(session_id, entry).catch(() => {})
      }
      notify_lifecycle(() => options.lifecycle?.opened({ id: session_id, projections }))
      return entry
    } catch (cause) {
      if (reference !== undefined && retained.get(session_id)?.reference === reference) retained.delete(session_id)
      release()
      throw cause
    }
  }

  const open_response_of = (id: WireId, session_id: string, entry: RetainedSession): WireResponse => {
    const read = entry.feed.read()
    const probe = context_window_probe(entry.reference.binding.eventSource.getSnapshot().entries)
    const state = with_context_window(entry.context_window, read.state, probe)
    const projections = entry.reference.binding.session.projections
    return make_response(id, {
      sessionId: session_id,
      state,
      items: read.items,
      revision: read.revision,
      meta: session_meta(session_id, projections),
      queue: queue_items(projections),
    })
  }

  const handlers: SessionHandlers = {
    'sessions.list': async (id) => {
      const snapshot = sessions.list.getSnapshot()
      return make_response(id, {
        sessions: snapshot.ids.map((session_id) => summary_view(session_id, snapshot.byId[session_id])),
        phase: snapshot.phase,
      })
    },
    'sessions.refresh': async (id) => {
      try {
        await sessions.refresh()
      } catch (cause) {
        return host_failure(id, cause)
      }
      return make_response(id, { phase: sessions.list.getSnapshot().phase })
    },
    'sessions.create': async (id, params) => {
      const cwd = field_of(params, 'cwd')
      const preset = field_of(params, 'agentPreset')
      if (!optional_string(cwd) || !optional_string(preset))
        return invalid(id, 'create needs string cwd and agentPreset')
      const preset_option = preset === undefined ? {} : { agentPreset: preset }
      try {
        if (cwd === undefined) {
          return make_response(id, { sessionId: await sessions.create(preset_option) })
        }
        const cwd_target = { cwd, ...preset_option }
        const workspace_id =
          resolve_workspace_id === undefined ? undefined : await resolve_workspace_id(cwd).catch(() => undefined)
        if (workspace_id === undefined) {
          return make_response(id, { sessionId: await sessions.create(cwd_target) })
        }
        try {
          return make_response(id, {
            sessionId: await sessions.create({ workspaceId: workspace_id, ...preset_option }),
          })
        } catch (cause) {
          if (rpc_code_of(cause) !== 'workspace/not-found') throw cause
          return make_response(id, { sessionId: await sessions.create(cwd_target) })
        }
      } catch (cause) {
        return host_failure(id, cause)
      }
    },
    'sessions.search': async (id, params) => {
      const query = field_of(params, 'query')
      if (typeof query !== 'string' || query.trim() === '') return invalid(id, 'search needs a non-blank query')
      const outcome = await sessions.search(query, AbortSignal.timeout(30000))
      if (!outcome.ok) return host_failure(id, outcome.error)
      return make_response(id, {
        items: outcome.value.items.map((item) => ({ sessionId: item.sessionId, snippet: item.snippet })),
        hasMore: outcome.value.hasMore,
      })
    },
    'session.open': async (id, params) => {
      const session_id = field_of(params, 'sessionId')
      if (!non_empty(session_id)) return invalid(id, 'open needs a sessionId')
      if (disposed) return host_failure(id, new Error('session handlers disposed'))
      const existing = retained.get(session_id)
      if (existing !== undefined) {
        notify_lifecycle(() =>
          options.lifecycle?.opened({
            id: session_id,
            projections: existing.reference.binding.session.projections,
          }),
        )
        return open_response_of(id, session_id, existing)
      }
      let pending = opening.get(session_id)
      if (pending === undefined) {
        const token: OpeningToken = { cancelled: false }
        pending = { token, ready: install_retained(session_id, token) }
        opening.set(session_id, pending)
      }
      let entry: RetainedSession
      try {
        entry = await pending.ready
      } catch (cause) {
        return pending.token.cancelled ? missing_session(id, session_id) : host_failure(id, cause)
      } finally {
        if (opening.get(session_id) === pending) opening.delete(session_id)
      }
      return open_response_of(id, session_id, entry)
    },
    'session.release': async (id, params) => {
      const session_id = field_of(params, 'sessionId')
      if (!non_empty(session_id)) return invalid(id, 'release needs a sessionId')
      const pending = opening.get(session_id)
      if (pending !== undefined) {
        pending.token.cancelled = true
        opening.delete(session_id)
        return make_response(id, { done: true })
      }
      const entry = retained.get(session_id)
      if (entry === undefined) return missing_session(id, session_id)
      retained.delete(session_id)
      notify_lifecycle(() => options.lifecycle?.closed(session_id))
      entry.release()
      return make_response(id, { done: true })
    },
    'session.prompt': async (id, params) => {
      const session_id = field_of(params, 'sessionId')
      const text = field_of(params, 'text')
      if (!non_empty(session_id) || !non_empty(text)) return invalid(id, 'prompt needs a sessionId and text')
      const session = face_of(session_id)
      if (session === undefined) return missing_session(id, session_id)
      const outcome = await session.prompt([{ type: 'text', text }], 'queue')
      if (!outcome.ok) return host_failure(id, outcome.error)
      return make_response(id, outcome.value)
    },
    'session.cancel': async (id, params) => {
      const session_id = field_of(params, 'sessionId')
      if (!non_empty(session_id)) return invalid(id, 'cancel needs a sessionId')
      const session = face_of(session_id)
      if (session === undefined) return missing_session(id, session_id)
      const outcome = await session.cancel()
      if (!outcome.ok) return host_failure(id, outcome.error)
      return make_response(id, outcome.value)
    },
    'session.loadOlder': async (id, params) => {
      const session_id = field_of(params, 'sessionId')
      if (!non_empty(session_id)) return invalid(id, 'loadOlder needs a sessionId')
      const session = face_of(session_id)
      if (session === undefined) return missing_session(id, session_id)
      try {
        await session.loadOlder()
      } catch (cause) {
        return host_failure(id, cause)
      }
      return make_response(id, { done: true })
    },
    'session.loadThrough': async (id, params) => {
      const session_id = field_of(params, 'sessionId')
      const seq = field_of(params, 'seq')
      if (!non_empty(session_id) || typeof seq !== 'number' || !Number.isInteger(seq) || seq < 0) {
        return invalid(id, 'loadThrough needs a sessionId and a non-negative integer seq')
      }
      const session = face_of(session_id)
      if (session === undefined) return missing_session(id, session_id)
      try {
        await session.loadThrough(brandNumber<SessionSeq>(seq))
      } catch (cause) {
        return host_failure(id, cause)
      }
      return make_response(id, { done: true })
    },
    'session.updateQueue': async (id, params) => {
      const session_id = field_of(params, 'sessionId')
      const item_id = field_of(params, 'itemId')
      const action = field_of(params, 'action')
      const text = field_of(params, 'text')
      if (
        !non_empty(session_id) ||
        !non_empty(item_id) ||
        (action !== 'edit' && action !== 'remove' && action !== 'steer') ||
        !optional_string(text)
      ) {
        return invalid(id, 'updateQueue needs a sessionId, itemId, action, and text for edit')
      }
      const queue_action = queue_action_of(action, text)
      if (queue_action === undefined) return invalid(id, 'edit needs non-empty text')
      const session = face_of(session_id)
      if (session === undefined) return missing_session(id, session_id)
      const outcome = await session.updateQueue(brandString<MessageId>(item_id), queue_action)
      if (!outcome.ok) return host_failure(id, outcome.error)
      return make_response(id, outcome.value)
    },
    'session.rename': async (id, params) => {
      const session_id = field_of(params, 'sessionId')
      const title = field_of(params, 'title')
      if (!non_empty(session_id) || !non_empty(title)) return invalid(id, 'rename needs a sessionId and title')
      const session = face_of(session_id)
      if (session === undefined) return missing_session(id, session_id)
      const outcome = await session.rename(title)
      if (!outcome.ok) return host_failure(id, outcome.error)
      return make_response(id, outcome.value)
    },
    'session.command': async (id, params) => {
      const session_id = field_of(params, 'sessionId')
      const line = field_of(params, 'line')
      if (!non_empty(session_id) || !non_empty(line)) return invalid(id, 'command needs a sessionId and line')
      const session = face_of(session_id)
      if (session === undefined) return missing_session(id, session_id)
      const outcome = await session.command(line)
      if (!outcome.ok) return host_failure(id, outcome.error)
      return make_response(id, outcome.value)
    },
    'session.permission': async (id, params) => {
      const session_id = field_of(params, 'sessionId')
      if (!non_empty(session_id)) return invalid(id, 'permission needs a sessionId')
      const entry = retained.get(session_id)
      if (entry === undefined) return missing_session(id, session_id)
      const current = string_field(
        entry.reference.binding.session.projections.faceOf('permissions').getSnapshot(),
        'currentValue',
      )
      try {
        const catalog = await sessions.permissionCatalog()
        const options: PermissionOptionView[] = []
        for (const option of catalog.options) {
          const view = permission_option_view(option)
          if (view !== undefined) options.push(view)
        }
        return make_response(id, {
          ...(current === undefined ? {} : { current }),
          ...(typeof catalog.defaultPreset === 'string' && catalog.defaultPreset !== ''
            ? { defaultPreset: catalog.defaultPreset }
            : {}),
          options,
        })
      } catch (cause) {
        return host_failure(id, cause)
      }
    },
    'session.selectModel': async (id, params) => {
      const session_id = field_of(params, 'sessionId')
      const provider = field_of(params, 'provider')
      const model = field_of(params, 'model')
      const effort = field_of(params, 'effort')
      if (!non_empty(session_id) || !non_empty(provider) || !non_empty(model) || !optional_string(effort)) {
        return invalid(id, 'selectModel needs a sessionId, provider, model, and optional effort')
      }
      if (!retained.has(session_id)) return missing_session(id, session_id)
      try {
        const outcome = await sessions.selectModel({
          sessionId: brandString<SessionId>(session_id),
          provider,
          model,
          ...(effort === undefined || effort === '' ? {} : { reasoningEffort: effort }),
        })
        const selected = selection_view(outcome.selected)
        if (selected === undefined) {
          return make_error_response(id, ERROR_CODES.host_error, 'host returned an invalid model selection')
        }
        return make_response(id, { selected })
      } catch (cause) {
        return host_failure(id, cause)
      }
    },
    'commands.list': async (id, params) => {
      const session_id = field_of(params, 'sessionId')
      if (!non_empty(session_id)) return invalid(id, 'commands.list needs a sessionId')
      if (!retained.has(session_id)) return missing_session(id, session_id)
      try {
        const commands: CommandSummaryView[] = []
        for (const descriptor of await sessions.listCommands(brandString<SessionId>(session_id))) {
          const view = command_view(descriptor)
          if (view !== undefined) commands.push(view)
        }
        return make_response(id, { commands })
      } catch (cause) {
        return host_failure(id, cause)
      }
    },
    'models.list': async (id) => {
      try {
        return make_response(id, catalog_view(await sessions.modelCatalog()))
      } catch (cause) {
        return host_failure(id, cause)
      }
    },
  }
  return { handlers, dispose }
}
