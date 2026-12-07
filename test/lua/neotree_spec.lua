local neotree = require('dsh_nvim.neotree')

local saved_init = nil
local saved_renderer = nil
local saved_manager = nil
local saved_notify = nil

local shown = nil
local notified = nil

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

local function stub_init(sessions_fn, open_fn)
  saved_init = package.loaded['dsh_nvim']
  package.loaded['dsh_nvim'] = {
    sessions = sessions_fn,
    open = open_fn or function() end,
  }
end

local function unstub_init()
  package.loaded['dsh_nvim'] = saved_init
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
  end)  it('列を根と子に写す', function()
    local nodes = neotree.to_nodes({
      { id = 's1', title = '一つ目', status = 'idle' },
      { id = 's2', title = '二つ目', status = 'busy', cwd = '/home/u/proj' },
    })
    check_eq(#nodes, 1)
    check_eq(nodes[1].id, 'dsh://sessions')
    check_eq(nodes[1].type, 'dsh_root')
    check_eq(#nodes[1].children, 2)
    check_eq(nodes[1].children[1].id, 's1')
    check_eq(nodes[1].children[1].type, 'dsh_session')
    check_eq(nodes[1].children[2].id, 's2')
    check_true(string.find(nodes[1].children[2].name, '/home/u/proj', 1, true) ~= nil)
  end)
  it('空は見出し語を添える', function()
    local nodes = neotree.to_nodes({}, 'ないよ')
    check_eq(#nodes[1].children, 1)
    check_eq(nodes[1].children[1].type, 'dsh_empty')
    check_eq(nodes[1].children[1].name, 'ないよ')
  end)
end)

describe('neotree navigate', function()
  it('取れた列を描く', function()
    with_stubs(function(callback)
      callback({ { id = 's9', title = '九', status = 'idle' } })
    end, function()
      local state = {}
      local fired = false
      neotree.navigate(state, nil, nil, function()
        fired = true
      end)
      check_true(shown ~= nil)
      check_true(shown.state == state)
      check_eq(shown.nodes[1].children[1].id, 's9')
      vim.wait(500, function()
        return fired
      end)
      check_true(fired)
    end)
  end)
  it('未取得は親切文言を描く', function()
    with_stubs(function(callback)
    end, function()
      local state = {}
      neotree.navigate(state)
      check_true(shown ~= nil)
      check_eq(shown.nodes[1].children[1].type, 'dsh_empty')
      check_true(string.find(shown.nodes[1].children[1].name, 'DshConnect', 1, true) ~= nil)
    end)
  end)
end)

describe('neotree commands', function()
  it('会話の行で開く', function()
    local opened = nil
    with_stubs(function(callback)
    end, function()
      package.loaded['dsh_nvim'].open = function(id)
        opened = id
      end
      local node = { type = 'dsh_session', get_id = function()
        return 's4'
      end }
      neotree.commands.open_session({ tree = { get_node = function()
        return node
      end } })
      check_eq(opened, 's4')
    end)
  end)
  it('空行では開かない', function()
    local opened = nil
    with_stubs(function(callback)
    end, function()
      package.loaded['dsh_nvim'].open = function(id)
        opened = id
      end
      neotree.commands.open_session({ tree = { get_node = function()
        return { type = 'dsh_empty' }
      end } })
      check_true(opened == nil)
    end)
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
local event_def = nil
local navigations = nil
local window_state = nil
local window_visible = nil
local session_watcher = nil
local hold_navigate = nil

local function stub_refresh_world()
  saved_events = package.loaded['neo-tree.events']
  saved_source_manager = package.loaded['neo-tree.sources.manager']
  saved_renderer = package.loaded['neo-tree.ui.renderer']
  saved_init = package.loaded['dsh_nvim']
  event_def = nil
  navigations = {}
  window_visible = true
  hold_navigate = false
  package.loaded['neo-tree.events'] = {
    subscribe = function(def)
      event_def = def
    end,
  }
  package.loaded['neo-tree.sources.manager'] = {
    get_state_for_window = function()
      return window_state
    end,
    get_state = function(name)
      return { name = name }
    end,
    navigate = function(source, path, path_to_reveal, callback)
      navigations[#navigations + 1] = { source = source, callback = callback }
      if not hold_navigate and type(callback) == 'function' then
        callback()
      end
    end,
  }
  package.loaded['neo-tree.ui.renderer'] = {
    show_nodes = function(nodes, state)
      shown = { nodes = nodes, state = state }
    end,
    window_exists = function(state)
      return window_visible
    end,
  }
  package.loaded['dsh_nvim'] = {
    sessions = function(callback)
    end,
    open = function(id)
    end,
    on_sessions_changed = function(fn)
      session_watcher = fn
      return function()
      end
    end,
  }
end

local function unstub_refresh_world()
  package.loaded['neo-tree.events'] = saved_events
  package.loaded['neo-tree.sources.manager'] = saved_source_manager
  package.loaded['neo-tree.ui.renderer'] = saved_renderer
  package.loaded['dsh_nvim'] = saved_init
end

local function with_refresh_world(fn)
  stub_refresh_world()
  local ok, err = pcall(fn)
  unstub_refresh_world()
  if not ok then
    error(err, 2)
  end
end

local function fire_held()
  for _, entry in ipairs(navigations) do
    if type(entry.callback) == 'function' then
      entry.callback()
    end
  end
end

describe('neotree refresh', function()
  it('窓に入り直すと自源だけ取り直す', function()
    with_refresh_world(function()
      session_watcher = nil
      neotree.setup({}, {})
      check_true(event_def ~= nil)
      check_eq(event_def.event, 'neo_tree_buffer_enter')
      check_true(type(session_watcher) == 'function')
      window_state = { name = 'dsh_sessions' }
      event_def.handler()
      check_eq(#navigations, 1)
      check_eq(navigations[1].source, 'dsh_sessions')
      window_state = { name = 'filesystem' }
      event_def.handler()
      check_eq(#navigations, 1)
      window_state = nil
      event_def.handler()
      check_eq(#navigations, 1)
      fire_held()
    end)
  end)
  it('進行中の取り直しは重ねない', function()
    with_refresh_world(function()
      hold_navigate = true
      neotree.setup({}, {})
      window_state = { name = 'dsh_sessions' }
      event_def.handler()
      check_eq(#navigations, 1)
      event_def.handler()
      check_eq(#navigations, 1)
      hold_navigate = false
      fire_held()
      event_def.handler()
      check_eq(#navigations, 2)
      fire_held()
    end)
  end)
  it('一覧の更新で自窓だけ取り直す', function()
    with_refresh_world(function()
      neotree.setup({}, {})
      window_visible = true
      session_watcher({ { id = 's1', title = 'T', status = 'idle' } })
      check_eq(#navigations, 1)
      fire_held()
      window_visible = false
      session_watcher({ { id = 's1', title = 'T', status = 'idle' } })
      check_eq(#navigations, 1)
      fire_held()
    end)
  end)
  it('未接続の取り直しは抑止を残さない', function()
    with_refresh_world(function()
      package.loaded['neo-tree.sources.manager'].navigate = function(source, path, path_to_reveal, callback)
        navigations[#navigations + 1] = { source = source }
        neotree.navigate({ name = source }, nil, nil, callback)
      end
      neotree.setup({}, {})
      window_state = { name = 'dsh_sessions' }
      event_def.handler()
      check_eq(#navigations, 1)
      check_eq(shown.nodes[1].children[1].type, 'dsh_empty')
      event_def.handler()
      check_eq(#navigations, 2)
    end)
  end)
  it('二重設定でも購読は一つ', function()
    with_refresh_world(function()
      package.loaded['dsh_nvim.neotree'] = nil
      neotree = require('dsh_nvim.neotree')
      local sub_defs = {}
      local unsubs = {}
      local watchers = {}
      package.loaded['neo-tree.events'] = {
        subscribe = function(def)
          sub_defs[#sub_defs + 1] = def
        end,
        unsubscribe = function(def)
          unsubs[#unsubs + 1] = def
        end,
      }
      package.loaded['dsh_nvim'].on_sessions_changed = function(fn)
        local entry = { fn = fn, live = true }
        watchers[#watchers + 1] = entry
        return function()
          entry.live = false
        end
      end
      neotree.setup({}, {})
      neotree.setup({}, {})
      check_eq(#sub_defs, 2)
      check_eq(#unsubs, 1)
      check_true(unsubs[1] == sub_defs[1])
      window_visible = true
      for _, watcher in ipairs(watchers) do
        if watcher.live then
          watcher.fn({})
        end
      end
      check_eq(#navigations, 1)
    end)
  end)
end)
