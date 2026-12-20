package.loaded['dsh_nvim.bridge'] = nil
package.loaded['dsh_nvim.rpc'] = nil
package.loaded['dsh_nvim'] = nil
package.loaded['dsh_nvim.init'] = nil

local ui = require('dsh_nvim.ui')

local saved_notify
local saved_input
local notified

package.loaded['dsh_nvim.bridge'] = {
  open = function(options, on_ready)
    on_ready(nil, { request = function() end, close = function() end })
  end,
}

local function stub_ui()
  saved_notify = vim.notify
  saved_input = ui.input
  notified = {}
  vim.notify = function(message)
    notified[#notified + 1] = message
  end
  ui.input = function(options, callback)
    callback(nil)
  end
end

local function unstub_ui()
  vim.notify = saved_notify
  ui.input = saved_input
end

describe('plugin commands', function()
  it('引数省略のコマンドが定義不足で落ちない', function()
    stub_ui()
    local ok, err = pcall(function()
      require('dsh_nvim').setup({ bridge_entry = 'test/lua/run.lua' })
      vim.g.loaded_dsh_nvim = nil
      dofile('plugin/dsh_nvim.lua')
      vim.cmd('DshConnect')
      vim.cmd('DshSearch')
      vim.cmd('DshOpen')
      vim.cmd('DshRename')
    end)
    unstub_ui()
    if not ok then
      error(err, 2)
    end
    check_true(#notified >= 4)
  end)

  it('全コマンドにdescが付く', function()
    stub_ui()
    local ok, err = pcall(function()
      require('dsh_nvim').setup({ bridge_entry = 'test/lua/run.lua' })
      vim.g.loaded_dsh_nvim = nil
      dofile('plugin/dsh_nvim.lua')
      local commands = vim.api.nvim_get_commands({})
      for _, name in ipairs({
        'DshConnect',
        'DshList',
        'DshRefresh',
        'DshNew',
        'DshSearch',
        'DshOpen',
        'DshRelease',
        'DshPrompt',
        'DshChat',
        'DshActivity',
        'DshParent',
        'DshQueue',
        'DshMenu',
        'DshCancel',
        'DshOlder',
        'DshRename',
        'DshShutdown',
        'DshCommand',
        'DshModel',
        'DshPermission',
      }) do
        check_true(commands[name] ~= nil)
        check_true(type(commands[name].definition) == 'string' and commands[name].definition ~= '')
      end
    end)
    unstub_ui()
    if not ok then
      error(err, 2)
    end
  end)

  it('DshChatコマンドが定義されている', function()
    stub_ui()
    local ok, err = pcall(function()
      require('dsh_nvim').setup({ bridge_entry = 'test/lua/run.lua' })
      vim.g.loaded_dsh_nvim = nil
      dofile('plugin/dsh_nvim.lua')
      check_eq(vim.fn.exists(':DshChat'), 2)
    end)
    unstub_ui()
    if not ok then
      error(err, 2)
    end
  end)

  it('DshQueueコマンドが定義されている', function()
    stub_ui()
    local ok, err = pcall(function()
      require('dsh_nvim').setup({ bridge_entry = 'test/lua/run.lua' })
      vim.g.loaded_dsh_nvim = nil
      dofile('plugin/dsh_nvim.lua')
      check_eq(vim.fn.exists(':DshQueue'), 2)
    end)
    unstub_ui()
    if not ok then
      error(err, 2)
    end
  end)

  it('DshMenuコマンドが定義されている', function()
    stub_ui()
    local ok, err = pcall(function()
      require('dsh_nvim').setup({ bridge_entry = 'test/lua/run.lua' })
      vim.g.loaded_dsh_nvim = nil
      dofile('plugin/dsh_nvim.lua')
      check_eq(vim.fn.exists(':DshMenu'), 2)
    end)
    unstub_ui()
    if not ok then
      error(err, 2)
    end
  end)

  it('DshKeysコマンドが定義されている', function()
    stub_ui()
    local ok, err = pcall(function()
      require('dsh_nvim').setup({ bridge_entry = 'test/lua/run.lua' })
      vim.g.loaded_dsh_nvim = nil
      dofile('plugin/dsh_nvim.lua')
      check_eq(vim.fn.exists(':DshKeys'), 2)
    end)
    unstub_ui()
    if not ok then
      error(err, 2)
    end
  end)

  it('DshNewはパス付きでもパスなしでも通知を出さない', function()
    stub_ui()
    local ok, err = pcall(function()
      require('dsh_nvim').setup({ bridge_entry = 'test/lua/run.lua' })
      vim.g.loaded_dsh_nvim = nil
      dofile('plugin/dsh_nvim.lua')
      vim.cmd('DshConnect http://x/?token=t')
      local before = #notified
      vim.cmd('DshNew')
      vim.cmd('DshNew .')
      check_eq(#notified, before)
    end)
    unstub_ui()
    if not ok then
      error(err, 2)
    end
  end)

  it('DshNewに存在しないパスを渡すとエラーを出す', function()
    stub_ui()
    local ok, err = pcall(function()
      require('dsh_nvim').setup({ bridge_entry = 'test/lua/run.lua' })
      vim.g.loaded_dsh_nvim = nil
      dofile('plugin/dsh_nvim.lua')
      vim.cmd('DshConnect http://x/?token=t')
      local before = #notified
      vim.cmd('DshNew ' .. vim.fn.tempname() .. '-missing')
      check_eq(#notified, before + 1)
      check_true(notified[#notified]:find('ディレクトリがありません', 1, true) ~= nil)
    end)
    unstub_ui()
    if not ok then
      error(err, 2)
    end
  end)

  it('DshKeysが絞り込んだ一覧を開く', function()
    stub_ui()
    local ok, err = pcall(function()
      require('dsh_nvim').setup({ bridge_entry = 'test/lua/run.lua' })
      vim.g.loaded_dsh_nvim = nil
      dofile('plugin/dsh_nvim.lua')
      vim.cmd('DshKeys パネル')
      local found = nil
      for _, bufnr in ipairs(vim.api.nvim_list_bufs()) do
        if vim.api.nvim_buf_get_name(bufnr):sub(-#'dsh-nvim-keys') == 'dsh-nvim-keys' then
          found = bufnr
        end
      end
      check_true(found ~= nil)
      local lines = vim.api.nvim_buf_get_lines(found, 0, -1, false)
      check_eq(#lines, 9)
      for _, line in ipairs(lines) do
        check_true(line:find('パネル', 1, true) ~= nil)
      end
      local winid = vim.fn.bufwinid(found)
      if winid ~= -1 then
        vim.api.nvim_win_close(winid, true)
      end
    end)
    unstub_ui()
    if not ok then
      error(err, 2)
    end
  end)
end)

describe('DshCommand', function()
  it('引数をそのまま実行する', function()
    stub_ui()
    local ok, err = pcall(function()
      local app = require('dsh_nvim')
      app.setup({ bridge_entry = 'test/lua/run.lua' })
      vim.g.loaded_dsh_nvim = nil
      dofile('plugin/dsh_nvim.lua')
      local seen = {}
      app.run_command = function(line)
        seen[#seen + 1] = line
      end
      vim.cmd('DshCommand /compact')
      check_eq(seen, { '/compact' })
    end)
    unstub_ui()
    if not ok then
      error(err, 2)
    end
  end)
end)

describe('DshCommandの補完', function()
  it('大小文字を無視し、完全一致は除く', function()
    stub_ui()
    local ok, err = pcall(function()
      local app = require('dsh_nvim')
      app.setup({ bridge_entry = 'test/lua/run.lua' })
      vim.g.loaded_dsh_nvim = nil
      dofile('plugin/dsh_nvim.lua')
      check_eq(vim.fn.getcompletion('DshCommand /MO', 'cmdline'), { '/model' })
      check_eq(vim.fn.getcompletion('DshCommand /model', 'cmdline'), {})
    end)
    unstub_ui()
    if not ok then
      error(err, 2)
    end
  end)
end)
