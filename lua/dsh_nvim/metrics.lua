local metrics = {}

function metrics.number(value)
  if type(value) ~= 'number' or value ~= value or value < 0 or value == math.huge then
    return nil
  end
  return value
end

function metrics.from_wire(value)
  if type(value) ~= 'table' then
    return nil
  end
  local normalized = {
    prompt_tokens = metrics.number(value.promptTokens),
    context_window = metrics.number(value.contextWindow),
    tokens_per_second = metrics.number(value.tokensPerSecond),
  }
  if next(normalized) == nil then
    return nil
  end
  return normalized
end

function metrics.field(source, key)
  if type(source) ~= 'table' then
    return nil
  end
  return metrics.number(source[key])
end

return metrics
