import {
  deriveEventMessage,
  isAppendSurfaceEvent,
  isReplacementSurfaceEvent,
} from '@deepseek-ai/dsh-session/surface';
import type {
  AssistantLiveChunkEvent,
  SessionEventLikeEntry,
} from '@deepseek-ai/dsh-api-session-controller/client';
import type { SessionEvent } from '@deepseek-ai/dsh-session/types';
import type { ContentBlock, StreamChunk } from '@deepseek-ai/dsh-llm';
import type {
  FileAttachmentRef,
  ImageAttachmentRef,
} from '@deepseek-ai/dsh-attachment';
import type {
  ItemsChange,
  TranscriptItem,
} from '../wire/protocol.ts';

const image_label = (ref: ImageAttachmentRef): string => {
  const raw = ref.name?.replace(/\s+/gu, ' ').replace(/\]/gu, '\\]').trim() ?? '';
  const name = raw === '' ? 'attachment' : raw;
  return `[Image: ${name} (${String(ref.width)}×${String(ref.height)}, ${String(ref.bytes)} bytes)]`;
};

const file_label = (ref: FileAttachmentRef): string => {
  const raw = ref.name.replace(/\s+/gu, ' ').replace(/\]/gu, '\\]').trim();
  const name = raw === '' ? 'attachment' : raw;
  return `[File: ${name} (${String(ref.bytes)} bytes)]`;
};

const text_of_blocks = (blocks: readonly ContentBlock[]): string => {
  const parts: string[] = [];
  for (const block of blocks) {
    switch (block.type) {
      case 'text':
        if (block.text !== '') parts.push(block.text);
        break;
      case 'image':
        parts.push(image_label(block.attachment));
        break;
      case 'file':
        parts.push(file_label(block.attachment));
        break;
      default:
        break;
    }
  }
  return parts.join('\n\n');
};

const error_text = (reason: string | undefined): string =>
  reason === undefined || reason === '' ? '' : `Error: ${reason}`;

type ToolIndex = Map<string, number>;

type LiveTool = {
  name: string;
  args: string;
  seq: number;
};

type LiveAttempt = {
  seq: number;
  text: string;
  tools: Map<string, LiveTool>;
};

const fold_live_chunk = (
  live: Map<string, LiveAttempt>,
  order: string[],
  event: AssistantLiveChunkEvent,
): void => {
  const id = String(event.data.attemptId);
  let attempt = live.get(id);
  if (attempt === undefined) {
    attempt = { seq: event.seq, text: '', tools: new Map() };
    live.set(id, attempt);
    order.push(id);
  }
  const chunk: StreamChunk = event.data.chunk;
  switch (chunk.type) {
    case 'text-delta':
      attempt.text += chunk.text;
      break;
    case 'reasoning-delta':
      break;
    case 'tool-call-delta': {
      const key = String(chunk.id);
      const tool = attempt.tools.get(key) ?? { name: '', args: '', seq: event.seq };
      tool.args += chunk.argumentsDelta;
      if (chunk.name !== undefined && chunk.name !== '') tool.name = chunk.name;
      attempt.tools.set(key, tool);
      break;
    }
    case 'block-end':
      if (chunk.block.type === 'tool-call') {
        attempt.tools.set(String(chunk.block.id), {
          name: chunk.block.name,
          args: chunk.block.arguments,
          seq: event.seq,
        });
      }
      break;
    default:
      break;
  }
};

const notice_item = (seq: number, level: 'info' | 'warn' | 'error', text: string): TranscriptItem => ({
  kind: 'notice',
  id: `e${String(seq)}`,
  seq,
  level,
  text,
});

