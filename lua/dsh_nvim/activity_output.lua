local activity_output = {}

local MAX_LINES = 5000
local MAX_PARTIAL = 64 * 1024
local MAX_ESCAPE = 4096
local TRUNCATED = '… 古い出力を省略しました'
local LOST = '… 出力の一部が欠けています'

local state = nil
local generation_counter = 0

local function ui()
  return require('dsh_nvim.ui')
end

local function window_valid()
  return state ~= nil and type(state.window) == 'number' and vim.api.nvim_win_is_valid(state.window)
end

local function buffer_valid()
  return state ~= nil and type(state.buffer) == 'number' and vim.api.nvim_buf_is_valid(state.buffer)
end

local function line_count()
  if not buffer_valid() then
    return 0
  end
  return vim.api.nvim_buf_line_count(state.buffer)
end

local function at_bottom()
  if not window_valid() then
    return true
  end
  local ok, cursor = pcall(vim.api.nvim_win_get_cursor, state.window)
  return not ok or cursor[1] >= line_count()
end

local function scroll_bottom()
  if not window_valid() then
    return
  end
  pcall(vim.api.nvim_win_set_cursor, state.window, { math.max(1, line_count()), 0 })
end

local function with_modifiable(run)
  if not buffer_valid() then
    return
  end
  vim.api.nvim_set_option_value('modifiable', true, { buf = state.buffer })
  local ok, err = pcall(run)
  if buffer_valid() then
    vim.api.nvim_set_option_value('modifiable', false, { buf = state.buffer })
  end
  if not ok then
    error(err, 0)
  end
end

local function trim_lines()
  if not buffer_valid() then
    return
  end
  if line_count() <= MAX_LINES then
    return
  end
  with_modifiable(function()
    if not state.notice then
      state.notice = true
      vim.api.nvim_buf_set_lines(state.buffer, 0, 0, false, { TRUNCATED })
    end
    local drop = line_count() - MAX_LINES - 1
    if drop > 0 then
      vim.api.nvim_buf_set_lines(state.buffer, 1, 1 + drop, false, {})
    end
  end)
end

local function append_lines(lines)
  if #lines == 0 or not buffer_valid() then
    return
  end
  local follow = at_bottom()
  with_modifiable(function()
    if not state.written then
      state.written = true
      vim.api.nvim_buf_set_lines(state.buffer, 0, 1, false, lines)
    else
      vim.api.nvim_buf_set_lines(state.buffer, -1, -1, false, lines)
    end
  end)
  trim_lines()
  if follow then
    scroll_bottom()
  end
end

