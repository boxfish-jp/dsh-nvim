import { deriveEventMessage, isAppendSurfaceEvent, isReplacementSurfaceEvent } from '@deepseek-ai/dsh-session'
import type {
  AssistantLiveChunkEvent,
  SessionEventChange,
  SessionEventLikeEntry,
} from '@deepseek-ai/dsh-api-session-controller/client'
import type { SessionEvent } from '@deepseek-ai/dsh-session/types'
import type { ContentBlock, StreamChunk } from '@deepseek-ai/dsh-llm'
import type { FileAttachmentRef, ImageAttachmentRef } from '@deepseek-ai/dsh-attachment'
import { is_record, type ItemsChange, type TranscriptItem, type TranscriptToolItem } from '../wire/protocol.ts'

const image_label = (ref: ImageAttachmentRef): string => {
  const raw = ref.name?.replace(/\s+/gu, ' ').replace(/\]/gu, '\\]').trim() ?? ''
  const name = raw === '' ? 'attachment' : raw
  return `[Image: ${name} (${String(ref.width)}×${String(ref.height)}, ${String(ref.bytes)} bytes)]`
}

const file_label = (ref: FileAttachmentRef): string => {
  const raw = ref.name.replace(/\s+/gu, ' ').replace(/\]/gu, '\\]').trim()
  const name = raw === '' ? 'attachment' : raw
  return `[File: ${name} (${String(ref.bytes)} bytes)]`
}

const text_of_blocks = (blocks: readonly ContentBlock[]): string => {
  const parts: string[] = []
  for (const block of blocks) {
    switch (block.type) {
      case 'text':
        if (block.text !== '') parts.push(block.text)
        break
      case 'image':
        parts.push(image_label(block.attachment))
        break
      case 'file':
        parts.push(file_label(block.attachment))
        break
      default:
        break
    }
  }
  return parts.join('\n\n')
}

type LiveReasoningBlock = {
  text: string
  closed: string | undefined
}

const error_text = (reason: string | undefined): string =>
  reason === undefined || reason === '' ? '' : `Error: ${reason}`

const tool_title_of = (args: string): string | undefined => {
  let parsed: unknown
  try {
    parsed = JSON.parse(args)
  } catch {
    return undefined
  }
  if (!is_record(parsed)) return undefined
  const description = parsed['description']
  if (typeof description !== 'string') return undefined
  const title = description
    .replace(/\p{Cc}/gu, ' ')
    .replace(/\s+/gu, ' ')
    .trim()
  return title === '' ? undefined : title
}

type ToolIndex = Map<string, number>

type LiveTool = {
  name: string
  args: string
  seq: number
}

type LiveAttempt = {
  seq: number
  turn: number
  step: number
  text: string
  reasoning: Map<number, LiveReasoningBlock>
  reasoningOrder: number[]
  reasoningSeq: number | undefined
  tools: Map<string, LiveTool>
}

const live_reasoning_text = (attempt: LiveAttempt): string => {
  const parts: string[] = []
  for (const index of attempt.reasoningOrder) {
    const block = attempt.reasoning.get(index)
    if (block === undefined) continue
    const text = block.closed ?? block.text
    if (text.trim() !== '') parts.push(text)
  }
  return parts.join('\n\n')
}

