local ui = require('dsh_nvim.ui')

local chat = {}

local INPUT_NAME = 'dsh-nvim-input'
local group_id = vim.api.nvim_create_augroup('dsh_nvim_chat', { clear = true })

local tabpage = nil
local hist_win = nil
local input_win = nil
local input_buf = nil
local placeholder_buf = nil
local prev_tab = nil
local follow = true
local wired_bufnr = nil
local sending = false

local function app()
  return require('dsh_nvim')
end

local function win_valid(winid)
  return type(winid) == 'number' and vim.api.nvim_win_is_valid(winid)
end

local function tab_valid()
  return type(tabpage) == 'number' and vim.api.nvim_tabpage_is_valid(tabpage)
end

function chat.is_open()
  return tab_valid() and win_valid(hist_win) and win_valid(input_win)
end

local function scroll_bottom()
  if not win_valid(hist_win) then
    return
  end
  local bufnr = vim.api.nvim_win_get_buf(hist_win)
  local count = vim.api.nvim_buf_line_count(bufnr)
  if count == 0 then
    return
  end
  vim.api.nvim_win_set_cursor(hist_win, { count, 0 })
end

local function update_follow()
  if not win_valid(hist_win) then
    return
  end
  if vim.api.nvim_get_current_win() ~= hist_win then
    return
  end
  local bufnr = vim.api.nvim_win_get_buf(hist_win)
  local count = vim.api.nvim_buf_line_count(bufnr)
  local last_visible = vim.fn.line('w$', hist_win)
  if last_visible >= count then
    follow = true
    return
  end
  local fold_end = vim.fn.foldclosedend(last_visible)
  follow = fold_end ~= -1 and fold_end >= count
end

vim.api.nvim_create_autocmd({ 'CursorMoved', 'WinScrolled' }, {
  group = group_id,
  callback = function()
    update_follow()
  end,
})

local function cancel()
  app().cancel()
end

local function fold_toggle()
  if vim.fn.foldclosed(vim.fn.line('.')) ~= -1 then
    vim.cmd('normal! zv')
  else
    vim.cmd('normal! zc')
  end
end

local function ensure_placeholder()
  if placeholder_buf ~= nil and vim.api.nvim_buf_is_valid(placeholder_buf) then
    return placeholder_buf
  end
  placeholder_buf = vim.api.nvim_create_buf(false, true)
  vim.api.nvim_set_option_value('buftype', 'nofile', { buf = placeholder_buf })
  vim.api.nvim_set_option_value('bufhidden', 'hide', { buf = placeholder_buf })
  vim.api.nvim_set_option_value('swapfile', false, { buf = placeholder_buf })
  pcall(vim.api.nvim_buf_set_name, placeholder_buf, 'dsh-nvim-chat-placeholder')
  vim.api.nvim_buf_set_lines(placeholder_buf, 0, -1, false, {
    '開いているセッションがありません',
    'ツリーや :DshList でセッションを選んでください',
  })
  vim.api.nvim_set_option_value('modifiable', false, { buf = placeholder_buf })
  return placeholder_buf
end

local function clear_input(bufnr)
  vim.api.nvim_buf_set_lines(bufnr, 0, -1, false, { '' })
  vim.bo[bufnr].modified = false
end

local function buf_valid(bufnr)
  return type(bufnr) == 'number' and vim.api.nvim_buf_is_valid(bufnr)
end

local function buf_text(bufnr)
  return table.concat(vim.api.nvim_buf_get_lines(bufnr, 0, -1, false), '\n')
end

local function send_from_input(bufnr)
  if sending then
    return
  end
  local captured = bufnr
  if captured == nil then
    captured = input_buf
  end
  if not buf_valid(captured) then
    return
  end
  local text = buf_text(captured)
  if text:find('%S') == nil then
    clear_input(captured)
    return
  end
  sending = true
  local finished = false
  local function finish(ok)
    if finished then
      return
    end
    finished = true
    sending = false
    if not buf_valid(captured) then
      return
    end
    if ok then
      if buf_text(captured) == text then
        clear_input(captured)
      end
    else
      vim.schedule(function()
        if buf_valid(captured) and buf_text(captured) == text then
          vim.bo[captured].modified = true
        end
      end)
    end
  end
  local called, dispatched = pcall(app().submit, text, finish)
  if not called then
    if not finished then
      finish(false)
    end
    error(dispatched, 0)
  end
  if not dispatched and not finished then
    finish(false)
  end
end

