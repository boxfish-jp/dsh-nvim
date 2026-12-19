import type {
  JobFollowFrame,
  JobFollowRequest,
  JobKillRequest,
  JobListFrame,
  JobListRequest,
  JobView,
} from '@deepseek-ai/dsh-api-job-controller/types'
import { brandString } from '@deepseek-ai/dsh-brand'
import type { ObservableSnapshot } from '@deepseek-ai/dsh-client-store'
import type { SessionId } from '@deepseek-ai/dsh-session/types'
import type {
  ActivityRow,
  ActivityRowKind,
  ActivityRowState,
  ActivitySnapshotParams,
  JobOutputChunk,
  JobOutputEvent,
  JobOutputParams,
} from '../wire/protocol.ts'
import type { SessionCatalog, SessionLifecycleObserver, SessionListRow, SessionListView } from './session_handlers.ts'

type SubagentCatalogEntry = {
  readonly id: string
  readonly createdAt: number
  readonly mode?: string
  readonly label?: string
  readonly name?: string
}

type SubagentTiming = {
  readonly settledMs: number
  readonly active?: { readonly since: number }
  readonly lastTurnCompleted?: boolean
  readonly lastTurnEndedAt?: number
}

export type JobStream<T> = AsyncIterable<T> & { readonly dispose: () => void }

export type JobRemote = {
  readonly list: (request: JobListRequest, signal?: AbortSignal) => JobStream<JobListFrame>
  readonly follow: (request: JobFollowRequest, signal?: AbortSignal) => JobStream<JobFollowFrame>
  readonly kill: (request: JobKillRequest) => Promise<{ readonly outcome: string }>
}

export type JobOutputSink = (params: JobOutputParams) => void

export type ActivityOptions = {
  readonly now?: () => number
  readonly jobs?: JobRemote
  readonly output?: JobOutputSink
}

export type ActivityTracker = SessionLifecycleObserver & {
  readonly dispose: () => void
  readonly kill: (jobId: string) => Promise<{ readonly outcome: string }>
  readonly follow: (jobId: string) => void
  readonly unfollow: (jobId: string) => void
}

export type ActivitySink = (params: ActivitySnapshotParams) => void

type SubagentCandidate = {
  readonly id: string
  readonly title: string
  readonly running: boolean
  readonly createdAt?: number
  readonly updatedAt: number
  readonly timing?: SubagentTiming
}

type ActivityEntry = {
  readonly id: string
  readonly kind: ActivityRowKind
  readonly title: string
  readonly state: ActivityRowState
  readonly elapsedMs: number
  readonly running: boolean
  readonly startedAt: number
  readonly finishedAt: number
}

type ActivityBuild = {
  readonly params: ActivitySnapshotParams
  readonly missingTiming: readonly string[]
}

type OpenState = {
  readonly id: string
  readonly catalogFace: ObservableSnapshot<unknown>
  readonly unsubscribe: () => void
}

type JobErrorCode = 'session_required' | 'method_not_found'

const job_error = (code: JobErrorCode, message: string): Error => Object.assign(new Error(message), { code })

const is_record = (value: unknown): value is Record<string, unknown> =>
  typeof value === 'object' && value !== null && !Array.isArray(value)

const string_of = (value: unknown): string | undefined =>
  typeof value === 'string' && value !== '' ? value : undefined

const number_of = (value: unknown): number | undefined => (typeof value === 'number' ? value : undefined)

const number_field = (value: unknown, key: string): number | undefined =>
  is_record(value) ? number_of(value[key]) : undefined

const message_of = (cause: unknown): string => (cause instanceof Error ? cause.message : String(cause))

