local ui = require('dsh_nvim.ui')
local activity_view = require('dsh_nvim.activity_view')
local output = require('dsh_nvim.activity_output')

local activity = {}

local uv = vim.uv or vim.loop

local HIGHLIGHT_GROUPS = {
  running = { group = 'DshActivityRunning', link = 'DiagnosticInfo' },
  completed = { group = 'DshActivityCompleted', link = 'DiagnosticOk' },
  failed = { group = 'DshActivityFailed', link = 'DiagnosticError' },
  stopped = { group = 'DshActivityStopped', link = 'DiagnosticWarn' },
  unknown = { group = 'DshActivityUnknown', link = 'Comment' },
  parent = { group = 'DshActivityParent', link = 'Title' },
  time = { group = 'DshActivityTime', link = 'Comment' },
}

local HIGHLIGHTS = {}
for key, entry in pairs(HIGHLIGHT_GROUPS) do
  HIGHLIGHTS[key] = entry.group
end

local SIDEBAR_WIDTH = 32
local DEFAULT_WIDTH = activity_view.MIN_WIDTH

local function sidebar_width(total)
  return math.max(1, math.min(SIDEBAR_WIDTH, math.floor(total / 2)))
end

local namespace = vim.api.nvim_create_namespace('dsh_nvim_activity')
local group = vim.api.nvim_create_augroup('dsh_nvim_activity', { clear = true })

local snapshot = { rows = {}, parent = nil }
local received_at = 0
local known_ids = {}
local known_order = {}
local mode = 'auto'
local window = nil
local anchor_win = nil
local buffer = nil
local timer = nil
local rendered = { entries = {}, width = DEFAULT_WIDTH }
local selected_key = nil
local last_ids = nil
local chat_tab = nil
local armed = nil

local KNOWN_LIMIT = 200
local ensure_buffer

local function chat()
  return require('dsh_nvim.chat')
end

local function mono_now()
  return uv.now()
end

local function window_valid()
  return type(window) == 'number' and vim.api.nvim_win_is_valid(window)
end

local function buffer_valid()
  return type(buffer) == 'number' and vim.api.nvim_buf_is_valid(buffer)
end

local function running_count()
  local count = 0
  for _, row in ipairs(snapshot.rows) do
    if row.state == 'running' then
      count = count + 1
    end
  end
  return count
end

local function belongs_to_open_session()
  local app = require('dsh_nvim')
  if type(app.open_session_id) ~= 'function' then
    return false
  end
  local ok, open_id = pcall(app.open_session_id)
  return ok and snapshot.sessionId ~= nil and snapshot.sessionId == open_id
end

local function should_auto_show()
  return running_count() > 0 or (snapshot.parent ~= nil and belongs_to_open_session())
end

local function apply_highlights(force)
  local default = not force
  for _, entry in pairs(HIGHLIGHT_GROUPS) do
    vim.api.nvim_set_hl(0, entry.group, { link = entry.link, default = default })
  end
end

apply_highlights(false)

vim.api.nvim_create_autocmd('ColorScheme', {
  group = group,
  callback = function()
    apply_highlights(true)
  end,
})

local function stop_timer()
  if timer == nil then
    return
  end
  timer:stop()
  if not timer:is_closing() then
    timer:close()
  end
  timer = nil
end

local function ensure_timer()
  if running_count() == 0 or not window_valid() or not chat().is_current_tab() then
    stop_timer()
    return
  end
  if timer == nil then
    timer = uv.new_timer()
  end
  if timer:is_active() then
    return
  end
  timer:start(
    1000,
    1000,
    vim.schedule_wrap(function()
      activity.render()
    end)
  )
end

local function find_entry(entries, key)
  for index, entry in ipairs(entries) do
    if entry.key == key then
      return index
    end
  end
  return nil
end

local function clamp_cursor()
  local entries = rendered.entries
  local ok, cursor = pcall(vim.api.nvim_win_get_cursor, window)
  if not ok then
    return
  end
  local line = cursor[1]
  if line >= 1 and line <= #entries then
    if entries[line].key ~= nil then
      selected_key = entries[line].key
    end
    return
  end
  local target = #entries
  while target >= 1 and entries[target].key == nil do
    target = target - 1
  end
  if target < 1 then
    target = 1
  end
  pcall(vim.api.nvim_win_set_cursor, window, { target, 0 })
end

