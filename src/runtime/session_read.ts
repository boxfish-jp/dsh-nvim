import type {
  SessionReadAction,
  SessionReadFrame,
  SessionReadState,
} from '@deepseek-ai/dsh-client-ui-session-status/types'

export type SessionReadStream = AsyncIterable<SessionReadFrame> & { readonly dispose: () => void }

export type SessionReadRemote = {
  readonly follow: (signal?: AbortSignal) => SessionReadStream
  readonly mark: (sessionId: string, action: SessionReadAction) => Promise<void>
}

export type SessionUnreadParams =
  | { readonly type: 'baseline'; readonly unread: readonly string[] }
  | { readonly type: 'changed'; readonly sessionId: string; readonly unread: boolean }

export type SessionUnreadSink = (params: SessionUnreadParams) => void

export type SessionReadLog = (message: string) => void

export type SessionReadFollower = {
  readonly opened: (open: { readonly id: string }) => void
  readonly closed: (sessionId: string) => void
  readonly dispose: () => void
}

type ReadSubscription = {
  readonly stream: SessionReadStream
  readonly abort: AbortController
}

const MIN_RETRY_DELAY_MS = 1000
const MAX_RETRY_DELAY_MS = 30000

const message_of = (cause: unknown): string => (cause instanceof Error ? cause.message : String(cause))

const is_unread = (record: SessionReadState | undefined): boolean =>
  record !== undefined && (record.manualUnread || record.completedTurn > record.readTurn)

const has_new_turn = (record: SessionReadState | undefined): boolean =>
  record !== undefined && record.completedTurn > record.readTurn

export const create_session_read = (
  remote: SessionReadRemote,
  sink: SessionUnreadSink,
  log: SessionReadLog = () => {},
): SessionReadFollower => {
  const records = new Map<string, SessionReadState>()
  let openId: string | undefined
  let markedTurn: number | undefined
  let subscription: ReadSubscription | undefined
  let retryTimer: ReturnType<typeof setTimeout> | undefined
  let retryDelayMs = MIN_RETRY_DELAY_MS
  let loggedFailure: string | undefined
  let disposed = false

  const mark = (sessionId: string, action: SessionReadAction, on_failure: () => void): void => {
    const failed = (cause: unknown): void => {
      log(message_of(cause))
      on_failure()
    }
    try {
      void remote.mark(sessionId, action).catch(failed)
    } catch (cause) {
      failed(cause)
    }
  }

  const send_open_mark = (sessionId: string, type: 'read' | 'acknowledge', turn: number): void => {
    if (markedTurn !== undefined && turn <= markedTurn) return
    markedTurn = turn
    mark(sessionId, { type, throughTurn: turn }, () => {
      if (markedTurn === turn) markedTurn = undefined
    })
  }

  const mark_open_if_unread = (): void => {
    const sessionId = openId
    if (sessionId === undefined) return
    const record = records.get(sessionId)
    if (record === undefined || !is_unread(record)) return
    send_open_mark(sessionId, 'read', record.completedTurn)
  }

  const acknowledge_open = (): void => {
    const sessionId = openId
    if (sessionId === undefined) return
    const record = records.get(sessionId)
    if (record === undefined || !has_new_turn(record)) return
    send_open_mark(sessionId, 'acknowledge', record.completedTurn)
  }

  const shown_unread = (record: SessionReadState | undefined, sessionId: string): boolean =>
    is_unread(record) && !(sessionId === openId && record?.manualUnread !== true)

  const reset_retry = (): void => {
    retryDelayMs = MIN_RETRY_DELAY_MS
    loggedFailure = undefined
  }

  const report_failure = (message: string): void => {
    if (loggedFailure === message) return
    loggedFailure = message
    log(message)
  }

  const accept_frame = (frame: SessionReadFrame): void => {
    reset_retry()
    if (frame.type === 'baseline') {
      records.clear()
      for (const record of frame.items) records.set(record.sessionId, record)
      acknowledge_open()
      mark_open_if_unread()
      sink({
        type: 'baseline',
        unread: frame.items
          .filter((record) => shown_unread(record, record.sessionId))
          .map((record) => record.sessionId),
      })
      return
    }
    records.set(frame.state.sessionId, frame.state)
    acknowledge_open()
    sink({
      type: 'changed',
      sessionId: frame.state.sessionId,
      unread: shown_unread(frame.state, frame.state.sessionId),
    })
  }

  const schedule_subscribe = (): void => {
    if (disposed || retryTimer !== undefined) return
    retryTimer = setTimeout(() => {
      retryTimer = undefined
      subscribe()
    }, retryDelayMs)
    retryDelayMs = Math.min(retryDelayMs * 2, MAX_RETRY_DELAY_MS)
  }

  const stop = (): void => {
    subscription?.abort.abort()
    subscription?.stream.dispose()
    subscription = undefined
  }

  const subscribe = (): void => {
    if (disposed) return
    stop()
    const abort = new AbortController()
    let stream: SessionReadStream
    try {
      stream = remote.follow(abort.signal)
    } catch (cause) {
      report_failure(message_of(cause))
      schedule_subscribe()
      return
    }
    subscription = { stream, abort }
    void (async () => {
      try {
        for await (const frame of stream) {
          if (abort.signal.aborted || disposed) break
          accept_frame(frame)
        }
        if (abort.signal.aborted || disposed) return
        report_failure('session reading stream ended')
        schedule_subscribe()
      } catch (cause) {
        if (abort.signal.aborted || disposed) return
        report_failure(message_of(cause))
        schedule_subscribe()
      }
    })()
  }

  subscribe()

  return {
    opened: (next) => {
      if (disposed || openId === next.id) return
      openId = next.id
      markedTurn = undefined
      mark_open_if_unread()
    },
    closed: (sessionId) => {
      if (disposed || openId !== sessionId) return
      openId = undefined
      markedTurn = undefined
    },
    dispose: () => {
      if (disposed) return
      disposed = true
      if (retryTimer !== undefined) clearTimeout(retryTimer)
      retryTimer = undefined
      stop()
    },
  }
}