const parse_catalog_entries = (value: unknown): readonly SubagentCatalogEntry[] => {
  if (!Array.isArray(value)) return []
  const entries: SubagentCatalogEntry[] = []
  for (const item of value) {
    if (!is_record(item)) continue
    const id = string_of(item['id'])
    const createdAt = number_of(item['createdAt'])
    if (id === undefined || createdAt === undefined) continue
    const mode = string_of(item['mode'])
    const label = string_of(item['label'])
    const name = string_of(item['name'])
    entries.push({
      id,
      createdAt,
      ...(mode === undefined ? {} : { mode }),
      ...(label === undefined ? {} : { label }),
      ...(name === undefined ? {} : { name }),
    })
  }
  return entries
}

const parse_subagent_timing = (value: unknown): SubagentTiming | undefined => {
  const settledMs = number_field(value, 'settledMs')
  if (settledMs === undefined) return undefined
  const active = is_record(value) ? value['active'] : undefined
  const since = number_field(active, 'since')
  const lastTurnEndedAt = number_field(value, 'lastTurnEndedAt')
  const lastTurnCompleted = is_record(value) ? value['lastTurnCompleted'] : undefined
  return {
    settledMs,
    ...(since === undefined ? {} : { active: { since } }),
    ...(typeof lastTurnCompleted === 'boolean' ? { lastTurnCompleted } : {}),
    ...(lastTurnEndedAt === undefined ? {} : { lastTurnEndedAt }),
  }
}

const subagent_timing_in = (view: SessionListView, id: string): SubagentTiming | undefined => {
  const projection = view.projectionsBySession?.[id]
  const values = is_record(projection) ? projection['values'] : undefined
  return parse_subagent_timing(is_record(values) ? values['subagentTiming'] : undefined)
}

const subagent_title = (
  id: string,
  row: SessionListRow | undefined,
  entry: SubagentCatalogEntry | undefined,
): string => {
  const display = string_of(row?.displayTitle)
  if (display !== undefined) return display
  if (entry?.label !== undefined) return entry.label
  if (entry?.name !== undefined) return entry.name
  return id
}

const subagent_state = (candidate: SubagentCandidate): ActivityRowState => {
  if (candidate.running) return 'running'
  if (candidate.timing?.lastTurnCompleted === true) return 'completed'
  if (candidate.timing?.lastTurnCompleted === false) return 'failed'
  return 'unknown'
}

const subagent_elapsed = (candidate: SubagentCandidate, now: number): number => {
  const timing = candidate.timing
  if (candidate.running && timing?.active !== undefined) {
    return timing.settledMs + Math.max(0, now - timing.active.since)
  }
  if (timing !== undefined) return timing.settledMs
  if (candidate.running) {
    return Math.max(0, now - (candidate.createdAt ?? candidate.updatedAt))
  }
  if (candidate.createdAt !== undefined) {
    return Math.max(0, candidate.updatedAt - candidate.createdAt)
  }
  return 0
}

const subagent_launch_at = (candidate: SubagentCandidate): number => candidate.createdAt ?? candidate.updatedAt

const subagent_finish_at = (candidate: SubagentCandidate): number =>
  candidate.timing?.lastTurnEndedAt ?? candidate.updatedAt

const subagent_candidates = (
  view: SessionListView,
  open_id: string,
  catalog: readonly SubagentCatalogEntry[],
): readonly SubagentCandidate[] => {
  const merged = new Map<string, { row?: SessionListRow; entry?: SubagentCatalogEntry }>()
  for (const [id, row] of Object.entries(view.byId)) {
    if (string_of(row.parentId) !== open_id) continue
    merged.set(id, { row })
  }
  for (const entry of catalog) {
    if (entry.mode === 'external') continue
    merged.set(entry.id, { ...merged.get(entry.id), entry })
  }
  const candidates: SubagentCandidate[] = []
  for (const [id, { row, entry }] of merged) {
    const timing = subagent_timing_in(view, id)
    candidates.push({
      id,
      title: subagent_title(id, row, entry),
      running: row?.running === true || timing?.active !== undefined,
      ...(entry === undefined ? {} : { createdAt: entry.createdAt }),
      updatedAt: number_of(row?.updatedAt) ?? 0,
      ...(timing === undefined ? {} : { timing }),
    })
  }
  return candidates
}

