local mirror_state = require('dsh_nvim.state')

describe('set_sessions', function()
  it('一覧を置き換える', function()
    local mirror = mirror_state.new()
    mirror_state.set_sessions(mirror, { { id = 'a', title = 'A', status = 'idle' } })
    mirror_state.set_sessions(mirror, { { id = 'b', title = 'B', status = 'busy' } })
    check_eq(mirror_state.get_session(mirror, 'a'), nil)
    check_eq(mirror_state.get_session(mirror, 'b'), { id = 'b', title = 'B', status = 'busy' })
  end)
  it('順序を保つ', function()
    local mirror = mirror_state.new()
    mirror_state.set_sessions(mirror, { { id = 'a' }, { id = 'b' } })
    check_eq(mirror.order, { 'a', 'b' })
  end)
end)

describe('open_session', function()
  it('窓と版を持つ', function()
    local mirror = mirror_state.new()
    mirror_state.open_session(mirror, 's1', { { id = 'e1' } }, 3, {
      status = 'busy',
      has_more = false,
      revision = 3,
      turn_started_at = 1234,
      metrics = { prompt_tokens = 10, context_window = 100, tokens_per_second = 5 },
    })
    check_eq(mirror.open.id, 's1')
    check_eq(mirror.open.items, { { id = 'e1' } })
    check_eq(mirror.open.revision, 3)
    check_eq(mirror.open.status, 'busy')
    check_eq(mirror.open.turn_started_at, 1234)
    check_eq(mirror.open.metrics, { prompt_tokens = 10, context_window = 100, tokens_per_second = 5 })
  end)
end)

describe('release', function()
  it('開きを消す', function()
    local mirror = mirror_state.new()
    mirror_state.open_session(mirror, 's1', {}, 1, { status = 'idle', has_more = false, revision = 1 })
    mirror_state.release(mirror)
    check_eq(mirror.open, nil)
  end)
end)

describe('apply_queue', function()
  it('開いているセッションのキューを置き換える', function()
    local mirror = mirror_state.new()
    mirror_state.open_session(mirror, 's1', {}, 1, { status = 'idle', has_more = false, revision = 1 })
    check_eq(
      mirror_state.apply_queue(mirror, {
        sessionId = 's1',
        items = { { id = 'q1', text = 'one', attachments = {}, editable = true } },
      }),
      true
    )
    check_eq(mirror.open.queue, { { id = 'q1', text = 'one', attachments = {}, editable = true } })
  end)
  it('別sessionのキューを破棄する', function()
    local mirror = mirror_state.new()
    mirror_state.open_session(
      mirror,
      's1',
      {},
      1,
      { status = 'idle', has_more = false, revision = 1 },
      { { id = 'q1' } }
    )
    check_eq(mirror_state.apply_queue(mirror, { sessionId = 's9', items = {} }), false)
    check_eq(mirror.open.queue, { { id = 'q1' } })
  end)
  it('同じセッションなら空のitemsで空にする', function()
    local mirror = mirror_state.new()
    mirror_state.open_session(
      mirror,
      's1',
      {},
      1,
      { status = 'idle', has_more = false, revision = 1 },
      { { id = 'q1' } }
    )
    check_eq(mirror_state.apply_queue(mirror, { sessionId = 's1', items = {} }), true)
    check_eq(mirror.open.queue, {})
  end)
  it('想定外の形を破棄する', function()
    local mirror = mirror_state.new()
    mirror_state.open_session(mirror, 's1', {}, 1, { status = 'idle', has_more = false, revision = 1 })
    check_eq(mirror_state.apply_queue(mirror, { sessionId = 's1' }), false)
    check_eq(mirror_state.apply_queue(mirror, { items = {} }), false)
    check_eq(mirror.open.queue, {})
  end)
end)

