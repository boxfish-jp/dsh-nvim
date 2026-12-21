local clock = {}

function clock.format(time_ms, now_ms)
  now_ms = now_ms or os.time() * 1000
  local seconds = math.floor(time_ms / 1000)
  local now = os.date('*t', math.floor(now_ms / 1000))
  local date = os.date('*t', seconds)
  if date.year ~= now.year then
    return os.date('%Y/%m/%d %H:%M', seconds)
  end
  if date.month ~= now.month or date.day ~= now.day then
    return os.date('%m/%d %H:%M', seconds)
  end
  return os.date('%H:%M', seconds)
end

return clock