const subagent_entries = (candidates: readonly SubagentCandidate[], now: number): readonly ActivityEntry[] =>
  candidates.map((candidate) => ({
    id: candidate.id,
    kind: 'subagent',
    title: candidate.title,
    state: subagent_state(candidate),
    elapsedMs: subagent_elapsed(candidate, now),
    running: candidate.running,
    startedAt: subagent_launch_at(candidate),
    finishedAt: subagent_finish_at(candidate),
  }))

const parse_job_view = (value: unknown): JobView | undefined => {
  if (!is_record(value)) return undefined
  const id = string_of(value['id'])
  const startedAt = number_of(value['startedAt'])
  const status = value['status']
  if (id === undefined || startedAt === undefined) return undefined
  if (
    status !== 'running' &&
    status !== 'stopping' &&
    status !== 'completed' &&
    status !== 'killed' &&
    status !== 'failed'
  ) {
    return undefined
  }
  const kind = string_of(value['kind'])
  const label = string_of(value['label'])
  const owner = string_of(value['owner'])
  const detail = string_of(value['detail'])
  const progress = string_of(value['progress'])
  const exitCode = number_of(value['exitCode'])
  const finishedAt = number_of(value['finishedAt'])
  const output = is_record(value['output']) ? value['output'] : undefined
  const spill =
    output !== undefined && Array.isArray(output['spillPaths'])
      ? output['spillPaths'].filter((path): path is string => typeof path === 'string')
      : undefined
  return {
    id: id as JobView['id'],
    kind: kind ?? 'job',
    label: label ?? id,
    status,
    startedAt,
    output: {
      total: number_of(output?.['total']) ?? 0,
      earliest: number_of(output?.['earliest']) ?? 0,
      ...(spill === undefined ? {} : { spillPaths: spill }),
    },
    ...(owner === undefined ? {} : { owner: owner as SessionId }),
    ...(detail === undefined ? {} : { detail }),
    ...(progress === undefined ? {} : { progress }),
    ...(exitCode === undefined ? {} : { exitCode }),
    ...(finishedAt === undefined ? {} : { finishedAt }),
  }
}

const parse_job_rows = (value: unknown): readonly JobView[] | undefined => {
  if (!is_record(value) || value['type'] !== 'rows' || !Array.isArray(value['jobs'])) return undefined
  const jobs: JobView[] = []
  for (const item of value['jobs']) {
    const job = parse_job_view(item)
    if (job !== undefined) jobs.push(job)
  }
  return jobs
}

const parse_job_chunk = (value: unknown): JobOutputChunk | undefined => {
  if (!is_record(value) || typeof value['text'] !== 'string') return undefined
  const channel = value['channel']
  return {
    text: value['text'],
    ...(channel === 'stdout' || channel === 'stderr' || channel === 'log' ? { channel } : {}),
    ...(value['gapBefore'] === true ? { gapBefore: true as const } : {}),
  }
}

const parse_job_output = (value: JobFollowFrame | unknown): JobOutputEvent | undefined => {
  if (!is_record(value)) return undefined
  if (value['type'] === 'opened') return { type: 'opened' }
  if (value['type'] === 'output') {
    if (!Array.isArray(value['chunks'])) return undefined
    const chunks: JobOutputChunk[] = []
    for (const item of value['chunks']) {
      const chunk = parse_job_chunk(item)
      if (chunk !== undefined) chunks.push(chunk)
    }
    return { type: 'output', chunks, ...(value['lossy'] === true ? { lossy: true as const } : {}) }
  }
  if (value['type'] === 'status') {
    const job = parse_job_view(value['job'])
    return {
      type: 'status',
      status: job?.status ?? 'unknown',
      ...(job?.detail === undefined ? {} : { detail: job.detail }),
    }
  }
  return undefined
}