describe('apply_items', function()
  it('appendで末尾に足す', function()
    local mirror = mirror_state.new()
    mirror_state.open_session(mirror, 's1', { { id = 'e1' } }, 1, { status = 'idle', has_more = false, revision = 1 })
    local ok, first = mirror_state.apply_items(mirror, 's1', 2, { kind = 'append', items = { { id = 'e2' } } })
    check_eq(ok, true)
    check_eq(first, 2)
    check_eq(mirror.open.items, { { id = 'e1' }, { id = 'e2' } })
    check_eq(mirror.open.revision, 2)
  end)
  it('patchでfrom以降を置き換える', function()
    local mirror = mirror_state.new()
    mirror_state.open_session(
      mirror,
      's1',
      { { id = 'e1' }, { id = 'e2' }, { id = 'e3' } },
      1,
      { status = 'idle', has_more = false, revision = 1 }
    )
    local ok, first = mirror_state.apply_items(mirror, 's1', 3, {
      kind = 'patch',
      from = 1,
      items = { { id = 'x1' }, { id = 'x2' } },
    })
    check_eq(ok, true)
    check_eq(first, 2)
    check_eq(mirror.open.items, { { id = 'e1' }, { id = 'x1' }, { id = 'x2' } })
    check_eq(mirror.open.revision, 3)
  end)
  it('patchで短く切り詰める', function()
    local mirror = mirror_state.new()
    mirror_state.open_session(
      mirror,
      's1',
      { { id = 'e1' }, { id = 'e2' }, { id = 'e3' } },
      1,
      { status = 'idle', has_more = false, revision = 1 }
    )
    local ok, first = mirror_state.apply_items(mirror, 's1', 4, { kind = 'patch', from = 2, items = {} })
    check_eq(ok, true)
    check_eq(first, 3)
    check_eq(mirror.open.items, { { id = 'e1' }, { id = 'e2' } })
  end)
  it('空のappendは変化なしにする', function()
    local mirror = mirror_state.new()
    mirror_state.open_session(mirror, 's1', { { id = 'e1' } }, 1, { status = 'idle', has_more = false, revision = 1 })
    local ok, first = mirror_state.apply_items(mirror, 's1', 2, { kind = 'append', items = {} })
    check_eq(ok, false)
    check_eq(first, nil)
  end)
  it('replaceで置き換える', function()
    local mirror = mirror_state.new()
    mirror_state.open_session(mirror, 's1', { { id = 'e1' } }, 1, { status = 'idle', has_more = false, revision = 1 })
    local ok, first = mirror_state.apply_items(mirror, 's1', 5, { kind = 'replace', items = { { id = 'e9' } } })
    check_eq(ok, true)
    check_eq(first, 1)
    check_eq(mirror.open.items, { { id = 'e9' } })
    check_eq(mirror.open.revision, 5)
  end)
  it('別sessionの更新を破棄する', function()
    local mirror = mirror_state.new()
    mirror_state.open_session(mirror, 's1', { { id = 'e1' } }, 1, { status = 'idle', has_more = false, revision = 1 })
    local ok, first = mirror_state.apply_items(mirror, 's9', 2, { kind = 'append', items = { { id = 'ex' } } })
    check_eq(ok, false)
    check_eq(first, nil)
    check_eq(mirror.open.items, { { id = 'e1' } })
  end)
  it('未openの更新を破棄する', function()
    local mirror = mirror_state.new()
    local ok, first = mirror_state.apply_items(mirror, 's1', 1, { kind = 'append', items = {} })
    check_eq(ok, false)
    check_eq(first, nil)
  end)
end)

describe('apply_state', function()
  it('状態を反映する', function()
    local mirror = mirror_state.new()
    mirror_state.open_session(mirror, 's1', {}, 1, { status = 'idle', has_more = false, revision = 1 })
    check_eq(
      mirror_state.apply_state(mirror, 's1', {
        status = 'busy',
        has_more = true,
        revision = 4,
        turn_started_at = 1234,
        metrics = { prompt_tokens = 10, context_window = 100, tokens_per_second = 5 },
      }),
      true
    )
    check_eq(mirror.open.status, 'busy')
    check_eq(mirror.open.has_more, true)
    check_eq(mirror.open.revision, 4)
    check_eq(mirror.open.turn_started_at, 1234)
    check_eq(mirror.open.metrics, { prompt_tokens = 10, context_window = 100, tokens_per_second = 5 })
    mirror_state.apply_state(mirror, 's1', { status = 'idle', has_more = true, revision = 5 })
    check_eq(mirror.open.turn_started_at, nil)
    check_eq(mirror.open.metrics, nil)
  end)
  it('別sessionの状態を破棄する', function()
    local mirror = mirror_state.new()
    mirror_state.open_session(mirror, 's1', {}, 1, { status = 'idle', has_more = false, revision = 1 })
    check_eq(mirror_state.apply_state(mirror, 's9', { status = 'busy', has_more = false, revision = 2 }), false)
    check_eq(mirror.open.status, 'idle')
  end)
end)