local function flush_partial(truncated)
  local line = table.concat(state.partial)
  state.partial = {}
  state.partial_size = 0
  if truncated then
    line = line .. ' …'
  end
  state.pending[#state.pending + 1] = line
end

local function add_fragment(text)
  if text == '' then
    return
  end
  state.partial[#state.partial + 1] = text
  state.partial_size = state.partial_size + #text
  if state.partial_size >= MAX_PARTIAL then
    flush_partial(true)
  end
end

local function feed(text)
  local start = 1
  while true do
    local newline = text:find('\n', start, true)
    if newline == nil then
      add_fragment(text:sub(start))
      return
    end
    add_fragment(text:sub(start, newline - 1))
    flush_partial(false)
    start = newline + 1
  end
end

local function flush_cr()
  if state.cr then
    state.cr = false
    feed('\n')
  end
end

local function flush_partial_if_any()
  if state.partial_size > 0 then
    flush_partial(false)
  end
end

local function normalize(text)
  local input = state.escape .. text
  state.escape = ''
  local out = {}
  local index = 1
  local length = #input
  if state.cr then
    state.cr = false
    if input:byte(1) == 10 then
      index = 2
    end
    out[#out + 1] = '\n'
  end
  while index <= length do
    local byte = input:byte(index)
    if byte == 13 then
      if index == length then
        state.cr = true
      else
        out[#out + 1] = '\n'
        if input:byte(index + 1) == 10 then
          index = index + 1
        end
      end
      index = index + 1
    elseif byte == 27 then
      local next_byte = input:byte(index + 1)
      if next_byte == nil then
        state.escape = input:sub(index)
        break
      end
      if next_byte == 91 then
        local scan = index + 2
        while scan <= length do
          local code = input:byte(scan)
          if code >= 0x40 and code <= 0x7e then
            break
          end
          scan = scan + 1
        end
        if scan > length then
          state.escape = input:sub(index)
          break
        end
        index = scan + 1
      elseif next_byte == 93 then
        local scan = index + 2
        local done = false
        while scan <= length do
          local code = input:byte(scan)
          if code == 7 then
            done = true
            break
          end
          if code == 27 and input:byte(scan + 1) == 92 then
            done = true
            scan = scan + 1
            break
          end
          scan = scan + 1
        end
        if not done then
          state.escape = input:sub(index)
          break
        end
        index = scan + 1
      else
        index = index + 2
      end
    else
      local scan = index
      while scan <= length do
        local code = input:byte(scan)
        if code == 13 or code == 27 then
          break
        end
        scan = scan + 1
      end
      out[#out + 1] = input:sub(index, scan - 1)
      index = scan
    end
  end
  if #state.escape > MAX_ESCAPE then
    state.escape = ''
  end
  return table.concat(out)
end

local function create_buffer()
  local bufnr = vim.api.nvim_create_buf(false, true)
  vim.api.nvim_set_option_value('buftype', 'nofile', { buf = bufnr })
  vim.api.nvim_set_option_value('bufhidden', 'wipe', { buf = bufnr })
  vim.api.nvim_set_option_value('swapfile', false, { buf = bufnr })
  vim.api.nvim_set_option_value('buflisted', false, { buf = bufnr })
  vim.api.nvim_set_option_value('modifiable', false, { buf = bufnr })
  pcall(vim.api.nvim_buf_set_name, bufnr, 'dsh-nvim-job-output')
  vim.keymap.set('n', 'q', function()
    activity_output.close()
  end, { buffer = bufnr, silent = true, nowait = true })
  vim.api.nvim_create_autocmd('BufWipeout', {
    buffer = bufnr,
    once = true,
    callback = function()
      if state ~= nil and state.buffer == bufnr then
        activity_output.close()
      end
    end,
  })
  return bufnr
end

function activity_output.open(job_id, options)
  if type(job_id) ~= 'string' or job_id == '' then
    return false
  end
  if state ~= nil and state.job == job_id then
    if window_valid() then
      vim.api.nvim_set_current_win(state.window)
    end
    return true
  end
  activity_output.close()
  local anchor = options ~= nil and options.anchor or nil
  if type(anchor) ~= 'number' or not vim.api.nvim_win_is_valid(anchor) then
    return false
  end
  local bufnr = create_buffer()
  local win = nil
  vim.api.nvim_win_call(anchor, function()
    vim.cmd('belowright 10split')
    win = vim.api.nvim_get_current_win()
  end)
  if win == nil then
    pcall(vim.api.nvim_buf_delete, bufnr, { force = true })
    return false
  end
  generation_counter = generation_counter + 1
  state = {
    window = win,
    buffer = bufnr,
    job = job_id,
    generation = generation_counter,
    hooks = options ~= nil and options.hooks or nil,
    partial = {},
    partial_size = 0,
    escape = '',
    cr = false,
    written = false,
    notice = false,
    pending = {},
  }
  vim.api.nvim_win_set_buf(win, bufnr)
  vim.api.nvim_set_option_value('winfixheight', true, { win = win })
  vim.api.nvim_set_option_value('number', false, { win = win })
  vim.api.nvim_set_option_value('wrap', true, { win = win })
  vim.api.nvim_set_option_value('signcolumn', 'no', { win = win })
  vim.api.nvim_set_option_value('winbar', ' job output: ' .. job_id .. ' ', { win = win })
  vim.api.nvim_set_current_win(win)
  local generation = state.generation
  local hooks = state.hooks
  if hooks ~= nil and type(hooks.follow) == 'function' then
    hooks.follow(job_id, function(err)
      if state == nil or state.job ~= job_id or state.generation ~= generation then
        return
      end
      if err ~= nil then
        ui().show_error(err.message or tostring(err))
        activity_output.close()
      end
    end)
  end
  return true
end

function activity_output.close()
  if state == nil then
    return
  end
  local closing = state
  state = nil
  if closing.window ~= nil and vim.api.nvim_win_is_valid(closing.window) then
    pcall(vim.api.nvim_win_close, closing.window, true)
  end
  if closing.buffer ~= nil and vim.api.nvim_buf_is_valid(closing.buffer) then
    pcall(vim.api.nvim_buf_delete, closing.buffer, { force = true })
  end
  if closing.job ~= nil and closing.hooks ~= nil and type(closing.hooks.unfollow) == 'function' then
    pcall(closing.hooks.unfollow, closing.job)
  end
end

vim.api.nvim_create_autocmd('WinClosed', {
  callback = function(event)
    if state ~= nil and tonumber(event.file) == state.window then
      activity_output.close()
    end
  end,
})

function activity_output.apply(params)
  if state == nil or type(params) ~= 'table' or params.jobId ~= state.job then
    return
  end
  local frame = params.frame
  if type(frame) ~= 'table' then
    return
  end
  if frame.type == 'opened' then
    state.partial = {}
    state.partial_size = 0
    state.escape = ''
    state.cr = false
    state.written = false
    state.notice = false
    with_modifiable(function()
      vim.api.nvim_buf_set_lines(state.buffer, 0, -1, false, {})
    end)
    return
  end
  state.pending = {}
  if frame.type == 'output' then
    if frame.lossy == true then
      state.pending[#state.pending + 1] = LOST
    end
    for _, chunk in ipairs(type(frame.chunks) == 'table' and frame.chunks or {}) do
      if type(chunk) == 'table' then
        if chunk.gapBefore == true then
          state.pending[#state.pending + 1] = LOST
        end
        if type(chunk.text) == 'string' then
          feed(normalize(chunk.text))
        end
      end
    end
  elseif frame.type == 'status' then
    flush_cr()
    flush_partial_if_any()
    local detail = type(frame.detail) == 'string' and frame.detail ~= '' and (' ' .. frame.detail) or ''
    state.pending[#state.pending + 1] = '[' .. tostring(frame.status) .. ']' .. detail
  end
  local pending = state.pending
  state.pending = {}
  append_lines(pending)
end

function activity_output.job_id()
  return state ~= nil and state.job or nil
end

function activity_output.is_open(job_id)
  return state ~= nil and window_valid() and (job_id == nil or state.job == job_id)
end

activity_output._test = {
  window = function()
    return state ~= nil and state.window or nil
  end,
  buffer = function()
    return state ~= nil and state.buffer or nil
  end,
  job = function()
    return state ~= nil and state.job or nil
  end,
  partial_size = function()
    return state ~= nil and state.partial_size or 0
  end,
  notice = function()
    return state ~= nil and state.notice or false
  end,
}

return activity_output