export const project_entries = (entries: readonly SessionEventLikeEntry[]): TranscriptItem[] => {
  const items: TranscriptItem[] = [];
  const tools: ToolIndex = new Map();
  const live = new Map<string, LiveAttempt>();
  const live_order: string[] = [];
  for (const entry of entries) {
    if (entry.type === 'transient') {
      fold_live_chunk(live, live_order, entry.event);
      continue;
    }
    const event: SessionEvent = entry.event;
    switch (event.type) {
      case 'user/message': {
        if (isReplacementSurfaceEvent(event)) {
          items.push(notice_item(event.seq, 'info', 'context compacted'));
          break;
        }
        if (!isAppendSurfaceEvent(event)) break;
        const message = deriveEventMessage(event);
        if (message === null || message.role !== 'user') break;
        if (message.source.kind !== 'user') break;
        const text = text_of_blocks(message.content);
        if (text.trim() === '') break;
        items.push({ kind: 'user', id: `e${String(event.seq)}`, seq: event.seq, text });
        break;
      }
      case 'assistant/message': {
        if (isReplacementSurfaceEvent(event)) {
          items.push(notice_item(event.seq, 'info', 'context compacted'));
          break;
        }
        if (!isAppendSurfaceEvent(event)) break;
        const message = deriveEventMessage(event);
        if (message === null || message.role !== 'assistant') break;
        const text = text_of_blocks(message.content);
        if (text.trim() === '') break;
        items.push({
          kind: 'assistant',
          id: `e${String(event.seq)}`,
          seq: event.seq,
          text,
          streaming: false,
        });
        break;
      }
      case 'tool/call': {
        const call_id = event.data.callId;
        const at = tools.get(call_id);
        if (at === undefined) {
          tools.set(call_id, items.length);
          items.push({
            kind: 'tool',
            id: `tool:${call_id}`,
            seq: event.seq,
            name: event.data.name,
            status: 'running',
            text: event.data.arguments,
          });
        } else {
          const row = items[at];
          if (row !== undefined && row.kind === 'tool' && row.status === 'running') {
            items[at] = { ...row, name: event.data.name, text: event.data.arguments };
          }
        }
        break;
      }
      case 'tool/result': {
        if (isReplacementSurfaceEvent(event)) {
          items.push(notice_item(event.seq, 'info', 'context compacted'));
          break;
        }
        if (!isAppendSurfaceEvent(event)) break;
        const message = deriveEventMessage(event);
        if (message === null || message.role !== 'tool') break;
        const call_id = message.toolCallId;
        const text = text_of_blocks(message.content);
        const reason = error_text(event.data.error?.reason);
        const body = text !== '' && reason !== '' ? `${text}\n\n${reason}` : `${text}${reason}`;
        const status = message.isError === true ? 'error' : 'done';
        const at = tools.get(call_id);
        if (at === undefined) {
          tools.set(call_id, items.length);
          items.push({
            kind: 'tool',
            id: `tool:${call_id}`,
            seq: event.seq,
            name: 'unknown',
            status,
            text: body,
          });
        } else {
          const row = items[at];
          if (row !== undefined && row.kind === 'tool') {
            items[at] = { ...row, status, text: body };
          }
        }
        break;
      }
      case 'assistant/attempt': {
        items.push(notice_item(event.seq, 'info', `model retried (step ${String(event.data.step)})`));
        break;
      }
      case 'turn/end': {
        const reason = event.data.reason;
        if (reason.kind === 'aborted') {
          items.push(notice_item(event.seq, 'warn', 'turn interrupted'));
        } else if (reason.kind === 'error') {
          const detail = reason.error.message;
          items.push(notice_item(
            event.seq,
            'error',
            detail === '' ? 'turn failed' : `turn failed: ${detail}`,
          ));
        }
        break;
      }
      default: {
        if (isReplacementSurfaceEvent(event)) {
          items.push(notice_item(event.seq, 'info', 'context compacted'));
        }
        break;
      }
    }
  }
  const live_rows: TranscriptItem[] = [];
  for (const attempt_id of live_order) {
    const attempt = live.get(attempt_id);
    if (attempt === undefined) continue;
    if (attempt.text !== '') {
      live_rows.push({
        kind: 'assistant',
        id: `live:${attempt_id}`,
        seq: attempt.seq,
        text: attempt.text,
        streaming: true,
      });
    }
    for (const [call_id, tool] of attempt.tools) {
      live_rows.push({
        kind: 'tool',
        id: `live:${attempt_id}:${call_id}`,
        seq: tool.seq,
        name: tool.name,
        status: 'running',
        text: tool.args,
      });
    }
  }
  const merged: TranscriptItem[] = [];
  let live_at = 0;
  for (const item of items) {
    while (live_at < live_rows.length) {
      const live_row = live_rows[live_at];
      if (live_row === undefined || live_row.seq >= item.seq) break;
      merged.push(live_row);
      live_at += 1;
    }
    merged.push(item);
  }
  while (live_at < live_rows.length) {
    const live_row = live_rows[live_at];
    if (live_row === undefined) break;
    merged.push(live_row);
    live_at += 1;
  }
  return merged;
};

const same_item = (left: TranscriptItem, right: TranscriptItem): boolean =>
  JSON.stringify(left) === JSON.stringify(right);

export const diff_items = (
  previous: readonly TranscriptItem[],
  next: readonly TranscriptItem[],
): ItemsChange => {
  let shared = 0;
  while (shared < previous.length && shared < next.length) {
    const left = previous[shared];
    const right = next[shared];
    if (left === undefined || right === undefined || !same_item(left, right)) break;
    shared += 1;
  }
  if (shared === previous.length) return { kind: 'append', items: next.slice(shared) };
  return { kind: 'replace', items: [...next] };
};
