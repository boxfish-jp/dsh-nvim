local state = {}

function state.new()
  return {
    sessions = {},
    order = {},
    open = nil,
    pending = {},
    pending_order = {},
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
  local copied = {}
  for index, item in ipairs(items) do
    copied[index] = item
  end
  local queued = {}
  for index, item in ipairs(queue or {}) do
    queued[index] = item
  end
  mirror.open = {
    id = session_id,
    items = copied,
    queue = queued,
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
  local copied = {}
  for index, item in ipairs(params.items) do
    copied[index] = item
  end
  mirror.open.queue = copied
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
  for index, kept in ipairs(mirror.pending_order) do
    if kept == interaction_id then
      table.remove(mirror.pending_order, index)
      break
    end
  end
  return request
end

function state.pending_list(mirror)
  local out = {}
  for _, interaction_id in ipairs(mirror.pending_order) do
    out[#out + 1] = mirror.pending[interaction_id]
  end
  return out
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
