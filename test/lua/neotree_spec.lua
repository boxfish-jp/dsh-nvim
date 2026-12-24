local neotree = require('dsh_nvim.neotree')

local restore_init = nil
local saved_renderer = nil
local saved_manager = nil
local saved_notify = nil

local shown = nil
local notified = nil

local function set_init(value)
  local by_name = package.loaded['dsh_nvim']
  local by_path = package.loaded['dsh_nvim.init']
  package.loaded['dsh_nvim'] = value
  package.loaded['dsh_nvim.init'] = value
  return function()
    package.loaded['dsh_nvim'] = by_name
    package.loaded['dsh_nvim.init'] = by_path
  end
end

local function stub_renderer()
  saved_renderer = package.loaded['neo-tree.ui.renderer']
  shown = nil
  package.loaded['neo-tree.ui.renderer'] = {
    show_nodes = function(nodes, state)
      shown = { nodes = nodes, state = state }
    end,
  }
end

local function unstub_renderer()
  package.loaded['neo-tree.ui.renderer'] = saved_renderer
end

local function stub_init(sessions_fn, open_fn, new_session_fn)
  restore_init = set_init({
    sessions = sessions_fn,
    open = open_fn or function() end,
    new_session = new_session_fn or function() end,
  })
end

local function unstub_init()
  if restore_init ~= nil then
    restore_init()
    restore_init = nil
  end
end

local function with_stubs(init_stub, fn)
  stub_renderer()
  stub_init(init_stub)
  local ok, err = pcall(fn)
  unstub_init()
  unstub_renderer()
  if not ok then
    error(err, 2)
  end
end

