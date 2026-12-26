local bridge = require('dsh_nvim.bridge')
local interaction = require('dsh_nvim.interaction')
local metrics = require('dsh_nvim.metrics')
local state = require('dsh_nvim.state')
local statusline = require('dsh_nvim.statusline')
local ui = require('dsh_nvim.ui')

local init = {}

local mirror = state.new()
local buffers = {}
local handle = nil
local connecting = false
local connection_generation = 0
local open_generation = 0
local open_in_flight = {}
local abandoned_opens = {}
local connection_listeners = {}
local config = { node_cmd = nil, bridge_entry = nil, token_url = nil }
local command_cache = { sessionId = nil, commands = {} }
local pending_commands = {}
local command_list_warned = false

local function connected()
  return handle ~= nil
end

local NOT_CONNECTED_MESSAGE = '未接続です。:DshConnect <url> で接続してください'

local function need_handle()
  if not connected() then
    ui.show_error(NOT_CONNECTED_MESSAGE)
    return nil
  end
  return handle
end

local function reset_opens()
  open_generation = open_generation + 1
  open_in_flight = {}
  abandoned_opens = {}
end

local function release_abandoned_open(rpc_handle, session_id)
  if type(session_id) ~= 'string' or session_id == '' then
    return
  end
  if mirror.open ~= nil and mirror.open.id == session_id then
    abandoned_opens[session_id] = nil
    return
  end
  for _, pending_id in pairs(open_in_flight) do
    if pending_id == session_id then
      return
    end
  end
  abandoned_opens[session_id] = nil
  if handle ~= nil and handle == rpc_handle then
    handle.request('session.release', { sessionId = session_id }, function() end)
  end
end

local function flush_abandoned_opens(rpc_handle)
  for _, session_id in ipairs(vim.tbl_keys(abandoned_opens)) do
    release_abandoned_open(rpc_handle, session_id)
  end
end

local function chat_module()
  local ok, chat = pcall(require, 'dsh_nvim.chat')
  if ok then
    return chat
  end
  return nil
end

local function activity_module()
  local ok, activity = pcall(require, 'dsh_nvim.activity')
  if ok then
    return activity
  end
  return nil
end

local function neotree_module()
  local ok, neo = pcall(require, 'dsh_nvim.neotree')
  if ok and type(neo.refresh) == 'function' then
    return neo
  end
  return nil
end

local function refresh_neotree()
  local neo = neotree_module()
  if neo ~= nil then
    pcall(neo.refresh)
  end
end

local function refresh_chat_pending()
  local chat = chat_module()
  if chat ~= nil and type(chat.on_pending) == 'function' then
    pcall(chat.on_pending)
  end
end

local function refresh_chat_statusline()
  local chat = chat_module()
  if chat ~= nil and type(chat.update_statusline) == 'function' then
    pcall(chat.update_statusline)
  end
end

local function refresh_chat_decorations()
  local chat = chat_module()
  if chat == nil then
    return
  end
  if type(chat.update_winbar) == 'function' then
    pcall(chat.update_winbar)
  end
  if type(chat.update_statusline) == 'function' then
    pcall(chat.update_statusline)
  end
end

local function drop_open_session()
  if mirror.open == nil then
    return
  end
  state.release(mirror)
  local chat = chat_module()
  if chat ~= nil and type(chat.refresh_queue) == 'function' then
    pcall(chat.refresh_queue)
  end
  refresh_chat_decorations()
end

local function refresh_current()
  if mirror.open == nil then
    return
  end
  local bufnr = ui.ensure_buffer(buffers, mirror.open.id)
  ui.render(bufnr, mirror.open.items)
  local chat = chat_module()
  if chat ~= nil then
    chat.open(bufnr)
    return
  end
  if vim.api.nvim_get_current_buf() ~= bufnr then
    vim.api.nvim_set_current_buf(bufnr)
  end
  ui.apply_folds(vim.api.nvim_get_current_win())
end

local function on_notification(method, params)
  if type(params) ~= 'table' then
    return
  end
  if method == 'session.items' then
    if type(params.sessionId) ~= 'string' or type(params.change) ~= 'table' or type(params.change.items) ~= 'table' then
      return
    end
    local changed, first = state.apply_items(mirror, params.sessionId, params.revision, params.change)
    if changed and mirror.open ~= nil and params.sessionId == mirror.open.id then
      local bufnr = ui.ensure_buffer(buffers, mirror.open.id)
      ui.render_from(bufnr, mirror.open.items, first)
      for _, winid in ipairs(vim.fn.win_findbuf(bufnr)) do
        ui.apply_folds(winid)
      end
      local chat = chat_module()
      if chat ~= nil then
        chat.on_render(bufnr)
      end
    end
  elseif method == 'session.state' then
    if type(params.sessionId) ~= 'string' or type(params.status) ~= 'string' then
      return
    end
    local previous_status = mirror.open ~= nil and mirror.open.status or nil
    local applied = state.apply_state(mirror, params.sessionId, {
      status = params.status,
      has_more = params.hasMore,
      revision = params.revision,
      turn_started_at = params.turnStartedAt,
      metrics = metrics.from_wire(params.metrics),
    })
    if applied then
      refresh_chat_statusline()
      if mirror.open.status ~= previous_status then
        refresh_neotree()
      end
    end
  elseif method == 'session.meta' then
    if state.apply_meta(mirror, params) then
      local chat = chat_module()
      if chat ~= nil and type(chat.update_winbar) == 'function' then
        pcall(chat.update_winbar)
      end
    end
  elseif method == 'session.queue' then
    if state.apply_queue(mirror, params) then
      local chat = chat_module()
      if chat ~= nil and type(chat.refresh_queue) == 'function' then
        pcall(chat.refresh_queue)
      end
    end
  elseif method == 'interaction' then
    if type(params.request) ~= 'table' then
      return
    end
    if state.add_interaction(mirror, params.request) then
      refresh_neotree()
      refresh_chat_pending()
    end
  elseif method == 'interaction.closed' then
    if type(params.id) ~= 'string' then
      return
    end
    if state.close_interaction(mirror, params.id) ~= nil then
      refresh_neotree()
      refresh_chat_pending()
    end
  elseif method == 'activity' then
    local activity = activity_module()
    if activity ~= nil then
      pcall(activity.apply, params)
    end
  elseif method == 'session.unread' then
    if not connected() and not connecting then
      return
    end
    if state.apply_unread(mirror, params) and connected() then
      refresh_neotree()
    end
  elseif method == 'job.output' then
    local activity = activity_module()
    if activity ~= nil then
      pcall(activity.apply_output, params)
    end
  end
