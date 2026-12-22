local state = {}

function state.new()
  return {
    sessions = {},
    order = {},
    open = nil,
    pending = {},
    pending_order = {},
    unread = {},
  }
end

function state.set_sessions(mirror, sessions)
  mirror.sessions = {}
  mirror.order = {}
  for _, session in ipairs(sessions) do
    mirror.sessions[session.id] = session
    mirror.order[#mirror.order + 1] = session.id
  end
end

function state.get_session(mirror, session_id)
  return mirror.sessions[session_id]
end

function state.open_session(mirror, session_id, items, revision, session_state, queue)
  mirror.open = {
    id = session_id,
    items = vim.list_slice(items),
    queue = vim.list_slice(queue or {}),
    revision = revision,
    status = session_state.status,
    has_more = session_state.has_more,
    turn_started_at = session_state.turn_started_at,
    metrics = session_state.metrics,
  }
end

function state.apply_queue(mirror, params)
  if type(params) ~= 'table' or type(params.sessionId) ~= 'string' or type(params.items) ~= 'table' then
    return false
  end
  if mirror.open == nil or mirror.open.id ~= params.sessionId then
    return false
  end
  mirror.open.queue = vim.list_slice(params.items)
  return true
end

function state.release(mirror)
  mirror.open = nil
end

function state.apply_items(mirror, session_id, revision, change)
  if mirror.open == nil or mirror.open.id ~= session_id then
    return false
  end
  local items = mirror.open.items
  local first
  if change.kind == 'replace' then
    items = {}
    mirror.open.items = items
    first = 1
  elseif change.kind == 'patch' then
    local from = change.from
    if type(from) ~= 'number' or from < 0 or from % 1 ~= 0 then
      return false
    end
    for index = #items, from + 1, -1 do
      items[index] = nil
    end
    first = from + 1
  else
    first = #items + 1
  end
  for _, item in ipairs(change.items) do
    items[#items + 1] = item
  end
  mirror.open.revision = revision
  if change.kind == 'append' and #change.items == 0 then
    return false
  end
  return true, first
end

function state.apply_state(mirror, session_id, session_state)
  if mirror.open == nil or mirror.open.id ~= session_id then
    return false
  end
  mirror.open.status = session_state.status
  mirror.open.has_more = session_state.has_more
  mirror.open.turn_started_at = session_state.turn_started_at
  mirror.open.metrics = session_state.metrics
  mirror.open.revision = session_state.revision
  return true
end

local function meta_string(value)
  if type(value) == 'string' and value ~= '' then
    return value
  end
  return nil
end

function state.apply_meta(mirror, params)
  if type(params) ~= 'table' or type(params.sessionId) ~= 'string' then
    return false
  end
  if mirror.open == nil or mirror.open.id ~= params.sessionId then
    return false
  end
  mirror.open.meta = {
    provider = meta_string(params.provider),
    model = meta_string(params.model),
    effort = meta_string(params.effort),
    permission = meta_string(params.permission),
  }
  return true
end

local function same_unread(left, right)
  for session_id in pairs(left) do
    if right[session_id] ~= true then
      return false
    end
  end
  for session_id in pairs(right) do
    if left[session_id] ~= true then
      return false
    end
  end
  return true
end

function state.apply_unread(mirror, params)
  if type(params) ~= 'table' then
    return false
  end
  if params.type == 'baseline' then
    if type(params.unread) ~= 'table' or not vim.islist(params.unread) then
      return false
    end
    local unread = {}
    for _, session_id in ipairs(params.unread) do
      if type(session_id) == 'string' and session_id ~= '' then
        unread[session_id] = true
      end
    end
    if same_unread(mirror.unread, unread) then
      return false
    end
    mirror.unread = unread
    return true
  end
  if
    params.type ~= 'changed'
    or type(params.sessionId) ~= 'string'
    or params.sessionId == ''
    or type(params.unread) ~= 'boolean'
  then
    return false
  end
  if params.unread then
    if mirror.unread[params.sessionId] == true then
      return false
    end
    mirror.unread[params.sessionId] = true
  else
    if mirror.unread[params.sessionId] == nil then
      return false
    end
    mirror.unread[params.sessionId] = nil
  end
  return true
end

function state.is_unread(mirror, session_id)
  return mirror.unread[session_id] == true
end

function state.clear_unread(mirror)
  mirror.unread = {}
end

function state.add_interaction(mirror, request)
  if type(request) ~= 'table' or type(request.id) ~= 'string' then
    return false
  end
  if mirror.pending[request.id] ~= nil then
    return false
  end
  mirror.pending[request.id] = request
  mirror.pending_order[#mirror.pending_order + 1] = request.id
  return true
end

function state.close_interaction(mirror, interaction_id)
  local request = mirror.pending[interaction_id]
  if request == nil then
    return nil
  end
  mirror.pending[interaction_id] = nil
  mirror.pending_order = vim.tbl_filter(function(kept)
    return kept ~= interaction_id
  end, mirror.pending_order)
  return request
end

function state.pending_list(mirror)
  return vim.tbl_map(function(interaction_id)
    return mirror.pending[interaction_id]
  end, mirror.pending_order)
end

function state.pending_count(mirror)
  return #mirror.pending_order
end
-- 数えるのは表示中以外のルートセッションでbusyのもののみ。subagentは一覧非表示のため数えない
function state.busy_count(mirror)
  local open_id = nil
  if mirror.open ~= nil then
    open_id = mirror.open.id
  end
  local count = 0
  for id, session in pairs(mirror.sessions) do
    if id ~= open_id and session.origin ~= 'subagent' and session.status == 'busy' then
      count = count + 1
    end
  end
  return count
end

return state