const job_state = (job: JobView): ActivityRowState => {
  if (job.status === 'running' || job.status === 'stopping') return 'running'
  if (job.status === 'killed') return 'stopped'
  if (job.status === 'failed') return 'failed'
  if (job.status === 'completed') {
    return job.exitCode === undefined || job.exitCode === 0 ? 'completed' : 'failed'
  }
  return 'unknown'
}

const job_title = (job: JobView): string => {
  const first = job.label.split('\n')[0] ?? ''
  const label = first.trim()
  return label === '' ? job.id : `${job.kind}: ${label}`
}

const job_entries = (jobs: readonly JobView[], now: number): readonly ActivityEntry[] =>
  jobs.map((job) => {
    const state = job_state(job)
    const running = state === 'running'
    const finishedAt = job.finishedAt ?? job.startedAt
    const end = running ? now : finishedAt
    return {
      id: job.id,
      kind: 'job',
      title: job_title(job),
      state,
      elapsedMs: Math.max(0, end - job.startedAt),
      running,
      startedAt: job.startedAt,
      finishedAt,
    }
  })

const order_activity = (entries: readonly ActivityEntry[]): readonly ActivityRow[] => {
  const running = entries
    .filter((entry) => entry.running)
    .sort((left, right) => left.startedAt - right.startedAt || left.id.localeCompare(right.id))
  const settled = entries
    .filter((entry) => !entry.running)
    .sort((left, right) => right.finishedAt - left.finishedAt || left.id.localeCompare(right.id))
  return [...running, ...settled].map((entry) => ({
    id: entry.id,
    kind: entry.kind,
    title: entry.title,
    state: entry.state,
    elapsedMs: entry.elapsedMs,
  }))
}

