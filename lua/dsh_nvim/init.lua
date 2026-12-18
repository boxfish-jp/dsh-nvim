local bridge = require('dsh_nvim.bridge')
local interaction = require('dsh_nvim.interaction')
local state = require('dsh_nvim.state')
local ui = require('dsh_nvim.ui')

local init = {}

local mirror = state.new()
local buffers = {}
local handle = nil
local connecting = false
local connection_generation = 0
local connection_listeners = {}
local config = { node_cmd = nil, bridge_entry = nil, token_url = nil }

local function connected()
  return handle ~= nil
end

local function need_handle()
  if not connected() then
    ui.show_error('未接続です。:DshConnect <url> で接続してください')
    return nil
  end
  return handle
end

local function chat_module()
  local ok, chat = pcall(require, 'dsh_nvim.chat')
  if ok then
    return chat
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

local function notify_neotree_pending()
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
    local ok = state.apply_items(mirror, params.sessionId, params.revision, params.change)
    if ok and mirror.open ~= nil and params.sessionId == mirror.open.id then
      local bufnr = ui.ensure_buffer(buffers, mirror.open.id)
      ui.render(bufnr, mirror.open.items)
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
    state.apply_state(mirror, params.sessionId, {
      status = params.status,
      has_more = params.hasMore,
      revision = params.revision,
    })
  elseif method == 'session.meta' then
    if state.apply_meta(mirror, params) then
      local chat = chat_module()
      if chat ~= nil and type(chat.update_winbar) == 'function' then
        pcall(chat.update_winbar)
      end
    end
  elseif method == 'interaction' then
    if type(params.request) ~= 'table' then
      return
    end
    if state.add_interaction(mirror, params.request) then
      notify_neotree_pending()
      refresh_chat_pending()
    end
  elseif method == 'interaction.closed' then
    if type(params.id) ~= 'string' then
      return
    end
    if state.close_interaction(mirror, params.id) ~= nil then
      notify_neotree_pending()
      refresh_chat_pending()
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
  local snapshot = {}
  for i, listener in ipairs(connection_listeners) do
    snapshot[i] = listener
  end
  for _, listener in ipairs(snapshot) do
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
  local trimmed = line:match('^%s*(.-)%s*$') or ''
  for _ = 1, 3 do
    if trimmed:sub(1, 9) ~= 'dsh-nvim:' then
      break
    end
    trimmed = trimmed:sub(10):match('^%s*(.-)%s*$') or ''
  end
  for _, label in ipairs(log_labels) do
    local prefix = label .. ':'
    if trimmed:sub(1, #prefix) == prefix then
      trimmed = trimmed:sub(#prefix + 1):match('^%s*(.-)%s*$') or ''
      break
    end
  end
  local class_message = trimmed:match('^[A-Z][A-Za-z]*Error:%s*(.+)$') or trimmed:match('^Error:%s*(.+)$')
  if class_message ~= nil then
    trimmed = class_message:match('^%s*(.-)%s*$') or ''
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
    if trimmed ~= ''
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
      and trimmed:match('^file://[^%s]+:%d+') == nil then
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
  if candidate:find('node が見つかりません', 1, true) ~= nil
    or candidate:find('wire version', 1, true) ~= nil
    or candidate:find('bridge を起動できませんでした', 1, true) ~= nil then
    return candidate
  end
  if candidate:find('usage:', 1, true) ~= nil
    or candidate:find('token-url', 1, true) ~= nil
    or candidate:find('token url must carry', 1, true) ~= nil then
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
    for i, listener in ipairs(connection_listeners) do
      if listener == fn then
        table.remove(connection_listeners, i)
        return
      end
    end
  end
end

function init.connect(url)
  if config.bridge_entry == nil and (env_value('DSH_NVIM_NODE') ~= nil or env_value('DSH_NVIM_BRIDGE') ~= nil) then
    init.setup()
  end
  if config.bridge_entry == nil then
    ui.show_error('setup が呼ばれていません。setup({ node_cmd = ..., bridge_entry = ... }) か環境変数 DSH_NVIM_NODE / DSH_NVIM_BRIDGE を設定してください（--clean を外すと同梱ラッパーの setup が走ります）')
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
    ui.show_error('接続先がありません。:DshConnect <url> で指定するか、setup({ token_url = ... }) を設定してください')
    return
  end
  if vim.fn.filereadable(config.bridge_entry) == 0 then
    ui.show_error('bridge が見つかりません: ' .. config.bridge_entry .. '（bridge_entry / DSH_NVIM_BRIDGE を確認してください）')
    return
  end
  connecting = true
  connection_generation = connection_generation + 1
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
      if handle ~= nil then
        handle = nil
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
      end
    end
    local entries = {}
    for _, session_id in ipairs(mirror.order) do
      entries[#entries + 1] = mirror.sessions[session_id]
    end
    callback(entries)
  end)
  return true
end

function init.list()
  init.sessions(function(entries, err)
    if err ~= nil then
      return
    end
    local visible = {}
    for _, entry in ipairs(entries) do
      if entry.origin ~= 'subagent' then
        visible[#visible + 1] = entry
      end
    end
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

function init.new_session()
  local rpc_handle = need_handle()
  if rpc_handle == nil then
    return
  end
  rpc_handle.request('sessions.create', {}, function(err, result)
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
  rpc_handle.request('session.open', { sessionId = session_id }, function(err, result)
    if err ~= nil then
      ui.show_error(err.message)
      return
    end
    state.open_session(mirror, result.sessionId, result.items or {}, result.revision or 0, {
      status = result.state.status,
      has_more = result.state.hasMore,
      revision = result.revision or 0,
    })
    state.apply_meta(mirror, result.meta)
    refresh_current()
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
    local chat = chat_module()
    if chat ~= nil then
      chat.show_placeholder()
    end
    ui.show_info('閉じました')
  end)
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
    rpc_handle.close()
    handle = nil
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