describe('neotree to_nodes', function()
  it('部品表を持つ', function()
    check_true(type(neotree.components) == 'table')
    check_true(type(neotree.default_config) == 'table')
  end)
  it('作業場所ごとにまとめる', function()
    local nodes = neotree.to_nodes({
      { id = 's1', title = '一つ目', status = 'idle', cwd = '/home/u/a' },
      { id = 's2', title = '二つ目', status = 'busy', cwd = '/home/u/b' },
      { id = 's3', title = '三つ目', status = 'idle', cwd = '/home/u/a' },
    })
    check_eq(#nodes, 1)
    check_eq(nodes[1].id, 'dsh://sessions')
    check_eq(nodes[1].type, 'dsh_root')
    local dirs = nodes[1].children
    check_eq(#dirs, 2)
    check_eq(dirs[1].id, 'cwd:///home/u/a')
    check_eq(dirs[1].name, '/home/u/a')
    check_eq(dirs[1].type, 'dsh_dir')
    check_true(dirs[1].loaded)
    check_eq(#dirs[1].children, 2)
    check_eq(dirs[1].children[1].id, 's1')
    check_eq(dirs[1].children[1].type, 'dsh_session')
    check_eq(dirs[1].children[2].id, 's3')
    check_eq(dirs[2].id, 'cwd:///home/u/b')
    check_eq(#dirs[2].children, 1)
    check_eq(dirs[2].children[1].id, 's2')
  end)
  it('作業場所の無い行をまとめる', function()
    local nodes = neotree.to_nodes({
      { id = 's1', title = '一つ目', status = 'idle' },
      { id = 's2', title = '二つ目', status = 'idle', cwd = '' },
      { id = 's3', title = '三つ目', status = 'idle', cwd = '/home/u/a' },
    })
    local dirs = nodes[1].children
    check_eq(#dirs, 2)
    check_eq(dirs[1].id, 'cwd://')
    check_eq(dirs[1].name, '(作業場所なし)')
    check_eq(#dirs[1].children, 2)
    check_eq(dirs[2].id, 'cwd:///home/u/a')
  end)
  it('行に作業場所を繰り返さない', function()
    local nodes = neotree.to_nodes({
      { id = 's1', title = '一つ目', status = 'idle', cwd = '/home/u/a' },
    })
    local row = nodes[1].children[1].children[1]
    check_true(string.find(row.name, '/home/u/a', 1, true) == nil)
  end)
  it('セッション行に正規化した作業場所を運ぶ', function()
    local nodes = neotree.to_nodes({
      { id = 's1', title = '一つ目', status = 'idle', cwd = '/home/u/a/' },
      { id = 's2', title = '二つ目', status = 'idle' },
    })
    local with_cwd = nodes[1].children[1].children[1]
    check_eq(with_cwd.extra.cwd, '/home/u/a')
    local without_cwd = nodes[1].children[2].children[1]
    check_eq(without_cwd.extra.cwd, '')
  end)
  it('文字列でない作業場所は無い扱いにする', function()
    local nodes = neotree.to_nodes({
      { id = 's1', title = '一つ目', status = 'idle', cwd = 123 },
    })
    local dirs = nodes[1].children
    check_eq(#dirs, 1)
    check_eq(dirs[1].name, '(作業場所なし)')
    check_eq(#dirs[1].children, 1)
  end)
  it('subagent行をツリーに出さない', function()
    local nodes = neotree.to_nodes({
      { id = 's1', title = '一つ目', status = 'busy', cwd = '/home/u/a' },
      { id = 's2', title = '子', status = 'busy', origin = 'subagent', parentId = 's1', cwd = '/home/u/a' },
    })
    local dirs = nodes[1].children
    check_eq(#dirs, 1)
    check_eq(#dirs[1].children, 1)
    check_eq(dirs[1].children[1].id, 's1')
  end)
  it('全行がsubagentなら空表示にする', function()
    local nodes = neotree.to_nodes({
      { id = 's2', title = '子', status = 'busy', origin = 'subagent', parentId = 's1', cwd = '/home/u/a' },
    })
    check_eq(#nodes[1].children, 1)
    check_eq(nodes[1].children[1].type, 'dsh_empty')
  end)
  it('末尾の区切りを無視して同じ場所にまとめる', function()
    local nodes = neotree.to_nodes({
      { id = 's1', title = '一つ目', status = 'idle', cwd = '/home/u/a' },
      { id = 's2', title = '二つ目', status = 'idle', cwd = '/home/u/a/' },
    })
    local dirs = nodes[1].children
    check_eq(#dirs, 1)
    check_eq(dirs[1].name, '/home/u/a')
    check_eq(#dirs[1].children, 2)
  end)
  it('根だけは区切りを残す', function()
    local nodes = neotree.to_nodes({
      { id = 's1', title = '一つ目', status = 'idle', cwd = '/' },
    })
    check_eq(nodes[1].children[1].name, '/')
  end)
  it('空は見出し語を添える', function()
    local nodes = neotree.to_nodes({}, 'ないよ')
    check_eq(#nodes[1].children, 1)
    check_eq(nodes[1].children[1].type, 'dsh_empty')
    check_eq(nodes[1].children[1].name, 'ないよ')
  end)
  it('空の見出し語が無くても名前を持つ', function()
    local nodes = neotree.to_nodes({})
    check_eq(nodes[1].children[1].type, 'dsh_empty')
    check_eq(nodes[1].children[1].name, '(セッションなし)')
  end)
  it('一覧の見出しは既定で作業場所を添える', function()
    local label =
      require('dsh_nvim.ui').session_label({ id = 's1', title = '一つ目', status = 'idle', cwd = '/home/u/a' })
    check_eq(label, '一つ目 /home/u/a')
  end)
  it('見出しに状態と識別子を含めない', function()
    local label = require('dsh_nvim.ui').session_label(
      { id = 'session-abcdef', title = '一つ目', status = 'busy', cwd = '/home/u/a' },
      false
    )
    check_eq(label, '一つ目')
  end)
  it('題が無ければ断片で見出しを作る', function()
    local label =
      require('dsh_nvim.ui').session_label({ sessionId = 's9', snippet = '断片', status = 'busy', cwd = '/home/u/a' })
    check_eq(label, '断片 /home/u/a')
  end)
  it('既定では作業場所ごとに5件まで出して残りをまとめる', function()
    local entries = {}
    for i = 1, 6 do
      entries[i] = { id = 's' .. i, title = 'T' .. i, status = 'idle', cwd = '/home/u/a' }
    end
    local nodes = neotree.to_nodes(entries)
    local children = nodes[1].children[1].children
    check_eq(#children, 6)
    check_eq(children[1].id, 's1')
    check_eq(children[5].id, 's5')
    check_eq(children[6].type, 'dsh_more')
    check_eq(children[6].id, 'more:///home/u/a')
  end)
  it('残りの件数を添える', function()
    local entries = {}
    for i = 1, 8 do
      entries[i] = { id = 's' .. i, title = 'T' .. i, status = 'idle', cwd = '/home/u/a' }
    end
    local children = neotree.to_nodes(entries)[1].children[1].children
    check_eq(children[#children].name, '… 他 3 件')
  end)
  it('上限を上げるとその分だけ出す', function()
    local entries = {}
    for i = 1, 6 do
      entries[i] = { id = 's' .. i, title = 'T' .. i, status = 'idle', cwd = '/home/u/a' }
    end
    local children = neotree.to_nodes(entries, nil, { ['/home/u/a'] = 10 })[1].children[1].children
    check_eq(#children, 6)
    check_eq(children[6].id, 's6')
  end)
  it('上限が件数以上ならまとめない', function()
    local entries = {}
    for i = 1, 5 do
      entries[i] = { id = 's' .. i, title = 'T' .. i, status = 'idle', cwd = '/home/u/a' }
    end
    local children = neotree.to_nodes(entries)[1].children[1].children
    check_eq(#children, 5)
    check_eq(children[5].id, 's5')
  end)
  it('上限は作業場所ごとに独立する', function()
    local entries = {}
    for i = 1, 6 do
      entries[#entries + 1] = { id = 'a' .. i, title = 'A' .. i, status = 'idle', cwd = '/home/u/a' }
      entries[#entries + 1] = { id = 'b' .. i, title = 'B' .. i, status = 'idle', cwd = '/home/u/b' }
    end
    local dirs = neotree.to_nodes(entries, nil, { ['/home/u/a'] = 10 })[1].children
    check_eq(#dirs[1].children, 6)
    check_eq(dirs[1].children[6].id, 'a6')
    check_eq(#dirs[2].children, 6)
    check_eq(dirs[2].children[6].type, 'dsh_more')
  end)
  it('上限の異常値は既定に戻す', function()
    local entries = {}
    for i = 1, 6 do
      entries[i] = { id = 's' .. i, title = 'T' .. i, status = 'idle', cwd = '/home/u/a' }
    end
    for _, bad in ipairs({ 0, -3, 'x' }) do
      local children = neotree.to_nodes(entries, nil, { ['/home/u/a'] = bad })[1].children[1].children
      check_eq(#children, 6)
      check_eq(children[6].type, 'dsh_more')
    end
  end)
  it('上限の表を書き換えない', function()
    local entries = {}
    for i = 1, 6 do
      entries[i] = { id = 's' .. i, title = 'T' .. i, status = 'idle', cwd = '/home/u/a' }
    end
    local limits = { ['/home/u/a'] = 10 }
    neotree.to_nodes(entries, nil, limits)
    check_eq(limits['/home/u/a'], 10)
    check_eq(limits['/home/u/b'], nil)
  end)
  it('作業場所が空でもまとめの行に印を付ける', function()
    local entries = {}
    for i = 1, 6 do
      entries[i] = { id = 's' .. i, title = 'T' .. i, status = 'idle' }
    end
    local dirs = neotree.to_nodes(entries)[1].children
    check_eq(dirs[1].name, '(作業場所なし)')
    check_eq(dirs[1].children[6].id, 'more://')
  end)
  it('根のまとめの行は根の印を持つ', function()
    local entries = {}
    for i = 1, 6 do
      entries[i] = { id = 's' .. i, title = 'T' .. i, status = 'idle', cwd = '/' }
    end
    local dirs = neotree.to_nodes(entries)[1].children
    check_eq(dirs[1].children[6].id, 'more:///')
  end)
  it('残りが1件でも件数を添える', function()
    local entries = {}
    for i = 1, 6 do
      entries[i] = { id = 's' .. i, title = 'T' .. i, status = 'idle', cwd = '/home/u/a' }
    end
    check_eq(neotree.to_nodes(entries)[1].children[1].children[6].name, '… 他 1 件')
  end)
end)

describe('neotree icon', function()
  local function fake_node(node_type, expanded, status, unread)
    return {
      type = node_type,
      extra = (status ~= nil or unread ~= nil) and { status = status, unread = unread } or nil,
      is_expanded = function(_self)
        return expanded == true
      end,
    }
  end
  it('閉じたまとまりは閉じたフォルダの印を出す', function()
    local icon = neotree.components.dsh_icon({}, fake_node('dsh_dir', false), {})
    check_eq(icon.text, '\239\129\187 ')
    check_eq(icon.highlight, 'NeoTreeDirectoryIcon')
  end)
  it('開いたまとまりは開いたフォルダの印を出す', function()
    local icon = neotree.components.dsh_icon({}, fake_node('dsh_dir', true), {})
    check_eq(icon.text, '\239\129\188 ')
    check_eq(icon.highlight, 'NeoTreeDirectoryIcon')
  end)
  it('実行中のセッションはスピナーの印を出す', function()
    local icon = neotree.components.dsh_icon({}, fake_node('dsh_session', false, 'busy'), {})
    check_eq(icon.text, '⠋ ')
    check_eq(icon.highlight, 'DshNvimSessionBusy')
  end)
  it('未読のセッションは塗りつぶし丸の印を出す', function()
    local icon = neotree.components.dsh_icon({}, fake_node('dsh_session', false, 'idle', true), {})
    check_eq(icon.text, '● ')
    check_eq(icon.highlight, 'DshNvimSessionUnread')
  end)
  it('実行中は未読より優先する', function()
    local icon = neotree.components.dsh_icon({}, fake_node('dsh_session', false, 'busy', true), {})
    check_eq(icon.text, '⠋ ')
    check_eq(icon.highlight, 'DshNvimSessionBusy')
  end)
  it('待機中のセッションは白丸の印を出す', function()
    local icon = neotree.components.dsh_icon({}, fake_node('dsh_session', false, 'idle'), {})
    check_eq(icon.text, '○ ')
    check_eq(icon.highlight, 'DshNvimSessionIdle')
  end)
  it('知らない状態は待機の印を出す', function()
    local icon = neotree.components.dsh_icon({}, fake_node('dsh_session', false, 'queued'), {})
    check_eq(icon.text, '○ ')
    check_eq(icon.highlight, 'DshNvimSessionIdle')
  end)
  it('表でないノードでは壊れない', function()
    local icon = neotree.components.dsh_icon({}, nil, {})
    check_eq(icon.text, '')
    check_eq(icon.highlight, 'NeoTreeFileIcon')
    local other = neotree.components.dsh_icon({}, 'ノード', {})
    check_eq(other.text, '')
  end)
  it('展開状態を持たないまとまりは閉じたフォルダの印を出す', function()
    local icon = neotree.components.dsh_icon({}, { type = 'dsh_dir' }, {})
    check_eq(icon.text, '\239\129\187 ')
    check_eq(icon.highlight, 'NeoTreeDirectoryIcon')
  end)
  it('状態の無いセッションは待機の印を出す', function()
    local icon = neotree.components.dsh_icon({}, fake_node('dsh_session', false, nil), {})
    check_eq(icon.text, '○ ')
  end)
  it('知らない型では壊れない', function()
    local icon = neotree.components.dsh_icon({}, fake_node('dsh_root', false), {})
    check_eq(icon.text, '')
  end)
  it('セッション行の状態を運ぶ', function()
    local nodes = neotree.to_nodes({
      { id = 's1', title = '一つ目', status = 'busy', unread = true, cwd = '/home/u/a' },
    })
    local row = nodes[1].children[1].children[1]
    check_true(type(row.extra) == 'table')
    check_eq(row.extra.status, 'busy')
    check_eq(row.extra.unread, true)
    check_eq(row.type, 'dsh_session')
  end)
  it('行のrendererに印の部品が入る', function()
    local renderers = neotree.default_config.renderers
    check_eq(renderers.dsh_dir[2][1], 'dsh_icon')
    check_eq(renderers.dsh_session[2][1], 'dsh_icon')
  end)
  it('部品表は共通の表を書き換えない', function()
    local sentinel = {
      sentinel_part = function()
        return {}
      end,
    }
    local previous_preload = package.preload['neo-tree.sources.common.components']
    local previous_common = package.loaded['neo-tree.sources.common.components']
    local previous_loaded = package.loaded['dsh_nvim.neotree']
    package.preload['neo-tree.sources.common.components'] = function()
      return sentinel
    end
    package.loaded['neo-tree.sources.common.components'] = nil
    package.loaded['dsh_nvim.neotree'] = nil
    local ok, err = pcall(function()
      local fresh = require('dsh_nvim.neotree')
      check_eq(sentinel.dsh_icon, nil)
      check_eq(fresh.components.sentinel_part, sentinel.sentinel_part)
      check_true(type(fresh.components.dsh_icon) == 'function')
      check_true(fresh.components ~= sentinel)
    end)
    package.preload['neo-tree.sources.common.components'] = previous_preload
    package.loaded['neo-tree.sources.common.components'] = previous_common
    package.loaded['dsh_nvim.neotree'] = previous_loaded
    if not ok then
      error(err, 2)
    end
  end)
end)

describe('neotree navigate', function()
  it('応答前には案内を描かず応答後に列を描く', function()
    local respond = nil
    with_stubs(function(callback)
      respond = callback
      return true
    end, function()
      local state = {}
      local fired = false
      neotree.navigate(state, nil, nil, function()
        fired = true
      end)
      check_true(shown == nil)
      respond({ { id = 's9', title = '九', status = 'idle' } })
      check_true(shown ~= nil)
      check_true(shown.state == state)
      check_eq(shown.nodes[1].children[1].type, 'dsh_dir')
      check_eq(shown.nodes[1].children[1].children[1].id, 's9')
      vim.wait(500, function()
        return fired
      end)
      check_true(fired)
    end)
  end)
  it('未接続は親切文言を描いて終える', function()
    with_stubs(function(callback)
      return false
    end, function()
      local state = {}
      local fired = false
      neotree.navigate(state, nil, nil, function()
        fired = true
      end)
      check_true(shown ~= nil)
      check_eq(shown.nodes[1].children[1].type, 'dsh_empty')
      check_true(string.find(shown.nodes[1].children[1].name, 'DshConnect', 1, true) ~= nil)
      vim.wait(500, function()
        return fired
      end)
      check_true(fired)
    end)
  end)
end)

describe('neotree commands', function()
  it('会話の行で開く', function()
    local opened = nil
    with_stubs(function(callback) end, function()
      package.loaded['dsh_nvim'].open = function(id)
        opened = id
      end
      local node = {
        type = 'dsh_session',
        get_id = function()
          return 's4'
        end,
      }
      neotree.commands.open_session({
        tree = {
          get_node = function()
            return node
          end,
        },
      })
      check_eq(opened, 's4')
    end)
  end)
  local function press_new_session(node)
    local created = nil
    local messages = {}
    local original_notify = vim.notify
    vim.notify = function(message)
      messages[#messages + 1] = message
    end
    local ok, err = pcall(function()
      with_stubs(function(callback) end, function()
        package.loaded['dsh_nvim'].new_session = function(cwd)
          created = cwd
        end
        neotree.commands.new_session({
          tree = {
            get_node = function()
              return node
            end,
          },
        })
      end)
    end)
    vim.notify = original_notify
    if not ok then
      error(err, 2)
    end
    return created, messages
  end
  it('まとまりの行ではその作業場所でnew_sessionを呼ぶ', function()
    local created = press_new_session({
      type = 'dsh_dir',
      get_id = function()
        return 'cwd:///home/u/a'
      end,
    })
    check_eq(created, '/home/u/a')
  end)
  it('セッションの行ではextraの作業場所でnew_sessionを呼ぶ', function()
    local created = press_new_session({
      type = 'dsh_session',
      extra = { cwd = '/home/u/b' },
      get_id = function()
        return 's4'
      end,
    })
    check_eq(created, '/home/u/b')
  end)
  it('残りの行ではその作業場所でnew_sessionを呼ぶ', function()
    local created = press_new_session({
      type = 'dsh_more',
      get_id = function()
        return 'more:///home/u/many'
      end,
    })
    check_eq(created, '/home/u/many')
  end)
  it('作業場所なしの行ではnew_sessionを呼ばずに知らせる', function()
    local created, messages = press_new_session({
      type = 'dsh_dir',
      get_id = function()
        return 'cwd://'
      end,
    })
    check_eq(created, nil)
    check_eq(#messages, 1)
    check_true(string.find(messages[1], '作業場所が分からない', 1, true) ~= nil)
  end)
  it('空や根の行ではnew_sessionを呼ばずに知らせる', function()
    for _, node_type in ipairs({ 'dsh_empty', 'dsh_root' }) do
      local created, messages = press_new_session({
        type = node_type,
        get_id = function()
          return 'x'
        end,
      })
      check_eq(created, nil)
      check_eq(#messages, 1)
      check_true(string.find(messages[1], '作業場所が分からない', 1, true) ~= nil)
    end
  end)
  it('extraを持たないセッションの行ではnew_sessionを呼ばずに知らせる', function()
    local created, messages = press_new_session({
      type = 'dsh_session',
      get_id = function()
        return 's4'
      end,
    })
    check_eq(created, nil)
    check_eq(#messages, 1)
    check_true(string.find(messages[1], '作業場所が分からない', 1, true) ~= nil)
  end)
  it('作業場所なしの残りの行ではnew_sessionを呼ばずに知らせる', function()
    local created, messages = press_new_session({
      type = 'dsh_more',
      get_id = function()
        return 'more://'
      end,
    })
    check_eq(created, nil)
    check_eq(#messages, 1)
    check_true(string.find(messages[1], '作業場所が分からない', 1, true) ~= nil)
  end)
  it('作業場所が空のセッションの行ではnew_sessionを呼ばずに知らせる', function()
    local created, messages = press_new_session({
      type = 'dsh_session',
      extra = { cwd = '' },
      get_id = function()
        return 's4'
      end,
    })
    check_eq(created, nil)
    check_eq(#messages, 1)
    check_true(string.find(messages[1], '作業場所が分からない', 1, true) ~= nil)
  end)
  it('行が無ければnew_sessionを呼ばずに知らせない', function()
    local created, messages = press_new_session(nil)
    check_eq(created, nil)
    check_eq(messages, {})
  end)
  it('空行では開かない', function()
    local opened = nil
    with_stubs(function(callback) end, function()
      package.loaded['dsh_nvim'].open = function(id)
        opened = id
      end
      neotree.commands.open_session({
        tree = {
          get_node = function()
            return { type = 'dsh_empty' }
          end,
        },
      })
      check_true(opened == nil)
    end)
  end)
  it('作業場所の行は畳む', function()
    local saved = package.loaded['neo-tree.sources.common.commands']
    local toggled = nil
    package.loaded['neo-tree.sources.common.commands'] = {
      toggle_node = function(state)
        toggled = state
      end,
    }
    local ok, err = pcall(function()
      local opened = nil
      with_stubs(function(callback) end, function()
        package.loaded['dsh_nvim'].open = function(id)
          opened = id
        end
        local state = {
          tree = {
            get_node = function()
              return {
                type = 'dsh_dir',
                get_id = function()
                  return 'cwd:///home/u'
                end,
                is_expanded = function()
                  return false
                end,
              }
            end,
            get_nodes = function()
              return {}
            end,
          },
        }
        neotree.commands.open_session(state)
        check_eq(toggled, state)
        check_true(opened == nil)
      end)
    end)
    package.loaded['neo-tree.sources.common.commands'] = saved
    if not ok then
      error(err, 0)
    end
  end)
  it('畳む命令が無ければ知らせる', function()
    local saved = package.loaded['neo-tree.sources.common.commands']
    local saved_preload = package.preload['neo-tree.sources.common.commands']
    package.loaded['neo-tree.sources.common.commands'] = nil
    package.preload['neo-tree.sources.common.commands'] = function()
      error('absent')
    end
    local original_notify = vim.notify
    local captured_notify = nil
    vim.notify = function(message)
      captured_notify = message
    end
    local ok, err = pcall(function()
      with_stubs(function(callback) end, function()
        neotree.commands.open_session({
          tree = {
            get_node = function()
              return {
                type = 'dsh_dir',
                is_expanded = function()
                  return false
                end,
              }
            end,
          },
        })
      end)
    end)
    vim.notify = original_notify
    package.preload['neo-tree.sources.common.commands'] = saved_preload
    package.loaded['neo-tree.sources.common.commands'] = saved
    if not ok then
      error(err, 0)
    end
    check_true(captured_notify ~= nil)
    check_true(string.find(captured_notify, 'commands', 1, true) ~= nil)
  end)
  it('畳む命令が失敗したら知らせる', function()
    local saved = package.loaded['neo-tree.sources.common.commands']
    package.loaded['neo-tree.sources.common.commands'] = {
      toggle_node = function()
        error('壊れた')
      end,
    }
    local original_notify = vim.notify
    local captured_notify = nil
    vim.notify = function(message)
      captured_notify = message
    end
    local ok, err = pcall(function()
      with_stubs(function(callback) end, function()
        neotree.commands.open_session({
          tree = {
            get_node = function()
              return {
                type = 'dsh_dir',
                is_expanded = function()
                  return false
                end,
              }
            end,
          },
        })
      end)
    end)
    vim.notify = original_notify
    package.loaded['neo-tree.sources.common.commands'] = saved
    if not ok then
      error(err, 0)
    end
    check_true(captured_notify ~= nil)
    check_true(string.find(captured_notify, '壊れた', 1, true) ~= nil)
  end)
  it('残りの行で上限を増やして取り直す', function()
    local original_manager = package.loaded['neo-tree.sources.manager']
    local navigated = 0
    local entries = {}
    for i = 1, 6 do
      entries[i] = { id = 'm' .. i, title = 'M' .. i, status = 'idle', cwd = '/home/u/many' }
    end
    package.loaded['neo-tree.sources.manager'] = {
      navigate = function(source, _, _, callback)
        navigated = navigated + 1
        neotree.navigate({ name = source }, nil, nil, callback)
      end,
    }
    local opened = nil
    local ok, err = pcall(function()
      with_stubs(function(callback)
        callback(entries)
        return true
      end, function()
        package.loaded['dsh_nvim'].open = function(id)
          opened = id
        end
        neotree.commands.open_session({
          tree = {
            get_node = function()
              return {
                type = 'dsh_more',
                get_id = function()
                  return 'more:///home/u/many'
                end,
              }
            end,
          },
        })
        check_eq(navigated, 1)
        check_true(opened == nil)
        check_eq(#shown.nodes[1].children[1].children, 6)
        check_eq(shown.nodes[1].children[1].children[6].type, 'dsh_session')
        check_eq(shown.nodes[1].children[1].children[6].id, 'm6')
      end)
    end)
    package.loaded['neo-tree.sources.manager'] = original_manager
    if not ok then
      error(err, 0)
    end
  end)
  it('開いていないまとまりは取り直さない', function()
    local original_manager = package.loaded['neo-tree.sources.manager']
    local saved_commands = package.loaded['neo-tree.sources.common.commands']
    local navigated = 0
    local entries = {}
    for i = 1, 12 do
      entries[i] = { id = 'a' .. i, title = 'A' .. i, status = 'idle', cwd = '/home/u/a' }
    end
    for i = 1, 3 do
      entries[#entries + 1] = { id = 'b' .. i, title = 'B' .. i, status = 'idle', cwd = '/home/u/b' }
    end
    package.loaded['neo-tree.sources.manager'] = {
      navigate = function(source, _, _, callback)
        navigated = navigated + 1
        neotree.navigate({ name = source }, nil, nil, callback)
      end,
    }
    package.loaded['neo-tree.sources.common.commands'] = {
      toggle_node = function() end,
    }
    local function press(node)
      neotree.commands.open_session({
        tree = {
          get_node = function()
            return node
          end,
          get_nodes = function()
            return {}
          end,
        },
      })
    end
    local ok, err = pcall(function()
      with_stubs(function(callback)
        callback(entries)
        return true
      end, function()
        press({
          type = 'dsh_more',
          get_id = function()
            return 'more:///home/u/a'
          end,
        })
        check_eq(navigated, 1)
        press({
          type = 'dsh_dir',
          get_id = function()
            return 'cwd:///home/u/b'
          end,
          is_expanded = function()
            return true
          end,
        })
        check_eq(navigated, 1)
        press({
          type = 'dsh_more',
          get_id = function()
            return 'more:///home/u/a'
          end,
        })
        check_eq(#shown.nodes[1].children[1].children, 12)
        check_eq(shown.nodes[1].children[1].children[12].type, 'dsh_session')
        press({
          type = 'dsh_dir',
          get_id = function()
            return 'cwd:///home/u/a'
          end,
          is_expanded = function()
            return false
          end,
        })
        check_eq(navigated, 2)
      end)
    end)
    package.loaded['neo-tree.sources.manager'] = original_manager
    package.loaded['neo-tree.sources.common.commands'] = saved_commands
    if not ok then
      error(err, 0)
    end
  end)
end)

describe('neotree setup', function()
  it('管理がいなければ知らせる', function()
    saved_manager = package.loaded['neo-tree.sources.manager']
    package.loaded['neo-tree.sources.manager'] = nil
    local saved_preload = package.preload['neo-tree.sources.manager']
    package.preload['neo-tree.sources.manager'] = function()
      error('absent')
    end
    saved_notify = vim.notify
    notified = nil
    vim.notify = function(message, level)
      notified = message
    end
    local ok, err = pcall(function()
      neotree.setup({}, {})
    end)
    vim.notify = saved_notify
    package.preload['neo-tree.sources.manager'] = saved_preload
    package.loaded['neo-tree.sources.manager'] = saved_manager
    if not ok then
      error(err, 2)
    end
    check_true(notified ~= nil)
    check_true(string.find(notified, 'neo-tree', 1, true) ~= nil)
  end)
end)

local saved_events = nil
local saved_source_manager = nil
local subs = nil
local navigations = nil
local window_state = nil
local window_open = true
local connected_watch = nil
local connected_watch_count = 0
local connected_unwatch_count = 0

local function stub_refresh_world()
  saved_events = package.loaded['neo-tree.events']
  saved_source_manager = package.loaded['neo-tree.sources.manager']
  saved_renderer = package.loaded['neo-tree.ui.renderer']
  package.loaded['dsh_nvim.neotree'] = nil
  neotree = require('dsh_nvim.neotree')
  subs = {}
  navigations = {}
  window_state = nil
  window_open = true
  connected_watch = nil
  connected_watch_count = 0
  connected_unwatch_count = 0
  package.loaded['neo-tree.events'] = {
    subscribe = function(def)
      subs[def.event] = def
    end,
  }
  package.loaded['neo-tree.sources.manager'] = {
    get_state_for_window = function()
      return window_state
    end,
    get_state = function(name)
      if window_state == nil or window_state.name ~= name then
        return nil
      end
      return window_state
    end,
    navigate = function(source, path, path_to_reveal, callback)
      navigations[#navigations + 1] = { source = source, callback = callback }
      neotree.navigate({ name = source }, nil, nil, callback)
    end,
  }
  package.loaded['neo-tree.ui.renderer'] = {
    show_nodes = function(nodes, state)
      shown = { nodes = nodes, state = state }
    end,
    window_exists = function(state)
      return state ~= nil and window_open
    end,
  }
  restore_init = set_init({
    sessions = function(callback) end,
    open = function(id) end,
    new_session = function(cwd) end,
    on_connected = function(fn)
      connected_watch_count = connected_watch_count + 1
      connected_watch = fn
      return function()
        connected_unwatch_count = connected_unwatch_count + 1
        if connected_watch == fn then
          connected_watch = nil
        end
      end
    end,
  })
end

local function unstub_refresh_world()
  package.loaded['neo-tree.events'] = saved_events
  package.loaded['neo-tree.sources.manager'] = saved_source_manager
  package.loaded['neo-tree.ui.renderer'] = saved_renderer
  if restore_init ~= nil then
    restore_init()
    restore_init = nil
  end
end

local function with_refresh_world(fn)
  stub_refresh_world()
  local ok, err = pcall(fn)
  unstub_refresh_world()
  if not ok then
    error(err, 2)
  end
end

local function dir_node(id, expanded)
  local node = { type = 'dsh_dir', id = id, expanded = expanded }
  node.get_id = function()
    return node.id
  end
  node.is_expanded = function()
    return node.expanded
  end
  node.get_child_ids = function()
    return {}
  end
  return node
end

local function collapse_state(dirs, current)
  local roots = {}
  local by_id = {}
  for _, dir in ipairs(dirs) do
    local id = dir:get_id()
    by_id[id] = dir
    roots[#roots + 1] = {
      get_child_ids = function()
        return { id }
      end,
    }
  end
  return {
    name = 'dsh_sessions',
    tree = {
      get_nodes = function()
        return roots
      end,
      get_node = function(_, id)
        if id == nil then
          return by_id[current]
        end
        return by_id[id]
      end,
    },
  }
end

local function stub_commands(calls)
  package.loaded['neo-tree.sources.common.commands'] = {
    toggle_node = function(state)
      calls[#calls + 1] = 'toggle'
      local node = state.tree:get_node()
      if node ~= nil then
        node.expanded = not node.expanded
      end
    end,
    close_node = function(state)
      calls[#calls + 1] = 'close'
      local node = state.tree:get_node()
      if node ~= nil then
        node.expanded = false
      end
    end,
    close_all_nodes = function()
      calls[#calls + 1] = 'close_all'
    end,
  }
end

local function press_more(id)
  neotree.commands.open_session({
    tree = {
      get_node = function()
        return {
          type = 'dsh_more',
          get_id = function()
            return id
          end,
        }
      end,
    },
  })
end

local function many_entries(prefix, cwd, count)
  local entries = {}
  for i = 1, count do
    entries[i] = { id = prefix .. i, title = prefix .. i, status = 'idle', cwd = cwd }
  end
  return entries
end

describe('neotree mappings', function()
  local disabled_keys = {
    '<space>',
    '<C-s>',
    '<Tab>',
    '<C-S-i>',
    '<C-;>',
    '<2-LeftMouse>',
    'P',
    '<C-f>',
    '<C-b>',
    'l',
    'h',
    'S',
    's',
    't',
    'w',
    'A',
    'd',
    'T',
    'u',
    'U',
    'r',
    'y',
    'x',
    'p',
    '<C-r>',
    'c',
    'm',
  }
  it('存在しないコマンドのキーは無効化する', function()
    local mappings = neotree.default_config.window.mappings
    for _, key in ipairs(disabled_keys) do
      check_eq(mappings[key], 'none')
    end
  end)
  it('aはnew_sessionに割り当てる', function()
    local mappings = neotree.default_config.window.mappings
    check_eq(mappings['a'], 'new_session')
    check_true(type(neotree.commands.new_session) == 'function')
  end)
  it('共通コマンドを取り込んで残したキーは実在する', function()
    local saved_preload = package.preload['neo-tree.sources.common.commands']
    local saved_cc = package.loaded['neo-tree.sources.common.commands']
    local saved_self = package.loaded['dsh_nvim.neotree']
    local keeper = function() end
    local fake = {
      close_window = keeper,
      cancel = keeper,
      show_help = keeper,
      prev_source = keeper,
      next_source = keeper,
      toggle_auto_expand_width = keeper,
      delete = keeper,
      open = keeper,
      open_tabnew = keeper,
      cut_to_clipboard = keeper,
    }
    fake._add_common_commands = function(to, pattern)
      for name, fn in pairs(fake) do
        if type(name) == 'string' and not to[name] and (not pattern or name:find(pattern)) and not name:find('^_') then
          to[name] = fn
        end
      end
    end
    package.preload['neo-tree.sources.common.commands'] = function()
      return fake
    end
    package.loaded['neo-tree.sources.common.commands'] = nil
    package.loaded['dsh_nvim.neotree'] = nil
    local ok, err = pcall(function()
      local fresh = require('dsh_nvim.neotree')
      check_eq(fresh.commands.close_window, keeper)
      check_eq(fresh.commands.cancel, keeper)
      check_eq(fresh.commands.show_help, keeper)
      check_eq(fresh.commands.prev_source, keeper)
      check_eq(fresh.commands.next_source, keeper)
      check_eq(fresh.commands.toggle_auto_expand_width, keeper)
      check_eq(fresh.commands.delete, nil)
      check_eq(fresh.commands.open, nil)
      check_eq(fresh.commands.open_tabnew, nil)
      check_eq(fresh.commands.cut_to_clipboard, nil)
      local mappings = fresh.default_config.window.mappings
      for _, value in pairs(mappings) do
        if value ~= 'none' then
          check_true(type(fresh.commands[value]) == 'function')
        end
      end
      check_true(type(fresh.commands.refresh) == 'function')
      check_eq(mappings['<cr>'], 'open_session')
      check_eq(mappings['<space>'], 'none')
      check_eq(mappings['C'], 'close_dir')
      check_eq(mappings['z'], 'close_all_dirs')
    end)
    package.preload['neo-tree.sources.common.commands'] = saved_preload
    package.loaded['neo-tree.sources.common.commands'] = saved_cc
    package.loaded['dsh_nvim.neotree'] = saved_self
    if not ok then
      error(err, 0)
    end
  end)
end)

describe('neotree refresh', function()
  it('窓に入り直すと自源だけ取り直す', function()
    with_refresh_world(function()
      neotree.setup({}, {})
      check_true(subs['neo_tree_buffer_enter'] ~= nil)
      check_eq(subs['neo_tree_buffer_enter'].event, 'neo_tree_buffer_enter')
      window_state = { name = 'dsh_sessions' }
      subs['neo_tree_buffer_enter'].handler()
      check_eq(#navigations, 1)
      check_eq(navigations[1].source, 'dsh_sessions')
      window_state = { name = 'filesystem' }
      subs['neo_tree_buffer_enter'].handler()
      check_eq(#navigations, 1)
      window_state = nil
      subs['neo_tree_buffer_enter'].handler()
      check_eq(#navigations, 1)
    end)
  end)
  it('入り直しの取り直しは一度に収まる', function()
    with_refresh_world(function()
      local pending = nil
      package.loaded['dsh_nvim'].sessions = function(callback)
        pending = callback
        return true
      end
      package.loaded['neo-tree.sources.manager'].navigate = function(source, path, path_to_reveal, callback)
        navigations[#navigations + 1] = { source = source }
        neotree.navigate({ name = source }, nil, nil, callback)
      end
      neotree.setup({}, {})
      window_state = { name = 'dsh_sessions' }
      subs['neo_tree_buffer_enter'].handler()
      check_eq(#navigations, 1)
      subs['neo_tree_buffer_enter'].handler()
      check_eq(#navigations, 1)
      pending({ { id = 's1', title = 'T', status = 'idle' } })
      subs['neo_tree_buffer_enter'].handler()
      check_eq(#navigations, 2)
      pending({})
    end)
  end)
  it('取得失敗でも callback を呼ぶ', function()
    with_refresh_world(function()
      local before = shown
      package.loaded['dsh_nvim'].sessions = function(callback)
        callback(nil, { code = -32002, message = 'boom' })
        return true
      end
      local done = 0
      neotree.navigate({ name = 'dsh_sessions' }, nil, nil, function()
        done = done + 1
      end)
      vim.wait(50)
      check_eq(done, 1)
      check_true(shown == before)
    end)
  end)
  it('接続すると窓がある時だけ取り直す', function()
    with_refresh_world(function()
      neotree.setup({}, {})
      check_true(connected_watch ~= nil)
      connected_watch()
      check_eq(#navigations, 0)
      window_state = { name = 'filesystem' }
      connected_watch()
      check_eq(#navigations, 0)
      window_state = { name = 'dsh_sessions' }
      connected_watch()
      check_eq(#navigations, 1)
    end)
  end)
  it('窓が閉じていれば接続でも取り直さない', function()
    with_refresh_world(function()
      neotree.setup({}, {})
      window_state = { name = 'dsh_sessions' }
      window_open = false
      connected_watch()
      check_eq(#navigations, 0)
    end)
  end)
  it('二重設定でも接続購読は一つ', function()
    with_refresh_world(function()
      neotree.setup({}, {})
      neotree.setup({}, {})
      check_eq(connected_watch_count, 2)
      check_eq(connected_unwatch_count, 1)
      check_true(connected_watch ~= nil)
    end)
  end)
  it('二重設定でも購読は一つ', function()
    with_refresh_world(function()
      package.loaded['dsh_nvim.neotree'] = nil
      neotree = require('dsh_nvim.neotree')
      local sub_defs = {}
      local unsubs = {}
      package.loaded['neo-tree.events'] = {
        subscribe = function(def)
          sub_defs[#sub_defs + 1] = def
        end,
        unsubscribe = function(def)
          unsubs[#unsubs + 1] = def
        end,
      }
      neotree.setup({}, {})
      neotree.setup({}, {})
      check_eq(#sub_defs, 2)
      check_eq(#unsubs, 1)
      check_true(unsubs[1] == sub_defs[1])
    end)
  end)
  it('畳むと上限を戻して取り直す', function()
    with_refresh_world(function()
      local calls = {}
      stub_commands(calls)
      local entries = many_entries('c', '/home/u/c', 12)
      package.loaded['dsh_nvim'].sessions = function(callback)
        callback(entries)
        return true
      end
      neotree.setup({}, {})
      press_more('more:///home/u/c')
      check_eq(#shown.nodes[1].children[1].children, 11)
      local dir = dir_node('cwd:///home/u/c', true)
      local count = #navigations
      neotree.commands.toggle_dir(collapse_state({ dir }, dir:get_id()))
      check_eq(#calls, 1)
      check_eq(#navigations, count + 1)
      check_eq(#shown.nodes[1].children[1].children, 6)
      check_eq(shown.nodes[1].children[1].children[6].type, 'dsh_more')
    end)
  end)
  it('開く時は上限を戻さない', function()
    with_refresh_world(function()
      local calls = {}
      stub_commands(calls)
      local entries = many_entries('c', '/home/u/c', 12)
      package.loaded['dsh_nvim'].sessions = function(callback)
        callback(entries)
        return true
      end
      neotree.setup({}, {})
      press_more('more:///home/u/c')
      local dir = dir_node('cwd:///home/u/c', false)
      local count = #navigations
      neotree.commands.toggle_dir(collapse_state({ dir }, dir:get_id()))
      check_eq(#navigations, count)
      check_eq(#shown.nodes[1].children[1].children, 11)
    end)
  end)
  it('畳む行だけ上限を戻す', function()
    with_refresh_world(function()
      stub_commands({})
      local entries = many_entries('a', '/home/u/a', 12)
      for _, entry in ipairs(many_entries('b', '/home/u/b', 12)) do
        entries[#entries + 1] = entry
      end
      package.loaded['dsh_nvim'].sessions = function(callback)
        callback(entries)
        return true
      end
      neotree.setup({}, {})
      press_more('more:///home/u/a')
      press_more('more:///home/u/b')
      local a = dir_node('cwd:///home/u/a', true)
      local b = dir_node('cwd:///home/u/b', true)
      neotree.commands.close_dir(collapse_state({ a, b }, a:get_id()))
      check_eq(#shown.nodes[1].children[1].children, 6)
      check_eq(#shown.nodes[1].children[2].children, 11)
    end)
  end)
  it('全部畳むと全部の上限を戻す', function()
    with_refresh_world(function()
      stub_commands({})
      local entries = many_entries('a', '/home/u/a', 12)
      for _, entry in ipairs(many_entries('b', '/home/u/b', 12)) do
        entries[#entries + 1] = entry
      end
      package.loaded['dsh_nvim'].sessions = function(callback)
        callback(entries)
        return true
      end
      neotree.setup({})
      press_more('more:///home/u/a')
      press_more('more:///home/u/b')
      neotree.commands.close_all_dirs(collapse_state({}, nil))
      check_eq(#shown.nodes[1].children[1].children, 6)
      check_eq(#shown.nodes[1].children[2].children, 6)
    end)
  end)
  it('上限が無ければ取り直さない', function()
    with_refresh_world(function()
      stub_commands({})
      package.loaded['dsh_nvim'].sessions = function(callback)
        callback(many_entries('c', '/home/u/c', 12))
        return true
      end
      neotree.setup({})
      local dir = dir_node('cwd:///home/u/c', true)
      local count = #navigations
      neotree.commands.toggle_dir(collapse_state({ dir }, dir:get_id()))
      check_eq(#navigations, count)
    end)
  end)
  it('接頭辞の合わない id では上限を戻さない', function()
    with_refresh_world(function()
      stub_commands({})
      package.loaded['dsh_nvim'].sessions = function(callback)
        callback(many_entries('c', '/home/u/c', 12))
        return true
      end
      neotree.setup({})
      press_more('more:///home/u/c')
      local dir = dir_node('bogus:/home/u/c', true)
      local count = #navigations
      neotree.commands.toggle_dir(collapse_state({ dir }, dir:get_id()))
      check_eq(#navigations, count)
    end)
  end)
end)

describe('neotree pending icon', function()
  local function fake_pending_node(pending_icon, status)
    return {
      type = 'dsh_session',
      extra = { status = status, pending_icon = pending_icon },
      is_expanded = function()
        return false
      end,
    }
  end
  it('承認待ちは実行中より優先して!を出す', function()
    local icon = neotree.components.dsh_icon({}, fake_pending_node('!', 'busy'), {})
    check_eq(icon.text, '! ')
    check_eq(icon.highlight, 'DshNvimSessionPending')
  end)
  it('質問待ちは?を出す', function()
    local icon = neotree.components.dsh_icon({}, fake_pending_node('?', 'idle'), {})
    check_eq(icon.text, '? ')
    check_eq(icon.highlight, 'DshNvimSessionPending')
  end)
  it('pending_iconを行へ運ぶ', function()
    local nodes = neotree.to_nodes({
      { id = 's1', title = '一つ目', status = 'idle', cwd = '/home/u/a', pending_icon = '?' },
    })
    local row = nodes[1].children[1].children[1]
    check_eq(row.extra.pending_icon, '?')
  end)
end)
