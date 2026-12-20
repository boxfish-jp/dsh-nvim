local float = require('dsh_nvim.float')

local function with_float(opts, fn)
  local handle = float.open(opts)
  local ok, err = pcall(fn, handle)
  handle.close()
  if not ok then
    error(err, 2)
  end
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

describe('float.open', function()
  it('画面中央の丸枠フロートをscratchバッファで開く', function()
    with_float({ lines = { 'hello' } }, function(handle)
      check_true(handle.is_valid())
      local config = vim.api.nvim_win_get_config(handle.win)
      check_eq(config.relative, 'editor')
      check_eq(config.border[1], '╭')
      check_eq(vim.api.nvim_get_option_value('buftype', { buf = handle.buf }), 'nofile')
      check_eq(vim.api.nvim_get_option_value('bufhidden', { buf = handle.buf }), 'wipe')
      check_eq(vim.api.nvim_get_option_value('swapfile', { buf = handle.buf }), false)
      check_eq(vim.api.nvim_get_option_value('buflisted', { buf = handle.buf }), false)
      check_eq(vim.api.nvim_get_option_value('modifiable', { buf = handle.buf }), false)
      check_eq(vim.api.nvim_buf_get_lines(handle.buf, 0, -1, false), { 'hello' })
    end)
  end)

  it('幅を日本語の表示幅で決める', function()
    with_float({ lines = { 'こんにちは' } }, function(handle)
      check_eq(vim.api.nvim_win_get_config(handle.win).width, vim.fn.strdisplaywidth('こんにちは'))
    end)
  end)

  it('画面より大きい指定は画面に収める', function()
    with_float({ lines = { 'x' }, width = 10000, height = 10000 }, function(handle)
      local config = vim.api.nvim_win_get_config(handle.win)
      check_true(config.width <= vim.o.columns)
      check_true(config.height <= vim.o.lines)
    end)
  end)

  it('タイトルとフッターを中央に置く', function()
    with_float({ lines = { 'x' }, title = ' title ', footer = ' footer ' }, function(handle)
      local config = vim.api.nvim_win_get_config(handle.win)
      check_eq(config.title, { { ' title ' } })
      check_eq(config.title_pos, 'center')
      check_eq(config.footer, { { ' footer ' } })
      check_eq(config.footer_pos, 'center')
    end)
  end)

  it('winhighlightをDshNvimのグループへ向ける', function()
    with_float({ lines = { 'x' } }, function(handle)
      local winhighlight = vim.api.nvim_get_option_value('winhighlight', { win = handle.win })
      check_true(winhighlight:find('Normal:DshNvimFloatNormal', 1, true) ~= nil)
      check_true(winhighlight:find('FloatBorder:DshNvimFloatBorder', 1, true) ~= nil)
      check_true(winhighlight:find('FloatTitle:DshNvimFloatTitle', 1, true) ~= nil)
      check_true(winhighlight:find('FloatFooter:DshNvimFloatFooter', 1, true) ~= nil)
    end)
  end)

  it('呼び出し側のwinhighlightを重ねる', function()
    with_float({ lines = { 'x' }, highlights = { CursorLine = 'PmenuSel' } }, function(handle)
      local winhighlight = vim.api.nvim_get_option_value('winhighlight', { win = handle.win })
      check_true(winhighlight:find('CursorLine:PmenuSel', 1, true) ~= nil)
      check_true(winhighlight:find('Normal:DshNvimFloatNormal', 1, true) ~= nil)
    end)
  end)

  it('呼び出し側のwin_optionsを当てる', function()
    with_float({ lines = { 'x' }, win_options = { cursorline = true, wrap = false } }, function(handle)
      check_eq(vim.api.nvim_get_option_value('cursorline', { win = handle.win }), true)
      check_eq(vim.api.nvim_get_option_value('wrap', { win = handle.win }), false)
    end)
  end)

  it('既定キーqで閉じる', function()
    local handle = float.open({ lines = { 'x' } })
    check_true(press(handle.buf, 'n', 'q'))
    check_eq(handle.is_valid(), false)
  end)

  it('既定キーEscとCtrl-cでも閉じる', function()
    local first = float.open({ lines = { 'x' } })
    check_true(press(first.buf, 'n', '<Esc>'))
    check_eq(first.is_valid(), false)
    local second = float.open({ lines = { 'x' } })
    check_true(press(second.buf, 'n', '<C-c>'))
    check_eq(second.is_valid(), false)
  end)

  it('呼び出し側の追加キーを割り当てる', function()
    local pressed = 0
    with_float({
      lines = { 'x' },
      keys = {
        {
          lhs = 'x',
          callback = function()
            pressed = pressed + 1
          end,
        },
      },
    }, function(handle)
      check_true(press(handle.buf, 'n', 'x'))
      check_eq(pressed, 1)
    end)
  end)

  it('close_keysを空にすると既定キーを割り当てない', function()
    with_float({ lines = { 'x' }, close_keys = {} }, function(handle)
      check_eq(press(handle.buf, 'n', 'q'), false)
      check_true(handle.is_valid())
    end)
  end)

  it('二重に閉じてもエラーにならない', function()
    local handle = float.open({ lines = { 'x' } })
    handle.close()
    local ok = pcall(handle.close)
    check_true(ok)
    check_eq(handle.is_valid(), false)
  end)

  it('窓を手で閉じるとhandleが無効になりon_closeを一度だけ呼ぶ', function()
    local closed = 0
    local handle = float.open({
      lines = { 'x' },
      on_close = function()
        closed = closed + 1
      end,
    })
    vim.api.nvim_win_close(handle.win, true)
    check_eq(handle.win, nil)
    check_eq(handle.is_valid(), false)
    check_eq(closed, 1)
    local ok = pcall(handle.close)
    check_true(ok)
    check_eq(closed, 1)
  end)

  it('handle.closeでもon_closeを一度だけ呼ぶ', function()
    local closed = 0
    local handle = float.open({
      lines = { 'x' },
      on_close = function()
        closed = closed + 1
      end,
    })
    handle.close()
    handle.close()
    check_eq(closed, 1)
  end)

  it('同じバッファで閉じて開き直しても新しいaugroupを消さない', function()
    local bufnr = vim.api.nvim_create_buf(false, true)
    local first = float.open({ buf = bufnr, lines = { 'a' } })
    first.close()
    local closed = 0
    local second = float.open({
      buf = bufnr,
      lines = { 'b' },
      on_close = function()
        closed = closed + 1
      end,
    })
    vim.wait(20)
    vim.api.nvim_win_close(second.win, true)
    check_eq(closed, 1)
    vim.api.nvim_buf_delete(bufnr, { force = true })
  end)

  it('set_linesで内容を差し替える', function()
    with_float({ lines = { 'old' } }, function(handle)
      handle.set_lines({ 'new', 'lines' })
      check_eq(vim.api.nvim_buf_get_lines(handle.buf, 0, -1, false), { 'new', 'lines' })
      check_eq(vim.api.nvim_get_option_value('modifiable', { buf = handle.buf }), false)
    end)
  end)

  it('改行を含む行は1行にまとめる', function()
    with_float({ lines = { 'a\nb', 'c\r\nd' } }, function(handle)
      check_eq(vim.api.nvim_buf_get_lines(handle.buf, 0, -1, false), { 'a b', 'c d' })
      handle.set_lines({ 'e\nf' })
      check_eq(vim.api.nvim_buf_get_lines(handle.buf, 0, -1, false), { 'e f' })
    end)
  end)

  it('resizeで幅と高さを変える', function()
    with_float({ lines = { 'x' }, width = 20, height = 2 }, function(handle)
      handle.resize(40, 6)
      local config = vim.api.nvim_win_get_config(handle.win)
      check_eq(config.width, 40)
      check_eq(config.height, 6)
    end)
  end)

  it('set_titleでタイトルを差し替える', function()
    with_float({ lines = { 'x' }, title = ' before ' }, function(handle)
      handle.set_title(' after ')
      check_eq(vim.api.nvim_win_get_config(handle.win).title, { { ' after ' } })
    end)
  end)

  it('set_footerでフッターを差し替える', function()
    with_float({ lines = { 'x' }, footer = ' before ' }, function(handle)
      handle.set_footer(' after ')
      local config = vim.api.nvim_win_get_config(handle.win)
      check_eq(config.footer, { { ' after ' } })
      check_eq(config.footer_pos, 'center')
    end)
  end)

  it('set_positionで窓を動かす', function()
    with_float({ lines = { 'x' }, row = 1, col = 1 }, function(handle)
      handle.set_position(3, 4)
      local config = vim.api.nvim_win_get_config(handle.win)
      check_eq(config.row, 3)
      check_eq(config.col, 4)
    end)
  end)

  it('長いタイトルを窓幅に切り詰める', function()
    with_float({ lines = { 'x' }, width = 10, title = ' こんにちは世界 ' }, function(handle)
      local title = vim.api.nvim_win_get_config(handle.win).title[1][1]
      check_true(vim.fn.strdisplaywidth(title) <= 10)
    end)
  end)

  it('set_titleの後に狭めると新しい幅で切り詰める', function()
    with_float({ lines = { 'x' }, width = 40, title = ' short ' }, function(handle)
      handle.set_title(' こんにちは世界 ')
      check_eq(vim.api.nvim_win_get_config(handle.win).title, { { ' こんにちは世界 ' } })
      handle.resize(10, 2)
      local title = vim.api.nvim_win_get_config(handle.win).title[1][1]
      check_true(vim.fn.strdisplaywidth(title) <= 10)
    end)
  end)

  it('anchor_winの上に置く', function()
    vim.cmd('split')
    vim.cmd('wincmd j')
    local anchor = vim.api.nvim_get_current_win()
    vim.api.nvim_win_set_height(anchor, 8)
    local anchor_row = vim.fn.win_screenpos(anchor)[1]
    with_float({ lines = { 'a', 'b' }, anchor_win = anchor }, function(handle)
      local config = vim.api.nvim_win_get_config(handle.win)
      check_eq(config.relative, 'editor')
      check_true(config.row + config.height + 2 < anchor_row)
    end)
    vim.api.nvim_win_close(anchor, true)
  end)

  it('既存バッファを渡すと名前とbufhiddenを変えない', function()
    local bufnr = vim.api.nvim_create_buf(false, true)
    vim.api.nvim_set_option_value('bufhidden', 'hide', { buf = bufnr })
    vim.api.nvim_buf_set_lines(bufnr, 0, -1, false, { 'kept' })
    with_float({ buf = bufnr, lines = { 'ignored' } }, function(handle)
      check_eq(handle.buf, bufnr)
      check_eq(vim.api.nvim_get_option_value('bufhidden', { buf = bufnr }), 'hide')
      check_eq(vim.api.nvim_buf_get_lines(bufnr, 0, -1, false), { 'kept' })
      handle.set_lines({ 'replaced' })
      check_eq(vim.api.nvim_buf_get_lines(bufnr, 0, -1, false), { 'replaced' })
    end)
    vim.api.nvim_buf_delete(bufnr, { force = true })
  end)
end)