describe('apply_meta', function()
  it('開いているセッションのメタを保持する', function()
    local mirror = mirror_state.new()
    mirror_state.open_session(mirror, 's1', {}, 1, { status = 'idle', has_more = false, revision = 1 })
    local ok = mirror_state.apply_meta(mirror, {
      sessionId = 's1',
      provider = 'deepseek',
      model = 'chat',
      effort = 'high',
      permission = 'workspace-write',
    })
    check_eq(ok, true)
    check_eq(mirror.open.meta, {
      provider = 'deepseek',
      model = 'chat',
      effort = 'high',
      permission = 'workspace-write',
    })
  end)
  it('別sessionのメタを破棄する', function()
    local mirror = mirror_state.new()
    mirror_state.open_session(mirror, 's1', {}, 1, { status = 'idle', has_more = false, revision = 1 })
    check_eq(mirror_state.apply_meta(mirror, { sessionId = 's9', permission = 'read-only' }), false)
    check_eq(mirror.open.meta, nil)
  end)
  it('未openのメタを破棄する', function()
    local mirror = mirror_state.new()
    check_eq(mirror_state.apply_meta(mirror, { sessionId = 's1', model = 'chat' }), false)
  end)
  it('sessionIdが無ければ破棄する', function()
    local mirror = mirror_state.new()
    mirror_state.open_session(mirror, 's1', {}, 1, { status = 'idle', has_more = false, revision = 1 })
    check_eq(mirror_state.apply_meta(mirror, { provider = 'deepseek' }), false)
    check_eq(mirror_state.apply_meta(mirror, nil), false)
    check_eq(mirror.open.meta, nil)
  end)
  it('不正な値は落とす', function()
    local mirror = mirror_state.new()
    mirror_state.open_session(mirror, 's1', {}, 1, { status = 'idle', has_more = false, revision = 1 })
    check_eq(
      mirror_state.apply_meta(mirror, {
        sessionId = 's1',
        provider = 1,
        model = '',
        effort = 'high',
        permission = 'custom',
      }),
      true
    )
    check_eq(mirror.open.meta.provider, nil)
    check_eq(mirror.open.meta.model, nil)
    check_eq(mirror.open.meta.effort, 'high')
    check_eq(mirror.open.meta.permission, 'custom')
  end)
end)

