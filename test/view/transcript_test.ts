import { describe, it } from 'vitest'
import assert from 'node:assert/strict'
import { LlmAttemptId, MessageId, type MessageSource, ToolCallId } from '@deepseek-ai/dsh-llm'
import type { SessionEventChange, SessionEventLikeEntry } from '@deepseek-ai/dsh-api-session-controller/client'
import { AttachmentId } from '@deepseek-ai/dsh-attachment'
import type { SessionEvent } from '@deepseek-ai/dsh-session/types'
import { brandString } from '@deepseek-ai/dsh-brand'
import type { CommandId } from '@deepseek-ai/dsh-commands'
import {
  assistant_event,
  attempt_event,
  durable,
  live_chunk,
  seq_of,
  text_block,
  tool_call_block,
  tool_call_event,
  tool_result_event,
  turn_end,
  turn_start,
  user_event,
} from '../support/events.ts'
import { create_projector, diff_items, project_entries } from '../../src/view/transcript.ts'
import type { TranscriptItem } from '../../src/wire/protocol.ts'
import { formatSessionMarkdown } from '@deepseek-ai/dsh-session-log-export'

const item_kinds = (items: readonly TranscriptItem[]): readonly string[] => items.map((item) => item.kind)

const command_run = (seq: number, command_id: CommandId, name: string): SessionEvent => ({
  type: 'command/run',
  seq: seq_of(seq),
  time: seq,
  data: { commandId: command_id, name, source: { kind: 'user' } },
})

const command_done = (seq: number, command_id: CommandId, kind: 'success' | 'error', text?: string): SessionEvent => ({
  type: 'command/done',
  seq: seq_of(seq),
  time: seq,
  data: { commandId: command_id, kind, ...(text === undefined ? {} : { text }) },
})

describe('project_entriesのuser行', () => {
  it('人間の発話を行にする', () => {
    const items = project_entries([durable(turn_start(1, 0)), durable(user_event(2, 'hi'))])
    assert.deepEqual(items, [{ kind: 'user', id: 'e2', seq: 2, text: 'hi' }])
  })

  it('人間以外のuserメッセージはagent行にする', () => {
    const items = project_entries([durable(user_event(2, 'ctx', false))])
    assert.deepEqual(items, [{ kind: 'agent', id: 'e2', seq: 2, text: 'ctx' }])
  })

  it('agent-message由来のuserメッセージをagent行にする', () => {
    const event: SessionEvent = {
      type: 'user/message',
      seq: seq_of(2),
      time: 2,
      data: {
        role: 'user',
        id: MessageId('m2'),
        content: [text_block('Agent lead sent a message: task')],
        source: { kind: 'agent-message', form: 'relay', senderSessionId: 'parent' } as unknown as MessageSource,
      },
      surfaceOp: 'append',
    }
    const items = project_entries([durable(event)])
    assert.deepEqual(items, [{ kind: 'agent', id: 'e2', seq: 2, text: 'Agent lead sent a message: task' }])
  })

  it('assistant・tool・systemのメッセージはuser行にしない', () => {
    const system: SessionEvent = {
      type: 'system/message',
      seq: seq_of(5),
      time: 5,
      data: {
        turn: 0,
        step: 0,
        message: {
          role: 'system',
          id: MessageId('s5'),
          content: [text_block('system')],
          source: { kind: 'system-prompt' },
        },
      },
      surfaceOp: 'append',
    }
    const items = project_entries([
      durable(assistant_event(3, [text_block('hello')])),
      durable(tool_result_event(4, 'c1', 'result')),
      durable(system),
    ])
    assert.deepEqual(
      items.filter((item) => item.kind === 'user' || item.kind === 'agent'),
      [],
    )
  })

  it('空の発話を落とす', () => {
    const items = project_entries([durable(user_event(2, '  \n  '))])
    assert.deepEqual(items, [])
  })

  it('置換された発話を縮約通知にする', () => {
    const items = project_entries([durable(user_event(2, 'hi', true, [2, 2]))])
    assert.deepEqual(items, [{ kind: 'notice', id: 'e2', seq: 2, level: 'info', text: 'context compacted' }])
  })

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
    }
    const items = project_entries([durable(event)])
    assert.equal(items.length, 1)
    const row = items[0]
    assert.ok(row !== undefined && row.kind === 'user')
    assert.ok(row.kind === 'user' && row.text.includes('[Image: pic.png (10×20, 30 bytes)]'))
  })
})

describe('project_entriesのassistant行', () => {
  it('応答文を行にする', () => {
    const items = project_entries([durable(assistant_event(3, [text_block('hello')]))])
    assert.deepEqual(items, [{ kind: 'assistant', id: 'e3', seq: 3, text: 'hello', streaming: false }])
  })

  it('推論だけの応答をthinking行にする', () => {
    const items = project_entries([durable(assistant_event(3, [{ type: 'reasoning', text: 'hmm' }]))])
    assert.deepEqual(items, [{ kind: 'thinking', id: 'e3:thinking:0', seq: 3, text: 'hmm', streaming: false }])
  })

  it('本文のない応答を落とす', () => {
    const items = project_entries([durable(assistant_event(3, []))])
    assert.deepEqual(items, [])
  })

  it('置換された応答を縮約通知にする', () => {
    const items = project_entries([durable(assistant_event(3, [text_block('hello')], [3, 3]))])
    assert.deepEqual(item_kinds(items), ['notice'])
  })
})

