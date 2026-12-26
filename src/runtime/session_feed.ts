import type { SessionEventChange, SessionEventLikeEntry } from '@deepseek-ai/dsh-api-session-controller/client'
import type { TokenUsage } from '@deepseek-ai/dsh-llm'
import { create_projector, diff_items } from '../view/transcript.ts'
import type {
  ItemsChange,
  SessionItemsParams,
  SessionMetricsView,
  SessionStateView,
  SessionStatus,
  TranscriptItem,
} from '../wire/protocol.ts'

export type SessionFeedSnapshot = {
  readonly entries: readonly SessionEventLikeEntry[]
  readonly hasMore: boolean
  readonly revision: number
  readonly change: SessionEventChange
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

const prompt_tokens_of = (usage: TokenUsage): number =>
  usage.inputTokens + (usage.cacheReadTokens ?? 0) + (usage.cacheWriteTokens ?? 0)

export type ContextWindowProbe =
  | { readonly kind: 'absent' }
  | { readonly kind: 'unknown' }
  | { readonly kind: 'known'; readonly value: number }

export const context_window_probe = (entries: readonly SessionEventLikeEntry[]): ContextWindowProbe => {
  let probe: ContextWindowProbe = { kind: 'absent' }
  for (const entry of entries) {
    if (entry.type === 'transient') continue
    const event = entry.event
    if (event.type !== 'request/context') continue
    probe =
      event.data.contextWindow === undefined ? { kind: 'unknown' } : { kind: 'known', value: event.data.contextWindow }
  }
  return probe
}

export const window_metrics = (entries: readonly SessionEventLikeEntry[]): SessionMetricsView | undefined => {
  let step_started_at: number | undefined
  let promptTokens: number | undefined
  let tokensPerSecond: number | undefined
  for (const entry of entries) {
    if (entry.type === 'transient') continue
    const event = entry.event
    if (event.type === 'step/start') {
      step_started_at = event.time
    } else if (event.type === 'assistant/message') {
      const usage = event.data.usage
      if (usage === undefined) continue
      promptTokens = prompt_tokens_of(usage)
      const elapsed = step_started_at === undefined ? undefined : event.time - step_started_at
      tokensPerSecond = elapsed === undefined || elapsed <= 0 ? undefined : usage.outputTokens / (elapsed / 1000)
    }
  }
  const probe = context_window_probe(entries)
  const contextWindow = probe.kind === 'known' ? probe.value : undefined
  if (promptTokens === undefined && contextWindow === undefined && tokensPerSecond === undefined) return undefined
  return {
    ...(promptTokens === undefined ? {} : { promptTokens }),
    ...(contextWindow === undefined ? {} : { contextWindow }),
    ...(tokensPerSecond === undefined ? {} : { tokensPerSecond }),
  }
}

const same_metrics = (left: SessionMetricsView | undefined, right: SessionMetricsView | undefined): boolean =>
  left === right ||
  (left !== undefined &&
    right !== undefined &&
    left.promptTokens === right.promptTokens &&
    left.contextWindow === right.contextWindow &&
    left.tokensPerSecond === right.tokensPerSecond)

const same_state = (left: SessionStateView, right: SessionStateView): boolean =>
  left.status === right.status &&
  left.hasMore === right.hasMore &&
  left.turnStartedAt === right.turnStartedAt &&
  same_metrics(left.metrics, right.metrics)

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
  const projector = create_projector()
  const project = (snapshot: SessionFeedSnapshot): readonly TranscriptItem[] => {
    projector.push(snapshot)
    return projector.items()
  }
  const state_of = (snapshot: SessionFeedSnapshot): SessionStateView => {
    const turn = window_turn_state(snapshot.entries)
    const started_at = turn_started_at(turn, previous_state, now)
    const metrics = window_metrics(snapshot.entries)
    return {
      sessionId: session_id,
      status: turn.status,
      hasMore: snapshot.hasMore,
      revision: snapshot.revision,
      ...(started_at === undefined ? {} : { turnStartedAt: started_at }),
      ...(metrics === undefined ? {} : { metrics }),
    }
  }
  const read = (): SessionFeedRead => {
    const snapshot = source.getSnapshot()
    previous = project(snapshot)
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
    const next = project(snapshot)
    const change: ItemsChange =
      previous === undefined ? { kind: 'append', items: [...next] } : diff_items(previous, next)
    previous = next
    if (!(change.kind === 'append' && change.items.length === 0)) {
      sinks.items({ sessionId: session_id, revision: snapshot.revision, change })
    }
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
