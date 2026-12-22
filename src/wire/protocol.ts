export const WIRE_VERSION = 2 as const
export const SUPPORTED_WIRE_VERSIONS = [2] as const

export const ERROR_CODES = {
  parse_error: -32700,
  invalid_request: -32600,
  method_not_found: -32601,
  invalid_params: -32602,
  internal_error: -32603,
  version_mismatch: -32000,
  session_required: -32001,
  host_error: -32002,
} as const

export type ErrorCode = (typeof ERROR_CODES)[keyof typeof ERROR_CODES]

export const KNOWN_METHODS = [
  'hello',
  'shutdown',
  'sessions.list',
  'sessions.refresh',
  'sessions.create',
  'sessions.search',
  'session.open',
  'session.release',
  'session.prompt',
  'session.cancel',
  'session.loadOlder',
  'session.loadThrough',
  'session.updateQueue',
  'session.rename',
  'session.command',
  'session.permission',
  'session.selectModel',
  'commands.list',
  'models.list',
  'interaction.respond',
  'ready',
  'connection',
  'sessions',
  'session.state',
  'session.meta',
  'session.items',
  'session.queue',
  'session.stream',
  'activity',
  'session.unread',
  'job.output',
  'jobs.kill',
  'jobs.follow',
  'jobs.unfollow',
  'interaction',
  'interaction.closed',
  'error',
  'log',
] as const

export type KnownMethod = (typeof KNOWN_METHODS)[number]

export type WireId = string | number

export type WireRequest = {
  readonly kind: 'request'
  readonly id: WireId
  readonly method: string
  readonly params?: unknown
}

export type WireNotification = {
  readonly kind: 'notification'
  readonly method: string
  readonly params?: unknown
}

export type WireError = {
  readonly code: number
  readonly message: string
  readonly data?: unknown
}

export type WireResultResponse = {
  readonly kind: 'response'
  readonly id: WireId
  readonly result: unknown
}

export type WireErrorResponse = {
  readonly kind: 'response'
  readonly id: WireId
  readonly error: WireError
}

export type WireResponse = WireResultResponse | WireErrorResponse

export type WireMessage = WireRequest | WireNotification | WireResponse

export type ParseFailure = {
  readonly code: number
  readonly message: string
}

export type ParseOutcome =
  | { readonly ok: true; readonly message: WireMessage }
  | { readonly ok: false; readonly error: ParseFailure }

export type HelloParams = {
  readonly client: string
  readonly version: number
}

export type HelloResult = {
  readonly bridge: string
  readonly dsh: string
  readonly version: number
}

export type HelloOutcome =
  | { readonly ok: true; readonly result: HelloResult }
  | { readonly ok: false; readonly error: WireError }

export type SessionStatus = 'idle' | 'busy' | 'error'

export type SessionSummaryView = {
  readonly id: string
  readonly title: string
  readonly status: SessionStatus
  readonly cwd?: string
  readonly parentId?: string
  readonly origin?: 'subagent'
}

export type SessionsListResult = {
  readonly sessions: readonly SessionSummaryView[]
}

export type SessionsCreateParams = {
  readonly cwd?: string
  readonly agentPreset?: string
}

export type SessionsSearchParams = {
  readonly query: string
}

export type SessionOpenParams = {
  readonly sessionId: string
}

export type SessionReleaseParams = {
  readonly sessionId: string
}

export type SessionPromptParams = {
  readonly sessionId: string
  readonly text: string
}

export type SessionCancelParams = {
  readonly sessionId: string
}

export type SessionLoadOlderParams = {
  readonly sessionId: string
}

export type SessionLoadThroughParams = {
  readonly sessionId: string
  readonly seq: number
}

export type SessionUpdateQueueAction = 'edit' | 'remove' | 'steer'

export type SessionUpdateQueueParams = {
  readonly sessionId: string
  readonly itemId: string
  readonly action: SessionUpdateQueueAction
  readonly text?: string
}

export type SessionRenameParams = {
  readonly sessionId: string
  readonly title: string
}

export type SessionCommandParams = {
  readonly sessionId: string
  readonly line: string
}

export type SessionPermissionParams = {
  readonly sessionId: string
}

export type PermissionOptionView = {
  readonly value: string
  readonly name: string
  readonly description?: string
}

export type SessionPermissionResult = {
  readonly current?: string
  readonly defaultPreset?: string
  readonly options: readonly PermissionOptionView[]
}

export type CommandsListParams = {
  readonly sessionId: string
}

export type CommandSummaryView = {
  readonly name: string
  readonly description: string
  readonly hint?: string
}

export type CommandsListResult = {
  readonly commands: readonly CommandSummaryView[]
}

