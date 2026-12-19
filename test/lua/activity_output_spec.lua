local output = require('dsh_nvim.activity_output')

local function lines()
  return vim.api.nvim_buf_get_lines(output._test.buffer(), 0, -1, false)
end

local function run(fn)
  vim.cmd('split')
  local anchor = vim.api.nvim_get_current_win()
  local unfollowed = {}
  local callbacks = {}
  local hooks = {
    follow = function(id, callback)
      callbacks[id] = callback
    end,
    unfollow = function(id)
      unfollowed[#unfollowed + 1] = id
    end,
  }
  local ok = output.open('j1', { anchor = anchor, hooks = hooks })
  if not ok then
    error('output did not open')
  end
  local result
  local ran, err = pcall(function()
    result = fn({ anchor = anchor, unfollowed = unfollowed, callbacks = callbacks })
  end)
  output.close()
  if anchor ~= nil and vim.api.nvim_win_is_valid(anchor) then
    pcall(vim.api.nvim_win_close, anchor, true)
  end
  if not ran then
    error(err, 0)
  end
  return result
end

local function frame(value)
  output.apply({ jobId = 'j1', frame = value })
end

describe('activity_output', function()
  it('断片を繋いで1行にする', function()
    run(function()
      frame({ type = 'output', chunks = { { text = 'hel' }, { text = 'lo\n' } } })
      check_eq(lines(), { 'hello' })
    end)
  end)

  it('改行で未完成の行を確定する', function()
    run(function()
      frame({ type = 'output', chunks = { { text = 'a\nb' } } })
      check_eq(lines(), { 'a' })
      frame({ type = 'output', chunks = { { text = '\nc\n' } } })
      check_eq(lines(), { 'a', 'b', 'c' })
    end)
  end)

  it('ANSIエスケープを除き、\\rは改行として扱う', function()
    run(function()
      frame({ type = 'output', chunks = { { text = '\27[31mred\27[0m\r\nnext\rlast' } } })
      check_eq(lines(), { 'red', 'next' })
    end)
  end)

  it('空行を捨てない', function()
    run(function()
      frame({ type = 'output', chunks = { { text = 'a\n\nb\n' } } })
      check_eq(lines(), { 'a', '', 'b' })
    end)
  end)

  it('先頭の連続した改行も空行として残す', function()
    run(function()
      frame({ type = 'output', chunks = { { text = '\n\n\n' } } })
      check_eq(lines(), { '', '', '' })
    end)
  end)

  it('チャンク境界をまたぐCRLFを1つの改行にする', function()
    run(function()
      frame({ type = 'output', chunks = { { text = 'a\r' } } })
      frame({ type = 'output', chunks = { { text = '\nb\n' } } })
      check_eq(lines(), { 'a', 'b' })
    end)
  end)

  it('改行の直後で終わったCRは改行として確定する', function()
    run(function()
      frame({ type = 'output', chunks = { { text = 'a\r' } } })
      frame({ type = 'output', chunks = { { text = 'b\n' } } })
      check_eq(lines(), { 'a', 'b' })
    end)
  end)

  it('statusは保留したCRを確定してから残す', function()
    run(function()
      frame({ type = 'output', chunks = { { text = 'a\r' } } })
      frame({ type = 'status', status = 'completed' })
      check_eq(lines(), { 'a', '[completed]' })
    end)
  end)

  it('分かれたエスケープも捨てる', function()
    run(function()
      frame({ type = 'output', chunks = { { text = 'a\27[' } } })
      frame({ type = 'output', chunks = { { text = '31mb\n' } } })
      check_eq(lines(), { 'ab' })
    end)
  end)

  it('末尾にいるときだけ追従する', function()
    run(function()
      frame({ type = 'output', chunks = { { text = string.rep('line\n', 40) } } })
      local win = output._test.window()
      local buf = output._test.buffer()
      frame({ type = 'output', chunks = { { text = 'next\n' } } })
      check_eq(vim.api.nvim_win_get_cursor(win)[1], vim.api.nvim_buf_line_count(buf))
      vim.api.nvim_win_set_cursor(win, { 1, 0 })
      local before = vim.api.nvim_buf_line_count(buf)
      frame({ type = 'output', chunks = { { text = 'more\n' } } })
      check_eq(vim.api.nvim_win_get_cursor(win)[1], 1)
      check_eq(vim.api.nvim_buf_line_count(buf), before + 1)
    end)
  end)

  it('長すぎる部分行は切って流す', function()
    run(function()
      frame({ type = 'output', chunks = { { text = string.rep('a', 70000) } } })
      local text = lines()[1]
      check_eq(text:sub(-#'…'), '…')
      check_eq(output._test.partial_size(), 0)
    end)
  end)

  it('行数に上限を設けて古い行を捨てる', function()
    run(function()
      frame({ type = 'output', chunks = { { text = string.rep('x\n', 5001) } } })
      local all = lines()
      check_eq(#all, 5001)
      check_eq(all[1], '… 古い出力を省略しました')
    end)
  end)

  it('openedで内容を消す', function()
    run(function()
      frame({ type = 'output', chunks = { { text = 'old\n' } } })
      frame({ type = 'opened' })
      check_eq(lines(), { '' })
    end)
  end)

  it('statusは未完成の行を確定してから残す', function()
    run(function()
      frame({ type = 'output', chunks = { { text = 'partial' } } })
      frame({ type = 'status', status = 'completed' })
      check_eq(lines(), { 'partial', '[completed]' })
    end)
  end)

  it('別のjobのframeは無視する', function()
    run(function()
      output.apply({ jobId = 'other', frame = { type = 'output', chunks = { { text = 'x\n' } } } })
      check_eq(lines(), { '' })
    end)
  end)

  it('窓を閉じるとunfollowする', function()
    run(function(ctx)
      local win = output._test.window()
      vim.api.nvim_win_close(win, true)
      check_eq(ctx.unfollowed[1], 'j1')
      check_eq(output._test.window(), nil)
    end)
  end)

  it('遅れて届いたfollowのエラーは閉じた後のjobに作用しない', function()
    run(function(ctx)
      local opened = output._test.job()
      check_eq(opened, 'j1')
      vim.cmd('close')
      ctx.callbacks['j1']({ message = 'boom' })
      check_eq(output._test.job(), nil)
    end)
  end)
end)