export const create_activity_tracker = (
  sessions: SessionCatalog,
  sink: ActivitySink,
  options: ActivityOptions = {},
): ActivityTracker => {
  const now = options.now ?? Date.now
  const jobs = options.jobs
  const output = options.output
  let open: OpenState | undefined
  let disposed = false
  let last: string | undefined
  const requested = new Set<string>()
  let job_rows: readonly JobView[] = []
  let rows: { readonly stream: JobStream<JobListFrame>; readonly abort: AbortController } | undefined
  let follow:
    | { readonly jobId: string; readonly stream: JobStream<JobFollowFrame>; readonly abort: AbortController }
    | undefined

  const request_timing = (id: string): void => {
    if (requested.has(id)) return
    requested.add(id)
    void sessions.refreshProjections(brandString<SessionId>(id)).then(
      () => {
        const view = sessions.list.getSnapshot()
        const projection = view.projectionsBySession?.[id]
        const failed = (is_record(projection) ? projection['state'] : undefined) === 'error'
        if (failed) {
          requested.delete(id)
          return
        }
        if (subagent_timing_in(view, id) !== undefined) {
          requested.delete(id)
        }
        push()
      },
      () => {
        requested.delete(id)
      },
    )
  }

  const build = (): ActivityBuild => {
    if (open === undefined) return { params: { rows: [] }, missingTiming: [] }
    const view = sessions.list.getSnapshot()
    const parent = string_of(view.byId[open.id]?.parentId)
    const catalog = parse_catalog_entries(open.catalogFace.getSnapshot())
    const candidates = subagent_candidates(view, open.id, catalog)
    const missingTiming: string[] = []
    for (const candidate of candidates) {
      if (candidate.timing === undefined) missingTiming.push(candidate.id)
    }
    const at = now()
    const entries = [...subagent_entries(candidates, at), ...job_entries(job_rows, at)]
    return {
      params: {
        sessionId: open.id,
        rows: order_activity(entries),
        ...(parent === undefined ? {} : { parent }),
      },
      missingTiming,
    }
  }

  const push = (): void => {
    if (disposed) return
    const built = build()
    const current = new Set(built.params.rows.map((row) => row.id))
    for (const id of requested) {
      if (!current.has(id)) requested.delete(id)
    }
    for (const id of built.missingTiming) request_timing(id)
    const encoded = JSON.stringify(built.params)
    if (encoded === last) return
    last = encoded
    sink(built.params)
  }

  const stop_rows = (): void => {
    if (rows !== undefined) {
      rows.abort.abort()
      rows.stream.dispose()
    }
    rows = undefined
    job_rows = []
  }

  const stop_follow = (): void => {
    if (follow === undefined) return
    follow.abort.abort()
    follow.stream.dispose()
    follow = undefined
  }

  const stop_open = (): void => {
    if (open === undefined) return
    open.unsubscribe()
    open = undefined
    stop_rows()
    stop_follow()
  }

  const start_rows = (session_id: string): void => {
    if (jobs === undefined) return
    stop_rows()
    const abort = new AbortController()
    let stream: JobStream<JobListFrame>
    try {
      stream = jobs.list({ sessionId: brandString<SessionId>(session_id) }, abort.signal)
    } catch {
      abort.abort()
      return
    }
    rows = { stream, abort }
    void (async () => {
      try {
        for await (const frame of stream) {
          if (abort.signal.aborted) break
          const parsed = parse_job_rows(frame)
          if (parsed === undefined) continue
          job_rows = parsed
          push()
        }
      } catch {
        if (!abort.signal.aborted) {
          job_rows = []
          push()
        }
      }
    })()
  }

  const start_follow = (jobId: string): void => {
    if (open === undefined) throw job_error('session_required', 'jobs.follow needs an open session')
    if (jobs === undefined) throw job_error('method_not_found', 'background jobs are unavailable')
    stop_follow()
    const row = job_rows.find((job) => job.id === jobId)
    const owner = row?.owner
    const abort = new AbortController()
    let stream: JobStream<JobFollowFrame>
    try {
      stream = jobs.follow(
        { ...(owner === undefined ? {} : { sessionId: owner }), jobId: jobId as JobFollowRequest['jobId'] },
        abort.signal,
      )
    } catch (cause) {
      abort.abort()
      throw cause
    }
    follow = { jobId, stream, abort }
    void (async () => {
      try {
        for await (const frame of stream) {
          if (abort.signal.aborted) break
          const event = parse_job_output(frame)
          if (event !== undefined) output?.({ jobId, frame: event })
        }
      } catch (cause) {
        if (!abort.signal.aborted) {
          output?.({ jobId, frame: { type: 'status', status: 'error', detail: message_of(cause) } })
        }
      }
    })()
  }

  const stop_list = sessions.list.subscribe(() => {
    push()
  })

  return {
    opened: (next) => {
      if (disposed) return
      const catalogFace = next.projections.faceOf('subagentCatalog')
      if (open !== undefined && open.catalogFace === catalogFace) {
        if (rows === undefined) start_rows(next.id)
        return
      }
      stop_open()
      requested.clear()
      const unsubscribe = catalogFace.subscribe(() => {
        push()
      })
      open = { id: next.id, catalogFace, unsubscribe }
      start_rows(next.id)
      push()
    },
    closed: (sessionId) => {
      if (disposed) return
      if (open?.id !== sessionId) return
      stop_open()
      requested.clear()
      push()
    },
    kill: async (jobId) => {
      if (open === undefined) throw job_error('session_required', 'jobs.kill needs an open session')
      if (jobs === undefined) throw job_error('method_not_found', 'background jobs are unavailable')
      return await jobs.kill({
        sessionId: brandString<SessionId>(open.id),
        jobId: jobId as JobKillRequest['jobId'],
      })
    },
    follow: (jobId) => start_follow(jobId),
    unfollow: (jobId) => {
      if (follow?.jobId !== jobId) return
      stop_follow()
    },
    dispose: () => {
      if (disposed) return
      disposed = true
      stop_list()
      stop_open()
    },
  }
}
