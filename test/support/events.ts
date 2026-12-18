import type { AssistantLiveChunkEvent, SessionEventLikeEntry } from '@deepseek-ai/dsh-api-session-controller/client'
import { brandNumber } from '@deepseek-ai/dsh-brand'
import type { ContentBlock, StreamChunk, TokenUsage } from '@deepseek-ai/dsh-llm'
import { LlmAttemptId, MessageId, ToolCallId } from '@deepseek-ai/dsh-llm'
import type { SessionEvent, SessionSeq, SurfaceOp } from '@deepseek-ai/dsh-session/types'

export const seq_of = (n: number): SessionSeq => brandNumber<SessionSeq>(n)

export const durable = (event: SessionEvent): SessionEventLikeEntry => ({ type: 'event', event })

export const live_chunk = (
  seq: number,
  attempt: string,
  chunk: StreamChunk,
  turn = 0,
  step = 0,
): SessionEventLikeEntry => ({
  type: 'transient',
  event: {
    type: 'assistant/live-chunk',
    seq,
    time: seq,
    data: {
      attemptId: LlmAttemptId(attempt),
      turn,
      step,
      chunk,
    },
  } satisfies AssistantLiveChunkEvent,
})

export const text_block = (text: string): ContentBlock => ({ type: 'text', text })

export const replace_op = (pair: readonly [number, number] | undefined): SurfaceOp =>
  pair === undefined ? 'append' : { op: 'replace', startSeq: seq_of(pair[0]), endSeq: seq_of(pair[1]) }

export const user_event = (
  seq: number,
  text: string,
  human = true,
  replace?: readonly [number, number],
): SessionEvent => ({
  type: 'user/message',
  seq: seq_of(seq),
  time: seq,
  data: {
    role: 'user',
    id: MessageId(`m${String(seq)}`),
    content: [text_block(text)],
    source: human ? { kind: 'user' } : { kind: 'model', provider: 'p', model: 'm' },
  },
  surfaceOp: replace_op(replace),
})

export const tool_call_block = (id: string, name: string, args: string): ContentBlock => ({
  type: 'tool-call',
  id: ToolCallId(id),
  name,
  arguments: args,
})

export const assistant_event = (
  seq: number,
  blocks: readonly ContentBlock[],
  replace?: readonly [number, number],
  turn = 0,
  step = 0,
): SessionEvent => ({
  type: 'assistant/message',
  seq: seq_of(seq),
  time: seq,
  data: {
    turn,
    step,
    message: {
      role: 'assistant',
      id: MessageId(`m${String(seq)}`),
      content: [...blocks],
      source: { kind: 'model', provider: 'p', model: 'm' },
    },
    stream: [],
  },
  surfaceOp: replace_op(replace),
})

export const tool_call_event = (seq: number, call: string, name: string, args: string): SessionEvent => ({
  type: 'tool/call',
  seq: seq_of(seq),
  time: seq,
  data: { turn: 0, step: 0, callId: ToolCallId(call), name, arguments: args },
})

export const tool_result_event = (
  seq: number,
  call: string,
  text: string,
  failed = false,
  replace?: readonly [number, number],
  reason?: string,
): SessionEvent => ({
  type: 'tool/result',
  seq: seq_of(seq),
  time: seq,
  data: {
    turn: 0,
    step: 0,
    message: {
      role: 'tool',
      id: MessageId(`r${String(seq)}`),
      content: [text_block(text)],
      source: { kind: 'tool', callId: ToolCallId(call) },
      toolCallId: ToolCallId(call),
      ...(failed ? { isError: true } : {}),
    },
    ...(reason === undefined ? {} : { error: { name: 'error', code: 'error', reason } }),
  },
  surfaceOp: replace_op(replace),
})

export const turn_start = (seq: number, turn: number, time = seq): SessionEvent => ({
  type: 'turn/start',
  seq: seq_of(seq),
  time,
  data: { turn },
})

export const turn_end = (
  seq: number,
  turn: number,
  reason:
    | { kind: 'completed' }
    | { kind: 'blocked' }
    | { kind: 'aborted'; reason: { kind: 'user' } }
    | { kind: 'error'; error: { message: string; code: string } },
  time = seq,
): SessionEvent => ({
  type: 'turn/end',
  seq: seq_of(seq),
  time,
  data: { turn, reason },
})

export const attempt_event = (seq: number, step: number): SessionEvent => ({
  type: 'assistant/attempt',
  seq: seq_of(seq),
  time: seq,
  data: { turn: 0, step, stream: [] },
})

export const step_start = (seq: number, turn: number, step: number, time = seq): SessionEvent => ({
  type: 'step/start',
  seq: seq_of(seq),
  time,
  data: { turn, step },
})

export const assistant_usage_event = (
  seq: number,
  usage: TokenUsage,
  time = seq,
  turn = 0,
  step = 0,
  interrupted = false,
): SessionEvent => ({
  type: 'assistant/message',
  seq: seq_of(seq),
  time,
  data: {
    turn,
    step,
    message: {
      role: 'assistant',
      id: MessageId(`m${String(seq)}`),
      content: [text_block('ok')],
      source: { kind: 'model', provider: 'p', model: 'm' },
    },
    stream: [],
    usage,
    ...(interrupted ? { interrupted: true as const } : {}),
  },
  surfaceOp: 'append',
})

export const request_context_event = (seq: number, contextWindow: number | undefined, time = seq): SessionEvent => ({
  type: 'request/context',
  seq: seq_of(seq),
  time,
  data: { provider: 'p', model: 'm', ...(contextWindow === undefined ? {} : { contextWindow }) },
})