describe('project_entriesのthinking行', () => {
  it('推論は本文より前にまとめる', () => {
    const items = project_entries([
      durable(assistant_event(3, [{ type: 'reasoning', text: 'why' }, text_block('done')])),
    ])
    assert.deepEqual(items, [
      { kind: 'thinking', id: 'e3:thinking:0', seq: 3, text: 'why', streaming: false },
      { kind: 'assistant', id: 'e3', seq: 3, text: 'done', streaming: false },
    ])
  })

  it('複数の推論ブロックを本文より前にまとめる', () => {
    const items = project_entries([
      durable(
        assistant_event(3, [
          { type: 'reasoning', text: 'first' },
          { type: 'reasoning', text: ' \n ' },
          text_block('mid'),
          { type: 'reasoning', text: 'second' },
        ]),
      ),
    ])
    assert.deepEqual(items, [
      { kind: 'thinking', id: 'e3:thinking:0', seq: 3, text: 'first', streaming: false },
      { kind: 'thinking', id: 'e3:thinking:2', seq: 3, text: 'second', streaming: false },
      { kind: 'assistant', id: 'e3', seq: 3, text: 'mid', streaming: false },
    ])
  })

  it('空白だけの推論を落とす', () => {
    const items = project_entries([
      durable(
        assistant_event(3, [{ type: 'reasoning', text: '  \n ' }, { type: 'reasoning', text: '' }, text_block('done')]),
      ),
    ])
    assert.deepEqual(item_kinds(items), ['assistant'])
  })

  it('reasoning-deltaをstreamingなthinking行にする', () => {
    const items = project_entries([
      durable(turn_start(1, 0)),
      live_chunk(2.5, 'a1', { type: 'reasoning-delta', index: 0, text: 'part ' }),
      live_chunk(2.6, 'a1', { type: 'reasoning-delta', index: 0, text: 'whole' }),
    ])
    assert.deepEqual(items, [
      { kind: 'thinking', id: 'live-thinking:a1', seq: 2.5, text: 'part whole', streaming: true },
    ])
  })

  it('空白だけのreasoning-deltaを落とす', () => {
    const items = project_entries([
      durable(turn_start(1, 0)),
      live_chunk(2.5, 'a1', { type: 'reasoning-delta', index: 0, text: '  \n ' }),
    ])
    assert.deepEqual(items, [])
  })

  it('block-endのreasoningでliveなthinking行を確定する', () => {
    const items = project_entries([
      durable(turn_start(1, 0)),
      live_chunk(2.5, 'a1', { type: 'reasoning-delta', index: 0, text: 'part ' }),
      live_chunk(2.6, 'a1', {
        type: 'block-end',
        index: 0,
        block: { type: 'reasoning', text: 'final' },
      }),
    ])
    assert.deepEqual(items, [{ kind: 'thinking', id: 'live-thinking:a1', seq: 2.5, text: 'final', streaming: true }])
  })

  it('block-endで閉じたindexへの追随と二重のblock-endを無視する', () => {
    const items = project_entries([
      durable(turn_start(1, 0)),
      live_chunk(2.5, 'a1', {
        type: 'block-end',
        index: 0,
        block: { type: 'reasoning', text: 'locked' },
      }),
      live_chunk(2.6, 'a1', { type: 'reasoning-delta', index: 0, text: 'straggler' }),
      live_chunk(2.7, 'a1', {
        type: 'block-end',
        index: 0,
        block: { type: 'reasoning', text: 'second' },
      }),
    ])
    assert.deepEqual(items, [{ kind: 'thinking', id: 'live-thinking:a1', seq: 2.5, text: 'locked', streaming: true }])
  })

  it('複数のreasoningブロックを初出順に保持する', () => {
    const items = project_entries([
      durable(turn_start(1, 0)),
      live_chunk(2.5, 'a1', { type: 'reasoning-delta', index: 1, text: 'B' }),
      live_chunk(2.6, 'a1', { type: 'reasoning-delta', index: 0, text: 'A' }),
      live_chunk(2.7, 'a1', {
        type: 'block-end',
        index: 1,
        block: { type: 'reasoning', text: 'Bfinal' },
      }),
    ])
    assert.deepEqual(items, [
      { kind: 'thinking', id: 'live-thinking:a1', seq: 2.5, text: 'Bfinal\n\nA', streaming: true },
    ])
  })

  it('確定した推論がある場合はliveなthinking行を出さない', () => {
    const before = project_entries([
      durable(turn_start(1, 0)),
      live_chunk(2.5, 'a1', { type: 'reasoning-delta', index: 0, text: 'thinking' }),
      durable(assistant_event(3, [{ type: 'reasoning', text: 'thinking done' }, text_block('answer')])),
    ])
    assert.deepEqual(
      before.map((item) => item.id),
      ['e3:thinking:0', 'e3'],
    )
    const after = project_entries([
      durable(turn_start(1, 0)),
      durable(assistant_event(3, [{ type: 'reasoning', text: 'thinking done' }, text_block('answer')])),
    ])
    assert.deepEqual(item_kinds(after), ['thinking', 'assistant'])
    assert.deepEqual(diff_items(before, after), { kind: 'append', items: [] })
  })

  it('別stepの確定した推論はliveなthinking行を消さない', () => {
    const items = project_entries([
      durable(turn_start(1, 0)),
      durable(
        assistant_event(3, [{ type: 'reasoning', text: 'done thinking' }, text_block('answer')], undefined, 0, 0),
      ),
      live_chunk(4.5, 'a2', { type: 'reasoning-delta', index: 0, text: 'still thinking' }, 0, 1),
    ])
    assert.deepEqual(
      items.map((item) => item.id),
      ['e3:thinking:0', 'e3', 'live-thinking:a2'],
    )
  })
})

