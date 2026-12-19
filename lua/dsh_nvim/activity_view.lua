local activity_view = {}

local MARKS = { running = '●', completed = '✓', failed = '✗', stopped = '■', unknown = '○' }
local MIN_WIDTH = 24
local MAX_WIDTH = 60

activity_view.MIN_WIDTH = MIN_WIDTH
activity_view.MAX_WIDTH = MAX_WIDTH

local function mark_of(state)
  return MARKS[state] or MARKS.unknown
end

local function truncate(text, budget)
  if budget <= 0 then
    return ''
  end
  if vim.fn.strdisplaywidth(text) <= budget then
    return text
  end
  local ellipsis = '…'
  local target = budget - vim.fn.strdisplaywidth(ellipsis)
  if target <= 0 then
    return ellipsis
  end
  local low = 0
  local high = vim.fn.strchars(text)
  while low < high do
    local mid = math.ceil((low + high) / 2)
    if vim.fn.strdisplaywidth(vim.fn.strcharpart(text, 0, mid)) <= target then
      low = mid
    else
      high = mid - 1
    end
  end
  return vim.fn.strcharpart(text, 0, low) .. ellipsis
end

function activity_view.format_elapsed(ms)
  local total = math.max(0, math.floor((tonumber(ms) or 0) / 1000))
  if total < 60 then
    return total .. '秒'
  end
  local minutes = math.floor(total / 60)
  if minutes < 60 then
    local seconds = total % 60
    return seconds == 0 and (minutes .. '分') or (minutes .. '分' .. seconds .. '秒')
  end
  local hours = math.floor(minutes / 60)
  local rest = minutes % 60
  return rest == 0 and (hours .. '時間') or (hours .. '時間' .. rest .. '分')
end

local function elapsed_at(row, arrived_at, now)
  local base = tonumber(row.elapsedMs) or 0
  if row.state ~= 'running' then
    return base
  end
  return base + math.max(0, now - arrived_at)
end

function activity_view.view(current, arrived_at, now, limit)
  local rows = type(current) == 'table' and type(current.rows) == 'table' and current.rows or {}
  local parent = type(current) == 'table'
      and type(current.parent) == 'string'
      and current.parent ~= ''
      and current.parent
    or nil
  local cap = math.min(MAX_WIDTH, math.max(1, tonumber(limit) or MAX_WIDTH))
  local entries = {}
  if parent ~= nil then
    entries[#entries + 1] =
      { id = parent, kind = 'parent', key = 'parent:' .. parent, state = 'parent', title = '親に戻る' }
  end
  for _, row in ipairs(rows) do
    if type(row) == 'table' and type(row.id) == 'string' then
      local state = row.state
      if state ~= 'running' and state ~= 'completed' and state ~= 'failed' and state ~= 'stopped' then
        state = 'unknown'
      end
      local kind = row.kind == 'job' and 'job' or 'subagent'
      entries[#entries + 1] = {
        id = row.id,
        kind = kind,
        key = kind .. ':' .. row.id,
        state = state,
        title = type(row.title) == 'string' and row.title ~= '' and row.title or row.id,
        elapsed = elapsed_at(row, arrived_at, now),
      }
    end
  end
  if #entries == 0 then
    local width = math.min(MIN_WIDTH, cap)
    return {
      entries = { { state = 'empty', line = truncate('実行中の処理はありません', width) } },
      width = width,
    }
  end
  local time_width = 0
  for _, entry in ipairs(entries) do
    if entry.elapsed ~= nil then
      entry.time = activity_view.format_elapsed(entry.elapsed)
      time_width = math.max(time_width, vim.fn.strdisplaywidth(entry.time))
    end
  end
  local natural = 0
  for _, entry in ipairs(entries) do
    local prefix = entry.state == 'parent' and '← ' or (mark_of(entry.state) .. ' ')
    local width = vim.fn.strdisplaywidth(prefix .. entry.title)
    if entry.time ~= nil then
      width = width + 2 + time_width
    end
    natural = math.max(natural, width)
  end
  local width = math.min(math.max(natural, math.min(MIN_WIDTH, cap)), cap)
  for _, entry in ipairs(entries) do
    if entry.state == 'parent' then
      entry.mark = '←'
      entry.mark_end = #entry.mark
      entry.line = truncate('← ' .. entry.title, width)
    else
      local mark = mark_of(entry.state)
      local prefix = mark .. ' '
      local time = entry.time
      local time_budget = time ~= nil and (vim.fn.strdisplaywidth(time) + 1) or 0
      local title_budget = width - vim.fn.strdisplaywidth(prefix) - time_budget
      if title_budget < 1 and time ~= nil then
        time = nil
        title_budget = width - vim.fn.strdisplaywidth(prefix)
      end
      local title = truncate(entry.title, math.max(0, title_budget))
      local line = prefix .. title
      entry.mark = mark
      entry.mark_end = #mark
      if time ~= nil then
        local gap = width - vim.fn.strdisplaywidth(line) - vim.fn.strdisplaywidth(time)
        if gap >= 1 then
          entry.time_start = #line + gap
          entry.time_end = entry.time_start + #time
          line = line .. string.rep(' ', gap) .. time
        else
          entry.time = nil
        end
      end
      if vim.fn.strdisplaywidth(line) > width then
        line = truncate(line, width)
      end
      entry.line = line
    end
  end
  return { entries = entries, width = width }
end

function activity_view.selectable_index(entries, line, delta)
  if delta == 0 then
    if entries[line] ~= nil and entries[line].key ~= nil then
      return line
    end
    return nil
  end
  local candidate = line + delta
  while candidate >= 1 and candidate <= #entries do
    if entries[candidate].key ~= nil then
      return candidate
    end
    candidate = candidate + delta
  end
  return nil
end

function activity_view.edge_index(entries, position)
  if position == 'last' then
    for index = #entries, 1, -1 do
      if entries[index].key ~= nil then
        return index
      end
    end
    return nil
  end
  for index = 1, #entries do
    if entries[index].key ~= nil then
      return index
    end
  end
  return nil
end

activity_view._test = {
  truncate = truncate,
}

return activity_view