local function sync_selection()
  local entries = rendered.entries
  local target = selected_key ~= nil and find_entry(entries, selected_key) or nil
  if target == nil then
    local ok, cursor = pcall(vim.api.nvim_win_get_cursor, window)
    local line = ok and cursor[1] or 1
    if entries[line] ~= nil and entries[line].key ~= nil then
      target = line
    else
      target = activity_view.edge_index(entries, 'first') or 1
    end
  end
  if entries[target] ~= nil then
    selected_key = entries[target].key
    pcall(vim.api.nvim_win_set_cursor, window, { target, 0 })
  end
end

local function ids_signature(entries)
  local ids = {}
  for index, entry in ipairs(entries) do
    ids[index] = tostring(entry.key)
  end
  return table.concat(ids, '\0')
end

function activity.render()
  if not window_valid() then
    return
  end
  if not buffer_valid() then
    ensure_buffer()
    pcall(vim.api.nvim_win_set_buf, window, buffer)
  end
  local limit = math.max(1, vim.api.nvim_win_get_width(window))
  rendered = activity_view.view(snapshot, received_at, mono_now(), limit)
  local lines = {}
  for index, entry in ipairs(rendered.entries) do
    lines[index] = entry.line
  end
  vim.api.nvim_set_option_value('modifiable', true, { buf = buffer })
  vim.api.nvim_buf_set_lines(buffer, 0, -1, false, lines)
  vim.api.nvim_set_option_value('modifiable', false, { buf = buffer })
  vim.api.nvim_buf_clear_namespace(buffer, namespace, 0, -1)
  for index, entry in ipairs(rendered.entries) do
    local hl = HIGHLIGHTS[entry.state]
    if hl ~= nil and entry.mark_end ~= nil then
      vim.api.nvim_buf_set_extmark(buffer, namespace, index - 1, 0, {
        end_col = entry.mark_end,
        hl_group = hl,
      })
    end
    if entry.time_start ~= nil then
      vim.api.nvim_buf_set_extmark(buffer, namespace, index - 1, entry.time_start, {
        end_col = entry.time_end,
        hl_group = HIGHLIGHTS.time,
      })
    end
  end
  local signature = ids_signature(rendered.entries)
  if signature ~= last_ids then
    last_ids = signature
    sync_selection()
  else
    clamp_cursor()
  end
  ensure_timer()
end

local function hide()
  stop_timer()
  anchor_win = nil
  if not window_valid() then
    return
  end
  local closing = window
  local focused = vim.api.nvim_get_current_win() == closing
  window = nil
  if focused and chat().is_open() then
    pcall(chat().focus_input)
  end
  pcall(vim.api.nvim_win_close, closing, true)
end

local function fit_sidebar_width()
  if not window_valid() then
    return
  end
  if anchor_win == nil or not vim.api.nvim_win_is_valid(anchor_win) then
    return
  end
  local total = vim.api.nvim_win_get_width(anchor_win) + vim.api.nvim_win_get_width(window) + 1
  local target = sidebar_width(total)
  if vim.api.nvim_win_get_width(window) ~= target then
    pcall(vim.api.nvim_win_set_width, window, target)
  end
end

local function show()
  if window_valid() then
    return true
  end
  if not chat().is_open() or not chat().is_current_tab() then
    return false
  end
  chat_tab = vim.api.nvim_get_current_tabpage()
  ensure_buffer()
  local anchor = chat().history_window()
  if anchor == nil then
    return false
  end
  local width = sidebar_width(vim.api.nvim_win_get_width(anchor))
  local opened = nil
  local ok = pcall(vim.api.nvim_win_call, anchor, function()
    vim.cmd('botright ' .. width .. 'vsplit')
    opened = vim.api.nvim_get_current_win()
  end)
  if not ok then
    return false
  end
  window = opened
  anchor_win = anchor
  vim.api.nvim_win_set_buf(window, buffer)
  last_ids = nil
  vim.api.nvim_set_option_value('winfixwidth', true, { win = window })
  vim.api.nvim_set_option_value('cursorline', true, { win = window })
  vim.api.nvim_set_option_value('wrap', false, { win = window })
  vim.api.nvim_set_option_value('number', false, { win = window })
  vim.api.nvim_set_option_value('signcolumn', 'no', { win = window })
  return true
end

local function reconcile()
  if mode == 'auto' then
    if should_auto_show() then
      if show() then
        activity.render()
      end
    else
      hide()
    end
    return
  end
  if mode == 'manual' then
    if not window_valid() and not show() then
      return
    end
    activity.render()
    return
  end
  hide()
