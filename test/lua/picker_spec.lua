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

local function picker_win()
  return find_window('dsh-nvim-picker')
end

local function press_picker(mode, lhs)
  local winid = picker_win()
  if winid == nil then
    return false
  end
  return press(vim.api.nvim_win_get_buf(winid), mode, lhs)
end

local function picker_cursor()
  return vim.api.nvim_win_get_cursor(picker_win())[1]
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
    picker.select(items, opts, function(choice)
      choices[#choices + 1] = { value = choice }
    end)
    local ok, err = pcall(fn, choices)
    local winid = picker_win()
    if winid ~= nil then
      vim.api.nvim_win_close(winid, true)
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
        end,
      },
    }, function()
      picker.select({ 'a' }, { prompt = 'p' }, function() end)
      check_eq(seen.items, { 'a' })
      check_eq(seen.opts.prompt, 'p')
      check_true(type(seen.callback) == 'function')
    end)
  end)

  it('何も返さない', function()
    with_snacks({
      picker = { select = function() end },
    }, function()
      check_eq(picker.select({ 'a' }, {}, function() end), nil)
    end)
    with_picker({ 'a' }, {}, function()
      check_true(picker_win() ~= nil)
    end)
  end)

  it('snacksにpicker.selectが無ければ自前で開く', function()
    with_picker({ 'a' }, { prompt = 'p:' }, function()
      check_true(picker_win() ~= nil)
    end)
    check_eq(picker_win(), nil)
  end)

  it('項目をプロンプト付きのフロートに並べる', function()
    with_picker({ 'alpha', 'beta' }, { prompt = 'test:' }, function()
      local winid = picker_win()
      local config = vim.api.nvim_win_get_config(winid)
      check_eq(config.relative, 'editor')
      check_eq(config.border[1], '╭')
      check_eq(config.title, { { ' test: ' } })
      check_eq(lines_of(winid), { ' alpha', ' beta' })
    end)
  end)

  it('format_itemを表示に使う', function()
    with_picker({ { label = 'L1' }, { label = 'L2' } }, {
      format_item = function(item)
        return item.label
      end,
    }, function()
      check_eq(lines_of(picker_win()), { ' L1', ' L2' })
    end)
  end)

  it('render_itemのiconとdetailを並べて色分けする', function()
    with_picker({ 'x' }, {
      render_item = function()
        return {
          icon = '!',
          icon_hl = 'DshNvimSessionPending',
          text = 'hello',
          detail = '/tmp',
          detail_hl = 'DshNvimPickerDetail',
        }
      end,
    }, function()
      local winid = picker_win()
      check_eq(lines_of(winid), { ' ! hello  /tmp' })
      local namespace = vim.api.nvim_get_namespaces()['dsh_nvim_picker']
      local seen = {}
      for _, mark in
        ipairs(vim.api.nvim_buf_get_extmarks(vim.api.nvim_win_get_buf(winid), namespace, 0, -1, { details = true }))
      do
        seen[#seen + 1] = {
          start = mark[3],
          end_col = mark[4].end_col,
          group = mark[4].hl_group,
        }
      end
      check_eq(seen, {
        { start = 1, end_col = 2, group = 'DshNvimSessionPending' },
        { start = 10, end_col = 14, group = 'DshNvimPickerDetail' },
      })
    end)
  end)

  it('日本語のtextとdetailでもバイト位置でextmarkを置く', function()
    with_picker({ 'x' }, {
      render_item = function()
        return { icon = '!', text = '日本語', detail = '詳細' }
      end,
    }, function()
      local winid = picker_win()
      check_eq(lines_of(winid), { ' ! 日本語  詳細' })
      local namespace = vim.api.nvim_get_namespaces()['dsh_nvim_picker']
      local marks = vim.api.nvim_buf_get_extmarks(vim.api.nvim_win_get_buf(winid), namespace, 0, -1, { details = true })
      check_eq(#marks, 2)
      check_eq(marks[1][3], 1)
      check_eq(marks[1][4].end_col, 2)
      check_eq(marks[2][3], 14)
      check_eq(marks[2][4].end_col, 20)
    end)
  end)

  it('jとkで選択を移動する', function()
    with_picker({ 'a', 'b', 'c' }, {}, function()
      check_eq(picker_cursor(), 1)
      check_true(press_picker('n', 'j'))
      check_eq(picker_cursor(), 2)
      press_picker('n', 'j')
      press_picker('n', 'j')
      check_eq(picker_cursor(), 3)
      check_true(press_picker('n', 'k'))
      check_eq(picker_cursor(), 2)
    end)
  end)

  it('DownとUpでも選択を移動する', function()
    with_picker({ 'a', 'b' }, {}, function()
      check_true(press_picker('n', '<Down>'))
      check_eq(picker_cursor(), 2)
      check_true(press_picker('n', '<Up>'))
      check_eq(picker_cursor(), 1)
    end)
  end)

  it('ggとGで先頭と末尾へ移動する', function()
    with_picker({ 'a', 'b', 'c' }, {}, function()
      check_true(press_picker('n', 'G'))
      check_eq(picker_cursor(), 3)
      check_true(press_picker('n', 'gg'))
      check_eq(picker_cursor(), 1)
    end)
  end)

  it('Enterで選択を確定して閉じる', function()
    with_picker({ 'a', 'b' }, {}, function(choices)
      press_picker('n', 'j')
      check_true(press_picker('n', '<CR>'))
      check_eq(picker_win(), nil)
      check_eq(choices, { { value = 'b' } })
    end)
  end)

  it('窓カーソルの行を選ぶ', function()
    with_picker({ 'a', 'b', 'c' }, {}, function(choices)
      vim.api.nvim_win_set_cursor(picker_win(), { 3, 0 })
      check_true(press_picker('n', '<CR>'))
      check_eq(choices, { { value = 'c' } })
    end)
  end)

  it('Escでnilを返して閉じる', function()
    with_picker({ 'a' }, {}, function(choices)
      check_true(press_picker('n', '<Esc>'))
      check_eq(picker_win(), nil)
      check_eq(#choices, 1)
      check_eq(choices[1].value, nil)
    end)
  end)

  it('qでも閉じる', function()
    with_picker({ 'a' }, {}, function(choices)
      check_true(press_picker('n', 'q'))
      check_eq(picker_win(), nil)
      check_eq(#choices, 1)
      check_eq(choices[1].value, nil)
    end)
  end)

  it('Ctrl-cでも閉じる', function()
    with_picker({ 'a' }, {}, function(choices)
      check_true(press_picker('n', '<C-c>'))
      check_eq(picker_win(), nil)
      check_eq(#choices, 1)
      check_eq(choices[1].value, nil)
    end)
  end)

  it('外から窓を閉じるとnilで一度だけ完了する', function()
    with_picker({ 'a' }, {}, function(choices)
      vim.api.nvim_win_close(picker_win(), true)
      check_eq(#choices, 1)
      check_eq(choices[1].value, nil)
      vim.wait(10)
      check_eq(#choices, 1)
    end)
  end)

  it('/で部分一致に絞り込みCtrl-lで解除する', function()
    with_picker({ 'alpha', 'beta', 'gamma' }, { prompt = 'test:' }, function()
      check_true(press_picker('n', '/'))
      local prompt_win = find_window('dsh-nvim-prompt')
      check_true(prompt_win ~= nil)
      local prompt_buf = vim.api.nvim_win_get_buf(prompt_win)
      vim.api.nvim_buf_set_lines(prompt_buf, 0, -1, false, { 'et' })
      check_true(press(prompt_buf, 'n', '<CR>'))
      check_eq(lines_of(picker_win()), { ' beta' })
      check_eq(vim.api.nvim_win_get_config(picker_win()).title, { { ' test: [et] ' } })
      check_true(press_picker('n', '<C-l>'))
      check_eq(lines_of(picker_win()), { ' alpha', ' beta', ' gamma' })
    end)
  end)

  it('絞り込みをキャンセルすると元の一覧を保つ', function()
    with_picker({ 'a', 'b' }, { prompt = 'test:' }, function()
      press_picker('n', '/')
      local prompt_buf = vim.api.nvim_win_get_buf(find_window('dsh-nvim-prompt'))
      vim.api.nvim_buf_set_lines(prompt_buf, 0, -1, false, { 'a' })
      check_true(press(prompt_buf, 'n', '<Esc>'))
      check_eq(lines_of(picker_win()), { ' a', ' b' })
      check_eq(vim.api.nvim_win_get_config(picker_win()).title, { { ' test: ' } })
    end)
  end)

  it('絞り込みの適用後は先頭へ戻り先頭一致を選ぶ', function()
    local items = {}
    for index = 1, 10 do
      items[index] = tostring(index)
    end
    with_picker(items, {}, function(choices)
      vim.api.nvim_win_set_cursor(picker_win(), { 8, 0 })
      press_picker('n', '/')
      local prompt_buf = vim.api.nvim_win_get_buf(find_window('dsh-nvim-prompt'))
      vim.api.nvim_buf_set_lines(prompt_buf, 0, -1, false, { '1' })
      press(prompt_buf, 'n', '<CR>')
      check_eq(lines_of(picker_win()), { ' 1', ' 10' })
      check_eq(picker_cursor(), 1)
      check_true(press_picker('n', '<CR>'))
      check_eq(choices, { { value = '1' } })
    end)
  end)

  it('絞り込みの解除後も先頭へ戻る', function()
    with_picker({ 'ab', 'b', 'cb' }, {}, function()
      press_picker('n', '/')
      local prompt_buf = vim.api.nvim_win_get_buf(find_window('dsh-nvim-prompt'))
      vim.api.nvim_buf_set_lines(prompt_buf, 0, -1, false, { 'b' })
      press(prompt_buf, 'n', '<CR>')
      check_eq(picker_cursor(), 1)
      press_picker('n', 'j')
      check_eq(picker_cursor(), 2)
      press_picker('n', '<C-l>')
      check_eq(picker_cursor(), 1)
      check_eq(lines_of(picker_win()), { ' ab', ' b', ' cb' })
    end)
  end)

  it('0件なら該当なしを出しEnterでは閉じない', function()
    with_picker({ 'a' }, {}, function(choices)
      press_picker('n', '/')
      local prompt_buf = vim.api.nvim_win_get_buf(find_window('dsh-nvim-prompt'))
      vim.api.nvim_buf_set_lines(prompt_buf, 0, -1, false, { 'zzz' })
      press(prompt_buf, 'n', '<CR>')
      check_eq(lines_of(picker_win()), { ' 該当なし' })
      check_true(press_picker('n', '<CR>'))
      check_true(picker_win() ~= nil)
      check_eq(#choices, 0)
      press_picker('n', '<Esc>')
      check_eq(#choices, 1)
    end)
  end)

  it('空のitemsでも閉じるキーだけ効く', function()
    with_picker({}, {}, function(choices)
      check_eq(lines_of(picker_win()), { ' 該当なし' })
      check_true(press_picker('n', '<CR>'))
      check_true(picker_win() ~= nil)
      check_eq(#choices, 0)
      check_true(press_picker('n', '<Esc>'))
      check_eq(picker_win(), nil)
      check_eq(#choices, 1)
    end)
  end)
end)