describe('project_entriesのtool行', () => {
  it('呼び出しを実行中カードにする', () => {
    const items = project_entries([durable(tool_call_event(4, 'c1', 'bash', '{"cmd":"ls"}'))])
    assert.deepEqual(items, [
      {
        kind: 'tool',
        id: 'tool:c1',
        seq: 4,
        name: 'bash',
        status: 'running',
        args: '{"cmd":"ls"}',
        text: '{"cmd":"ls"}',
      },
    ])
  })

  it('結果でカードを完了にする', () => {
    const items = project_entries([
      durable(tool_call_event(4, 'c1', 'bash', '{}')),
      durable(tool_result_event(5, 'c1', 'a.txt')),
    ])
    assert.deepEqual(items, [
      { kind: 'tool', id: 'tool:c1', seq: 4, name: 'bash', status: 'done', args: '{}', text: 'a.txt' },
    ])
  })

  it('失敗結果をerrorにして理由を残す', () => {
    const items = project_entries([
      durable(tool_call_event(4, 'c1', 'bash', '{}')),
      durable(tool_result_event(5, 'c1', '', true, undefined, 'nope')),
    ])
    assert.deepEqual(items, [
      {
        kind: 'tool',
        id: 'tool:c1',
        seq: 4,
        name: 'bash',
        status: 'error',
        args: '{}',
        text: 'Error: nope',
      },
    ])
  })

  it('本文と理由がある失敗は両方残す', () => {
    const items = project_entries([
      durable(tool_call_event(4, 'c1', 'bash', '{}')),
      durable(tool_result_event(5, 'c1', 'partial', true, undefined, 'nope')),
    ])
    assert.deepEqual(items, [
      {
        kind: 'tool',
        id: 'tool:c1',
        seq: 4,
        name: 'bash',
        status: 'error',
        args: '{}',
        text: 'partial\n\nError: nope',
      },
    ])
  })

  it('呼び出しの無い結果をunknownで拾う', () => {
    const items = project_entries([durable(tool_result_event(5, 'c9', 'out'))])
    assert.deepEqual(items, [
      { kind: 'tool', id: 'tool:c9', seq: 5, name: 'unknown', status: 'done', args: '', text: 'out' },
    ])
  })

  it('descriptionをtitleにして結果の後も保持する', () => {
    const args = '{"description":"list files","cmd":"ls"}'
    const called = project_entries([durable(tool_call_event(4, 'c1', 'bash', args))])
    assert.deepEqual(called, [
      { kind: 'tool', id: 'tool:c1', seq: 4, name: 'bash', status: 'running', args, text: args, title: 'list files' },
    ])
    const done = project_entries([
      durable(tool_call_event(4, 'c1', 'bash', args)),
      durable(tool_result_event(5, 'c1', 'a.txt')),
    ])
    assert.deepEqual(done, [
      { kind: 'tool', id: 'tool:c1', seq: 4, name: 'bash', status: 'done', args, text: 'a.txt', title: 'list files' },
    ])
  })

  it('descriptionの空白を畳んでtitleにする', () => {
    const args = '{"description":"  run   ls\\n -la\\t "}'
    const items = project_entries([durable(tool_call_event(4, 'c1', 'bash', args))])
    assert.deepEqual(items, [
      { kind: 'tool', id: 'tool:c1', seq: 4, name: 'bash', status: 'running', args, text: args, title: 'run ls -la' },
    ])
  })

  it('descriptionの制御文字を空白にしてtitleにする', () => {
    const args = '{"description":"run\\u0007ls\\u001b[31m\\u007f done"}'
    const items = project_entries([durable(tool_call_event(4, 'c1', 'bash', args))])
    assert.deepEqual(items, [
      {
        kind: 'tool',
        id: 'tool:c1',
        seq: 4,
        name: 'bash',
        status: 'running',
        args,
        text: args,
        title: 'run ls [31m done',
      },
    ])
    const control_only = '{"description":"\\u0000\\u0007"}'
    const control_items = project_entries([durable(tool_call_event(4, 'c1', 'bash', control_only))])
    assert.deepEqual(control_items, [
      { kind: 'tool', id: 'tool:c1', seq: 4, name: 'bash', status: 'running', args: control_only, text: control_only },
    ])
    const c1_control = '{"description":"a\\u0085b"}'
    const c1_items = project_entries([durable(tool_call_event(5, 'c2', 'bash', c1_control))])
    assert.deepEqual(c1_items, [
      {
        kind: 'tool',
        id: 'tool:c2',
        seq: 5,
        name: 'bash',
        status: 'running',
        args: c1_control,
        text: c1_control,
        title: 'a b',
      },
    ])
  })

  it('壊れたJSONの引数にはtitleを付けない', () => {
    const items = project_entries([durable(tool_call_event(4, 'c1', 'bash', '{broken'))])
    assert.deepEqual(items, [
      { kind: 'tool', id: 'tool:c1', seq: 4, name: 'bash', status: 'running', args: '{broken', text: '{broken' },
    ])
  })

  it('argumentsがrecordでない場合はtitleを付けない', () => {
    for (const args of ['["description"]', '"text"', 'null']) {
      const items = project_entries([durable(tool_call_event(4, 'c1', 'bash', args))])
      assert.deepEqual(items, [
        { kind: 'tool', id: 'tool:c1', seq: 4, name: 'bash', status: 'running', args, text: args },
      ])
    }
  })

  it('descriptionが文字列でない場合はtitleを付けない', () => {
    for (const value of ['42', 'null', '{}', '[]', 'true']) {
      const args = `{"description":${value}}`
      const items = project_entries([durable(tool_call_event(4, 'c1', 'bash', args))])
      assert.deepEqual(items, [
        { kind: 'tool', id: 'tool:c1', seq: 4, name: 'bash', status: 'running', args, text: args },
      ])
    }
  })

  it('空白だけのdescriptionにはtitleを付けない', () => {
    const args = '{"description":"  \\n "}'
    const items = project_entries([durable(tool_call_event(4, 'c1', 'bash', args))])
    assert.deepEqual(items, [
      { kind: 'tool', id: 'tool:c1', seq: 4, name: 'bash', status: 'running', args, text: args },
    ])
  })

  it('tool/callの更新でtitleを付け外しする', () => {
    const with_title = project_entries([
      durable(tool_call_event(4, 'c1', 'bash', '{}')),
      durable(tool_call_event(5, 'c1', 'bash', '{"description":"now"}')),
    ])
    assert.deepEqual(with_title, [
      {
        kind: 'tool',
        id: 'tool:c1',
        seq: 4,
        name: 'bash',
        status: 'running',
        args: '{"description":"now"}',
        text: '{"description":"now"}',
        title: 'now',
      },
    ])
    const without_title = project_entries([
      durable(tool_call_event(4, 'c1', 'bash', '{"description":"first"}')),
      durable(tool_call_event(5, 'c1', 'bash', '{}')),
    ])
    assert.deepEqual(without_title, [
      { kind: 'tool', id: 'tool:c1', seq: 4, name: 'bash', status: 'running', args: '{}', text: '{}' },
    ])
  })

  it('壊れた断片の引数にはtitleを付けず揃えば付ける', () => {
    const partial = project_entries([
      live_chunk(2.5, 'a1', {
        type: 'tool-call-delta',
        index: 0,
        id: ToolCallId('c1'),
        name: 'bash',
        argumentsDelta: '{"desc',
      }),
    ])
    assert.deepEqual(partial, [
      {
        kind: 'tool',
        id: 'live:a1:c1',
        seq: 2.5,
        name: 'bash',
        status: 'running',
        args: '{"desc',
        text: '{"desc',
      },
    ])
    const completed = project_entries([
      live_chunk(2.5, 'a1', {
        type: 'tool-call-delta',
        index: 0,
        id: ToolCallId('c1'),
        name: 'bash',
        argumentsDelta: '{"desc',
      }),
      live_chunk(2.6, 'a1', {
        type: 'block-end',
        index: 0,
        block: tool_call_block('c1', 'bash', '{"description":"do it"}'),
      }),
    ])
    assert.deepEqual(completed, [
      {
        kind: 'tool',
        id: 'live:a1:c1',
        seq: 2.6,
        name: 'bash',
        status: 'running',
        args: '{"description":"do it"}',
        text: '{"description":"do it"}',
        title: 'do it',
      },
    ])
  })

  it('置換された結果を縮約通知にする', () => {
    const items = project_entries([durable(tool_result_event(5, 'c1', 'out', false, [5, 5]))])
    assert.deepEqual(item_kinds(items), ['notice'])
  })

  it('tool/callイベントを正としassistantのblockより優先する', () => {
    const items = project_entries([
      durable(assistant_event(3, [text_block('run it'), tool_call_block('c1', 'echo-block', '{"x":1}')])),
      durable(tool_call_event(4, 'c1', 'bash-event', '{"y":2}')),
      durable(tool_result_event(5, 'c1', 'done')),
    ])
    const tool = items.find((item) => item.kind === 'tool')
    assert.ok(tool !== undefined && tool.kind === 'tool')
    assert.equal(tool.kind === 'tool' && tool.name, 'bash-event')
    assert.equal(tool.kind === 'tool' && tool.text, 'done')
  })
})

