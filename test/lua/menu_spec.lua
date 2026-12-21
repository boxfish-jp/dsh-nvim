local menu = require('dsh_nvim.menu')
local ui = require('dsh_nvim.ui')

local function with_commands(commands, fn)
  local saved = vim.api.nvim_get_commands
  vim.api.nvim_get_commands = function()
    return commands
  end
  local ok, err = pcall(fn)
  vim.api.nvim_get_commands = saved
  if not ok then
    error(err, 2)
  end
end

local function with_ui(stubs, fn)
  local saved_select = ui.select
  local saved_input = ui.input
  local saved_warn = ui.show_warn
  local saved_execute = menu.execute
  local saved_commands = vim.api.nvim_get_commands
  ui.select = stubs.select or saved_select
  ui.input = stubs.input or saved_input
  ui.show_warn = stubs.show_warn or saved_warn
  menu.execute = stubs.execute or saved_execute
  vim.api.nvim_get_commands = function()
    return stubs.commands or {}
  end
  local ok, err = pcall(fn)
  vim.api.nvim_get_commands = saved_commands
  ui.select = saved_select
  ui.input = saved_input
  ui.show_warn = saved_warn
  menu.execute = saved_execute
  if not ok then
    error(err, 2)
  end
end

local function recorder(executed)
  return function(name, args)
    executed[#executed + 1] = { name = name, args = args }
  end
end

describe('menu.entries', function()
  it('Dshで始まるコマンドだけを名前順に返す', function()
    with_commands({
      DshOpen = { definition = 'セッションを開く', nargs = '?' },
      Foo = { definition = 'foo', nargs = '0' },
      DshList = { definition = '一覧を出す', nargs = '0' },
    }, function()
      check_eq(menu.entries(), {
        { name = 'DshList', desc = '一覧を出す', nargs = '0' },
        { name = 'DshOpen', desc = 'セッションを開く', nargs = '?' },
      })
    end)
  end)

  it('DshMenu自身は含めない', function()
    with_commands({
      DshMenu = { definition = 'メニュー', nargs = '0' },
      DshKeys = { definition = 'キー一覧', nargs = '?' },
    }, function()
      check_eq(menu.entries(), { { name = 'DshKeys', desc = 'キー一覧', nargs = '?' } })
    end)
  end)

  it('nargsと説明が無いコマンドを補う', function()
    with_commands({ DshBare = {} }, function()
      check_eq(menu.entries(), { { name = 'DshBare', desc = '', nargs = '0' } })
    end)
  end)
end)

describe('menu.open', function()
  it('引数なしのコマンドは選択後そのまま実行する', function()
    local executed = {}
    local picked = nil
    with_ui({
      commands = { DshList = { definition = '一覧を出す', nargs = '0' } },
      select = function(items, opts, callback)
        picked = { items = items, opts = opts }
        callback(items[1])
      end,
      execute = recorder(executed),
    }, function()
      menu.open()
      check_eq(#picked.items, 1)
      check_eq(picked.opts.prompt, 'dsh command:')
      check_eq(picked.opts.format_item(picked.items[1]), ':DshList  一覧を出す')
      check_eq(executed, { { name = 'DshList', args = nil } })
    end)
  end)

  it('引数を取るコマンドは入力した文字列を空白ごと渡す', function()
    local executed = {}
    local prompt = nil
    with_ui({
      commands = { DshOpen = { definition = '開く', nargs = '?' } },
      select = function(items, _, callback)
        callback(items[1])
      end,
      input = function(opts, callback)
        prompt = opts.prompt
        callback('a b  c')
      end,
      execute = recorder(executed),
    }, function()
      menu.open()
      check_eq(prompt, ':DshOpen ')
      check_eq(executed, { { name = 'DshOpen', args = 'a b  c' } })
    end)
  end)

  it('引数が空でも実行する', function()
    local executed = {}
    with_ui({
      commands = { DshNew = { definition = '新規', nargs = '*' } },
      select = function(items, _, callback)
        callback(items[1])
      end,
      input = function(_, callback)
        callback('')
      end,
      execute = recorder(executed),
    }, function()
      menu.open()
      check_eq(executed, { { name = 'DshNew', args = '' } })
    end)
  end)

  it('引数の入力がキャンセルされたら実行しない', function()
    local executed = {}
    with_ui({
      commands = { DshNew = { definition = '新規', nargs = '?' } },
      select = function(items, _, callback)
        callback(items[1])
      end,
      input = function(_, callback)
        callback(nil)
      end,
      execute = recorder(executed),
    }, function()
      menu.open()
      check_eq(executed, {})
    end)
  end)

  it('選択がキャンセルされたら何もしない', function()
    local executed = {}
    local input_called = false
    with_ui({
      commands = { DshList = { definition = '一覧', nargs = '0' } },
      select = function(_, _, callback)
        callback(nil)
      end,
      input = function()
        input_called = true
      end,
      execute = recorder(executed),
    }, function()
      menu.open()
      check_eq(executed, {})
      check_eq(input_called, false)
    end)
  end)

  it('コマンドが無ければ実行せず知らせる', function()
    local warned = {}
    local selected = false
    with_ui({
      commands = {},
      show_warn = function(text)
        warned[#warned + 1] = text
      end,
      select = function()
        selected = true
      end,
    }, function()
      menu.open()
      check_eq(selected, false)
      check_eq(warned, { 'DSH コマンドがありません' })
    end)
  end)

  it('menuフックがあればそれを使う', function()
    local called = 0
    ui.configure({
      menu = function()
        called = called + 1
        return 'custom'
      end,
    })
    local ok, result = pcall(menu.open)
    ui.reset()
    if not ok then
      error(result, 2)
    end
    check_eq(result, 'custom')
    check_eq(called, 1)
  end)
end)

describe('menu.execute', function()
  local function with_cmd(fn)
    local saved = vim.api.nvim_cmd
    local seen = nil
    vim.api.nvim_cmd = function(command, opts)
      seen = { command = command, opts = opts }
    end
    local ok, err = pcall(fn, function()
      return seen
    end)
    vim.api.nvim_cmd = saved
    if not ok then
      error(err, 2)
    end
  end

  it('コマンド名と引数を構造化して渡す', function()
    with_cmd(function(seen)
      menu.execute('DshOpen', 'a b  c')
      check_eq(seen().command, { cmd = 'DshOpen', args = { 'a b  c' } })
      check_eq(seen().opts, {})
    end)
  end)

  it('引数が空ならargsを付けない', function()
    with_cmd(function(seen)
      menu.execute('DshList')
      check_eq(seen().command, { cmd = 'DshList' })
      menu.execute('DshList', '')
      check_eq(seen().command, { cmd = 'DshList' })
    end)
  end)

  it('パイプや改行を含む引数もそのまま1つの引数として渡す', function()
    with_cmd(function(seen)
      menu.execute('DshOpen', 'a|b\nc')
      check_eq(seen().command, { cmd = 'DshOpen', args = { 'a|b\nc' } })
    end)
  end)
end)