const fold_live_chunk = (live: Map<string, LiveAttempt>, event: AssistantLiveChunkEvent): void => {
  const id = String(event.data.attemptId)
  let attempt = live.get(id)
  if (attempt === undefined) {
    attempt = {
      seq: event.seq,
      turn: event.data.turn,
      step: event.data.step,
      text: '',
      reasoning: new Map(),
      reasoningOrder: [],
      reasoningSeq: undefined,
      tools: new Map(),
    }
    live.set(id, attempt)
  }
  const chunk: StreamChunk = event.data.chunk
  switch (chunk.type) {
    case 'text-delta':
      attempt.text += chunk.text
      break
    case 'reasoning-delta': {
      const existing = attempt.reasoning.get(chunk.index)
      if (existing !== undefined && existing.closed !== undefined) break
      const block = existing ?? { text: '', closed: undefined }
      if (existing === undefined) {
        attempt.reasoning.set(chunk.index, block)
        attempt.reasoningOrder.push(chunk.index)
      }
      block.text += chunk.text
      attempt.reasoningSeq = attempt.reasoningSeq ?? event.seq
      break
    }
    case 'tool-call-delta': {
      const key = String(chunk.id)
      const tool = attempt.tools.get(key) ?? { name: '', args: '', seq: event.seq }
      tool.args += chunk.argumentsDelta
      if (chunk.name !== undefined && chunk.name !== '') tool.name = chunk.name
      attempt.tools.set(key, tool)
      break
    }
    case 'block-end':
      if (chunk.block.type === 'tool-call') {
        attempt.tools.set(String(chunk.block.id), {
          name: chunk.block.name,
          args: chunk.block.arguments,
          seq: event.seq,
        })
      } else if (chunk.block.type === 'reasoning') {
        let block = attempt.reasoning.get(chunk.index)
        if (block === undefined) {
          block = { text: '', closed: undefined }
          attempt.reasoning.set(chunk.index, block)
          attempt.reasoningOrder.push(chunk.index)
        }
        if (block.closed === undefined) block.closed = chunk.block.text
        attempt.reasoningSeq = attempt.reasoningSeq ?? event.seq
      }
      break
    default:
      break
  }
}

const notice_item = (seq: number, level: 'info' | 'warn' | 'error', text: string): TranscriptItem => ({
  kind: 'notice',
  id: `e${String(seq)}`,
  seq,
  level,
  text,
})

const last_turn_start_before = (
  entries: readonly SessionEventLikeEntry[],
  before: number,
): { turn: number; seq: number } | undefined => {
  for (let index = before - 1; index >= 0; index -= 1) {
    const entry = entries[index]
    if (entry === undefined || entry.type !== 'event') continue
    const event = entry.event
    if (event.type === 'turn/start') return { turn: event.data.turn, seq: event.seq }
  }
  return undefined
}

type ProjectionState = {
  items: TranscriptItem[]
  tools: ToolIndex
  command_names: Map<string, string>
  durable_thinking_steps: Set<string>
  live: Map<string, LiveAttempt>
}

const new_projection_state = (): ProjectionState => ({
  items: [],
  tools: new Map(),
  command_names: new Map(),
  durable_thinking_steps: new Set(),
  live: new Map(),
})