describe('project_entriesのturn通知', () => {
  it('中断をwarnにする', () => {
    const items = project_entries([durable(turn_end(9, 0, { kind: 'aborted', reason: { kind: 'user' } }))])
    assert.deepEqual(items, [{ kind: 'notice', id: 'e9', seq: 9, level: 'warn', text: 'turn interrupted' }])
  })

  it('失敗をerrorにして文言を残す', () => {
    const items = project_entries([durable(turn_end(9, 0, { kind: 'error', error: { message: 'boom', code: 'E1' } }))])
    assert.deepEqual(items, [{ kind: 'notice', id: 'e9', seq: 9, level: 'error', text: 'turn failed: boom' }])
  })

  it('完了と停止では行を作らない', () => {
    const items = project_entries([
      durable(turn_end(9, 0, { kind: 'completed' })),
      durable(turn_end(10, 1, { kind: 'blocked' })),
    ])
    assert.deepEqual(items, [])
  })

  it('再試行をinfoにする', () => {
    const items = project_entries([durable(attempt_event(6, 2))])
    assert.deepEqual(items, [{ kind: 'notice', id: 'e6', seq: 6, level: 'info', text: 'model retried (step 2)' }])
  })
})

describe('project_entriesのassistant終了時刻', () => {
  it('ターン終了前は付けない', () => {
    const items = project_entries([durable(turn_start(1, 0)), durable(assistant_event(3, [text_block('hello')]))])
    assert.deepEqual(items, [{ kind: 'assistant', id: 'e3', seq: 3, text: 'hello', streaming: false }])
  })

  it('turn/endで末尾のassistant行だけに付ける', () => {
    const items = project_entries([
      durable(turn_start(1, 0)),
      durable(assistant_event(3, [text_block('first')])),
      durable(assistant_event(5, [text_block('second')])),
      durable(turn_end(9, 0, { kind: 'completed' })),
    ])
    assert.deepEqual(items, [
      { kind: 'assistant', id: 'e3', seq: 3, text: 'first', streaming: false },
      { kind: 'assistant', id: 'e5', seq: 5, text: 'second', streaming: false, turnEndedAt: 9 },
    ])
  })

  it('turn/endのtimeをそのまま入れる', () => {
    const items = project_entries([
      durable(turn_start(1, 0)),
      durable(assistant_event(3, [text_block('hello')])),
      durable(turn_end(9, 0, { kind: 'completed' }, 1700000000000)),
    ])
    assert.deepEqual(items, [
      { kind: 'assistant', id: 'e3', seq: 3, text: 'hello', streaming: false, turnEndedAt: 1700000000000 },
    ])
  })

  it('最終assistantがreasoningのみなら中間の本文にも付けない', () => {
    const items = project_entries([
      durable(turn_start(1, 0)),
      durable(assistant_event(3, [text_block('answer')])),
      durable(assistant_event(5, [{ type: 'reasoning', text: 'hmm' }])),
      durable(turn_end(7, 0, { kind: 'completed' })),
    ])
    assert.deepEqual(items, [
      { kind: 'assistant', id: 'e3', seq: 3, text: 'answer', streaming: false },
      { kind: 'thinking', id: 'e5:thinking:0', seq: 5, text: 'hmm', streaming: false },
    ])
  })

  it('最終assistantがtool-callのみなら付けない', () => {
    const items = project_entries([
      durable(turn_start(1, 0)),
      durable(assistant_event(3, [tool_call_block('c1', 'bash', '{}')])),
      durable(tool_call_event(4, 'c1', 'bash', '{}')),
      durable(turn_end(5, 0, { kind: 'completed' })),
    ])
    assert.deepEqual(items, [
      { kind: 'tool', id: 'tool:c1', seq: 4, name: 'bash', status: 'running', args: '{}', text: '{}' },
    ])
  })

  it('中断や失敗のturn/endでも末尾がassistant本文なら付ける', () => {
    const aborted = project_entries([
      durable(turn_start(1, 0)),
      durable(assistant_event(3, [text_block('partial')])),
      durable(turn_end(9, 0, { kind: 'aborted', reason: { kind: 'user' } })),
    ])
    assert.deepEqual(aborted, [
      { kind: 'assistant', id: 'e3', seq: 3, text: 'partial', streaming: false, turnEndedAt: 9 },
      { kind: 'notice', id: 'e9', seq: 9, level: 'warn', text: 'turn interrupted' },
    ])
    const failed = project_entries([
      durable(turn_start(1, 0)),
      durable(assistant_event(3, [text_block('partial')])),
      durable(turn_end(9, 0, { kind: 'error', error: { message: 'boom', code: 'E1' } })),
    ])
    assert.deepEqual(failed, [
      { kind: 'assistant', id: 'e3', seq: 3, text: 'partial', streaming: false, turnEndedAt: 9 },
      { kind: 'notice', id: 'e9', seq: 9, level: 'error', text: 'turn failed: boom' },
    ])
  })

  it('turn/startを含まない途中開始でも付ける', () => {
    const items = project_entries([
      durable(assistant_event(13, [text_block('hello')], undefined, 4)),
      durable(turn_end(14, 4, { kind: 'completed' })),
    ])
    assert.deepEqual(items, [
      { kind: 'assistant', id: 'e13', seq: 13, text: 'hello', streaming: false, turnEndedAt: 14 },
    ])
  })

  it('turn/endの後に来たassistantを次のturn/endで付ける', () => {
    const items = project_entries([
      durable(turn_start(1, 0)),
      durable(assistant_event(3, [text_block('first')])),
      durable(turn_end(4, 0, { kind: 'completed' })),
      durable(turn_start(5, 1)),
      durable(assistant_event(6, [text_block('second')], undefined, 1)),
      durable(turn_end(7, 1, { kind: 'completed' })),
    ])
    assert.deepEqual(items, [
      { kind: 'assistant', id: 'e3', seq: 3, text: 'first', streaming: false, turnEndedAt: 4 },
      { kind: 'assistant', id: 'e6', seq: 6, text: 'second', streaming: false, turnEndedAt: 7 },
    ])
  })

  it('前のターンのassistant行を新しいturn/endで上書きしない', () => {
    const items = project_entries([
      durable(turn_start(1, 0)),
      durable(assistant_event(3, [text_block('first')])),
      durable(turn_end(4, 0, { kind: 'completed' })),
      durable(turn_start(5, 1)),
      durable(turn_end(6, 1, { kind: 'error', error: { message: 'boom', code: 'E1' } })),
    ])
    assert.deepEqual(items, [
      { kind: 'assistant', id: 'e3', seq: 3, text: 'first', streaming: false, turnEndedAt: 4 },
      { kind: 'notice', id: 'e6', seq: 6, level: 'error', text: 'turn failed: boom' },
    ])
  })

  it('直近のturn/startが別のターンなら付けない', () => {
    const items = project_entries([
      durable(turn_start(1, 0)),
      durable(assistant_event(3, [text_block('hello')])),
      durable(turn_end(4, 1, { kind: 'completed' })),
    ])
    assert.deepEqual(items, [{ kind: 'assistant', id: 'e3', seq: 3, text: 'hello', streaming: false }])
  })

  it('windowにturn/startが無ければ途中開始として付ける', () => {
    const items = project_entries([
      durable(assistant_event(3, [text_block('hello')])),
      durable(turn_end(4, 1, { kind: 'completed' })),
    ])
    assert.deepEqual(items, [{ kind: 'assistant', id: 'e3', seq: 3, text: 'hello', streaming: false, turnEndedAt: 4 }])
  })

  it('後のturn/startより前のassistant行には付けない', () => {
    const items = project_entries([
      durable(assistant_event(3, [text_block('earlier')])),
      durable(turn_start(5, 1)),
      durable(turn_end(6, 1, { kind: 'completed' })),
    ])
    assert.deepEqual(items, [{ kind: 'assistant', id: 'e3', seq: 3, text: 'earlier', streaming: false }])
  })

  it('liveのassistant行には付けない', () => {
    const items = project_entries([
      durable(turn_start(1, 0)),
      live_chunk(2.5, 'a1', { type: 'text-delta', index: 0, text: 'typing' }),
      durable(turn_end(3, 0, { kind: 'completed' })),
    ])
    assert.deepEqual(items, [{ kind: 'assistant', id: 'live:a1', seq: 2.5, text: 'typing', streaming: true }])
  })

  it('projectorの継続pushでも同じ', () => {
    const entries = [
      durable(turn_start(1, 0)),
      durable(assistant_event(3, [text_block('hello')])),
      durable(turn_end(4, 0, { kind: 'completed' })),
    ]
    const projector = create_projector()
    projector.push({
      entries: entries.slice(0, 2),
      change: { kind: 'replace', entries: entries.slice(0, 2) },
      revision: 1,
    })
    assert.deepEqual(projector.items(), project_entries(entries.slice(0, 2)))
    projector.push({ entries, change: { kind: 'append', entries: entries.slice(2) }, revision: 2 })
    assert.deepEqual(projector.items(), project_entries(entries))
    assert.deepEqual(
      projector.items().map((item) => (item.kind === 'assistant' ? item.turnEndedAt : undefined)),
      [4],
    )
  })
})

