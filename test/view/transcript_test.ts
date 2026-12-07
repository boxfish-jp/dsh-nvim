import { describe, it } from 'node:test';
import assert from 'node:assert/strict';
import { brandNumber } from '@deepseek-ai/dsh-brand';
import { LlmAttemptId, MessageId, ToolCallId } from '@deepseek-ai/dsh-llm/brand';
import { AttachmentId } from '@deepseek-ai/dsh-attachment';
import type { SessionEvent, SessionSeq, SurfaceOp } from '@deepseek-ai/dsh-session/types';
import type {
  AssistantLiveChunkEvent,
  SessionEventLikeEntry,
} from '@deepseek-ai/dsh-api-session-controller/client';
import type { ContentBlock, StreamChunk } from '@deepseek-ai/dsh-llm';
import { diff_items, project_entries } from '../../src/view/transcript.ts';
import type { TranscriptItem } from '../../src/wire/protocol.ts';
import { formatSessionMarkdown } from '@deepseek-ai/dsh-session-log-export';

const seq_of = (n: number): SessionSeq => brandNumber<SessionSeq>(n);

const durable = (event: SessionEvent): SessionEventLikeEntry => ({ type: 'event', event });

const live_chunk = (
  seq: number,
  attempt: string,
  chunk: StreamChunk,
): SessionEventLikeEntry => ({
  type: 'transient',
  event: {
    type: 'assistant/live-chunk',
    seq,
    time: seq,
    data: {
      attemptId: LlmAttemptId(attempt),
      turn: 0,
      step: 0,
      chunk,
    },
  } satisfies AssistantLiveChunkEvent,
});

const text_block = (text: string): ContentBlock => ({ type: 'text', text });

const replace_op = (pair: readonly [number, number] | undefined): SurfaceOp =>
  pair === undefined
    ? 'append'
    : { op: 'replace', startSeq: seq_of(pair[0]), endSeq: seq_of(pair[1]) };

const user_event = (seq: number, text: string, human = true, replace?: readonly [number, number]): SessionEvent => ({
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
});

const tool_call_block = (id: string, name: string, args: string): ContentBlock => ({
  type: 'tool-call',
  id: ToolCallId(id),
  name,
  arguments: args,
});

const assistant_event = (seq: number, blocks: readonly ContentBlock[], replace?: readonly [number, number]): SessionEvent => ({
  type: 'assistant/message',
  seq: seq_of(seq),
  time: seq,
  data: {
    turn: 0,
    step: 0,
    message: {
      role: 'assistant',
      id: MessageId(`m${String(seq)}`),
      content: [...blocks],
      source: { kind: 'model', provider: 'p', model: 'm' },
    },
    stream: [],
  },
  surfaceOp: replace_op(replace),
});

const tool_call_event = (seq: number, call: string, name: string, args: string): SessionEvent => ({
  type: 'tool/call',
  seq: seq_of(seq),
  time: seq,
  data: { turn: 0, step: 0, callId: ToolCallId(call), name, arguments: args },
});

const tool_result_event = (
  seq: number,
  call: string,
  text: string,
  failed = false,
  replace?: readonly [number, number],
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
  },
  surfaceOp: replace_op(replace),
});

const turn_start = (seq: number, turn: number): SessionEvent => ({
  type: 'turn/start',
  seq: seq_of(seq),
  time: seq,
  data: { turn },
});

const turn_end = (
  seq: number,
  turn: number,
  reason:
    | { kind: 'completed' }
    | { kind: 'blocked' }
    | { kind: 'aborted'; reason: { kind: 'user' } }
    | { kind: 'error'; error: { message: string; code: string } },
): SessionEvent => ({
  type: 'turn/end',
  seq: seq_of(seq),
  time: seq,
  data: { turn, reason },
});

const attempt_event = (seq: number, step: number): SessionEvent => ({
  type: 'assistant/attempt',
  seq: seq_of(seq),
  time: seq,
  data: { turn: 0, step, stream: [] },
});

const item_kinds = (items: readonly TranscriptItem[]): readonly string[] =>
  items.map((item) => item.kind);

