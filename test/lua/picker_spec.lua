local picker = require('dsh_nvim.picker')

local function find_window(name)
  for _, winid in ipairs(vim.api.nvim_list_wins()) do
    local buffer_name = vim.api.nvim_buf_get_name(vim.api.nvim_win_get_buf(winid))
    if buffer_name:sub(-#name) == name then
      return winid
    end
  end
  return nil
end

local function press(bufnr, mode, lhs)
  for _, map in ipairs(vim.api.nvim_buf_get_keymap(bufnr, mode)) do
    if map.lhs:lower() == lhs:lower() and type(map.callback) == 'function' then
      map.callback()
      return true
    end
  end
  return false
end

local function lines_of(winid)
  return vim.api.nvim_buf_get_lines(vim.api.nvim_win_get_buf(winid), 0, -1, false)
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

local function with_picker(items, opts, fn)
  with_snacks({}, function()
    local choices = {}
    local handle = picker.select(items, opts, function(choice)
      choices[#choices + 1] = { value = choice }
    end)
    local ok, err = pcall(fn, handle, choices)
    if type(handle) == 'table' and type(handle.is_valid) == 'function' and handle.is_valid() then
      handle.close()
    end
    if not ok then
      error(err, 2)
    end
  end)
end

describe('picker.select', function()
  it('snacksがあればSnacks.picker.selectへ委譲する', function()
    local seen = {}
    with_snacks({
      picker = {
        select = function(items, opts, callback)
          seen.items = items
          seen.opts = opts
          seen.callback = callback
          return 'delegated'
        end,
      },
    }, function()
      local result = picker.select({ 'a' }, { prompt = 'p' }, function() end)
      check_eq(result, 'delegated')
      check_eq(seen.items, { 'a' })
      check_eq(seen.opts.prompt, 'p')
      check_true(type(seen.callback) == 'function')
    end)
  end)

  it('snacksにpicker.selectが無ければ自前で開く', function()
    with_picker({ 'a' }, { prompt = 'p:' }, function()
      check_true(find_window('dsh-nvim-picker') ~= nil)
    end)
    check_eq(find_window('dsh-nvim-picker'), nil)
  end)

  it('項目をプロンプト付きのフロートに並べる', function()
    with_picker({ 'alpha', 'beta' }, { prompt = 'test:' }, function(handle)
      check_true(handle.is_valid())
      local config = vim.api.nvim_win_get_config(handle.win)
      check_eq(config.relative, 'editor')
      check_eq(config.border[1], '╭')
      check_eq(config.title, { { ' test: ' } })
      check_eq(lines_of(handle.win), { ' alpha', ' beta' })
    end)
  end)

  it('format_itemを表示に使う', function()
    with_picker({ { label = 'L1' }, { label = 'L2' } }, {
      format_item = function(item)
        return item.label
      end,
    }, function(handle)
      check_eq(lines_of(handle.win), { ' L1', ' L2' })
    end)
  end)

  it('render_itemのiconとdetailを並べて色分けする', function()
    with_picker({ 'x' }, {
      render_item = function()
        return {
          icon = '!',
          icon_hl = 'DshNvimStatusBusy',
          text = 'hello',
          detail = '/tmp',
          detail_hl = 'DshNvimPickerDetail',
        }
      end,
    }, function(handle)
      check_eq(lines_of(handle.win), { ' ! hello  /tmp' })
      local namespace = vim.api.nvim_get_namespaces()['dsh_nvim_picker']
      local marks = vim.api.nvim_buf_get_extmarks(handle.buf, namespace, 0, -1, { details = true })
      local seen = {}
      for _, mark in ipairs(marks) do
        seen[#seen + 1] = {
          start = mark[3],
          end_col = mark[4].end_col,
          group = mark[4].hl_group,
        }
      end
      check_eq(seen, {
        { start = 1, end_col = 2, group = 'DshNvimStatusBusy' },
        { start = 10, end_col = 14, group = 'DshNvimPickerDetail' },
      })
    end)
  end)

  it('jとkで選択を移動する', function()
    with_picker({ 'a', 'b', 'c' }, {}, function(handle)
      check_eq(vim.api.nvim_win_get_cursor(handle.win)[1], 1)
      check_true(press(handle.buf, 'n', 'j'))
      check_eq(vim.api.nvim_win_get_cursor(handle.win)[1], 2)
      press(handle.buf, 'n', 'j')
      press(handle.buf, 'n', 'j')
      check_eq(vim.api.nvim_win_get_cursor(handle.win)[1], 3)
      check_true(press(handle.buf, 'n', 'k'))
      check_eq(vim.api.nvim_win_get_cursor(handle.win)[1], 2)
    end)
  end)

  it('DownとUpでも選択を移動する', function()
    with_picker({ 'a', 'b' }, {}, function(handle)
      check_true(press(handle.buf, 'n', '<Down>'))
      check_eq(vim.api.nvim_win_get_cursor(handle.win)[1], 2)
      check_true(press(handle.buf, 'n', '<Up>'))
      check_eq(vim.api.nvim_win_get_cursor(handle.win)[1], 1)
    end)
  end)

  it('ggとGで先頭と末尾へ移動する', function()
    with_picker({ 'a', 'b', 'c' }, {}, function(handle)
      check_true(press(handle.buf, 'n', 'G'))
      check_eq(vim.api.nvim_win_get_cursor(handle.win)[1], 3)
      check_true(press(handle.buf, 'n', 'gg'))
      check_eq(vim.api.nvim_win_get_cursor(handle.win)[1], 1)
    end)
  end)

  it('Enterで選択を確定して閉じる', function()
    with_picker({ 'a', 'b' }, {}, function(handle, choices)
      press(handle.buf, 'n', 'j')
      check_true(press(handle.buf, 'n', '<CR>'))
      check_eq(handle.is_valid(), false)
      check_eq(choices, { { value = 'b' } })
    end)
  end)

  it('Escでnilを返して閉じる', function()
    with_picker({ 'a' }, {}, function(handle, choices)
      check_true(press(handle.buf, 'n', '<Esc>'))
      check_eq(handle.is_valid(), false)
      check_eq(#choices, 1)
      check_eq(choices[1].value, nil)
    end)
  end)

  it('qでも閉じる', function()
    with_picker({ 'a' }, {}, function(handle, choices)
      check_true(press(handle.buf, 'n', 'q'))
      check_eq(handle.is_valid(), false)
      check_eq(#choices, 1)
      check_eq(choices[1].value, nil)
    end)
  end)

  it('/で部分一致に絞り込みCtrl-lで解除する', function()
    with_picker({ 'alpha', 'beta', 'gamma' }, { prompt = 'test:' }, function(handle)
      check_true(press(handle.buf, 'n', '/'))
      local prompt_win = find_window('dsh-nvim-prompt')
      check_true(prompt_win ~= nil)
      local prompt_buf = vim.api.nvim_win_get_buf(prompt_win)
      vim.api.nvim_buf_set_lines(prompt_buf, 0, -1, false, { 'et' })
      check_true(press(prompt_buf, 'n', '<CR>'))
      check_eq(lines_of(handle.win), { ' beta' })
      check_eq(vim.api.nvim_win_get_config(handle.win).title, { { ' test: [et] ' } })
      check_true(press(handle.buf, 'n', '<C-l>'))
      check_eq(lines_of(handle.win), { ' alpha', ' beta', ' gamma' })
    end)
  end)

  it('絞り込みをキャンセルすると元の一覧を保つ', function()
    with_picker({ 'a', 'b' }, { prompt = 'test:' }, function(handle)
      press(handle.buf, 'n', '/')
      local prompt_win = find_window('dsh-nvim-prompt')
      local prompt_buf = vim.api.nvim_win_get_buf(prompt_win)
      vim.api.nvim_buf_set_lines(prompt_buf, 0, -1, false, { 'a' })
      check_true(press(prompt_buf, 'n', '<Esc>'))
      check_eq(lines_of(handle.win), { ' a', ' b' })
      check_eq(vim.api.nvim_win_get_config(handle.win).title, { { ' test: ' } })
    end)
  end)

  it('0件なら該当なしを出しEnterでは閉じない', function()
    with_picker({ 'a' }, {}, function(handle, choices)
      press(handle.buf, 'n', '/')
      local prompt_buf = vim.api.nvim_win_get_buf(find_window('dsh-nvim-prompt'))
      vim.api.nvim_buf_set_lines(prompt_buf, 0, -1, false, { 'zzz' })
      press(prompt_buf, 'n', '<CR>')
      check_eq(lines_of(handle.win), { ' 該当なし' })
      check_true(press(handle.buf, 'n', '<CR>'))
      check_true(handle.is_valid())
      check_eq(#choices, 0)
      press(handle.buf, 'n', '<Esc>')
      check_eq(#choices, 1)
    end)
  end)

  it('空のitemsでも閉じるキーだけ効く', function()
    with_picker({}, {}, function(handle, choices)
      check_eq(lines_of(handle.win), { ' 該当なし' })
      check_true(press(handle.buf, 'n', '<CR>'))
      check_true(handle.is_valid())
      check_eq(#choices, 0)
      check_true(press(handle.buf, 'n', '<Esc>'))
      check_eq(handle.is_valid(), false)
      check_eq(#choices, 1)
    end)
  end)
end)