describe('project_entriesのcommand通知', () => {
  it('runとdoneを対応させてnoticeにする', () => {
    const id = brandString<CommandId>('cmd-1')
    const items = project_entries([
      durable(command_run(5, id, 'compact')),
      durable(command_done(6, id, 'success', '12 items condensed')),
    ])
    assert.deepEqual(items, [{ kind: 'notice', id: 'e6', seq: 6, level: 'info', text: '/compact: 12 items condensed' }])
  })

  it('runが無ければdoneの文言だけにする', () => {
    const id = brandString<CommandId>('cmd-1')
    const items = project_entries([durable(command_done(6, id, 'success', 'done'))])
    assert.deepEqual(items, [{ kind: 'notice', id: 'e6', seq: 6, level: 'info', text: 'done' }])
  })

  it('失敗をerrorにする', () => {
    const id = brandString<CommandId>('cmd-1')
    const items = project_entries([
      durable(command_run(5, id, 'permission')),
      durable(command_done(6, id, 'error', 'unknown preset')),
    ])
    assert.deepEqual(items, [{ kind: 'notice', id: 'e6', seq: 6, level: 'error', text: '/permission: unknown preset' }])
  })

  it('文言が無ければkindにする', () => {
    const id = brandString<CommandId>('cmd-1')
    const items = project_entries([durable(command_run(5, id, 'goal')), durable(command_done(6, id, 'success'))])
    assert.deepEqual(items, [{ kind: 'notice', id: 'e6', seq: 6, level: 'info', text: '/goal: success' }])
  })

  it('空の文言はkindにする', () => {
    const id = brandString<CommandId>('cmd-1')
    const items = project_entries([durable(command_run(5, id, 'goal')), durable(command_done(6, id, 'success', ''))])
    assert.deepEqual(items, [{ kind: 'notice', id: 'e6', seq: 6, level: 'info', text: '/goal: success' }])
  })

  it('commandIdごとに対応させる', () => {
    const first = brandString<CommandId>('cmd-1')
    const second = brandString<CommandId>('cmd-2')
    const items = project_entries([
      durable(command_run(5, first, 'compact')),
      durable(command_run(6, second, 'permission')),
      durable(command_done(7, second, 'success', 'workspace-write')),
      durable(command_done(8, first, 'success', 'saved')),
    ])
    assert.deepEqual(items, [
      { kind: 'notice', id: 'e7', seq: 7, level: 'info', text: '/permission: workspace-write' },
      { kind: 'notice', id: 'e8', seq: 8, level: 'info', text: '/compact: saved' },
    ])
  })
})

