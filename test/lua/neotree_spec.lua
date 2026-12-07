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