export type ModelSelectionView = {
  readonly provider: string
  readonly model: string
  readonly effort?: string
}

export type ModelEffortView = {
  readonly id: string
  readonly name: string
  readonly description?: string
}

export type ModelView = {
  readonly id: string
  readonly name: string
  readonly description?: string
  readonly efforts: readonly ModelEffortView[]
  readonly defaultEffort?: string
}

export type ModelGroupView = {
  readonly id: string
  readonly name: string
  readonly models: readonly ModelView[]
}

export type ModelFailureView = {
  readonly id: string
  readonly name: string
  readonly message: string
}

export type ModelsListResult = {
  readonly default?: ModelSelectionView
  readonly groups: readonly ModelGroupView[]
  readonly failures: readonly ModelFailureView[]
}

export type SessionSelectModelParams = {
  readonly sessionId: string
  readonly provider: string
  readonly model: string
  readonly effort?: string
}

export type SessionSelectModelResult = {
  readonly selected: ModelSelectionView
}

export type SessionMetricsView = {
  readonly promptTokens?: number
  readonly contextWindow?: number
  readonly tokensPerSecond?: number
}

export type SessionStateView = {
  readonly sessionId: string
  readonly status: SessionStatus
  readonly hasMore: boolean
  readonly revision: number
  readonly turnStartedAt?: number
  readonly metrics?: SessionMetricsView
}

export type SessionMetaParams = {
  readonly sessionId: string
  readonly provider?: string
  readonly model?: string
  readonly effort?: string
  readonly permission?: string
}

export type ActivityRowKind = 'subagent' | 'job'

export type ActivityRowState = 'running' | 'completed' | 'failed' | 'stopped' | 'unknown'

export type ActivityRow = {
  readonly id: string
  readonly kind: ActivityRowKind
  readonly title: string
  readonly state: ActivityRowState
  readonly elapsedMs: number
}

export type ActivitySnapshotParams = {
  readonly sessionId?: string
  readonly rows: readonly ActivityRow[]
  readonly parent?: string
}

export type JobsKillParams = {
  readonly jobId: string
}

export type JobsKillResult = {
  readonly outcome: string
}

export type JobsFollowParams = {
  readonly jobId: string
}

export type JobsFollowResult = {
  readonly started: boolean
}

export type JobsUnfollowParams = {
  readonly jobId: string
}

export type JobsUnfollowResult = {
  readonly done: true
}

export type JobOutputChunk = {
  readonly text: string
  readonly channel?: 'stdout' | 'stderr' | 'log'
  readonly gapBefore?: true
}

export type JobOutputEvent =
  | { readonly type: 'opened' }
  | {
      readonly type: 'output'
      readonly chunks: readonly JobOutputChunk[]
      readonly lossy?: true
    }
  | { readonly type: 'status'; readonly status: string; readonly detail?: string }

export type JobOutputParams = {
  readonly jobId: string
  readonly frame: JobOutputEvent
}

export type SessionQueueAttachment = 'image' | 'file'

export type SessionQueueItemView = {
  readonly id: string
  readonly text: string
  readonly attachments: readonly SessionQueueAttachment[]
  readonly editable: boolean
}

export type SessionQueueParams = {
  readonly sessionId: string
  readonly items: readonly SessionQueueItemView[]
}

export type TranscriptUserItem = {
  readonly kind: 'user'
  readonly id: string
  readonly seq: number
  readonly text: string
}

export type TranscriptAgentItem = {
  readonly kind: 'agent'
  readonly id: string
  readonly seq: number
  readonly text: string
}

export type TranscriptAssistantItem = {
  readonly kind: 'assistant'
  readonly id: string
  readonly seq: number
  readonly text: string
  readonly streaming: boolean
  // 最後の応答があるターンにだけ付く、ターン終了時刻（epoch ミリ秒）
  readonly turnEndedAt?: number
}

export type TranscriptThinkingItem = {
  readonly kind: 'thinking'
  readonly id: string
  readonly seq: number
  readonly text: string
  readonly streaming: boolean
}

export type TranscriptToolItem = {
  readonly kind: 'tool'
  readonly id: string
  readonly seq: number
  readonly name: string
  readonly status: 'running' | 'done' | 'error'
  readonly text: string
  readonly args: string
  readonly title?: string
}

export type TranscriptNoticeItem = {
  readonly kind: 'notice'
  readonly id: string
  readonly seq: number
  readonly level: 'info' | 'warn' | 'error'
  readonly text: string
}

export type TranscriptItem =
  | TranscriptUserItem
  | TranscriptAgentItem
  | TranscriptAssistantItem
  | TranscriptThinkingItem
  | TranscriptToolItem
  | TranscriptNoticeItem