end

local function disarm()
  armed = nil
end

function activity.move(delta)
  if not window_valid() then
    return
  end
  disarm()
  local line = vim.api.nvim_win_get_cursor(window)[1]
  local target = activity_view.selectable_index(rendered.entries, line, delta)
  if target ~= nil then
    vim.api.nvim_win_set_cursor(window, { target, 0 })
    selected_key = rendered.entries[target].key
  end
end

function activity.move_to(position)
  if not window_valid() then
    return
  end
  disarm()
  local target = activity_view.edge_index(rendered.entries, position)
  if target ~= nil then
    vim.api.nvim_win_set_cursor(window, { target, 0 })
    selected_key = rendered.entries[target].key
  end
end

function activity.activate_selected()
  if not window_valid() then
    return
  end
  local entries = rendered.entries
  local entry = entries[vim.api.nvim_win_get_cursor(window)[1]]
  if entry == nil or entry.id == nil then
    return
  end
  selected_key = entry.key
  disarm()
  if entry.kind == 'parent' then
    require('dsh_nvim').go_parent()
    return
  end
  if entry.kind == 'job' then
    activity.open_output(entry.id)
    return
  end
  require('dsh_nvim').open(entry.id)
end

function activity.stop_selected()
  if not window_valid() then
    return
  end
  local entry = rendered.entries[vim.api.nvim_win_get_cursor(window)[1]]
  if entry == nil or entry.kind ~= 'job' or entry.state ~= 'running' then
    disarm()
    ui.show_warn('実行中の job の行で x を押してください')
    return
  end
  if armed ~= nil and armed.key == entry.key then
    disarm()
    require('dsh_nvim').kill_job(entry.id)
    return
  end
  local token = { key = entry.key, id = entry.id, kind = entry.kind }
  armed = token
  ui.show_warn('もう一度 x で停止')
  vim.defer_fn(function()
    if armed == token then
      armed = nil
    end
  end, 3000)
end

function activity.open_output(job_id)
  if not chat().is_open() then
    ui.show_error('チャットが開いていません')
    return
  end
  local anchor = chat().history_window()
  if anchor == nil then
    return
  end
  local app = require('dsh_nvim')
  local ok = output.open(job_id, {
    anchor = anchor,
    hooks = {
      follow = function(id, on_result)
        app.follow_job(id, on_result)
      end,
      unfollow = function(id)
        app.unfollow_job(id)
      end,
    },
  })
  if not ok then
    ui.show_error('出力を開けません')
  end
end

function activity.close_output()
  output.close()
end

function activity.apply_output(params)
  output.apply(params)
end

function activity.parent()
  return snapshot.sessionId, snapshot.parent
end

function activity.close()
  disarm()
  mode = 'suppressed'
  hide()
end

function activity.toggle()
  if window_valid() and vim.api.nvim_get_current_win() == window then
    activity.close()
    return
  end
  if not chat().is_open() or not chat().is_current_tab() then
    local ok = pcall(chat().open)
    if not ok then
      ui.show_error('チャットを開けません')
      return
    end
  end
  local previous = mode
  mode = 'manual'
  if not show() then
    mode = previous
    ui.show_error('アクティビティ窓を開けません')
    return
  end
  activity.render()
  vim.api.nvim_set_current_win(window)
end