describe('project_entriesのlive行', () => {
  it('到着順に文を畳む', () => {
    const items = project_entries([
      durable(turn_start(1, 0)),
      live_chunk(2.5, 'a1', { type: 'text-delta', index: 0, text: 'half ' }),
      live_chunk(2.6, 'a1', { type: 'text-delta', index: 1, text: 'done' }),
    ])
    assert.deepEqual(items, [
      {
        kind: 'assistant',
        id: 'live:a1',
        seq: 2.5,
        text: 'half done',
        streaming: true,
      },
    ])
  })

  it('推論をthinking行に分ける', () => {
    const items = project_entries([
      durable(turn_start(1, 0)),
      live_chunk(2.5, 'a1', { type: 'reasoning-delta', index: 0, text: 'think ' }),
      live_chunk(2.6, 'a1', { type: 'text-delta', index: 1, text: 'answer' }),
    ])
    assert.deepEqual(items, [
      { kind: 'thinking', id: 'live-thinking:a1', seq: 2.5, text: 'think ', streaming: true },
      {
        kind: 'assistant',
        id: 'live:a1',
        seq: 2.5,
        text: 'answer',
        streaming: true,
      },
    ])
  })

  it('本文が先に届いた場合はassistant行を先にする', () => {
    const items = project_entries([
      durable(turn_start(1, 0)),
      live_chunk(2.5, 'a1', { type: 'text-delta', index: 1, text: 'answer' }),
      live_chunk(2.6, 'a1', { type: 'reasoning-delta', index: 0, text: 'think' }),
    ])
    assert.deepEqual(
      items.map((item) => item.id),
      ['live:a1', 'live-thinking:a1'],
    )
  })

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
    ])
    assert.deepEqual(items, [
      {
        kind: 'tool',
        id: 'live:a1:c1',
        seq: 2.5,
        name: 'bash',
        status: 'running',
        args: '{"cmd"}',
        text: '{"cmd"}',
      },
    ])
  })

  it('確定文でlive行を置き換える', () => {
    const before = project_entries([
      durable(turn_start(1, 0)),
      live_chunk(2.5, 'a1', { type: 'text-delta', index: 0, text: 'half' }),
      durable(assistant_event(3, [text_block('half done')])),
    ])
    assert.deepEqual(
      before.map((item) => item.id),
      ['live:a1', 'e3'],
    )
    const after = project_entries([durable(turn_start(1, 0)), durable(assistant_event(3, [text_block('half done')]))])
    assert.deepEqual(item_kinds(after), ['assistant'])
    assert.equal(diff_items(before, after).kind, 'replace')
  })

  it('live行をseq順に混ぜる', () => {
    const items = project_entries([
      durable(turn_start(1, 0)),
      durable(user_event(2, 'hi')),
      live_chunk(2.5, 'a1', { type: 'text-delta', index: 0, text: 'typing' }),
      durable(assistant_event(4, [text_block('done')])),
    ])
    assert.deepEqual(
      items.map((item) => item.id),
      ['e2', 'live:a1', 'e4'],
    )
  })

  it('同値seqは確定行を先にする', () => {
    const items = project_entries([
      durable(turn_start(1, 0)),
      durable(assistant_event(3, [text_block('done')])),
      live_chunk(3, 'a1', { type: 'text-delta', index: 0, text: 'typing' }),
    ])
    assert.deepEqual(
      items.map((item) => item.id),
      ['e3', 'live:a1'],
    )
  })
})