const fold_entries = (state: ProjectionState, entries: readonly SessionEventLikeEntry[], from: number): void => {
  const { items, tools, command_names, durable_thinking_steps, live } = state
  for (let index = from; index < entries.length; index += 1) {
    const entry = entries[index]
    if (entry === undefined) continue
    if (entry.type === 'transient') {
      fold_live_chunk(live, entry.event)
      continue
    }
    const event: SessionEvent = entry.event
    switch (event.type) {
      case 'user/message': {
        if (isReplacementSurfaceEvent(event)) {
          items.push(notice_item(event.seq, 'info', 'context compacted'))
          break
        }
        if (!isAppendSurfaceEvent(event)) break
        const message = deriveEventMessage(event)
        if (message === null || message.role !== 'user') break
        const text = text_of_blocks(message.content)
        if (text.trim() === '') break
        if (message.source.kind === 'user') {
          items.push({ kind: 'user', id: `e${String(event.seq)}`, seq: event.seq, text })
        } else {
          items.push({ kind: 'agent', id: `e${String(event.seq)}`, seq: event.seq, text })
        }
        break
      }
      case 'assistant/message': {
        if (isReplacementSurfaceEvent(event)) {
          items.push(notice_item(event.seq, 'info', 'context compacted'))
          break
        }
        if (!isAppendSurfaceEvent(event)) break
        const message = deriveEventMessage(event)
        if (message === null || message.role !== 'assistant') break
        const text = text_of_blocks(message.content)
        const thinks: TranscriptItem[] = []
        let reasoning_ordinal = 0
        for (const block of message.content) {
          if (block.type !== 'reasoning') continue
          const ordinal = reasoning_ordinal
          reasoning_ordinal += 1
          if (block.text.trim() === '') continue
          thinks.push({
            kind: 'thinking',
            id: `e${String(event.seq)}:thinking:${String(ordinal)}`,
            seq: event.seq,
            text: block.text,
            streaming: false,
          })
        }
        if (text.trim() === '' && thinks.length === 0) break
        if (thinks.length > 0) {
          durable_thinking_steps.add(`${String(event.data.turn)}:${String(event.data.step)}`)
          items.push(...thinks)
        }
        if (text.trim() !== '') {
          items.push({
            kind: 'assistant',
            id: `e${String(event.seq)}`,
            seq: event.seq,
            text,
            streaming: false,
          })
        }
        break
      }
      case 'tool/call': {
        const call_id = event.data.callId
        const at = tools.get(call_id)
        if (at === undefined) {
          tools.set(call_id, items.length)
          const title = tool_title_of(event.data.arguments)
          items.push({
            kind: 'tool',
            id: `tool:${call_id}`,
            seq: event.seq,
            name: event.data.name,
            status: 'running',
            args: event.data.arguments,
            text: event.data.arguments,
            ...(title === undefined ? {} : { title }),
          })
        } else {
          const row = items[at]
          if (row !== undefined && row.kind === 'tool' && row.status === 'running') {
            const title = tool_title_of(event.data.arguments)
            const updated: TranscriptToolItem = {
              kind: 'tool',
              id: row.id,
              seq: row.seq,
              name: event.data.name,
              status: row.status,
              args: event.data.arguments,
              text: event.data.arguments,
              ...(title === undefined ? {} : { title }),
            }
            items[at] = updated
          }
        }
        break
      }
      case 'tool/result': {
        if (isReplacementSurfaceEvent(event)) {
          items.push(notice_item(event.seq, 'info', 'context compacted'))
          break
        }
        if (!isAppendSurfaceEvent(event)) break
        const message = deriveEventMessage(event)
        if (message === null || message.role !== 'tool') break
        const call_id = message.toolCallId
        const text = text_of_blocks(message.content)
        const reason = error_text(event.data.error?.reason)
        const body = text !== '' && reason !== '' ? `${text}\n\n${reason}` : `${text}${reason}`
        const status = message.isError === true ? 'error' : 'done'
        const at = tools.get(call_id)
        if (at === undefined) {
          tools.set(call_id, items.length)
          items.push({
            kind: 'tool',
            id: `tool:${call_id}`,
            seq: event.seq,
            name: 'unknown',
            status,
            args: '',
            text: body,
          })
        } else {
          const row = items[at]
          if (row !== undefined && row.kind === 'tool') {
            items[at] = { ...row, status, text: body }
          }
        }
        break
      }
      case 'assistant/attempt': {
        items.push(notice_item(event.seq, 'info', `model retried (step ${String(event.data.step)})`))
        break
      }
      case 'command/run': {
        command_names.set(String(event.data.commandId), event.data.name)
        break
      }
      case 'command/done': {
        const command_id = String(event.data.commandId)
        const name = command_names.get(command_id)
        command_names.delete(command_id)
        const text = event.data.text
        const body = text === undefined || text === '' ? event.data.kind : text
        items.push(
          notice_item(
            event.seq,
            event.data.kind === 'error' ? 'error' : 'info',
            name === undefined ? body : `/${name}: ${body}`,
          ),
        )
        break
      }
      case 'turn/end': {
        const last = items[items.length - 1]
        if (last !== undefined && last.kind === 'assistant') {
          const started = last_turn_start_before(entries, index)
          if (started === undefined || (started.turn === event.data.turn && last.seq > started.seq)) {
            items[items.length - 1] = { ...last, turnEndedAt: event.time }
          }
        }
        const reason = event.data.reason
        if (reason.kind === 'aborted') {
          items.push(notice_item(event.seq, 'warn', 'turn interrupted'))
        } else if (reason.kind === 'error') {
          const detail = reason.error.message
          items.push(notice_item(event.seq, 'error', detail === '' ? 'turn failed' : `turn failed: ${detail}`))
        }
        break
      }
      default: {
        if (isReplacementSurfaceEvent(event)) {
          items.push(notice_item(event.seq, 'info', 'context compacted'))
        }
        break
      }
    }
  }
}