describe('pending interactions', function()
  it('追加と一覧ができる', function()
    local mirror = mirror_state.new()
    mirror_state.add_interaction(mirror, { kind = 'approval', id = 'a1' })
    mirror_state.add_interaction(mirror, { kind = 'question', id = 'q1' })
    check_eq(mirror_state.pending_count(mirror), 2)
    local listed = mirror_state.pending_list(mirror)
    check_eq(#listed, 2)
    check_eq(listed[1].id, 'a1')
  end)
  it('重複追加を無視する', function()
    local mirror = mirror_state.new()
    check_eq(mirror_state.add_interaction(mirror, { kind = 'approval', id = 'a1' }), true)
    check_eq(mirror_state.add_interaction(mirror, { kind = 'approval', id = 'a1' }), false)
    check_eq(mirror_state.pending_count(mirror), 1)
  end)
  it('idなしを落とす', function()
    local mirror = mirror_state.new()
    check_eq(mirror_state.add_interaction(mirror, { kind = 'approval' }), false)
  end)
  it('閉じたら外れる', function()
    local mirror = mirror_state.new()
    mirror_state.add_interaction(mirror, { kind = 'approval', id = 'a1' })
    local closed = mirror_state.close_interaction(mirror, 'a1')
    check_eq(closed.id, 'a1')
    check_eq(mirror_state.pending_count(mirror), 0)
  end)
  it('未知のcloseはnilを返す', function()
    local mirror = mirror_state.new()
    check_eq(mirror_state.close_interaction(mirror, 'zz'), nil)
  end)
end)

describe('apply_unread', function()
  it('baselineで全件を置き換える', function()
    local mirror = mirror_state.new()
    check_eq(mirror_state.apply_unread(mirror, { type = 'baseline', unread = { 's1', 's2' } }), true)
    check_eq(mirror.unread, { s1 = true, s2 = true })
    check_eq(mirror_state.apply_unread(mirror, { type = 'baseline', unread = { 's3' } }), true)
    check_eq(mirror.unread, { s3 = true })
    check_eq(mirror_state.apply_unread(mirror, { type = 'baseline', unread = { 's3' } }), false)
  end)
  it('changedで1件だけ更新する', function()
    local mirror = mirror_state.new()
    mirror_state.apply_unread(mirror, { type = 'baseline', unread = { 's1' } })
    check_eq(mirror_state.apply_unread(mirror, { type = 'changed', sessionId = 's2', unread = true }), true)
    check_eq(mirror.unread.s2, true)
    check_eq(mirror_state.apply_unread(mirror, { type = 'changed', sessionId = 's2', unread = true }), false)
    check_eq(mirror_state.apply_unread(mirror, { type = 'changed', sessionId = 's1', unread = false }), true)
    check_eq(mirror.unread.s1, nil)
    check_eq(mirror_state.apply_unread(mirror, { type = 'changed', sessionId = 's1', unread = false }), false)
  end)
  it('baselineの不正なidを落とす', function()
    local mirror = mirror_state.new()
    check_eq(mirror_state.apply_unread(mirror, { type = 'baseline', unread = { 's1', '', 2, false } }), true)
    check_eq(mirror.unread, { s1 = true })
  end)
  it('不正な形を無視する', function()
    local mirror = mirror_state.new()
    check_eq(mirror_state.apply_unread(mirror, nil), false)
    check_eq(mirror_state.apply_unread(mirror, { type = 'baseline' }), false)
    check_eq(mirror_state.apply_unread(mirror, { type = 'baseline', unread = 'bad' }), false)
    check_eq(mirror_state.apply_unread(mirror, { type = 'baseline', unread = { s1 = true } }), false)
    check_eq(mirror_state.apply_unread(mirror, { type = 'changed', unread = true }), false)
    check_eq(mirror_state.apply_unread(mirror, { type = 'changed', sessionId = '', unread = true }), false)
    check_eq(mirror_state.apply_unread(mirror, { type = 'changed', sessionId = 's1', unread = 'yes' }), false)
    check_eq(mirror_state.apply_unread(mirror, { type = 'other' }), false)
    check_eq(mirror.unread, {})
  end)
  it('配列でないbaselineで既存の集合を消さない', function()
    local mirror = mirror_state.new()
    mirror_state.apply_unread(mirror, { type = 'baseline', unread = { 's1' } })
    check_eq(mirror_state.apply_unread(mirror, { type = 'baseline', unread = { s2 = true } }), false)
    check_eq(mirror.unread, { s1 = true })
  end)
end)

describe('is_unread', function()
  it('未読のセッションでtrueを返す', function()
    local mirror = mirror_state.new()
    mirror_state.apply_unread(mirror, { type = 'changed', sessionId = 's1', unread = true })
    check_eq(mirror_state.is_unread(mirror, 's1'), true)
  end)
  it('既読や未知のセッションでfalseを返す', function()
    local mirror = mirror_state.new()
    mirror_state.apply_unread(mirror, { type = 'changed', sessionId = 's1', unread = false })
    check_eq(mirror_state.is_unread(mirror, 's1'), false)
    check_eq(mirror_state.is_unread(mirror, 's9'), false)
  end)
end)

describe('clear_unread', function()
  it('未読の集合を消す', function()
    local mirror = mirror_state.new()
    mirror_state.apply_unread(mirror, { type = 'baseline', unread = { 's1' } })
    mirror_state.clear_unread(mirror)
    check_eq(mirror.unread, {})
  end)
end)

describe('busy_count', function()
  it('表示中のbusyセッションを数えない', function()
    local mirror = mirror_state.new()
    mirror_state.set_sessions(mirror, { { id = 's1', status = 'busy' }, { id = 's2', status = 'busy' } })
    mirror_state.open_session(mirror, 's1', {}, 1, { status = 'busy', has_more = false, revision = 1 })
    check_eq(mirror_state.busy_count(mirror), 1)
  end)
  it('openが無ければルートのbusy全件を数える', function()
    local mirror = mirror_state.new()
    mirror_state.set_sessions(mirror, { { id = 's1', status = 'busy' }, { id = 's2', status = 'busy' } })
    check_eq(mirror_state.busy_count(mirror), 2)
  end)
  it('空の一覧では0を返す', function()
    local mirror = mirror_state.new()
    check_eq(mirror_state.busy_count(mirror), 0)
  end)
  it('idleのルートセッションを数えない', function()
    local mirror = mirror_state.new()
    mirror_state.set_sessions(mirror, { { id = 's1', status = 'idle' }, { id = 's2', status = 'busy' } })
    check_eq(mirror_state.busy_count(mirror), 1)
  end)
  it('subagentのbusyは数えない', function()
    local mirror = mirror_state.new()
    mirror_state.set_sessions(
      mirror,
      { { id = 's1', status = 'idle' }, { id = 's2', status = 'busy', origin = 'subagent', parentId = 's1' } }
    )
    check_eq(mirror_state.busy_count(mirror), 0)
  end)
  it('配下のsubagentがbusyで祖先マーク済みのルートは数える', function()
    local mirror = mirror_state.new()
    mirror_state.set_sessions(
      mirror,
      { { id = 's1', status = 'busy' }, { id = 's2', status = 'busy', origin = 'subagent', parentId = 's1' } }
    )
    check_eq(mirror_state.busy_count(mirror), 1)
  end)
end)