describe('diff_items', () => {
  const row = (id: string, text: string): TranscriptItem => ({
    kind: 'user',
    id,
    seq: 1,
    text,
  })

  it('末尾の追加をappendにする', () => {
    assert.deepEqual(diff_items([row('e1', 'a')], [row('e1', 'a'), row('e2', 'b')]), {
      kind: 'append',
      items: [row('e2', 'b')],
    })
  })

  it('同一なら空のappendにする', () => {
    assert.deepEqual(diff_items([row('e1', 'a')], [row('e1', 'a')]), {
      kind: 'append',
      items: [],
    })
  })

  it('途中の変化をreplaceにする', () => {
    assert.deepEqual(diff_items([row('e1', 'a')], [row('e1', 'changed')]), {
      kind: 'replace',
      items: [row('e1', 'changed')],
    })
  })

  it('先頭一致の後ろをpatchにする', () => {
    assert.deepEqual(diff_items([row('e1', 'a'), row('e2', 'b')], [row('e1', 'a'), row('e2', 'changed')]), {
      kind: 'patch',
      from: 1,
      items: [row('e2', 'changed')],
    })
  })

  it('同一参照はJSON比較なしで一致にする', () => {
    const shared = row('e1', 'a')
    assert.deepEqual(diff_items([shared], [shared]), { kind: 'append', items: [] })
  })

  it('実行中から完了への変化をreplaceにする', () => {
    const running: TranscriptItem = {
      kind: 'tool',
      id: 'tool:c1',
      seq: 4,
      name: 'bash',
      status: 'running',
      args: '{}',
      text: '{}',
    }
    const done: TranscriptItem = { ...running, status: 'done', text: 'out' }
    assert.deepEqual(diff_items([running], [done]), { kind: 'replace', items: [done] })
  })
})

describe('create_projector', () => {
  const stream = [
    durable(turn_start(1, 0)),
    durable(user_event(2, 'hi')),
    live_chunk(2.5, 'a1', { type: 'text-delta', index: 0, text: 'he' }),
    live_chunk(2.6, 'a1', { type: 'reasoning-delta', index: 0, text: 'think' }),
    durable(assistant_event(3, [text_block('half done')])),
    durable(tool_call_event(4, 'c1', 'bash', '{"cmd":"ls"}')),
    durable(tool_result_event(5, 'c1', 'out')),
    live_chunk(6.5, 'a2', { type: 'text-delta', index: 0, text: 'again' }),
  ]
  const appended = (entries: readonly SessionEventLikeEntry[]): SessionEventChange => ({ kind: 'append', entries })
  const replaced = (entries: readonly SessionEventLikeEntry[]): SessionEventChange => ({
    kind: 'replace',
    entries,
  })

  it('各prefixで全投影と一致する', () => {
    const projector = create_projector()
    for (let end = 0; end <= stream.length; end += 1) {
      const prefix = stream.slice(0, end)
      projector.push({ entries: prefix, change: appended(stream.slice(end - 1, end)), revision: end + 1 })
      assert.deepEqual(projector.items(), project_entries(prefix))
    }
  })

  it('窓の先頭がシフトしたら全件を投影し直す', () => {
    const projector = create_projector()
    projector.push({ entries: stream.slice(1, 5), change: replaced(stream.slice(1, 5)), revision: 1 })
    projector.push({
      entries: stream.slice(0, 5),
      change: { kind: 'prepend', entries: [stream[0]!] },
      revision: 2,
    })
    assert.deepEqual(projector.items(), project_entries(stream.slice(0, 5)))
  })

  it('中間のtransientがdurableに置き換わっても投影し直す', () => {
    const head = durable(turn_start(1, 0))
    const tail = durable(user_event(3, 'next'))
    const live = live_chunk(2.5, 'a1', { type: 'text-delta', index: 0, text: 'typing' })
    const projector = create_projector()
    projector.push({ entries: [head, live, tail], change: replaced([head, live, tail]), revision: 1 })
    const next = [head, durable(assistant_event(2, [text_block('typed')])), tail]
    projector.push({ entries: next, change: { kind: 'settle-assistant', attemptId: LlmAttemptId('a1') }, revision: 2 })
    assert.deepEqual(projector.items(), project_entries(next))
  })

  it('revisionが飛んだ後のappendは全件を投影し直す', () => {
    const head = durable(turn_start(1, 0))
    const tail = durable(user_event(3, 'next'))
    const live = live_chunk(2.5, 'a1', { type: 'text-delta', index: 0, text: 'typing' })
    const projector = create_projector()
    projector.push({ entries: [head, live, tail], change: replaced([head, live, tail]), revision: 1 })
    const extra = durable(tool_call_event(4, 'c1', 'bash', '{}'))
    const next = [head, durable(assistant_event(2, [text_block('typed')])), tail, extra]
    projector.push({ entries: next, change: appended([extra]), revision: 3 })
    assert.deepEqual(projector.items(), project_entries(next))
  })

  it('窓が縮んだら全件を投影し直す', () => {
    const projector = create_projector()
    projector.push({ entries: stream.slice(0, 5), change: replaced(stream.slice(0, 5)), revision: 1 })
    projector.push({ entries: stream.slice(0, 2), change: replaced(stream.slice(0, 2)), revision: 2 })
    assert.deepEqual(projector.items(), project_entries(stream.slice(0, 2)))
  })

  it('窓の末尾が置き換わったら全件を投影し直す', () => {
    const projector = create_projector()
    const base = stream.slice(0, 4)
    projector.push({ entries: base, change: replaced(base), revision: 1 })
    const next = [...base.slice(0, 3), durable(assistant_event(9, [text_block('other')]))]
    projector.push({ entries: next, change: replaced(next), revision: 2 })
    assert.deepEqual(projector.items(), project_entries(next))
  })

  it('変化が無ければ永続行の参照を保つ', () => {
    const entries = [durable(user_event(2, 'hi')), durable(assistant_event(3, [text_block('done')]))]
    const projector = create_projector()
    projector.push({ entries, change: replaced(entries), revision: 1 })
    const first = projector.items()
    projector.push({ entries, change: appended([]), revision: 2 })
    const second = projector.items()
    assert.equal(second, first)
    assert.equal(first[0], second[0])
    assert.equal(first[1], second[1])
    assert.deepEqual(second, project_entries(entries))
  })

  it('同じrevisionと同じentriesの再pushは何もしない', () => {
    const entries = [durable(user_event(2, 'hi'))]
    const projector = create_projector()
    projector.push({ entries, change: replaced(entries), revision: 1 })
    const first = projector.items()
    projector.push({ entries, change: replaced(entries), revision: 1 })
    assert.equal(projector.items(), first)
    assert.deepEqual(projector.items(), project_entries(entries))
  })

  it('同じスナップショットの再pushでもitemsの配列を再利用する', () => {
    const entries = [durable(user_event(2, 'hi'))]
    const projector = create_projector()
    projector.push({ entries, change: replaced(entries), revision: 1 })
    const first = projector.items()
    assert.equal(projector.items(), first)
    projector.push({ entries, change: appended([]), revision: 2 })
    assert.equal(projector.items(), first)
  })

  it('状態が変わるとitemsを組み直す', () => {
    const entries = [durable(user_event(2, 'hi'))]
    const projector = create_projector()
    projector.push({ entries, change: replaced(entries), revision: 1 })
    const first = projector.items()
    const next = [...entries, durable(assistant_event(3, [text_block('done')]))]
    projector.push({ entries: next, change: appended(next.slice(entries.length)), revision: 2 })
    const second = projector.items()
    assert.notEqual(second, first)
    assert.deepEqual(second, project_entries(next))
  })

  it('空のreplaceで古い投影を失う', () => {
    const entries = [durable(user_event(2, 'hi'))]
    const projector = create_projector()
    projector.push({ entries, change: replaced(entries), revision: 1 })
    assert.deepEqual(projector.items(), project_entries(entries))
    projector.push({ entries: [], change: replaced([]), revision: 2 })
    assert.deepEqual(projector.items(), [])
  })
})