// wire の patch.from は「先頭から保持する item 数」で、items はその後の内容（0-based 個数）
export type ItemsChange =
  | { readonly kind: 'append'; readonly items: readonly TranscriptItem[] }
  | { readonly kind: 'replace'; readonly items: readonly TranscriptItem[] }
  | { readonly kind: 'patch'; readonly from: number; readonly items: readonly TranscriptItem[] }

export type SessionItemsParams = {
  readonly sessionId: string
  readonly revision: number
  readonly change: ItemsChange
}

export type ApprovalRequest = {
  readonly kind: 'approval'
  readonly id: string
  readonly sessionId: string
  readonly toolName: string
  readonly reason?: string
}

export type QuestionOption = {
  readonly label: string
  readonly description?: string
}

export type QuestionItem = {
  readonly id: string
  readonly question: string
  readonly detail?: string
  readonly header?: string
  readonly options?: readonly QuestionOption[]
  readonly multiSelect?: boolean
}

export type QuestionRequest = {
  readonly kind: 'question'
  readonly id: string
  readonly sessionId: string
  readonly questions: readonly QuestionItem[]
}

export type InteractionRequest = ApprovalRequest | QuestionRequest

export type InteractionOutcome = 'allowed-once' | 'rejected' | 'cancelled' | 'unavailable' | 'answered'

export type InteractionAnswer = {
  readonly questionId: string
  readonly selected: readonly string[]
  readonly custom?: string
}

export type InteractionRespondParams = {
  readonly id: string
  readonly outcome: InteractionOutcome
  readonly answers?: readonly InteractionAnswer[]
}

export type InteractionEventParams = {
  readonly request: InteractionRequest
}

export type InteractionClosedParams = {
  readonly id: string
  readonly outcome: InteractionOutcome
}

export const is_record = (value: unknown): value is Record<string, unknown> =>
  typeof value === 'object' && value !== null && !Array.isArray(value)

const is_non_empty_string = (value: unknown): value is string => typeof value === 'string' && value.length > 0

export const is_wire_id = (value: unknown): value is WireId => typeof value === 'string' || typeof value === 'number'

export const is_known_method = (method: string): method is KnownMethod =>
  (KNOWN_METHODS as readonly string[]).includes(method)

const is_wire_error = (value: unknown): value is WireError => {
  if (!is_record(value)) return false
  return typeof value['code'] === 'number' && typeof value['message'] === 'string'
}

export const parse_message = (value: unknown): ParseOutcome => {
  if (!is_record(value) || value['jsonrpc'] !== '2.0') {
    return { ok: false, error: { code: ERROR_CODES.invalid_request, message: 'not a JSON-RPC 2.0 envelope' } }
  }
  if (typeof value['method'] === 'string') {
    if (!is_non_empty_string(value['method'])) {
      return { ok: false, error: { code: ERROR_CODES.invalid_request, message: 'method must be a non-empty string' } }
    }
    if ('id' in value) {
      if (!is_wire_id(value['id'])) {
        return {
          ok: false,
          error: { code: ERROR_CODES.invalid_request, message: 'request id must be a string or number' },
        }
      }
      if (value['params'] === undefined) {
        return { ok: true, message: { kind: 'request', id: value['id'], method: value['method'] } }
      }
      return {
        ok: true,
        message: { kind: 'request', id: value['id'], method: value['method'], params: value['params'] },
      }
    }
    if (value['params'] === undefined) {
      return { ok: true, message: { kind: 'notification', method: value['method'] } }
    }
    return { ok: true, message: { kind: 'notification', method: value['method'], params: value['params'] } }
  }
  if (!is_wire_id(value['id'])) {
    return {
      ok: false,
      error: { code: ERROR_CODES.invalid_request, message: 'response id must be a string or number' },
    }
  }
  const hasResult = 'result' in value && value['result'] !== undefined
  const hasError = 'error' in value && value['error'] !== undefined
  if (hasResult && hasError) {
    return {
      ok: false,
      error: { code: ERROR_CODES.invalid_request, message: 'response must carry either result or error' },
    }
  }
  if (hasError) {
    if (!is_wire_error(value['error'])) {
      return {
        ok: false,
        error: { code: ERROR_CODES.invalid_request, message: 'response error must carry code and message' },
      }
    }
    return { ok: true, message: { kind: 'response', id: value['id'], error: value['error'] } }
  }
  if (!hasResult) {
    return { ok: false, error: { code: ERROR_CODES.invalid_request, message: 'response must carry result or error' } }
  }
  return { ok: true, message: { kind: 'response', id: value['id'], result: value['result'] } }
}

const assert_wire_id: (id: unknown) => asserts id is WireId = (id) => {
  if (!is_wire_id(id)) throw new TypeError('wire id must be a string or number')
}