end

local function env_value(name)
  local value = vim.env[name]
  if value == nil or value == '' then
    return nil
  end
  return value
end

local function default_bridge_entry()
  local source = debug.getinfo(1, 'S').source:sub(2)
  local root = vim.fn.fnamemodify(source, ':h:h:h')
  return root .. '/src/runtime/startup.ts'
end

function init.setup(options)
  local given = options or {}
  config = {
    node_cmd = given.node_cmd or env_value('DSH_NVIM_NODE'),
    bridge_entry = given.bridge_entry or env_value('DSH_NVIM_BRIDGE') or default_bridge_entry(),
    token_url = given.token_url,
  }
  ui.configure(given.ui)
end

local function resolved_config()
  local node_cmd = config.node_cmd or env_value('DSH_NVIM_NODE')
  local bridge_entry = config.bridge_entry or env_value('DSH_NVIM_BRIDGE')
  if bridge_entry == nil and (env_value('DSH_NVIM_NODE') ~= nil or env_value('DSH_NVIM_BRIDGE') ~= nil) then
    bridge_entry = default_bridge_entry()
  end
  return {
    node_cmd = bridge.resolve_node(node_cmd),
    bridge_entry = bridge_entry,
    has_token_url = config.token_url ~= nil and config.token_url ~= '',
  }
end

function init.config()
  return resolved_config()
end

local function notify_connected()
  for _, listener in ipairs(vim.list_slice(connection_listeners)) do
    local ok, err = pcall(listener)
    if not ok then
      ui.show_error(tostring(err))
    end
  end
end

-- TS側 log_failure のラベル文字列の複製（src/main.ts / src/runtime/startup.ts）
local log_labels = {
  'bridge startup failed',
  'runtime close failed',
  'notify failed',
  'session reply failed',
  'message handling failed',
  'stdin failed',
}