describe('project_entriesのuser行', () => {
  it('人間の発話を行にする', () => {
    const items = project_entries([durable(turn_start(1, 0)), durable(user_event(2, 'hi'))]);
    assert.deepEqual(items, [{ kind: 'user', id: 'e2', seq: 2, text: 'hi' }]);
  });

  it('人間以外のuserメッセージを落とす', () => {
    const items = project_entries([durable(user_event(2, 'ctx', false))]);
    assert.deepEqual(items, []);
  });

  it('空の発話を落とす', () => {
    const items = project_entries([durable(user_event(2, '  \n  '))]);
    assert.deepEqual(items, []);
  });

  it('置換された発話を縮約通知にする', () => {
    const items = project_entries([durable(user_event(2, 'hi', true, [2, 2]))]);
    assert.deepEqual(items, [
      { kind: 'notice', id: 'e2', seq: 2, level: 'info', text: 'context compacted' },
    ]);
  });

  it('添付の表示名を行に入れる', () => {
    const event: SessionEvent = {
      type: 'user/message',
      seq: seq_of(2),
      time: 2,
      data: {
        role: 'user',
        id: MessageId('m2'),
        content: [
          text_block('see'),
          {
            type: 'image',
            attachment: {
              attachmentId: AttachmentId('a1'),
              mediaType: 'image/png',
              bytes: 30,
              width: 10,
              height: 20,
              name: 'pic.png',
            },
          },
        ],
        source: { kind: 'user' },
      },
      surfaceOp: 'append',
    };
    const items = project_entries([durable(event)]);
    assert.equal(items.length, 1);
    const row = items[0];
    assert.ok(row !== undefined && row.kind === 'user');
    assert.ok(row.kind === 'user' && row.text.includes('[Image: pic.png (10×20, 30 bytes)]'));
  });
});

describe('project_entriesのassistant行', () => {
  it('応答文を行にする', () => {
    const items = project_entries([durable(assistant_event(3, [text_block('hello')]))]);
    assert.deepEqual(items, [
      { kind: 'assistant', id: 'e3', seq: 3, text: 'hello', streaming: false },
    ]);
  });

  it('推論だけの応答を落とす', () => {
    const items = project_entries([
      durable(assistant_event(3, [{ type: 'reasoning', text: 'hmm' }])),
    ]);
    assert.deepEqual(items, []);
  });

  it('本文のない応答を落とす', () => {
    const items = project_entries([durable(assistant_event(3, []))]);
    assert.deepEqual(items, []);
  });

  it('置換された応答を縮約通知にする', () => {
    const items = project_entries([durable(assistant_event(3, [text_block('hello')], [3, 3]))]);
    assert.deepEqual(item_kinds(items), ['notice']);
  });
});

describe('project_entriesのtool行', () => {
  it('呼び出しを実行中カードにする', () => {
    const items = project_entries([durable(tool_call_event(4, 'c1', 'bash', '{"cmd":"ls"}'))]);
    assert.deepEqual(items, [
      {
        kind: 'tool',
        id: 'tool:c1',
        seq: 4,
        name: 'bash',
        status: 'running',
        text: '{"cmd":"ls"}',
      },
    ]);
  });

  it('結果でカードを完了にする', () => {
    const items = project_entries([
      durable(tool_call_event(4, 'c1', 'bash', '{}')),
      durable(tool_result_event(5, 'c1', 'a.txt')),
    ]);
    assert.deepEqual(items, [
      { kind: 'tool', id: 'tool:c1', seq: 4, name: 'bash', status: 'done', text: 'a.txt' },
    ]);
  });

  it('失敗結果をerrorにして理由を残す', () => {
    const items = project_entries([
      durable(tool_call_event(4, 'c1', 'bash', '{}')),
      durable(tool_result_event(5, 'c1', '', true)),
    ]);
    assert.equal(items.length, 1);
    const row = items[0];
    assert.ok(row !== undefined && row.kind === 'tool' && row.status === 'error');
  });

  it('呼び出しの無い結果をunknownで拾う', () => {
    const items = project_entries([durable(tool_result_event(5, 'c9', 'out'))]);
    assert.deepEqual(items, [
      { kind: 'tool', id: 'tool:c9', seq: 5, name: 'unknown', status: 'done', text: 'out' },
    ]);
  });

  it('置換された結果を縮約通知にする', () => {
    const items = project_entries([durable(tool_result_event(5, 'c1', 'out', false, [5, 5]))]);
    assert.deepEqual(item_kinds(items), ['notice']);
  });

  it('tool/callイベントを正としassistantのblockより優先する', () => {
    const items = project_entries([
      durable(assistant_event(3, [
        text_block('run it'),
        tool_call_block('c1', 'echo-block', '{"x":1}'),
      ])),
      durable(tool_call_event(4, 'c1', 'bash-event', '{"y":2}')),
      durable(tool_result_event(5, 'c1', 'done')),
    ]);
    const tool = items.find((item) => item.kind === 'tool');
    assert.ok(tool !== undefined && tool.kind === 'tool');
    assert.equal(tool.kind === 'tool' && tool.name, 'bash-event');
    assert.equal(tool.kind === 'tool' && tool.text, 'done');
  });
});

