local codec = {}

codec.null = {}

local function encode_string(text)
  return '"'
    .. text:gsub('[%z\1-\31\\"]', function(char)
      if char == '"' then
        return '\\"'
      elseif char == '\\' then
        return '\\\\'
      elseif char == '\n' then
        return '\\n'
      elseif char == '\r' then
        return '\\r'
      elseif char == '\t' then
        return '\\t'
      elseif char == '\b' then
        return '\\b'
      elseif char == '\f' then
        return '\\f'
      end
      return string.format('\\u%04x', string.byte(char))
    end)
    .. '"'
end

local function is_array(value)
  if type(value) ~= 'table' then
    return false
  end
  local count = 0
  for key in pairs(value) do
    if type(key) ~= 'number' or key < 1 or key % 1 ~= 0 then
      return false
    end
    count = count + 1
  end
  return count == #value
end

local function encode_value(value)
  local kind = type(value)
  if kind == 'string' then
    return encode_string(value)
  elseif kind == 'number' then
    if value ~= value or value == math.huge or value == -math.huge then
      error('cannot encode non-finite number')
    end
    return tostring(value)
  elseif kind == 'boolean' then
    return value and 'true' or 'false'
  elseif kind == 'table' then
    if value == codec.null or (next(value) == nil) then
      if value == codec.null then
        return 'null'
      end
      return '[]'
    end
    if is_array(value) then
      local parts = {}
      for index = 1, #value do
        parts[index] = encode_value(value[index])
      end
      return '[' .. table.concat(parts, ',') .. ']'
    end
    local parts = {}
    for key, member in pairs(value) do
      if type(key) ~= 'string' then
        error('cannot encode non-string object key')
      end
      parts[#parts + 1] = encode_string(key) .. ':' .. encode_value(member)
    end
    return '{' .. table.concat(parts, ',') .. '}'
  end
  error('cannot encode value of type ' .. kind)
end

function codec.encode_line(value)
  return encode_value(value) .. '\n'
end

function codec.decode_line(line)
  local body = line
  if body:sub(-1) == '\r' then
    body = body:sub(1, -2)
  end
  if body:match('^%s*$') then
    return { kind = 'empty' }
  end
  local ok, value = pcall(vim.json.decode, body)
  if not ok then
    return { kind = 'invalid', raw = line }
  end
  return { kind = 'value', value = value }
end

function codec.split_buffer(buffered, chunk)
  buffered = buffered .. chunk
  local lines = {}
  while true do
    local stop = buffered:find('\n', 1, true)
    if stop == nil then
      break
    end
    lines[#lines + 1] = buffered:sub(1, stop - 1)
    buffered = buffered:sub(stop + 1)
  end
  return lines, buffered
end

local function is_id(value)
  return type(value) == 'string' or type(value) == 'number'
end

local function is_non_empty_string(value)
  return type(value) == 'string' and value ~= ''
end

local function is_wire_error(value)
  return type(value) == 'table' and type(value.code) == 'number' and type(value.message) == 'string'
end

function codec.parse_line(line)
  local decoded = codec.decode_line(line)
  if decoded.kind ~= 'value' then
    return decoded
  end
  local value = decoded.value
  if type(value) ~= 'table' then
    return { kind = 'invalid', code = -32600, raw = line }
  end
  if value.kind == 'response' then
    if not is_id(value.id) then
      return { kind = 'invalid', code = -32600, raw = line }
    end
    local has_result = value.result ~= nil
    local has_error = value.error ~= nil
    if has_result == has_error then
      return { kind = 'invalid', code = -32600, raw = line }
    end
    if has_error then
      if not is_wire_error(value.error) then
        return { kind = 'invalid', code = -32600, raw = line }
      end
      return { kind = 'response', id = value.id, error = value.error }
    end
    return { kind = 'response', id = value.id, result = value.result }
  end
  if value.kind == 'notification' then
    if not is_non_empty_string(value.method) then
      return { kind = 'invalid', code = -32600, raw = line }
    end
    if value.id ~= nil then
      return { kind = 'invalid', code = -32600, raw = line }
    end
    if value.params == nil then
      return { kind = 'notification', method = value.method }
    end
    return { kind = 'notification', method = value.method, params = value.params }
  end
  return { kind = 'invalid', code = -32600, raw = line }
end

function codec.make_request(id, method, params)
  if not is_id(id) then
    error('request id must be a string or number')
  end
  if not is_non_empty_string(method) then
    error('method must be a non-empty string')
  end
  if params == nil then
    return codec.encode_line({ jsonrpc = '2.0', id = id, method = method })
  end
  return codec.encode_line({ jsonrpc = '2.0', id = id, method = method, params = params })
end

function codec.make_notification(method, params)
  if not is_non_empty_string(method) then
    error('method must be a non-empty string')
  end
  if params == nil then
    return codec.encode_line({ jsonrpc = '2.0', method = method })
  end
  return codec.encode_line({ jsonrpc = '2.0', method = method, params = params })
end

return codec
