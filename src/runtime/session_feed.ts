import type { SessionEventLikeEntry } from '@deepseek-ai/dsh-api-session-controller/client'
import type {
  ItemsChange,
  SessionItemsParams,
  SessionStateView,
  SessionStatus,
  TranscriptItem,
} from '../wire/protocol.ts'
import { diff_items, project_entries } from '../view/transcript.ts'

export type SessionFeedSnapshot = {
  readonly entries: readonly SessionEventLikeEntry[]
  readonly hasMore: boolean
  readonly revision: number
}

export type SessionEventFeed = {
  readonly getSnapshot: () => SessionFeedSnapshot
  readonly subscribe: (listener: () => void) => () => void
}

export type ItemsSink = (params: SessionItemsParams) => void

export type StateSink = (state: SessionStateView) => void

export type SessionSinks = {
  readonly items: ItemsSink
  readonly state: StateSink
}

export type SessionFeedRead = {
  readonly items: readonly TranscriptItem[]
  readonly revision: number
  readonly hasMore: boolean
  readonly state: SessionStateView
}

export type SessionFeed = {
  readonly read: () => SessionFeedRead
  readonly dispose: () => void
}

export type WindowTurnState =
  | { readonly status: 'busy'; readonly startedAt?: number }
  | { readonly status: 'idle' | 'error' }

export const window_turn_state = (entries: readonly SessionEventLikeEntry[]): WindowTurnState => {
  const open = new Map<number, number | undefined>()
  let failed = false
  for (const entry of entries) {
    if (entry.type === 'transient') {
      if (!open.has(entry.event.data.turn)) open.set(entry.event.data.turn, undefined)
      continue
    }
    const event = entry.event
    if (event.type === 'turn/start') {
      open.set(event.data.turn, event.time)
    } else if (event.type === 'turn/end') {
      open.delete(event.data.turn)
      if (event.data.reason.kind === 'error') failed = true
    }
  }
  if (open.size > 0) {
    const started = [...open.values()].filter((time): time is number => time !== undefined)
    return { status: 'busy', ...(started.length === 0 ? {} : { startedAt: Math.max(...started) }) }
  }
  return { status: failed ? 'error' : 'idle' }
}

export const window_status = (entries: readonly SessionEventLikeEntry[]): SessionStatus =>
  window_turn_state(entries).status

const same_state = (left: SessionStateView, right: SessionStateView): boolean =>
  left.status === right.status && left.hasMore === right.hasMore && left.turnStartedAt === right.turnStartedAt

export type TurnClock = () => number

const turn_started_at = (
  turn: WindowTurnState,
  previous: SessionStateView | undefined,
  now: TurnClock,
): number | undefined => {
  if (turn.status !== 'busy') return undefined
  if (turn.startedAt !== undefined) return turn.startedAt
  if (previous !== undefined && previous.status === 'busy') return previous.turnStartedAt ?? now()
  return now()
}

export const create_session_feed = (
  session_id: string,
  source: SessionEventFeed,
  sinks: SessionSinks,
  now: TurnClock = Date.now,
): SessionFeed => {
  let previous: readonly TranscriptItem[] | undefined
  let previous_state: SessionStateView | undefined
  const state_of = (snapshot: SessionFeedSnapshot): SessionStateView => {
    const turn = window_turn_state(snapshot.entries)
    const started_at = turn_started_at(turn, previous_state, now)
    return {
      sessionId: session_id,
      status: turn.status,
      hasMore: snapshot.hasMore,
      revision: snapshot.revision,
      ...(started_at === undefined ? {} : { turnStartedAt: started_at }),
    }
  }
  const read = (): SessionFeedRead => {
    const snapshot = source.getSnapshot()
    previous = project_entries(snapshot.entries)
    previous_state = state_of(snapshot)
    return {
      items: previous,
      revision: snapshot.revision,
      hasMore: snapshot.hasMore,
      state: previous_state,
    }
  }
  const unsubscribe = source.subscribe(() => {
    const snapshot = source.getSnapshot()
    const next = project_entries(snapshot.entries)
    const change: ItemsChange =
      previous === undefined ? { kind: 'append', items: [...next] } : diff_items(previous, next)
    previous = next
    sinks.items({ sessionId: session_id, revision: snapshot.revision, change })
    const next_state = state_of(snapshot)
    if (previous_state === undefined || !same_state(previous_state, next_state)) {
      sinks.state(next_state)
    }
    previous_state = next_state
  })
  return {
    read,
    dispose: (): void => {
      unsubscribe()
    },
  }
}