local function find_named_buffer(name)
  for _, bufnr in ipairs(vim.api.nvim_list_bufs()) do
    if vim.api.nvim_buf_is_valid(bufnr) then
      local full_name = vim.api.nvim_buf_get_name(bufnr)
      if full_name == name or full_name:sub(-#name - 1) == '/' .. name then
        return bufnr
      end
    end
  end
  return nil
end

local function ensure_input_buf()
  if input_buf ~= nil and vim.api.nvim_buf_is_valid(input_buf) and wired_bufnr == input_buf then
    return input_buf
  end
  local existing = find_named_buffer(INPUT_NAME)
  if existing ~= nil then
    input_buf = existing
  elseif input_buf == nil or not vim.api.nvim_buf_is_valid(input_buf) then
    input_buf = vim.api.nvim_create_buf(false, true)
    pcall(vim.api.nvim_buf_set_name, input_buf, INPUT_NAME)
  end
  if wired_bufnr == input_buf then
    return input_buf
  end
  wired_bufnr = input_buf
  vim.api.nvim_set_option_value('buftype', 'acwrite', { buf = input_buf })
  vim.api.nvim_set_option_value('bufhidden', 'hide', { buf = input_buf })
  vim.api.nvim_set_option_value('swapfile', false, { buf = input_buf })
  vim.api.nvim_create_autocmd('BufWriteCmd', {
    group = group_id,
    buffer = input_buf,
    callback = function(event)
      send_from_input(event.buf)
    end,
  })
  vim.keymap.set({ 'n', 'i' }, '<C-c>', cancel, { buffer = input_buf, silent = true })
  return input_buf
end

local function current_transcript()
  local ok, bufnr = pcall(function()
    return app().current_transcript_buffer()
  end)
  if ok and type(bufnr) == 'number' then
    return bufnr
  end
  return nil
end

function chat.show(bufnr)
  if not chat.is_open() then
    return
  end
  vim.api.nvim_win_set_buf(hist_win, bufnr)
  vim.api.nvim_set_option_value('wrap', true, { win = hist_win })
  vim.keymap.set('n', '<CR>', fold_toggle, { buffer = bufnr, silent = true })
  vim.keymap.set({ 'n', 'i' }, '<C-c>', cancel, { buffer = bufnr, silent = true })
  ui.apply_folds(hist_win)
  follow = true
  scroll_bottom()
end

function chat.show_placeholder()
  if not chat.is_open() then
    return
  end
  chat.show(ensure_placeholder())
end

function chat.on_render(bufnr)
  if not chat.is_open() then
    return
  end
  if vim.api.nvim_win_get_buf(hist_win) ~= bufnr then
    return
  end
  if follow then
    scroll_bottom()
  end
end

function chat.open(target_bufnr)
  if chat.is_open() then
    if vim.api.nvim_get_current_tabpage() ~= tabpage then
      prev_tab = vim.api.nvim_get_current_tabpage()
    end
    vim.api.nvim_set_current_tabpage(tabpage)
    ensure_input_buf()
    vim.api.nvim_win_set_buf(input_win, input_buf)
    if target_bufnr ~= nil then
      chat.show(target_bufnr)
    end
    vim.api.nvim_set_current_win(input_win)
    return
  end
  if tab_valid() then
    if vim.api.nvim_get_current_tabpage() ~= tabpage then
      prev_tab = vim.api.nvim_get_current_tabpage()
    end
    vim.api.nvim_set_current_tabpage(tabpage)
    if not win_valid(hist_win) and win_valid(input_win) then
      vim.api.nvim_set_current_win(input_win)
      vim.cmd('topleft split')
      hist_win = vim.api.nvim_get_current_win()
    elseif not win_valid(input_win) and win_valid(hist_win) then
      vim.api.nvim_set_current_win(hist_win)
      vim.cmd('belowright split')
      input_win = vim.api.nvim_get_current_win()
    elseif not win_valid(hist_win) and not win_valid(input_win) then
      hist_win = vim.api.nvim_get_current_win()
      vim.cmd('belowright split')
      input_win = vim.api.nvim_get_current_win()
    end
  else
    prev_tab = vim.api.nvim_get_current_tabpage()
    vim.cmd('tabnew')
    tabpage = vim.api.nvim_get_current_tabpage()
    hist_win = vim.api.nvim_get_current_win()
    vim.cmd('belowright split')
    input_win = vim.api.nvim_get_current_win()
  end
  ensure_input_buf()
  vim.api.nvim_win_set_buf(input_win, input_buf)
  vim.api.nvim_win_set_height(input_win, 6)
  vim.api.nvim_set_option_value('wrap', true, { win = input_win })
  chat.show(target_bufnr or current_transcript() or ensure_placeholder())
  vim.api.nvim_set_current_win(input_win)
end

function chat.toggle()
  if tab_valid() and vim.api.nvim_get_current_tabpage() == tabpage then
    if type(prev_tab) == 'number' and vim.api.nvim_tabpage_is_valid(prev_tab) and prev_tab ~= tabpage then
      vim.api.nvim_set_current_tabpage(prev_tab)
    else
      vim.cmd('tabprevious')
    end
    return
  end
  chat.open()
end

return chat