describe('project_entriesのturn通知', () => {
  it('中断をwarnにする', () => {
    const items = project_entries([
      durable(turn_end(9, 0, { kind: 'aborted', reason: { kind: 'user' } })),
    ]);
    assert.deepEqual(items, [
      { kind: 'notice', id: 'e9', seq: 9, level: 'warn', text: 'turn interrupted' },
    ]);
  });

  it('失敗をerrorにして文言を残す', () => {
    const items = project_entries([
      durable(turn_end(9, 0, { kind: 'error', error: { message: 'boom', code: 'E1' } })),
    ]);
    assert.deepEqual(items, [
      { kind: 'notice', id: 'e9', seq: 9, level: 'error', text: 'turn failed: boom' },
    ]);
  });

  it('完了と停止では行を作らない', () => {
    const items = project_entries([
      durable(turn_end(9, 0, { kind: 'completed' })),
      durable(turn_end(10, 1, { kind: 'blocked' })),
    ]);
    assert.deepEqual(items, []);
  });

  it('再試行をinfoにする', () => {
    const items = project_entries([durable(attempt_event(6, 2))]);
    assert.deepEqual(items, [
      { kind: 'notice', id: 'e6', seq: 6, level: 'info', text: 'model retried (step 2)' },
    ]);
  });
});

describe('project_entriesのlive行', () => {
  it('到着順に文を畳む', () => {
    const items = project_entries([
      durable(turn_start(1, 0)),
      live_chunk(2.5, 'a1', { type: 'reasoning-delta', index: 0, text: 'think ' }),
      live_chunk(2.6, 'a1', { type: 'text-delta', index: 1, text: 'answer' }),
    ]);
    assert.deepEqual(items, [
      {
        kind: 'assistant',
        id: 'live:a1',
        seq: 2.5,
        text: 'think answer',
        streaming: true,
      },
    ]);
  });

  it('tool呼び出しを実行中カードにする', () => {
    const items = project_entries([
      live_chunk(2.5, 'a1', {
        type: 'tool-call-delta',
        index: 0,
        id: ToolCallId('c1'),
        name: 'bash',
        argumentsDelta: '{"cm',
      }),
      live_chunk(2.6, 'a1', {
        type: 'tool-call-delta',
        index: 0,
        id: ToolCallId('c1'),
        argumentsDelta: 'd"}',
      }),
    ]);
    assert.deepEqual(items, [
      {
        kind: 'tool',
        id: 'live:a1:c1',
        seq: 2.5,
        name: 'bash',
        status: 'running',
        text: '{"cmd"}',
      },
    ]);
  });

  it('確定文でlive行を置き換える', () => {
    const before = project_entries([
      durable(turn_start(1, 0)),
      live_chunk(2.5, 'a1', { type: 'text-delta', index: 0, text: 'half' }),
      durable(assistant_event(3, [text_block('half done')])),
    ]);
    assert.deepEqual(item_kinds(before), ['assistant', 'assistant']);
    const after = project_entries([
      durable(turn_start(1, 0)),
      durable(assistant_event(3, [text_block('half done')])),
    ]);
    assert.deepEqual(item_kinds(after), ['assistant']);
    assert.equal(diff_items(before, after).kind, 'replace');
  });
});

describe('diff_items', () => {
  const row = (id: string, text: string): TranscriptItem => ({
    kind: 'user',
    id,
    seq: 1,
    text,
  });

  it('末尾の追加をappendにする', () => {
    assert.deepEqual(diff_items([row('e1', 'a')], [row('e1', 'a'), row('e2', 'b')]), {
      kind: 'append',
      items: [row('e2', 'b')],
    });
  });

  it('同一なら空のappendにする', () => {
    assert.deepEqual(diff_items([row('e1', 'a')], [row('e1', 'a')]), {
      kind: 'append',
      items: [],
    });
  });

  it('途中の変化をreplaceにする', () => {
    assert.deepEqual(diff_items([row('e1', 'a')], [row('e1', 'changed')]), {
      kind: 'replace',
      items: [row('e1', 'changed')],
    });
  });

  it('実行中から完了への変化をreplaceにする', () => {
    const running: TranscriptItem = {
      kind: 'tool',
      id: 'tool:c1',
      seq: 4,
      name: 'bash',
      status: 'running',
      text: '{}',
    };
    const done: TranscriptItem = { ...running, status: 'done', text: 'out' };
    assert.deepEqual(diff_items([running], [done]), { kind: 'replace', items: [done] });
  });
});

describe('公式投影との対応', () => {
  it('投影の文言が公式Markdownに含まれる', () => {
    const log: SessionEvent[] = [
      turn_start(1, 0),
      user_event(2, 'list files'),
      assistant_event(3, [text_block('I will run ls.'), tool_call_block('c1', 'bash', '{"cmd":"ls"}')]),
      tool_call_event(4, 'c1', 'bash', '{"cmd":"ls"}'),
      tool_result_event(5, 'c1', 'a.txt\nb.txt'),
      assistant_event(6, [text_block('Two files.')]),
      turn_end(7, 0, { kind: 'completed' }),
    ];
    const items = project_entries(log.map(durable));
    const markdown = formatSessionMarkdown(log);
    for (const item of items) {
      if (item.kind === 'notice') continue;
      const key = item.kind === 'tool' ? item.name : item.text;
      assert.ok(markdown.includes(key), `markdownに${key}が含まれる`);
    }
    assert.ok(markdown.includes('Two files.'));
  });
});