function activity.apply(params)
  if type(params) ~= 'table' then
    return
  end
  local session_id = type(params.sessionId) == 'string' and params.sessionId or nil
  if session_id ~= snapshot.sessionId then
    output.close()
    selected_key = nil
    last_ids = nil
    if mode == 'suppressed' then
      mode = 'auto'
    end
  end
  local rows = {}
  if type(params.rows) == 'table' then
    for _, row in ipairs(params.rows) do
      if type(row) == 'table' and type(row.id) == 'string' then
        rows[#rows + 1] = row
      end
    end
  end
  local parent = type(params.parent) == 'string' and params.parent ~= '' and params.parent or nil
  for _, row in ipairs(rows) do
    if known_ids[row.id] == nil then
      known_ids[row.id] = true
      known_order[#known_order + 1] = row.id
      if #known_order > KNOWN_LIMIT then
        known_ids[table.remove(known_order, 1)] = nil
      end
    end
  end
  snapshot = { rows = rows, parent = parent, sessionId = session_id }
  if armed ~= nil then
    local keep = false
    for _, row in ipairs(rows) do
      if row.kind == 'job' and row.id == armed.id and row.state == 'running' then
        keep = true
        break
      end
    end
    if not keep then
      disarm()
    end
  end
  received_at = mono_now()
  reconcile()
end

function activity.clear()
  snapshot = { rows = {}, parent = nil, sessionId = nil }
  known_ids = {}
  known_order = {}
  mode = 'auto'
  received_at = 0
  selected_key = nil
  last_ids = nil
  rendered = { entries = {}, width = DEFAULT_WIDTH }
  disarm()
  activity.close_output()
  hide()
end

local function wire_buffer(bufnr)
  local function map(key, run)
    vim.keymap.set('n', key, run, { buffer = bufnr, silent = true, nowait = true })
  end
  map('j', function()
    activity.move(1)
  end)
  map('k', function()
    activity.move(-1)
  end)
  map('g', function()
    activity.move_to('first')
  end)
  map('G', function()
    activity.move_to('last')
  end)
  map('<CR>', function()
    activity.activate_selected()
  end)
  map('x', function()
    activity.stop_selected()
  end)
  map('u', function()
    require('dsh_nvim').go_parent()
  end)
  map('<BS>', function()
    require('dsh_nvim').go_parent()
  end)
  map('q', function()
    activity.close()
  end)
  map('<Esc>', function()
    activity.close()
  end)
end

ensure_buffer = function()
  if buffer_valid() then
    return buffer
  end
  buffer = vim.api.nvim_create_buf(false, true)
  vim.api.nvim_set_option_value('buftype', 'nofile', { buf = buffer })
  vim.api.nvim_set_option_value('bufhidden', 'hide', { buf = buffer })
  vim.api.nvim_set_option_value('swapfile', false, { buf = buffer })
  vim.api.nvim_set_option_value('buflisted', false, { buf = buffer })
  vim.api.nvim_set_option_value('modifiable', false, { buf = buffer })
  pcall(vim.api.nvim_buf_set_name, buffer, 'dsh-nvim-activity')
  wire_buffer(buffer)
  return buffer
end

local function on_tab_enter()
  if not chat().is_current_tab() then
    return
  end
  local current = vim.api.nvim_get_current_tabpage()
  if chat_tab ~= current then
    chat_tab = current
    mode = 'auto'
  end
  reconcile()
end

vim.api.nvim_create_autocmd('TabEnter', {
  group = group,
  callback = function()
    vim.schedule(on_tab_enter)
  end,
})

vim.api.nvim_create_autocmd('TabLeave', {
  group = group,
  callback = function()
    stop_timer()
  end,
})

vim.api.nvim_create_autocmd('WinEnter', {
  group = group,
  callback = function()
    vim.schedule(function()
      if mode == 'auto' and chat().is_open() and should_auto_show() and not window_valid() then
        reconcile()
      end
    end)
  end,
})

vim.api.nvim_create_autocmd('WinClosed', {
  group = group,
  callback = function(event)
    local closed = tonumber(event.file)
    if closed ~= nil and closed == anchor_win then
      hide()
    end
    if closed ~= nil and closed == window then
      disarm()
      window = nil
      anchor_win = nil
      stop_timer()
      mode = 'suppressed'
    end
    vim.schedule(function()
      if not chat().is_open() then
        activity.close_output()
        hide()
      end
    end)
  end,
})

vim.api.nvim_create_autocmd('BufWipeout', {
  group = group,
  callback = function(event)
    if tonumber(event.buf) == buffer then
      buffer = nil
      if mode == 'suppressed' then
        mode = 'auto'
      end
    end
  end,
})

vim.api.nvim_create_autocmd('VimResized', {
  group = group,
  callback = function()
    vim.schedule(function()
      fit_sidebar_width()
      activity.render()
    end)
  end,
})

vim.api.nvim_create_autocmd('WinResized', {
  group = group,
  callback = function()
    vim.schedule(fit_sidebar_width)
  end,
})

activity._test = {
  window = function()
    return window
  end,
  buffer = function()
    return buffer
  end,
  mode = function()
    return mode
  end,
  timer_active = function()
    return timer ~= nil and timer:is_active()
  end,
  width_for = function(total)
    return sidebar_width(total)
  end,
  armed_key = function()
    return armed ~= nil and armed.key or nil
  end,
  output_job = function()
    return output.job_id()
  end,
  output_window = function()
    return output._test.window()
  end,
  output_buffer = function()
    return output._test.buffer()
  end,
  output_partial_size = function()
    return output._test.partial_size()
  end,
}

return activity