const project_items = (state: ProjectionState): TranscriptItem[] => {
  const { items, live, durable_thinking_steps } = state
  const live_rows: TranscriptItem[] = []
  for (const [attempt_id, attempt] of live) {
    const reasoning_text = live_reasoning_text(attempt)
    const step_key = `${String(attempt.turn)}:${String(attempt.step)}`
    if (reasoning_text !== '' && !durable_thinking_steps.has(step_key)) {
      live_rows.push({
        kind: 'thinking',
        id: `live-thinking:${attempt_id}`,
        seq: attempt.reasoningSeq ?? attempt.seq,
        text: reasoning_text,
        streaming: true,
      })
    }
    if (attempt.text !== '') {
      live_rows.push({
        kind: 'assistant',
        id: `live:${attempt_id}`,
        seq: attempt.seq,
        text: attempt.text,
        streaming: true,
      })
    }
    for (const [call_id, tool] of attempt.tools) {
      const title = tool_title_of(tool.args)
      live_rows.push({
        kind: 'tool',
        id: `live:${attempt_id}:${call_id}`,
        seq: tool.seq,
        name: tool.name,
        status: 'running',
        args: tool.args,
        text: tool.args,
        ...(title === undefined ? {} : { title }),
      })
    }
  }
  live_rows.sort((left, right) => left.seq - right.seq)
  const merged: TranscriptItem[] = []
  let live_at = 0
  for (const item of items) {
    while (live_at < live_rows.length) {
      const live_row = live_rows[live_at]
      if (live_row === undefined || live_row.seq >= item.seq) break
      merged.push(live_row)
      live_at += 1
    }
    merged.push(item)
  }
  while (live_at < live_rows.length) {
    const live_row = live_rows[live_at]
    if (live_row === undefined) break
    merged.push(live_row)
    live_at += 1
  }
  return merged
}

export const project_entries = (entries: readonly SessionEventLikeEntry[]): TranscriptItem[] => {
  const state = new_projection_state()
  fold_entries(state, entries, 0)
  return project_items(state)
}

export type ProjectionInput = {
  readonly entries: readonly SessionEventLikeEntry[]
  readonly change: SessionEventChange
  readonly revision: number
}

export type TranscriptProjector = {
  readonly push: (input: ProjectionInput) => void
  readonly items: () => readonly TranscriptItem[]
}

export const create_projector = (): TranscriptProjector => {
  let state = new_projection_state()
  let processed = 0
  let last: { readonly revision: number; readonly entries: readonly SessionEventLikeEntry[] } | undefined
  let cached_items: readonly TranscriptItem[] | undefined
  const push = ({ entries, change, revision }: ProjectionInput): void => {
    if (last !== undefined && revision === last.revision && entries === last.entries) return
    const continues = last !== undefined && revision === last.revision + 1
    const appended = continues && change.kind === 'append' && entries.length === processed + change.entries.length
    if (!appended) {
      state = new_projection_state()
      processed = 0
    }
    const before = processed
    fold_entries(state, entries, processed)
    processed = entries.length
    last = { revision, entries }
    if (!appended || processed !== before) cached_items = undefined
  }
  const items = (): readonly TranscriptItem[] => (cached_items ??= project_items(state))
  return { push, items }
}

const same_item = (left: TranscriptItem, right: TranscriptItem): boolean =>
  left === right || JSON.stringify(left) === JSON.stringify(right)

export const diff_items = (previous: readonly TranscriptItem[], next: readonly TranscriptItem[]): ItemsChange => {
  let shared = 0
  while (shared < previous.length && shared < next.length) {
    const left = previous[shared]
    const right = next[shared]
    if (left === undefined || right === undefined || !same_item(left, right)) break
    shared += 1
  }
  if (shared === previous.length) return { kind: 'append', items: next.slice(shared) }
  if (shared === 0) return { kind: 'replace', items: [...next] }
  return { kind: 'patch', from: shared, items: next.slice(shared) }
}
