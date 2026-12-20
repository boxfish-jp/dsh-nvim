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
    input.open(opts, function(text)
      results[#results + 1] = { value = text }
    end)
    local winid = find_window('dsh-nvim-prompt')
    local ok, err = pcall(fn, winid, results)
    if winid ~= nil and vim.api.nvim_win_is_valid(winid) then
      vim.api.nvim_win_close(winid, true)
    end
    if not ok then
      error(err, 2)
    end
  end)
end

describe('input.open', function()
  it('snacksがあればSnacks.inputへ委譲する', function()
    local seen = {}
    with_snacks({
      input = function(opts, callback)
        seen.opts = opts
        seen.callback = callback
      end,
    }, function()
      input.open({ prompt = 'p> ', default = 'd' }, function() end)
      check_eq(seen.opts, { prompt = 'p> ', default = 'd' })
      check_true(type(seen.callback) == 'function')
    end)
  end)

  it('何も返さない', function()
    with_snacks({
      input = function() end,
    }, function()
      check_eq(input.open({}, function() end), nil)
    end)
    with_snacks({}, function()
      check_eq(input.open({}, function() end), nil)
      local winid = find_window('dsh-nvim-prompt')
      check_true(winid ~= nil)
      vim.api.nvim_win_close(winid, true)
    end)
  end)

  it('中央の丸枠フロートをpromptのタイトルで開く', function()
    with_input({ prompt = 'dsh> ' }, function(winid)
      check_true(winid ~= nil)
      local config = vim.api.nvim_win_get_config(winid)
      check_eq(config.relative, 'editor')
      check_eq(config.border[1], '╭')
      check_eq(config.title, { { ' dsh>  ' } })
      check_eq(vim.api.nvim_get_option_value('modifiable', { buf = vim.api.nvim_win_get_buf(winid) }), true)
      check_eq(vim.api.nvim_get_option_value('wrap', { win = winid }), false)
    end)
  end)

  it('defaultを初期値にしてカーソルを末尾に置く', function()
    with_input({ prompt = 'p> ', default = 'abc' }, function(winid)
      local bufnr = vim.api.nvim_win_get_buf(winid)
      check_eq(vim.api.nvim_buf_get_lines(bufnr, 0, -1, false), { 'abc' })
      check_eq(vim.api.nvim_win_get_cursor(winid)[2], 3)
    end)
  end)

  it('Enterで現在の文字列を確定して閉じる', function()
    with_input({}, function(winid, results)
      local bufnr = vim.api.nvim_win_get_buf(winid)
      vim.api.nvim_buf_set_lines(bufnr, 0, -1, false, { 'hello' })
      check_true(press(bufnr, 'n', '<CR>'))
      check_eq(vim.api.nvim_win_is_valid(winid), false)
      check_eq(results, { { value = 'hello' } })
    end)
  end)

  it('複数行は改行で連結して確定する', function()
    with_input({}, function(winid, results)
      local bufnr = vim.api.nvim_win_get_buf(winid)
      vim.api.nvim_buf_set_lines(bufnr, 0, -1, false, { 'one', 'two' })
      check_true(press(bufnr, 'n', '<CR>'))
      check_eq(results, { { value = 'one\ntwo' } })
    end)
  end)

  it('insertモードのEnterでも確定する', function()
    with_input({}, function(winid, results)
      local bufnr = vim.api.nvim_win_get_buf(winid)
      vim.api.nvim_buf_set_lines(bufnr, 0, -1, false, { 'typed' })
      check_true(press(bufnr, 'i', '<CR>'))
      check_eq(results, { { value = 'typed' } })
    end)
  end)

  it('Escでnilを返して閉じる', function()
    with_input({}, function(winid, results)
      check_true(press(vim.api.nvim_win_get_buf(winid), 'n', '<Esc>'))
      check_eq(vim.api.nvim_win_is_valid(winid), false)
      check_eq(#results, 1)
      check_eq(results[1].value, nil)
    end)
  end)

  it('Ctrl-cでもキャンセルする', function()
    with_input({}, function(winid, results)
      check_true(press(vim.api.nvim_win_get_buf(winid), 'i', '<C-c>'))
      check_eq(vim.api.nvim_win_is_valid(winid), false)
      check_eq(#results, 1)
      check_eq(results[1].value, nil)
    end)
  end)

  it('確定は一度だけ呼ぶ', function()
    with_input({}, function(winid, results)
      local bufnr = vim.api.nvim_win_get_buf(winid)
      local enter = callback_of(bufnr, 'n', '<CR>')
      local escape = callback_of(bufnr, 'n', '<Esc>')
      vim.api.nvim_buf_set_lines(bufnr, 0, -1, false, { 'once' })
      enter()
      escape()
      check_eq(#results, 1)
      check_eq(results[1].value, 'once')
    end)
  end)

  it('外から窓を閉じるとnilで一度だけ完了する', function()
    with_input({}, function(winid, results)
      vim.api.nvim_win_close(winid, true)
      check_eq(#results, 1)
      check_eq(results[1].value, nil)
      vim.wait(10)
      check_eq(#results, 1)
    end)
  end)
end)
