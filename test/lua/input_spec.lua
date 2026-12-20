local input = require('dsh_nvim.input')

local function find_window(name)
  for _, winid in ipairs(vim.api.nvim_list_wins()) do
    local buffer_name = vim.api.nvim_buf_get_name(vim.api.nvim_win_get_buf(winid))
    if buffer_name:sub(-#name) == name then
      return winid
    end
  end
  return nil
end

local function callback_of(bufnr, mode, lhs)
  for _, map in ipairs(vim.api.nvim_buf_get_keymap(bufnr, mode)) do
    if map.lhs:lower() == lhs:lower() and type(map.callback) == 'function' then
      return map.callback
    end
  end
  return nil
end

local function press(bufnr, mode, lhs)
  local callback = callback_of(bufnr, mode, lhs)
  if callback == nil then
    return false
  end
  callback()
  return true
end

local function with_snacks(value, fn)
  local saved = package.loaded.snacks
  package.loaded.snacks = value
  local ok, err = pcall(fn)
  package.loaded.snacks = saved
  if not ok then
    error(err, 2)
  end
end

local function with_input(opts, fn)
  with_snacks({}, function()
    local results = {}
    local handle = input.input(opts, function(text)
      results[#results + 1] = { value = text }
    end)
    local ok, err = pcall(fn, handle, results)
    if handle ~= nil and handle.is_valid() then
      handle.close()
    end
    if not ok then
      error(err, 2)
    end
  end)
end

describe('input.input', function()
  it('snacksがあればSnacks.inputへ委譲する', function()
    local seen = {}
    with_snacks({
      input = function(opts, callback)
        seen.opts = opts
        seen.callback = callback
        return 'delegated'
      end,
    }, function()
      local result = input.input({ prompt = 'p> ', default = 'd' }, function() end)
      check_eq(result, 'delegated')
      check_eq(seen.opts, { prompt = 'p> ', default = 'd' })
      check_true(type(seen.callback) == 'function')
    end)
  end)

  it('中央の丸枠フロートをpromptのタイトルで開く', function()
    with_input({ prompt = 'dsh> ' }, function(handle)
      check_true(handle.is_valid())
      check_eq(handle.win, find_window('dsh-nvim-prompt'))
      local config = vim.api.nvim_win_get_config(handle.win)
      check_eq(config.relative, 'editor')
      check_eq(config.border[1], '╭')
      check_eq(config.title, { { ' dsh>  ' } })
      check_eq(vim.api.nvim_get_option_value('modifiable', { buf = handle.buf }), true)
    end)
  end)

  it('defaultを初期値にしてカーソルを末尾に置く', function()
    with_input({ prompt = 'p> ', default = 'abc' }, function(handle)
      check_eq(vim.api.nvim_buf_get_lines(handle.buf, 0, -1, false), { 'abc' })
      check_eq(vim.api.nvim_win_get_cursor(handle.win)[2], 3)
    end)
  end)

  it('Enterで現在の文字列を確定して閉じる', function()
    with_input({}, function(handle, results)
      vim.api.nvim_buf_set_lines(handle.buf, 0, -1, false, { 'hello' })
      check_true(press(handle.buf, 'n', '<CR>'))
      check_eq(handle.is_valid(), false)
      check_eq(results, { { value = 'hello' } })
    end)
  end)

  it('insertモードのEnterでも確定する', function()
    with_input({}, function(handle, results)
      vim.api.nvim_buf_set_lines(handle.buf, 0, -1, false, { 'typed' })
      check_true(press(handle.buf, 'i', '<CR>'))
      check_eq(results, { { value = 'typed' } })
    end)
  end)

  it('Escでnilを返して閉じる', function()
    with_input({}, function(handle, results)
      check_true(press(handle.buf, 'n', '<Esc>'))
      check_eq(handle.is_valid(), false)
      check_eq(#results, 1)
      check_eq(results[1].value, nil)
    end)
  end)

  it('Ctrl-cでもキャンセルする', function()
    with_input({}, function(handle, results)
      check_true(press(handle.buf, 'i', '<C-c>'))
      check_eq(handle.is_valid(), false)
      check_eq(#results, 1)
      check_eq(results[1].value, nil)
    end)
  end)

  it('確定は一度だけ呼ぶ', function()
    with_input({}, function(handle, results)
      local enter = callback_of(handle.buf, 'n', '<CR>')
      local escape = callback_of(handle.buf, 'n', '<Esc>')
      vim.api.nvim_buf_set_lines(handle.buf, 0, -1, false, { 'once' })
      enter()
      escape()
      check_eq(#results, 1)
      check_eq(results[1].value, 'once')
    end)
  end)
end)