const assert_method: (method: unknown) => asserts method is string = (method) => {
  if (!is_non_empty_string(method)) throw new TypeError('method must be a non-empty string')
}

export const make_request = (id: WireId, method: string, params?: unknown): WireRequest => {
  assert_wire_id(id)
  assert_method(method)
  return params === undefined ? { kind: 'request', id, method } : { kind: 'request', id, method, params }
}

export const make_notification = (method: string, params?: unknown): WireNotification => {
  assert_method(method)
  return params === undefined ? { kind: 'notification', method } : { kind: 'notification', method, params }
}

export const make_response = (id: WireId, result: unknown): WireResultResponse => {
  assert_wire_id(id)
  if (result === undefined) throw new TypeError('result must not be undefined')
  return { kind: 'response', id, result }
}

export const make_ack = (id: WireId): WireResultResponse => {
  assert_wire_id(id)
  return { kind: 'response', id, result: null }
}

export const make_error_response = (id: WireId, code: number, message: string, data?: unknown): WireErrorResponse => {
  assert_wire_id(id)
  if (typeof code !== 'number') throw new TypeError('error code must be a number')
  if (!is_non_empty_string(message)) throw new TypeError('error message must be a non-empty string')
  return data === undefined
    ? { kind: 'response', id, error: { code, message } }
    : { kind: 'response', id, error: { code, message, data } }
}

const is_hello_params = (value: unknown): value is HelloParams => {
  if (!is_record(value)) return false
  return is_non_empty_string(value['client']) && typeof value['version'] === 'number'
}

export const negotiate_hello = (
  params: unknown,
  versions: { readonly bridge: string; readonly dsh: string },
): HelloOutcome => {
  if (!is_hello_params(params)) {
    return {
      ok: false,
      error: { code: ERROR_CODES.invalid_params, message: 'hello params must carry client and version' },
    }
  }
  if (!(SUPPORTED_WIRE_VERSIONS as readonly number[]).includes(params.version)) {
    return {
      ok: false,
      error: { code: ERROR_CODES.version_mismatch, message: `unsupported wire version ${params.version}` },
    }
  }
  return { ok: true, result: { bridge: versions.bridge, dsh: versions.dsh, version: WIRE_VERSION } }
}

export const is_interaction_respond_params = (value: unknown): value is InteractionRespondParams => {
  if (!is_record(value)) return false
  if (!is_non_empty_string(value['id'])) return false
  const outcome = value['outcome']
  if (
    outcome !== 'allowed-once' &&
    outcome !== 'rejected' &&
    outcome !== 'cancelled' &&
    outcome !== 'unavailable' &&
    outcome !== 'answered'
  )
    return false
  const answers = value['answers']
  if (outcome !== 'answered') return answers === undefined
  if (answers === undefined || !Array.isArray(answers)) return false
  return answers.every((answer) => {
    if (!is_record(answer)) return false
    if (!is_non_empty_string(answer['questionId'])) return false
    if (!Array.isArray(answer['selected'])) return false
    if (!(answer['selected'] as readonly unknown[]).every((label) => typeof label === 'string')) return false
    return answer['custom'] === undefined || typeof answer['custom'] === 'string'
  })
}

const is_transcript_base = (value: Record<string, unknown>): boolean =>
  is_non_empty_string(value['id']) && Number.isInteger(value['seq']) && typeof value['text'] === 'string'

export const is_transcript_item = (value: unknown): value is TranscriptItem => {
  if (!is_record(value) || !is_transcript_base(value)) return false
  switch (value['kind']) {
    case 'user':
      return true
    case 'agent':
      return true
    case 'assistant':
      return (
        typeof value['streaming'] === 'boolean' &&
        (value['turnEndedAt'] === undefined || Number.isSafeInteger(value['turnEndedAt']))
      )
    case 'thinking':
      return typeof value['streaming'] === 'boolean'
    case 'tool':
      return (
        is_non_empty_string(value['name']) &&
        (value['status'] === 'running' || value['status'] === 'done' || value['status'] === 'error') &&
        typeof value['args'] === 'string' &&
        (value['title'] === undefined || typeof value['title'] === 'string')
      )
    case 'notice':
      return value['level'] === 'info' || value['level'] === 'warn' || value['level'] === 'error'
    default:
      return false
  }
}

export const is_items_change = (value: unknown): value is ItemsChange => {
  if (!is_record(value) || !Array.isArray(value['items'])) return false
  if (value['kind'] === 'patch') {
    const from = value['from']
    if (typeof from !== 'number' || !Number.isInteger(from) || from < 0) return false
  } else if (value['kind'] !== 'append' && value['kind'] !== 'replace') {
    return false
  }
  return (value['items'] as readonly unknown[]).every(is_transcript_item)
}