local function trimmed_line(line)
  local trimmed = vim.trim(line)
  for _ = 1, 3 do
    if trimmed:sub(1, 9) ~= 'dsh-nvim:' then
      break
    end
    trimmed = vim.trim(trimmed:sub(10))
  end
  for _, label in ipairs(log_labels) do
    local prefix = label .. ':'
    if trimmed:sub(1, #prefix) == prefix then
      trimmed = vim.trim(trimmed:sub(#prefix + 1))
      break
    end
  end
  local class_message = trimmed:match('^[A-Z][A-Za-z]*Error:%s*(.+)$') or trimmed:match('^Error:%s*(.+)$')
  if class_message ~= nil then
    trimmed = vim.trim(class_message)
  end
  return trimmed
end

local function meaningful_log_lines(text)
  local lines = {}
  if text == nil then
    return lines
  end
  for line in tostring(text):gmatch('[^\n]+') do
    local trimmed = trimmed_line(line)
    if
      trimmed ~= ''
      and trimmed ~= 'Error'
      and trimmed ~= 'Error:'
      and trimmed:match('^[A-Z][A-Za-z]+Error:$') == nil
      and trimmed:match('^[A-Z][A-Za-z]*Error$') == nil
      and trimmed:match('^at%s') == nil
      and trimmed:match('^%^+%s*$') == nil
      and trimmed:match('^%(node:%d+%)%s') == nil
      and trimmed:match('^%(?Use `?node %-%-trace%-warnings') == nil
      and trimmed:find('%($') == nil
      and trimmed:match('^Node%.js v') == nil
      and trimmed:match('^%S+:%d+:%d+') == nil
      and trimmed:match('^%S+:%d+$') == nil
      and trimmed:match('^file://[^%s]+:%d+') == nil
    then
      lines[#lines + 1] = trimmed
    end
  end
  return lines
end

local function meaningful_log_line(text)
  return meaningful_log_lines(text)[1]
end

local function is_wrapper_line(line)
  return line ~= nil and line:match('^connect to %S+/connect failed$') ~= nil
end

-- remember_log_line（init.connect）と同じ追随規則のため、片方を変えたらもう片方も合わせる
local function cause_line_after_wrapper(lines)
  local seen = false
  local fallback = nil
  for _, line in ipairs(lines) do
    if seen then
      if not is_wrapper_line(line) then
        if fallback == nil then
          fallback = line
        end
        if line ~= 'fetch failed' then
          return line
        end
      end
    elseif is_wrapper_line(line) then
      seen = true
    end
  end
  return fallback
end

local function connection_failure_text(err, startup_reason)
  local err_lines = meaningful_log_lines(err)
  local candidate = err_lines[1]
  if startup_reason ~= nil and (candidate == nil or candidate:find('channel closed', 1, true) ~= nil) then
    candidate = startup_reason
  elseif is_wrapper_line(candidate) then
    candidate = cause_line_after_wrapper(err_lines) or candidate
  end
  local hello_rest = candidate ~= nil and candidate:match('^hello に失敗しました:%s*(.*)$') or nil
  if hello_rest ~= nil then
    if hello_rest == '' or hello_rest == 'channel closed' then
      return '接続できませんでした（URL・サーバ・tokenを確認してください）'
    end
    candidate = hello_rest:match('^%s*(.-)%s*$') or hello_rest
  end
  if candidate == nil or candidate == '' then
    return '接続できませんでした（URL・サーバ・tokenを確認してください）'
  end
  if
    candidate:find('node が見つかりません', 1, true) ~= nil
    or candidate:find('wire version', 1, true) ~= nil
    or candidate:find('bridge を起動できませんでした', 1, true) ~= nil
  then
    return candidate
  end
  if
    candidate:find('usage:', 1, true) ~= nil
    or candidate:find('token-url', 1, true) ~= nil
    or candidate:find('token url must carry', 1, true) ~= nil
  then
    return '接続できませんでした: 接続URLの形式が違います（token付きのURLを確認してください）'
  end
  if candidate:find('接続できませんでした', 1, true) ~= nil then
    return candidate
  end
  return '接続できませんでした: ' .. candidate .. '（URL・サーバ・tokenを確認してください）'
end

function init.on_connected(fn)
  if type(fn) ~= 'function' then
    error('on_connected expects a function', 2)
  end
  connection_listeners[#connection_listeners + 1] = fn
  local active = true
  return function()
    if not active then
      return
    end
    active = false
    local removed = false
    connection_listeners = vim.tbl_filter(function(listener)
      if removed or listener ~= fn then
        return true
      end
      removed = true
      return false
    end, connection_listeners)
  end
end

function init.connect(url)
  if config.bridge_entry == nil and (env_value('DSH_NVIM_NODE') ~= nil or env_value('DSH_NVIM_BRIDGE') ~= nil) then
    init.setup()
  end
  if config.bridge_entry == nil then
    ui.show_error(
      'setup が呼ばれていません。setup({ node_cmd = ..., bridge_entry = ... }) か環境変数 DSH_NVIM_NODE / DSH_NVIM_BRIDGE を設定してください（--clean を外すと同梱ラッパーの setup が走ります）'
    )
    return
  end
  if connected() or connecting then
    ui.show_error('接続中です。切り替える時は先に :DshShutdown してください')
    return
  end
  local token_url = url
  if token_url == nil or token_url == '' then
    token_url = config.token_url
  end
  if token_url == nil or token_url == '' then
    ui.show_error(
      '接続先がありません。:DshConnect <url> で指定するか、setup({ token_url = ... }) を設定してください'
    )
    return
  end
  if vim.fn.filereadable(config.bridge_entry) == 0 then
    ui.show_error(
      'bridge が見つかりません: '
        .. config.bridge_entry
        .. '（bridge_entry / DSH_NVIM_BRIDGE を確認してください）'
    )
    return
  end
  connecting = true
  connection_generation = connection_generation + 1
  reset_opens()
  local generation = connection_generation
  local startup_reason = nil
  local awaiting_cause = false
  -- cause_line_after_wrapper と同じ追随規則のため、片方を変えたらもう片方も合わせる
  local function remember_log_line(line)
    for _, meaning in ipairs(meaningful_log_lines(line)) do
      if startup_reason == nil then
        startup_reason = meaning
        awaiting_cause = is_wrapper_line(meaning)
      elseif awaiting_cause and not is_wrapper_line(meaning) then
        startup_reason = meaning
        if meaning ~= 'fetch failed' then
          awaiting_cause = false
        end
      end
    end
  end
  local connection_ready = false
  bridge.open({
    node_cmd = config.node_cmd,
    bridge_entry = config.bridge_entry,
    token_url = token_url,
    on_notification = function(method, params)
      if generation ~= connection_generation then
        return
      end
      on_notification(method, params)
    end,
    on_log = function(line)
      if generation ~= connection_generation then
        return
      end
      if not connection_ready then
        remember_log_line(line)
        return
      end
      local reason = meaningful_log_line(line)
      if reason ~= nil then
        ui.show_error(reason)
      end
    end,
    on_exit = function()
      if generation ~= connection_generation then
        return
      end
      connecting = false
      reset_opens()
      command_cache = { sessionId = nil, commands = {} }
      pending_commands = {}
      command_list_warned = false
      local activity = activity_module()
      if activity ~= nil then
        pcall(activity.clear)
      end
      state.clear_unread(mirror)
      if handle ~= nil then
        handle = nil
        drop_open_session()
        ui.show_error('切断されました。:DshConnect <url> で再接続してください')
      end
    end,
  }, function(err, opened)
    if generation ~= connection_generation then
      return
    end
    connecting = false
    if err ~= nil then
      ui.show_error(connection_failure_text(err, startup_reason))
      return
    end
    connection_ready = true
    handle = opened
    ui.show_info('接続しました')
    notify_connected()
  end)
end

local function mark_busy_ancestors()
  for _, session_id in ipairs(mirror.order) do
    local session = mirror.sessions[session_id]
    if session ~= nil and session.origin == 'subagent' and session.status == 'busy' then
      local seen = {}
      local parent_id = session.parentId
      while type(parent_id) == 'string' and parent_id ~= '' and not seen[parent_id] do
        seen[parent_id] = true
        local parent = mirror.sessions[parent_id]
        if parent == nil then
          break
        end
        parent.status = 'busy'
        parent_id = parent.parentId
      end
    end
  end
end

function init.sessions(callback)
  local rpc_handle = need_handle()
  if rpc_handle == nil then
    return false
  end
  rpc_handle.request('sessions.list', nil, function(err, result)
    if err ~= nil then
      ui.show_error(err.message)
      callback(nil, err)
      return
    end
    state.set_sessions(mirror, result.sessions or {})
    mark_busy_ancestors()
    for _, session_id in ipairs(mirror.order) do
      local session = mirror.sessions[session_id]
      if session ~= nil then
        session.pending_icon = init.pending_icon(session_id)
        session.unread = state.is_unread(mirror, session_id)
      end
    end
    local entries = vim.tbl_map(function(session_id)
      return mirror.sessions[session_id]
    end, mirror.order)
    callback(entries)
  end)
  return true
end

function init.list()
  init.sessions(function(entries, err)
    if err ~= nil then
      return
    end
    local visible = vim
      .iter(entries)
      :filter(function(entry)
        return entry.origin ~= 'subagent'
      end)
      :totable()
    ui.show_sessions(visible, function(choice)
      if choice ~= nil then
        init.open(choice.id)
      end
    end)
  end)
end
function init.refresh()
  local rpc_handle = need_handle()
  if rpc_handle == nil then
    return
  end
  rpc_handle.request('sessions.refresh', nil, function(err)
    if err ~= nil then
      ui.show_error(err.message)
      return
    end
    init.list()
  end)
end

function init.new_session(cwd)
  local rpc_handle = need_handle()
  if rpc_handle == nil then
    return
  end
  local params = {}
  if cwd ~= nil then
    if type(cwd) ~= 'string' then
      ui.show_error('パスが文字列ではありません')
      return
    end
    local trimmed = vim.trim(cwd)
    if trimmed ~= '' then
      local abs = vim.fs.normalize(vim.fn.fnamemodify(trimmed, ':p'))
      if vim.fn.isdirectory(abs) ~= 1 then
        if vim.fn.filereadable(abs) == 1 then
          ui.show_error('ディレクトリではありません: ' .. abs)
        else
          ui.show_error('ディレクトリがありません: ' .. abs)
        end
        return
      end
      params = { cwd = abs }
    end
  end
  rpc_handle.request('sessions.create', params, function(err, result)
    if err ~= nil then
      ui.show_error(err.message)
      return
    end
    init.open(result.sessionId)
  end)
end

function init.search(query)
  local rpc_handle = need_handle()
  if rpc_handle == nil then
    return
  end
  local function run(text)
    if text == nil then
      return
    end
    if text == '' then
      ui.show_error('検索ワードがありません')
      return
    end
    rpc_handle.request('sessions.search', { query = text }, function(search_err, result)
      if search_err ~= nil then
        ui.show_error(search_err.message)
        return
      end
      ui.show_sessions(result.items or {}, function(choice)
        if choice ~= nil then
          init.open(choice.sessionId or choice.id)
        end
      end)
    end)
  end
  if query ~= nil and query ~= '' then
    run(query)
    return
  end
  ui.search_input(run)
end

function init.open(session_id)
  local rpc_handle = need_handle()
  if rpc_handle == nil then
    return
  end
  if session_id == nil or session_id == '' then
    ui.show_error('開くセッションがありません')
    return
  end
  open_generation = open_generation + 1
  local generation = open_generation
  local connection_at_open = connection_generation
  open_in_flight[generation] = session_id
  rpc_handle.request('session.open', { sessionId = session_id }, function(err, result)
    open_in_flight[generation] = nil
    if connection_at_open ~= connection_generation then
      return
    end
    if generation ~= open_generation then
      if err == nil then
        local stale_id = type(result) == 'table' and result.sessionId or nil
        if type(stale_id) == 'string' and stale_id ~= '' then
          abandoned_opens[stale_id] = true
          release_abandoned_open(rpc_handle, stale_id)
        end
      end
      flush_abandoned_opens(rpc_handle)
      return
    end
    if err ~= nil then
      ui.show_error(err.message)
      flush_abandoned_opens(rpc_handle)
      return
    end
    local previous_id = mirror.open ~= nil and mirror.open.id or nil
    state.open_session(mirror, result.sessionId, result.items or {}, result.revision or 0, {
      status = result.state.status,
      has_more = result.state.hasMore,
      revision = result.revision or 0,
      turn_started_at = result.state.turnStartedAt,
      metrics = metrics.from_wire(result.state.metrics),
    }, result.queue or {})
    state.apply_meta(mirror, result.meta)
    command_cache = { sessionId = result.sessionId, commands = {} }
    rpc_handle.request('commands.list', { sessionId = result.sessionId }, function(list_err, list_result)
      if list_err ~= nil then
        if not command_list_warned then
          command_list_warned = true
          ui.show_warn('コマンド一覧を取得できないため、補完はローカルのみになります')
        end
        return
      end
      command_list_warned = false
      if mirror.open == nil or mirror.open.id ~= result.sessionId or command_cache.sessionId ~= result.sessionId then
        return
      end
      if type(list_result) == 'table' and type(list_result.commands) == 'table' then
        command_cache.commands = list_result.commands
      end
    end)
    refresh_current()
    if previous_id ~= nil and previous_id ~= result.sessionId then
      local released_bufnr = buffers[previous_id]
      rpc_handle.request('session.release', { sessionId = previous_id }, function(release_err)
        if release_err ~= nil then
          return
        end
        if generation ~= open_generation then
          return
        end
        if mirror.open == nil or mirror.open.id == previous_id then
          return
        end
        if buffers[previous_id] ~= released_bufnr then
          return
        end
        ui.forget_buffer(buffers, previous_id)
      end)
    end
    for _, stale_id in ipairs(vim.tbl_keys(buffers)) do
      if stale_id ~= result.sessionId and stale_id ~= previous_id then
        ui.forget_buffer(buffers, stale_id)
      end
    end
    flush_abandoned_opens(rpc_handle)
  end)
end

function init.release()
  local rpc_handle = need_handle()
  if rpc_handle == nil then
    return
  end
  if mirror.open == nil then
    ui.show_error('開いているセッションがありません')
    return
  end
  local session_id = mirror.open.id
  rpc_handle.request('session.release', { sessionId = session_id }, function(err)
    if err ~= nil then
      ui.show_error(err.message)
      return
    end
    ui.forget_buffer(buffers, session_id)
    state.release(mirror)
    command_cache = { sessionId = nil, commands = {} }
    pending_commands[session_id] = nil
    local chat = chat_module()
    if chat ~= nil then
      chat.show_placeholder()
    end
    ui.show_info('閉じました')
  end)
end

function init.go_parent()
  if mirror.open == nil then
    ui.show_error('開いているセッションがありません')
    return
  end
  local parent_id = nil
  local activity = activity_module()
  if activity ~= nil and type(activity.parent) == 'function' then
    local session_id, parent = activity.parent()
    if parent ~= nil and session_id == mirror.open.id then
      parent_id = parent
    end
  end
  if parent_id == nil then
    local session = mirror.sessions[mirror.open.id]
    if session ~= nil and type(session.parentId) == 'string' and session.parentId ~= '' then
      parent_id = session.parentId
    end
  end
  if parent_id == nil then
    ui.show_error('親セッションがありません')
    return
  end
  init.open(parent_id)
end

function init.kill_job(job_id)
  local rpc_handle = need_handle()
  if rpc_handle == nil then
    return
  end
  rpc_handle.request('jobs.kill', { jobId = job_id }, function(err)
    if err ~= nil then
      ui.show_error(err.message)
    end
  end)
end

function init.follow_job(job_id, on_result)
  local rpc_handle = need_handle()
  if rpc_handle == nil then
    if on_result ~= nil then
      on_result({ message = '未接続です' })
    end
    return
  end
  rpc_handle.request('jobs.follow', { jobId = job_id }, function(err, result)
    if on_result ~= nil then
      on_result(err, result)
    elseif err ~= nil then
      ui.show_error(err.message)
    end
  end)
end

function init.unfollow_job(job_id)
  if handle == nil then
    return
  end
  handle.request('jobs.unfollow', { jobId = job_id }, function() end)
end

function init.current_transcript_buffer()
  if mirror.open == nil then
    return nil
  end
  return ui.ensure_buffer(buffers, mirror.open.id)
end

function init.open_session_id()
  if mirror.open == nil then
    return nil
  end
  return mirror.open.id
end

function init.open_session_title()
  if mirror.open == nil then
    return nil
  end
  local session = mirror.sessions[mirror.open.id]
  if session ~= nil then
    if type(session.title) == 'string' and session.title ~= '' then
      return session.title
    end
    if type(session.snippet) == 'string' and session.snippet ~= '' then
      return session.snippet
    end
  end
  return mirror.open.id
end

function init.open_session_meta()
  if mirror.open == nil then
    return nil
  end
  return mirror.open.meta
end

function init.open_session_state()
  if mirror.open == nil or not connected() then
    return nil
  end
  return {
    status = mirror.open.status,
    turn_started_at = mirror.open.turn_started_at,
    metrics = mirror.open.metrics,
  }
end

local function statusline_edit_text()
  local chat = chat_module()
  if chat ~= nil and type(chat.queue_edit_segment) == 'function' then
    local ok, text = pcall(chat.queue_edit_segment)
    if ok then
      return text
    end
  end
  return nil
end

local function statusline_time_ms(now_ms)
  if type(now_ms) == 'number' then
    return now_ms
  end
  return os.time() * 1000
end

function init.statusline_segments(now_ms)
  return statusline.segments(init.open_session_state(), statusline_time_ms(now_ms), statusline_edit_text())
end

function init.statusline_text(now_ms)
  return statusline.text(init.open_session_state(), statusline_time_ms(now_ms), statusline_edit_text())
end

function init.statusline_highlighted(now_ms)
  local now = statusline_time_ms(now_ms)
  local session_state = init.open_session_state()
  local hook = ui.hook('statusline')
  if hook ~= nil then
    local text = hook({ session_state = session_state, now_ms = now })
    if type(text) == 'string' then
      return text
    end
  end
  return statusline.highlighted(session_state, now, statusline_edit_text())
end

function init.open_session_queue()
  if mirror.open == nil then
    return {}
  end
  return mirror.open.queue or {}
end

function init.session_id_for_buffer(bufnr)
  for session_id, buf in pairs(buffers) do
    if buf == bufnr then
      return session_id
    end
  end
  return nil
end

function init.pending_session()
  local session_id = init.open_session_id()
  if session_id == nil then
    return nil
  end
  for _, request in ipairs(state.pending_list(mirror)) do
    if request.sessionId == session_id and interaction.is_valid(request) then
      return request
    end
  end
  return nil
end

function init.pending_icon(session_id)
  local question_seen = false
  for _, request in ipairs(state.pending_list(mirror)) do
    if request.sessionId == session_id and interaction.is_valid(request) then
      if interaction.is_approval(request) then
        return '!'
      end
      question_seen = true
    end
  end
  if question_seen then
    return '?'
  end
  return nil
end

function init.respond_interaction(params, on_done)
  local rpc_handle = need_handle()
  if rpc_handle == nil then
    if on_done ~= nil then
      on_done(false)
    end
    return false
  end
  rpc_handle.request('interaction.respond', params, function(err)
    if err ~= nil then
      ui.show_error(err.message)
      if on_done ~= nil then
        on_done(false)
      end
    elseif on_done ~= nil then
      on_done(true)
    end
  end)
  return true
end

function init.submit(text, on_result)
  local rpc_handle = need_handle()
  if rpc_handle == nil then
    if on_result ~= nil then
      on_result(false)
    end
    return false
  end
  if mirror.open == nil then
    ui.show_error('開いているセッションがありません')
    if on_result ~= nil then
      on_result(false)
    end
    return false
  end
  rpc_handle.request('session.prompt', { sessionId = mirror.open.id, text = text }, function(err)
    if err ~= nil then
      ui.show_error(err.message)
      if on_result ~= nil then
        on_result(false)
      end
    elseif on_result ~= nil then
      on_result(true)
    end
  end)
  return true
end

function init.update_queue(item_id, action, text, on_result)
  if not connected() then
    if on_result ~= nil then
      on_result(false, { message = '未接続です' })
    else
      ui.show_error(NOT_CONNECTED_MESSAGE)
    end
    return false
  end
  local rpc_handle = handle
  if mirror.open == nil then
    if on_result ~= nil then
      on_result(false, { message = '開いているセッションがありません' })
    else
      ui.show_error('開いているセッションがありません')
    end
    return false
  end
  local params = { sessionId = mirror.open.id, itemId = item_id, action = action }
  if text ~= nil then
    params.text = text
  end
  rpc_handle.request('session.updateQueue', params, function(err, result)
    if err ~= nil then
      if on_result ~= nil then
        on_result(false, err)
      else
        ui.show_error(err.message)
      end
      return
    end
    if on_result ~= nil then
      on_result(true, result)
    end
  end)
  return true
end

function init.prompt()
  if need_handle() == nil then
    return
  end
  if mirror.open == nil then
    ui.show_error('開いているセッションがありません')
    return
  end
  ui.prompt_input(function(text)
    if text == nil or text == '' then
      return
    end
    init.submit(text)
  end)
end

function init.cancel()
  local rpc_handle = need_handle()
  if rpc_handle == nil then
    return
  end
  if mirror.open == nil then
    ui.show_error('開いているセッションがありません')
    return
  end
  rpc_handle.request('session.cancel', { sessionId = mirror.open.id }, function(err)
    if err ~= nil then
      ui.show_error(err.message)
    else
      ui.show_info('キャンセルを受け付けました')
    end
  end)
end

function init.older()
  local rpc_handle = need_handle()
  if rpc_handle == nil then
    return
  end
  if mirror.open == nil then
    ui.show_error('開いているセッションがありません')
    return
  end
  rpc_handle.request('session.loadOlder', { sessionId = mirror.open.id }, function(err)
    if err ~= nil then
      ui.show_error(err.message)
    end
  end)
end

function init.rename(title)
  local rpc_handle = need_handle()
  if rpc_handle == nil then
    return
  end
  if mirror.open == nil then
    ui.show_error('開いているセッションがありません')
    return
  end
  local function run(text)
    if text == nil then
      return
    end
    if text == '' then
      ui.show_error('タイトルがありません')
      return
    end
    local target_id = mirror.open.id
    rpc_handle.request('session.rename', { sessionId = target_id, title = text }, function(err)
      if err ~= nil then
        ui.show_error(err.message)
        return
      end
      local session = mirror.sessions[target_id]
      if session ~= nil then
        session.title = text
      end
      local chat = chat_module()
      if chat ~= nil and type(chat.update_winbar) == 'function' then
        pcall(chat.update_winbar)
      end
      ui.show_info('タイトルを変更しました')
    end)
  end
  if title ~= nil and title ~= '' then
    run(title)
    return
  end
  ui.title_input(run)
end

local local_commands = {
  {
    name = 'model',
    description = 'モデルとエフォートを選ぶ (local)',
    run = function(args)
      init.select_model(args)
    end,
  },
  {
    name = 'permission',
    description = '権限を選ぶ (local picker)',
    run = function(args)
      if type(args) == 'string' and args ~= '' then
        init.run_command('/permission ' .. args)
        return
      end
      init.select_permission()
    end,
  },
}

local function local_command_of(name)
  for _, command in ipairs(local_commands) do
    if command.name == name then
      return command
    end
  end
  return nil
end

local function cached_commands()
  if mirror.open == nil or command_cache.sessionId ~= mirror.open.id then
    return {}
  end
  return command_cache.commands
end

local function merged_commands()
  local merged = {}
  local shadowed = {}
  for _, command in ipairs(local_commands) do
    merged[#merged + 1] = { name = command.name, description = command.description, local_command = true }
    shadowed[command.name] = true
  end
  for _, command in ipairs(cached_commands()) do
    if not shadowed[command.name] then
      merged[#merged + 1] = { name = command.name, description = command.description, hint = command.hint }
    end
  end
  return merged
end

function init.command_list()
  return merged_commands()
end

function init.local_command(name)
  if type(name) ~= 'string' then
    return nil
  end
  local command = local_command_of(name:lower())
  if command == nil then
    return nil
  end
  return command.run
end

local function normalize_command_line(line)
  if type(line) ~= 'string' then
    return nil
  end
  local command_line = line
  if command_line:sub(1, 1) ~= '/' then
    command_line = '/' .. command_line
  end
  if command_line:match('^/%s*$') ~= nil then
    return nil
  end
  local name, rest = command_line:match('^/(%S+)(.*)$')
  if name == nil then
    return nil
  end
  return '/' .. name:lower() .. rest
end

local function trimmed(value)
  return tostring(value or ''):match('^%s*(.-)%s*$') or ''
end

local function session_still_open(session_id)
  if not connected() or mirror.open == nil or mirror.open.id ~= session_id then
    ui.show_warn('セッションが切り替わったため適用しません')
    return false
  end
  return true
end

local function dispatch_command(session_id, command_line, on_result)
  if pending_commands[session_id] ~= nil then
    ui.show_warn('コマンド実行中です')
    if on_result ~= nil then
      on_result(false)
    end
    return false
  end
  local rpc_handle = handle
  if rpc_handle == nil then
    if on_result ~= nil then
      on_result(false)
    end
    return false
  end
  local token = {}
  pending_commands[session_id] = token
  rpc_handle.request('session.command', { sessionId = session_id, line = command_line }, function(err, result)
    if pending_commands[session_id] == token then
      pending_commands[session_id] = nil
    end
    local ok = err == nil and type(result) == 'table' and result.matched == true
    if err ~= nil then
      ui.show_error(err.message)
    elseif not ok then
      local name = command_line:match('^/(%S+)') or command_line
      ui.show_error('不明なコマンドです: ' .. name)
    end
    if on_result ~= nil then
      on_result(ok)
    end
  end)
  return true
end

local function apply_permission(value, session_id, on_result)
  local preset = trimmed(value)
  if preset == '' then
    if on_result ~= nil then
      on_result(false)
    end
    return false
  end
  if not session_still_open(session_id) then
    if on_result ~= nil then
      on_result(false)
    end
    return false
  end
  local function send()
    if not session_still_open(session_id) then
      if on_result ~= nil then
        on_result(false)
      end
      return
    end
    dispatch_command(session_id, '/permission ' .. preset, on_result)
  end
  if preset ~= 'danger-full-access' and preset ~= 'auto' then
    send()
    return true
  end
  ui.select({ 'No', 'Yes' }, { prompt = preset .. ' に変更しますか?' }, function(choice)
    if choice == 'Yes' then
      send()
    elseif on_result ~= nil then
      on_result(false)
    end
  end)
  return true
end

function init.run_command(line, on_result)
  local rpc_handle = need_handle()
  if rpc_handle == nil then
    if on_result ~= nil then
      on_result(false)
    end
    return false
  end
  if mirror.open == nil then
    ui.show_error('開いているセッションがありません')
    if on_result ~= nil then
      on_result(false)
    end
    return false
  end
  local command_line = normalize_command_line(line)
  if command_line == nil then
    if on_result ~= nil then
      on_result(false)
    end
    return false
  end
  local session_id = mirror.open.id
  local name, args = command_line:match('^/(%S+)%s*(.*)$')
  if name == 'permission' and args ~= '' then
    return apply_permission(args, session_id, on_result)
  end
  return dispatch_command(session_id, command_line, on_result)
end

function init.prompt_command()
  ui.input({ prompt = 'dsh command> ' }, function(text)
    if text == nil or text == '' then
      return
    end
    init.run_command(text)
  end)
end

function init.model_catalog(on_done)
  local rpc_handle = need_handle()
  if rpc_handle == nil then
    on_done(nil)
    return
  end
  rpc_handle.request('models.list', nil, function(err, result)
    if err ~= nil then
      ui.show_error(err.message)
      on_done(nil)
      return
    end
    on_done(result)
  end)
end

function init.set_model(choice, effort_id)
  local rpc_handle = need_handle()
  if rpc_handle == nil then
    return
  end
  if mirror.open == nil then
    ui.show_error('開いているセッションがありません')
    return
  end
  local params = { sessionId = mirror.open.id, provider = choice.provider, model = choice.model }
  if effort_id ~= nil then
    params.effort = effort_id
  end
  rpc_handle.request('session.selectModel', params, function(err, result)
    if err ~= nil then
      ui.show_error(err.message)
      return
    end
    local selected = type(result) == 'table' and result.selected or {}
    local label = (selected.provider or choice.provider) .. '/' .. (selected.model or choice.model)
    if type(selected.effort) == 'string' and selected.effort ~= '' then
      label = label .. ':' .. selected.effort
    end
    ui.show_info('model: ' .. label)
  end)
end

local function parse_model_spec(spec)
  if type(spec) ~= 'string' then
    return nil
  end
  local provider, rest = spec:match('^%s*([^/%s]+)/([^%s]+)%s*$')
  if provider == nil or rest == nil then
    return nil
  end
  local model, effort = rest:match('^([^:]+):(.+)$')
  if model == nil then
    if rest:find(':') ~= nil then
      return nil
    end
    model = rest
  end
  if model == '' then
    return nil
  end
  return { provider = provider, model = model, effort = effort }
end

local function submit_model_spec(spec, apply)
  local parsed = parse_model_spec(spec)
  if parsed == nil then
    ui.show_error('provider/model[:effort] の形式で指定してください')
    return false
  end
  apply({ provider = parsed.provider, model = parsed.model }, parsed.effort)
  return true
end

function init.select_model(spec)
  if mirror.open == nil then
    ui.show_error('開いているセッションがありません')
    return
  end
  local session_id = mirror.open.id
  local function apply(choice, effort)
    if init.open_session_id() ~= session_id then
      ui.show_warn('セッションが切り替わったため適用しません')
      return
    end
    init.set_model(choice, effort)
  end
  if spec ~= nil and spec ~= '' then
    submit_model_spec(spec, apply)
    return
  end
  init.model_catalog(function(catalog)
    if catalog == nil then
      ui.input({ prompt = 'provider/model[:effort]> ' }, function(text)
        if text == nil or text == '' then
          return
        end
        submit_model_spec(text, apply)
      end)
      return
    end
    for _, failure in ipairs(catalog.failures or {}) do
      local name = type(failure.name) == 'string' and failure.name ~= '' and failure.name or failure.id
      local message = type(failure.message) == 'string' and failure.message ~= '' and failure.message or 'unavailable'
      ui.show_warn((type(name) == 'string' and name or 'provider') .. ': ' .. message)
    end
    local choices = {}
    for _, group in ipairs(catalog.groups or {}) do
      for _, model in ipairs(group.models or {}) do
        choices[#choices + 1] = {
          provider = group.id,
          provider_name = group.name,
          model = model.id,
          model_name = model.name,
          efforts = model.efforts or {},
          default_effort = model.defaultEffort,
        }
      end
    end
    if #choices == 0 then
      ui.show_error('利用できるモデルがありません')
      return
    end
    local prompt = 'model:'
    if
      type(catalog.default) == 'table'
      and type(catalog.default.provider) == 'string'
      and type(catalog.default.model) == 'string'
    then
      prompt = 'model (default: ' .. catalog.default.provider .. '/' .. catalog.default.model .. '):'
    end
    ui.select(choices, {
      prompt = prompt,
      format_item = function(choice)
        local detail = choice.provider_name or choice.provider
        if
          type(catalog.default) == 'table'
          and catalog.default.provider == choice.provider
          and catalog.default.model == choice.model
        then
          detail = detail .. ' (default)'
        end
        return choice.model_name .. '  ' .. detail
      end,
    }, function(choice)
      if choice == nil then
        return
      end
      if #choice.efforts == 0 then
        apply(choice, nil)
        return
      end
      local efforts = {}
      local default_effort = nil
      for _, effort in ipairs(choice.efforts) do
        if effort.id == choice.default_effort then
          default_effort = effort
        else
          efforts[#efforts + 1] = effort
        end
      end
      if default_effort ~= nil then
        table.insert(efforts, 1, default_effort)
      end
      ui.select(efforts, {
        prompt = 'effort:',
        format_item = function(effort)
          if effort.id == choice.default_effort then
            return effort.name .. ' (default)'
          end
          return effort.name
        end,
      }, function(effort)
        if effort == nil then
          return
        end
        apply(choice, effort.id)
      end)
    end)
  end)
end

function init.select_permission()
  local rpc_handle = need_handle()
  if rpc_handle == nil then
    return
  end
  if mirror.open == nil then
    ui.show_error('開いているセッションがありません')
    return
  end
  local session_id = mirror.open.id
  rpc_handle.request('session.permission', { sessionId = mirror.open.id }, function(err, result)
    if err ~= nil then
      ui.show_error(err.message)
      return
    end
    local current = type(result) == 'table' and result.current or nil
    local prompt = 'permission:'
    if type(current) == 'string' and current ~= '' then
      prompt = 'permission (current: ' .. current .. '):'
    end
    local choices = {}
    local seen = {}
    for _, option in ipairs(type(result) == 'table' and result.options or {}) do
      if
        type(option) == 'table'
        and type(option.value) == 'string'
        and option.value ~= ''
        and not seen[option.value]
      then
        seen[option.value] = true
        local name = type(option.name) == 'string' and option.name ~= '' and option.name or option.value
        local description = type(option.description) == 'string' and option.description ~= '' and option.description
          or nil
        local is_default = option.value == result.defaultPreset
        choices[#choices + 1] = {
          value = option.value,
          name = name,
          description = description,
          is_default = is_default,
        }
      end
    end
    choices[#choices + 1] = { custom = true }
    ui.select(choices, {
      prompt = prompt,
      format_item = function(choice)
        if choice.custom then
          return '+ 自由入力…'
        end
        local detail = choice.value
        if choice.description ~= nil then
          detail = detail .. ' · ' .. choice.description
        end
        if choice.is_default then
          detail = 'default · ' .. detail
        end
        return choice.name .. '  ' .. detail
      end,
    }, function(choice)
      if choice == nil then
        return
      end
      if choice.custom then
        ui.input({ prompt = 'permission: ' }, function(text)
          if text == nil or text == '' then
            return
          end
          apply_permission(text, session_id)
        end)
        return
      end
      apply_permission(choice.value, session_id)
    end)
  end)
end

function init.keys(word)
  return ui.show_keys(word)
end

function init.shutdown()
  if not connected() then
    ui.show_error('未接続です')
    return
  end
  local rpc_handle = handle
  rpc_handle.request('shutdown', nil, function()
    connection_generation = connection_generation + 1
    reset_opens()
    rpc_handle.close()
    handle = nil
    drop_open_session()
    command_cache = { sessionId = nil, commands = {} }
    pending_commands = {}
    command_list_warned = false
    local activity = activity_module()
    if activity ~= nil then
      pcall(activity.clear)
    end
    state.clear_unread(mirror)
    ui.show_info('切断しました')
  end)
end

function init.status()
  local pending = state.pending_count(mirror)
  local busy = state.busy_count(mirror)
  if mirror.open ~= nil then
    return ui.status_string(connected(), { status = mirror.open.status }, pending, busy)
  end
  return ui.status_string(connected(), nil, pending, busy)
end

-- Lua の検索規則で require('dsh_nvim') と require('dsh_nvim.init') が同じファイルに解決されるため、両名で同一実体を返す
package.loaded['dsh_nvim'] = init
package.loaded['dsh_nvim.init'] = init

return init
