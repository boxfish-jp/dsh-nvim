local highlights = require('dsh_nvim.highlights')
local metrics = require('dsh_nvim.metrics')

local statusline = {}

local STATUS_GROUPS = {
  busy = highlights.groups.status_busy,
  idle = highlights.groups.status_idle,
  error = highlights.groups.status_error,
}

function statusline.literal_text(text)
  return text:gsub('[\r\n]+', ' '):gsub('%%', '%%%%')
end

local function elapsed_text(elapsed_ms)
  local seconds = math.max(0, math.floor(elapsed_ms / 1000))
  if seconds < 60 then
    return seconds .. '秒'
  end
  return math.floor(seconds / 60) .. '分'
end

local function turn_segment(session_state, now_ms)
  local status = nil
  if type(session_state) == 'table' then
    status = session_state.status
  end
  if status == 'busy' then
    local started_at = session_state.turn_started_at
    if type(started_at) ~= 'number' then
      return '実行中'
    end
    return '実行中 ' .. elapsed_text(now_ms - started_at)
  end
  if status == 'idle' then
    return '待機中'
  end
  if status == 'error' then
    return 'エラー'
  end
  return '--'
end

local function trimmed_decimal(value)
  return (string.format('%.1f', value):gsub('%.0$', ''))
end

local function compact_count(value)
  local millions = value / 1000000
  if millions >= 0.99995 then
    return trimmed_decimal(millions) .. 'M'
  end
  local thousands = value / 1000
  if thousands >= 0.99995 then
    return trimmed_decimal(thousands) .. 'k'
  end
  return trimmed_decimal(value)
end

local function context_segment(session_state)
  local source = session_state.metrics
  local used = metrics.field(source, 'prompt_tokens')
  local limit = metrics.field(source, 'context_window')
  if limit ~= nil and limit <= 0 then
    limit = nil
  end
  if used ~= nil and limit ~= nil then
    local percent = math.floor(used / limit * 100 + 0.5)
    return 'ctx ' .. percent .. '% ' .. compact_count(used) .. '/' .. compact_count(limit)
  end
  if used ~= nil then
    return 'ctx ' .. compact_count(used)
  end
  if limit ~= nil then
    return 'ctx --/' .. compact_count(limit)
  end
  return 'ctx --'
end

local function speed_segment(session_state)
  local speed = metrics.field(session_state.metrics, 'tokens_per_second')
  if speed == nil then
    return '-- tok/s'
  end
  return trimmed_decimal(speed) .. ' tok/s'
end

function statusline.segments(session_state, now_ms, edit_text)
  local parts = {}
  if edit_text ~= nil then
    parts[#parts + 1] = { text = edit_text, group = highlights.groups.status_busy, kind = 'edit' }
  end
  if type(session_state) ~= 'table' then
    parts[#parts + 1] = { text = '--', group = highlights.groups.status_unknown, kind = 'turn' }
    return parts
  end
  parts[#parts + 1] = {
    text = turn_segment(session_state, now_ms),
    group = STATUS_GROUPS[session_state.status] or highlights.groups.status_unknown,
    kind = 'turn',
  }
  parts[#parts + 1] =
    { text = context_segment(session_state), group = highlights.groups.status_context, kind = 'context' }
  parts[#parts + 1] = { text = speed_segment(session_state), group = highlights.groups.status_speed, kind = 'speed' }
  return parts
end

function statusline.text(session_state, now_ms, edit_text)
  return table.concat(statusline.segment_texts(session_state, now_ms, edit_text), '  ')
end

function statusline.segment_texts(session_state, now_ms, edit_text)
  return vim.tbl_map(function(segment)
    return segment.text
  end, statusline.segments(session_state, now_ms, edit_text))
end

function statusline.highlighted(session_state, now_ms, edit_text)
  local parts = vim.tbl_map(function(segment)
    return '%#' .. segment.group .. '#' .. statusline.literal_text(segment.text) .. '%*'
  end, statusline.segments(session_state, now_ms, edit_text))
  return table.concat(parts, '  ')
end

return statusline