describe('公式投影との対応', () => {
  const happy_log: SessionEvent[] = [
    turn_start(1, 0),
    user_event(2, 'list files'),
    assistant_event(3, [text_block('I will run ls.'), tool_call_block('c1', 'bash', '{"cmd":"ls"}')]),
    tool_call_event(4, 'c1', 'bash', '{"cmd":"ls"}'),
    tool_result_event(5, 'c1', 'a.txt\nb.txt'),
    assistant_event(6, [text_block('Two files.')]),
    turn_end(7, 0, { kind: 'completed' }),
  ]

  it('行列全体が期待通りになる', () => {
    const items = project_entries(happy_log.map(durable))
    assert.deepEqual(items, [
      { kind: 'user', id: 'e2', seq: 2, text: 'list files' },
      {
        kind: 'assistant',
        id: 'e3',
        seq: 3,
        text: 'I will run ls.',
        streaming: false,
      },
      {
        kind: 'tool',
        id: 'tool:c1',
        seq: 4,
        name: 'bash',
        status: 'done',
        args: '{"cmd":"ls"}',
        text: 'a.txt\nb.txt',
      },
      {
        kind: 'assistant',
        id: 'e6',
        seq: 6,
        text: 'Two files.',
        streaming: false,
        turnEndedAt: 7,
      },
    ])
  })

  it('投影の文言が公式Markdownに含まれる', () => {
    const items = project_entries(happy_log.map(durable))
    const markdown = formatSessionMarkdown(happy_log)
    for (const item of items) {
      if (item.kind === 'notice' || item.text === '') continue
      assert.ok(markdown.includes(item.text), `markdownに${item.text}が含まれる`)
    }
    assert.ok(markdown.includes('Two files.'))
  })

  it('失敗文の順序は公式と逆でも両文言が公式Markdownに含まれる', () => {
    const log: SessionEvent[] = [
      turn_start(1, 0),
      user_event(2, 'run it'),
      tool_call_event(3, 'c1', 'bash', '{}'),
      tool_result_event(4, 'c1', 'partial', true, undefined, 'nope'),
      turn_end(5, 0, { kind: 'completed' }),
    ]
    const items = project_entries(log.map(durable))
    const tool = items.find((item) => item.kind === 'tool')
    assert.ok(tool !== undefined && tool.kind === 'tool')
    assert.equal(tool.kind === 'tool' && tool.text, 'partial\n\nError: nope')
    const markdown = formatSessionMarkdown(log)
    assert.ok(markdown.includes('partial'))
    assert.ok(markdown.includes('Error: nope'))
  })

  it('通知行は公式Markdownに出ない', () => {
    const log: SessionEvent[] = [
      turn_start(1, 0),
      user_event(2, 'stop now'),
      turn_end(3, 0, { kind: 'aborted', reason: { kind: 'user' } }),
    ]
    const items = project_entries(log.map(durable))
    assert.deepEqual(item_kinds(items), ['user', 'notice'])
    const markdown = formatSessionMarkdown(log)
    assert.ok(!markdown.includes('turn interrupted'))
  })

  it('推論は公式Markdownに出ない', () => {
    const log: SessionEvent[] = [
      turn_start(1, 0),
      user_event(2, 'hi'),
      assistant_event(3, [{ type: 'reasoning', text: 'secret think' }, text_block('visible answer')]),
    ]
    const items = project_entries(log.map(durable))
    assert.deepEqual(item_kinds(items), ['user', 'thinking', 'assistant'])
    const markdown = formatSessionMarkdown(log)
    assert.ok(markdown.includes('visible answer'))
    assert.ok(!markdown.includes('secret think'))
  })

  it('置換は縮約通知になり本文はMarkdownに出ない', () => {
    const log: SessionEvent[] = [user_event(2, 'hi', true, [2, 2])]
    const items = project_entries(log.map(durable))
    assert.deepEqual(items, [{ kind: 'notice', id: 'e2', seq: 2, level: 'info', text: 'context compacted' }])
    const markdown = formatSessionMarkdown(log)
    assert.ok(!markdown.includes('hi\n'))
  })
})
